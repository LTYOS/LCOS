#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSTaskRegistry.h"
#import "LCOSAppModel.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <objc/message.h>

/// 由 LCOSCore+Window 的窗口级门禁维护：后台在台上时任何非 LCOS 窗口都不接受触摸。
extern BOOL LCOSBackgroundGateActive;
/// 跨进程门禁心跳：客应用在别的进程里，宿主进后台时通知它关掉自己的窗口。
FOUNDATION_EXPORT void LCOSBackgroundGateHeartbeatBegin(void);
FOUNDATION_EXPORT void LCOSBackgroundGateHeartbeatEnd(void);

/// 后台页自己的触摸阶段（宿主原始触摸唯一来源）。
typedef NS_ENUM(NSInteger, LCOSBackgroundTouchPhase) {
    LCOSBackgroundTouchPhaseBegan = 0,
    LCOSBackgroundTouchPhaseMoved = 1,
    LCOSBackgroundTouchPhaseEnded = 2,
    LCOSBackgroundTouchPhaseCancelled = 3,
};

// 托管场景的 CALayerHost 在 Core Animation 命中层截走卡片触摸（UIKit 关窗口/容器/识别器都挡不住，
// 见 ref/LC-SS-widget-export LCOrbitTaskPlacement -suppressLayerInput）。后台门禁递归关闭任务层树的
// allowsHitTesting（私有属性，用 selector 调），把卡片区触摸让给宿主 switcher；退出后台原值恢复。
static BOOL LCOSBackgroundLayerAllowsHitTesting(CALayer *layer) {
    SEL get = NSSelectorFromString(@"allowsHitTesting");
    if (!layer || ![layer respondsToSelector:get]) return YES;
    return ((BOOL (*)(id, SEL))objc_msgSend)(layer, get);
}

static void LCOSBackgroundLayerSetAllowsHitTesting(CALayer *layer, BOOL value) {
    SEL set = NSSelectorFromString(@"setAllowsHitTesting:");
    if (!layer || ![layer respondsToSelector:set]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(layer, set, value);
}

static void LCOSBackgroundCollectBlockedLayers(CALayer *layer,
                                               NSMutableArray<CALayer *> *layers,
                                               NSMutableArray<NSNumber *> *values,
                                               NSHashTable<CALayer *> *seen,
                                               NSMutableArray<NSString *> *newClasses) {
    if (!layer) return;
    if (![seen containsObject:layer]) {
        [seen addObject:layer];
        [layers addObject:layer];
        [values addObject:@(LCOSBackgroundLayerAllowsHitTesting(layer))];
        NSString *className = NSStringFromClass(layer.class);
        if (className.length && ![newClasses containsObject:className]) [newClasses addObject:className];
    }
    if (LCOSBackgroundLayerAllowsHitTesting(layer)) LCOSBackgroundLayerSetAllowsHitTesting(layer, NO);
    for (CALayer *child in layer.sublayers) {
        LCOSBackgroundCollectBlockedLayers(child, layers, values, seen, newClasses);
    }
}

CGFloat const LCOSSwitcherCardScale = 0.681;

// 卡片垂直中心（占屏高）。折叠槽位都以屏宽比例定义，换机型不用改代码。
static const CGFloat kLCOSCardCenterY = 0.49;
// d = -2 / -1 / 0 / +1 四个槽位的左边缘：0、10%、20%、68%。
static const CGFloat kLCOSSlotRatios[4] = {0.00, 0.10, 0.20, 0.68};
// 4 张卡时的水平微调：2 号左移 18（1 号图标正好贴住 2 号图标），
// 3 号右移 18，4 号右移 36（2 倍）。只有 4 张卡时生效，3 张卡保持原槽位。
static const CGFloat kLCOSSlotOffsets[4] = {0.0, -18.0, 18.0, 36.0};
// 4 张卡时以焦点卡为准的高度增量：4 号上下各外扩 5（一个视觉导航条宽度），
// 2 号比焦点小 10，1 号比焦点小 20。宽度按同一比例跟着变。
static const CGFloat kLCOSSizeDeltas[4] = {-20.0, -10.0, 0.0, 10.0};
// 卡片视觉半径：60 × 0.681 ≈ 41。卡片大小不同，按 scale 反算图层半径才能一样。
static const CGFloat kLCOSCardVisualRadius = 41.0;
static const CGFloat kLCOSLabelGap = 42.0;    // 30pt 标签 + 12pt 间距
static const CGFloat kLCOSLabelInset = 22.0;  // 标签左边缘相对卡片左边缘
// 收拢态里 2 号的位置：平时 1 号露出宽度（26pt）的一半。
static const CGFloat kLCOSCompactMiddleX = 13.0;
// 收缩态叠堆后继续左滑：贴边再缩小一点（指数阻尼平滑趋近最多 5%，不再线性硬截断）。
static const CGFloat kLCOSStackShrinkMaxScale = 0.05;
static const CGFloat kLCOSStackShrinkSoftness = 80.0;
// 松手惯性：主人确认先按 0.30s 滑行时间常数（v×0.30/233.72 页），左右同式、慢拖最近页、快甩至少一张。
static const CGFloat kLCOSMomentumCoastSeconds = 0.30;
static const CGFloat kLCOSFlickMinVelocity = 300.0;
// 左端越界橡皮筋：初始斜率 0.45，平滑趋近最大 160pt（不再线性到 200pt 硬截断）。
static const CGFloat kLCOSOverscrollResistance = 0.45;
static const CGFloat kLCOSOverscrollLimit = 160.0;
// 正常换页从释放瞬间的卡片 rect/alpha 用 0.35s easeOut 混合到目标槽位。
static const CGFloat kLCOSDragSettleDuration = 0.35;
// 越界/回原位松手：0.50s 临界阻尼弹簧（起始速度为 0，平滑收敛，不再 easeOut 3× 猛回）。
static const CGFloat kLCOSSpringSettleDuration = 0.50;
// 左端越界回弹单独用更柔的 0.80s smoothstep（起止速度为 0；右端回弹保持 0.50s 不动）。
static const CGFloat kLCOSLeftSpringSettleDuration = 0.80;
// 桌面进后台：卡片从屏幕左缘外滑入，起始略大于终点卡（同步缩回正常大小）；相邻卡再往左错开。
static const CGFloat kLCOSEntryStartScale = 1.18;
static const CGFloat kLCOSEntryStackGap = 40.0;

// 删卡补位：按每张卡自己的 fromRect → 目标 rect 做缓动，避免“重排索引+动画 deckPos”导致右侧卡首帧跳一槽。
static inline CGRect LCOSRectLerp(CGRect from, CGRect to, CGFloat t) {
    return CGRectMake(from.origin.x + (to.origin.x - from.origin.x) * t,
                      from.origin.y + (to.origin.y - from.origin.y) * t,
                      from.size.width + (to.size.width - from.size.width) * t,
                      from.size.height + (to.size.height - from.size.height) * t);
}

static inline CGFloat LCOSEaseInOutCubic(CGFloat t) {
    t = MAX(0.0, MIN(1.0, t));
    return (t < 0.5) ? (4.0 * t * t * t) : (1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0);
}


#pragma mark - Core Animation 关键帧（进场/激活/退场/松手走渲染服务器插值）

// 动画组前缀：同一类动画用统一 key 前缀，便于取消时整组移除。
static NSString *const kLCOSAnimEntryPrefix = @"lcos.entry.";
static NSString *const kLCOSAnimSettlePrefix = @"lcos.settle.";
static NSString *const kLCOSAnimActivatePrefix = @"lcos.activate.";
static NSString *const kLCOSAnimExitPrefix = @"lcos.exit.";

typedef NS_ENUM(NSInteger, LCOSEaseKind) {
    LCOSEaseKindLinear = 0,
    LCOSEaseKindOutCubic,
    LCOSEaseKindInOutCubic,
    LCOSEaseKindInQuad,
    LCOSEaseKindSmoothstep,
    LCOSEaseKindSpring,
};

static CGFloat LCOSEaseKindValue(LCOSEaseKind kind, CGFloat t) {
    t = MAX(0.0, MIN(1.0, t));
    switch (kind) {
        case LCOSEaseKindOutCubic: return 1.0 - pow(1.0 - t, 3.0);
        case LCOSEaseKindInOutCubic:
            return (t < 0.5) ? (4.0 * t * t * t) : (1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0);
        case LCOSEaseKindInQuad: return t * t;
        case LCOSEaseKindSmoothstep: return t * t * (3.0 - 2.0 * t);
        case LCOSEaseKindSpring: {
            CGFloat x = 8.5 * t;
            return 1.0 - (1.0 + x) * exp(-x);
        }
        case LCOSEaseKindLinear:
        default: return t;
    }
}

static NSArray<NSNumber *> *LCOSKeyframeTimes(NSUInteger steps) {
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:steps + 1];
    for (NSUInteger i = 0; i <= steps; i++) [times addObject:@((CGFloat)i / (CGFloat)MAX(1, steps))];
    return times;
}

static CAKeyframeAnimation *LCOSKeyframePosition(CGPoint from, CGPoint to, CFTimeInterval duration,
                                                 LCOSEaseKind ease, NSUInteger steps) {
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:steps + 1];
    NSArray<NSNumber *> *times = LCOSKeyframeTimes(steps);
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat e = LCOSEaseKindValue(ease, i / (CGFloat)MAX(1, steps));
        [values addObject:[NSValue valueWithCGPoint:
            CGPointMake(from.x + (to.x - from.x) * e, from.y + (to.y - from.y) * e)]];
    }
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    animation.values = values;
    animation.keyTimes = times;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    animation.fillMode = kCAFillModeBoth;
    animation.removedOnCompletion = YES;
    return animation;
}

static CAKeyframeAnimation *LCOSKeyframeTransformScale(CGFloat fromScale, CGFloat toScale, CFTimeInterval duration,
                                                       LCOSEaseKind ease, NSUInteger steps) {
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:steps + 1];
    NSArray<NSNumber *> *times = LCOSKeyframeTimes(steps);
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat e = LCOSEaseKindValue(ease, i / (CGFloat)MAX(1, steps));
        CGFloat scale = fromScale + (toScale - fromScale) * e;
        [values addObject:[NSValue valueWithCATransform3D:CATransform3DMakeScale(scale, scale, 1.0)]];
    }
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    animation.values = values;
    animation.keyTimes = times;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    animation.fillMode = kCAFillModeBoth;
    animation.removedOnCompletion = YES;
    return animation;
}

static CAKeyframeAnimation *LCOSKeyframeOpacity(CGFloat fromOpacity, CGFloat toOpacity, CFTimeInterval duration,
                                                LCOSEaseKind ease, NSUInteger steps) {
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:steps + 1];
    NSArray<NSNumber *> *times = LCOSKeyframeTimes(steps);
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat e = LCOSEaseKindValue(ease, i / (CGFloat)MAX(1, steps));
        [values addObject:@(fromOpacity + (toOpacity - fromOpacity) * e)];
    }
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    animation.values = values;
    animation.keyTimes = times;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    animation.fillMode = kCAFillModeBoth;
    animation.removedOnCompletion = YES;
    return animation;
}

static void LCOSRemoveAnimationsWithPrefix(CALayer *layer, NSString *prefix) {
    if (!layer || prefix.length == 0) return;
    for (NSString *key in [layer.animationKeys copy]) {
        if ([key hasPrefix:prefix]) [layer removeAnimationForKey:key];
    }
}

static CAKeyframeAnimation *LCOSKeyframeValues(NSString *keyPath, NSArray *values, NSArray<NSNumber *> *times,
                                               CFTimeInterval duration) {
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:keyPath];
    animation.values = values;
    animation.keyTimes = times;
    animation.duration = duration;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    animation.fillMode = kCAFillModeBoth;
    animation.removedOnCompletion = YES;
    return animation;
}

#pragma mark - 卡片上方的图标与名称

@interface LCOSCardBadge : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
- (void)applyName:(NSString *)name icon:(UIImage *)icon;
- (void)layoutForWidth:(CGFloat)width;
@end

@implementation LCOSCardBadge
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.clipsToBounds = YES;
        _iconView.layer.cornerRadius = 7;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_iconView];
        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        _nameLabel.textColor = UIColor.whiteColor;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _nameLabel.layer.shadowColor = UIColor.blackColor.CGColor;
        _nameLabel.layer.shadowOpacity = 0.5;
        _nameLabel.layer.shadowRadius = 6;
        _nameLabel.layer.shadowOffset = CGSizeMake(0, 1);
        [self addSubview:_nameLabel];
    }
    return self;
}

- (void)applyName:(NSString *)name icon:(UIImage *)icon {
    // 名字显隐只由 layoutLabelForPlacement 按 |delta| 连续写 alpha；这里不再做独立淡入。
    self.nameLabel.text = name;
    self.iconView.image = icon;
}

- (void)layoutForWidth:(CGFloat)width {
    // 图标尺寸固定：翻卡时不在 26/30 之间跳；名字常驻，只由 alpha 控制显隐。
    CGFloat iconSide = 30.0;
    self.iconView.frame = CGRectMake(0, 0, iconSide, iconSide);
    // 桌面图标 68.5pt 用 20pt 圆角，这里按同一比例换算，视觉上是同一条弧。
    self.iconView.layer.cornerRadius = MIN(20.0, iconSide * 20.0 / 68.5);
    self.nameLabel.hidden = NO;
    CGFloat textX = iconSide + 10.0;
    self.nameLabel.frame = CGRectMake(textX, 3, MAX(20, width - textX), 24);
}
@end


#pragma mark - 一张卡片

@interface LCOSCardPlacement : NSObject
@property (nonatomic, weak) UIView *task;
/// 卡片上一层透明挡板：只吸触摸，没有任何手势，后台里手指落不到应用。
@property (nonatomic, strong) UIView *shield;
@property (nonatomic, strong) LCOSCardBadge *label;
/// 卡片位（后台页坐标）。
@property (nonatomic, assign) CGRect cardRect;
@property (nonatomic, assign) BOOL wasHidden;
@property (nonatomic, assign) BOOL wasInteractive;
@property (nonatomic, assign) CGFloat wasAlpha;
@property (nonatomic, assign) CGFloat wasZ;
/// 标签最近一次排版宽度：宽度变化才重排内部子视图。
@property (nonatomic, assign) CGFloat lastLabelWidth;
/// 渲染缓存：只在几何/透明度变化时写 CALayer，避免每帧重复写 6 张远程场景。
@property (nonatomic, assign) CGSize cachedFullSize;
@property (nonatomic, assign) BOOL hasRenderedCard;
@property (nonatomic, assign) CGPoint lastCardCenter;
@property (nonatomic, assign) CGFloat lastCardScale;
@property (nonatomic, assign) CGFloat lastCardCornerRadius;
@property (nonatomic, assign) CGFloat lastCardOpacity;
@property (nonatomic, assign) CGFloat lastCardZ;
@property (nonatomic, assign) BOOL lastCardHiddenApplied;
@property (nonatomic, assign) CGPoint lastLabelPosition;
@property (nonatomic, assign) CGFloat lastLabelOpacity;
@property (nonatomic, assign) CGFloat lastNameAlpha;
@property (nonatomic, assign) BOOL hasLabelSnapshot;
/// 进场段：从 entryStartCenter 等比过渡到卡片位；entryStartTime=0 表示尚未起播（停在起点）。
@property (nonatomic, assign) BOOL entryActive;
@property (nonatomic, assign) CGPoint entryStartCenter;
@property (nonatomic, assign) CGFloat entryStartScale;
@property (nonatomic, assign) CGFloat entryStartAlpha;
@property (nonatomic, assign) NSTimeInterval entryDuration;
@property (nonatomic, assign) CFTimeInterval entryStartTime;
/// 竖直拖动/收起时这张卡的 y 位移（父视图坐标）；松手后由统一显示链接弹簧回 0。
@property (nonatomic, assign) CGFloat dragOffsetY;
/// 被手指拎起期间标签收掉，落位后再淡回。
@property (nonatomic, assign) BOOL labelLifted;
/// 上滑关闭动画（0.22s）与关闭后等待宿主移除期间的透明度/偏移。
@property (nonatomic, assign) CGFloat closeAlpha;
@property (nonatomic, assign) BOOL closedAway;
@property (nonatomic, assign) CGFloat closedOffsetY;
/// 点卡回应用：同一显示链接逐帧写 layer。
@property (nonatomic, assign) BOOL activating;
/// 删卡补位：删除前这张卡的 cardRect（当前视觉位置），补位期间向新槽位目标 rect 混合。
@property (nonatomic, assign) CGRect reflowFromRect;
@property (nonatomic, assign) BOOL reflowFromRectValid;
@property (nonatomic, assign) CGFloat reflowFromAlpha;
@end

@implementation LCOSCardPlacement
@end


#pragma mark - 触摸幕

// 后台期间盖在任务窗口最上面的一层：只吸触摸、什么都不做。
// 视图标志（userInteractionEnabled）会被宿主、修复闭包、收尾恢复反复改写，
// 这层不依赖任何标志：只要它在，落在应用画面上的手指就永远到不了应用。
@interface LCOSBackgroundCurtain : UIView
@end

@implementation LCOSBackgroundCurtain

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (event && event.type == UIEventTypeTouches) {
        // 不按 phase 过滤：hitTest 阶段新手指还没标记成 Began，过滤等于不记录。
        static NSUInteger LCOSCurtainLogs = 0;
        if (LCOSCurtainLogs < 400) {
            LCOSCurtainLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG curtain touch x=%.0f y=%.0f absorbed frame=%@",
                point.x, point.y, NSStringFromCGRect(self.frame)]];
        }
    }
    // 永远返回自己：这一下既不进应用，也不触发后台页自己的手势。
    return self;
}

@end

#pragma mark - 应用侧探针

// 只观察、永不开始的手势：挂在任务视图和它的父容器上。
// 后台期间如果有手指从任何路径真的到了应用这一层，它一定先在这里留一行记录；
// 以前"应用到底有没有收到手指"只能靠猜，就是因为缺这条探针。
@interface LCOSPassiveTouchProbe : UIGestureRecognizer
@end

@implementation LCOSPassiveTouchProbe

- (instancetype)init {
    self = [super initWithTarget:nil action:nil];
    if (self) {
        self.cancelsTouchesInView = NO;
        self.delaysTouchesBegan = NO;
        self.delaysTouchesEnded = NO;
    }
    return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UITouch *touch = touches.anyObject;
    UIWindow *window = self.view.window;
    CGPoint point = [touch locationInView:window];
    static NSUInteger LCOSAppTouchLogs = 0;
    if (LCOSAppTouchLogs < 120) {
        LCOSAppTouchLogs += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"APP touch x=%.0f y=%.0f win=%@ view=%@",
            point.x, point.y, NSStringFromClass(window.class), NSStringFromClass(self.view.class)]];
    }
}

@end

#pragma mark -


#pragma mark - 后台页

@interface LCOSBackgroundView ()
@property (nonatomic, copy) NSArray<UIView *> *taskViews;
@property (nonatomic, strong) NSMutableArray<LCOSCardPlacement *> *placements;
@property (nonatomic, assign) NSUInteger focusIndex;
@property (nonatomic, assign) CGFloat transitionProgress;
/// 整排当前位置（单位：卡数，0…count-1 连续）；收缩态由 compactness 叠加，折叠段 1…2。拖动、吸附、补位都只改这一组值。
@property (nonatomic, assign) CGFloat deckPos;
/// 唯一动画驱动：进场、整排吸附、垂直回弹、点卡放大、退场、删卡补位、松手过渡都在这一条上。
@property (nonatomic, strong) CADisplayLink *motionLink;
@property (nonatomic, assign) BOOL presentingTask;
@property (nonatomic, weak) UIView *taskHost;
@property (nonatomic, strong) NSMutableArray<UIView *> *clearedRadiusViews;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *clearedRadiusValues;
/// 后台期间被临时关掉交互的任务窗口；退出后台时逐个恢复。
@property (nonatomic, strong) NSMutableArray<UIWindow *> *blockedWindows;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *blockedWindowValues;
/// 宿主把触摸转发给客应用的那层容器（任务视图的父视图）：和窗口一起关。
@property (nonatomic, strong) NSMutableArray<UIView *> *blockedContainers;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *blockedContainerValues;
@property (nonatomic, strong) UILabel *emptyLabel;
/// 垂直拖动/收起的卡片；松手后由统一显示链接弹簧回 0。
@property (nonatomic, weak) LCOSCardPlacement *draggedPlacement;
@property (nonatomic, assign) BOOL cardSpringActive;
@property (nonatomic, assign) CFTimeInterval cardSpringStartTime;
@property (nonatomic, assign) CGFloat cardSpringFromY;
/// 收尾窗口只记一次日志，避免拖动时刷屏。
@property (nonatomic, assign) BOOL settlingLogged;
/// 任务窗口里的全屏触摸幕：后台期间盖住应用，任何视图标志被恢复都绕不过它。
@property (nonatomic, strong) NSMutableArray<LCOSBackgroundCurtain *> *touchCurtains;
/// 后台期间定时把幕重新置顶：宿主可能把应用层重新挂到窗口最上面。
@property (nonatomic, strong) NSTimer *curtainTimer;
/// 应用窗口/容器/任务视图上的手势识别器：后台期间统一关掉，退出后台逐个恢复原值。
@property (nonatomic, strong) NSMutableArray<UIGestureRecognizer *> *blockedRecognizers;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *blockedRecognizerValues;
/// 任务视图层树（含托管场景的 CALayerHost）的 allowsHitTesting：后台期间关掉，退出恢复原值。
@property (nonatomic, strong) NSMutableArray<CALayer *> *blockedLayers;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *blockedLayerValues;
@property (nonatomic, strong) NSHashTable<CALayer *> *blockedLayerSet;
/// 层命中全量补扫节流：0.12s 巡检只重申已有层，每 8 次（约 1s）才递归补扫新层。
@property (nonatomic, assign) NSInteger layerSweepCount;
/// 应用侧探针（永不开始），只用来证明手指有没有到过应用层。
@property (nonatomic, strong) NSMutableArray<LCOSPassiveTouchProbe *> *probeRecognizers;
/// 退场中：卡片/背景只淡出一次。
@property (nonatomic, assign) BOOL exiting;
/// 形态是一个连续量：0 = 普通态，1 = 收缩态，1…2 = 收缩态继续左滑的折叠段（5 淡出、6/7 都缩到槽 5 旧 5 号大小）。
@property (nonatomic, assign) CGFloat compactness;
/// 左端越界拉伸（屏幕 pt，最左端继续右拉时为正）；只做视觉位移，不混进 deckPos。
@property (nonatomic, assign) CGFloat deckOverscrollX;
@property (nonatomic, assign) BOOL overscrollActive;
/// 收缩态叠堆后继续左滑的贴边缩小进度 0…1（只缩放视觉，不混进 deckPos）。
@property (nonatomic, assign) CGFloat stackShrink;
/// 左端弹簧锚点卡：抓卡拖动=抓到那张；空白起手=按压点横向覆盖/最近的可见卡（仅越界段生效）。
@property (nonatomic, assign) NSInteger springAnchorIndex;
@property (nonatomic, assign) BOOL springAnchorValid;
/// 竖向上滑补位预览：拖动卡预计移除后的 focus/compactness 与补位进度 0…1（不改真实 deckPos/focusIndex）。
@property (nonatomic, assign) BOOL dragPreviewValid;
@property (nonatomic, assign) NSUInteger dragPreviewRemovedIndex;
@property (nonatomic, assign) NSInteger dragPreviewFocus;
@property (nonatomic, assign) CGFloat dragPreviewCompactness;
@property (nonatomic, assign) CGFloat dragPreviewProgress;
@property (nonatomic, assign) CGFloat dragPreviewFromProgress;
@property (nonatomic, assign) CGFloat closingPreviewFromProgress;
/// 手势起手时的连续位置（普通 0…maxPos，收缩 maxPos…maxPos+1）。
@property (nonatomic, assign) CGFloat touchStartU;
/// 手指位移（宿主原始屏幕坐标，直接 1:1）。
@property (nonatomic, assign) CGFloat trackFingerX;
@property (nonatomic, assign) CGFloat trackFingerY;
/// 横向松手过渡：释放快照 → 目标槽位（普通换页 0.35s easeOut；回原位 0.50s 临界阻尼弹簧）。
@property (nonatomic, assign) BOOL deckSettleActive;
@property (nonatomic, assign) BOOL deckSettleSpringActive;
@property (nonatomic, assign) BOOL deckSettleLeftSpringActive;
@property (nonatomic, assign) CFTimeInterval deckSettleStartTime;
@property (nonatomic, assign) NSTimeInterval deckSettleDuration;

// 统一输入状态机（v1.0.219 起唯一来源是宿主原始触摸屏幕坐标，卡片与空白同一条路径）。
@property (nonatomic, assign) BOOL touchActive;
@property (nonatomic, assign) BOOL ignoreTouch;
@property (nonatomic, assign) BOOL axisLocked;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, strong) LCOSCardPlacement *activeTouchCard;
@property (nonatomic, strong) NSMutableArray<NSValue *> *samplePoints;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *sampleTimes;
@property (nonatomic, assign) CGPoint touchOrigin;
@property (nonatomic, assign) CFTimeInterval touchStartTime;
@property (nonatomic, assign) BOOL needsRender;
@property (nonatomic, assign) BOOL reflowActive;
@property (nonatomic, assign) CFTimeInterval reflowStartTime;
@property (nonatomic, assign) NSTimeInterval reflowDuration;
@property (nonatomic, assign) BOOL closingActive;
@property (nonatomic, weak) LCOSCardPlacement *closingPlacement;
@property (nonatomic, assign) CFTimeInterval closingStartTime;
@property (nonatomic, assign) CGFloat closingStartOffset;
@property (nonatomic, assign) CGFloat closingTargetOffset;
@property (nonatomic, assign) BOOL activationActive;
@property (nonatomic, weak) LCOSCardPlacement *activationFocus;
@property (nonatomic, assign) CFTimeInterval activationStartTime;
@property (nonatomic, assign) CFTimeInterval exitStartTime;
@property (nonatomic, assign) NSTimeInterval exitLongestDuration;
@property (nonatomic, copy) void (^exitCompletion)(void);
@property (nonatomic, assign) BOOL exitCompletionCalled;
/// 本实例已打的判据条数（替代 static 计数，避免被早先会话耗尽）。
@property (nonatomic, assign) NSUInteger cardGeometryLogCount;
@property (nonatomic, assign) NSUInteger inputLogCount;
@property (nonatomic, assign) NSUInteger gestureLogCount;
@property (nonatomic, weak) LCOSCardPlacement *pendingLabelRestore;
/// 本实例判据日志计数（替代 static，避免早先会话耗尽）。
@property (nonatomic, assign) NSUInteger gestureEndLogCount;
@property (nonatomic, assign) NSUInteger staleLogCount;

- (UIView *)commonHostForTasks:(NSArray<UIView *> *)tasks;
- (LCOSCardBadge *)badgeForTask:(UIView *)task;
- (CGFloat)deckSlotXForDelta:(CGFloat)delta compactness:(CGFloat)compactness;
- (CGFloat)deckSlotHeightForDelta:(CGFloat)delta;
- (CGFloat)deckSlotAlphaForDelta:(CGFloat)delta;
- (CGFloat)speedFactorForDelta:(NSInteger)delta;
- (NSString *)poseName;
- (void)animateExitToLeftWithCompletion:(void (^)(void))completion;
- (void)clearAncestorRoundingForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreAncestorRounding;
- (CGSize)fullscreenSizeForTask:(UIView *)task;
- (void)performTapOnPlacement:(LCOSCardPlacement *)placement atPoint:(CGPoint)point;
- (void)blockTaskWindowsForTasks:(NSArray<UIView *> *)tasks;
- (void)installTouchProbesForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreBlockedWindows;
- (LCOSCardPlacement *)placementForTask:(UIView *)task;
- (LCOSCardPlacement *)placementAtPoint:(CGPoint)point;
- (CGRect)cardRectForIndex:(NSUInteger)index deckPos:(CGFloat)deckPos compactness:(CGFloat)compactness;
- (CGFloat)maxDeckU;
- (CGFloat)currentDeckU;
- (CGRect)displayRectForIndex:(NSUInteger)index;
- (NSUInteger)indexOfPlacement:(LCOSCardPlacement *)placement;
- (CGFloat)normalSlotXForAnchoredDelta:(CGFloat)anchored;
- (CGFloat)compactSlotXForAnchoredDelta:(CGFloat)anchored;
- (void)applyDeckU:(CGFloat)u overscroll:(CGFloat)overscroll;
- (void)applyDeckProgressFromFinger;
- (void)applyTrackedFingerToCards;
- (CGRect)stackShrunkenRect:(CGRect)rect;
- (void)resetDragVisualState;
- (void)prepareVerticalDragPreviewForPlacement:(LCOSCardPlacement *)placement;
- (void)beginDeckSettleToPage:(CGFloat)targetPage compactness:(CGFloat)targetCompact spring:(BOOL)spring leftSpring:(BOOL)leftSpring;
- (void)clearDeckSettleState;
- (void)logCardGeometryIfNeeded;
- (void)teardownPlacements;
- (void)settleDeckWithVelocity:(CGPoint)velocity samples:(NSUInteger)samples;
- (CGFloat)deckPageDistance;
- (CGFloat)alphaForDelta:(CGFloat)delta rect:(CGRect)rect;
- (void)startMotion;
- (void)stopMotion;
- (void)motionTick:(CADisplayLink *)link;
- (void)finishEntryImmediately;
- (void)cancelCardSpring;
- (void)cancelClosing;
- (void)resetActiveTouchWithoutAnimation;
- (void)restoreTaskToCanonical:(UIView *)task placement:(LCOSCardPlacement *)placement;
- (void)renderCards;
- (void)renderCard:(LCOSCardPlacement *)placement index:(NSUInteger)index delta:(CGFloat)delta rect:(CGRect)rect now:(CFTimeInterval)now;
- (void)requestRender;
- (void)layoutLabelForPlacement:(LCOSCardPlacement *)placement rect:(CGRect)rect delta:(CGFloat)delta alpha:(CGFloat)alpha;
- (void)recordSample:(CGPoint)point time:(CFTimeInterval)time;
- (CGPoint)velocityToPoint:(CGPoint)point time:(CFTimeInterval)time;
- (void)clearSamples;
- (void)ingestTouchPhase:(LCOSBackgroundTouchPhase)phase
                   point:(CGPoint)point
                    time:(CFTimeInterval)time;
- (BOOL)lockAxisWithDX:(CGFloat)dx dy:(CGFloat)dy time:(CFTimeInterval)time strict:(BOOL)strict;
- (void)beginClosingPlacement:(LCOSCardPlacement *)placement;
- (void)tickClosing:(CFTimeInterval)now;
- (void)tickActivation:(CFTimeInterval)now;
- (void)tickExit:(CFTimeInterval)now;
- (void)activatePlacement:(LCOSCardPlacement *)placement;
- (void)addSlideInAnimationForPlacement:(LCOSCardPlacement *)placement index:(NSUInteger)index startCenter:(CGPoint)startCenter startScale:(CGFloat)startScale startAlpha:(CGFloat)startAlpha duration:(NSTimeInterval)duration;
- (void)reassertTouchCurtain;
- (void)refreshWindowBlockingForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreLabelAlphaForPlacement:(LCOSCardPlacement *)placement;
- (void)scheduleLabelRestoreForPlacement:(LCOSCardPlacement *)placement;
- (void)resetInteractionState;
- (CGFloat)cardScaleForPlacement:(LCOSCardPlacement *)placement;
@end

@implementation LCOSBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.taskViews = @[];
        self.placements = [NSMutableArray array];
        self.samplePoints = [NSMutableArray array];
        self.sampleTimes = [NSMutableArray array];
        self.emptyLabel = [[UILabel alloc] init];
        self.emptyLabel.text = @"没有正在运行的 App";
        self.emptyLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
        self.emptyLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        self.emptyLabel.textAlignment = NSTextAlignmentCenter;
        self.emptyLabel.hidden = YES;
        [self addSubview:self.emptyLabel];
        // v1.0.214：宿主输入改为裸 touches（touchesBegan/Moved/Ended/Cancelled），不再用 Tap/Pan 识别器：
        // 识别器起手时 translation 已被重置、会丢前 13–28pt 且按当前点命中卡片；裸触摸能拿到精确按下点。
        self.multipleTouchEnabled = NO;
    }
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self startMotion];
    else [self stopMotion];
}

- (void)willMoveToWindow:(UIWindow *)newWindow {
    [super willMoveToWindow:newWindow];
    if (!newWindow) [self stopMotion];
}

- (NSUInteger)placementCount { return self.placements.count; }
- (NSUInteger)cardCount { return self.placements.count; }

- (CGFloat)cardWidth { return self.bounds.size.width * LCOSSwitcherCardScale; }
- (CGFloat)cardHeight {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    return [self cardWidth] * (height / MAX(1.0, width));
}

#pragma mark - 宿主与背景

- (UIView *)commonHostForTasks:(NSArray<UIView *> *)tasks {
    UIView *host = nil;
    for (UIView *task in tasks) {
        if (!task.superview) continue;
        if (!host) { host = task.superview; continue; }
        UIView *candidate = host;
        while (candidate && ![task isDescendantOfView:candidate]) candidate = candidate.superview;
        host = candidate;
    }
    return host;
}

// 卡片视觉半径 = kLCOSCardVisualRadius，所以图层半径要按 scale 反算：
// 任务 440 宽还是 404 宽，落到卡片上看到的是同一条弧。
- (CGFloat)cardRadiusForScale:(CGFloat)scale {
    if (scale < 0.02) return kLCOSCardVisualRadius;
    return kLCOSCardVisualRadius / scale;
}

// 宿主给任务父链加过 10pt 圆角（DecoratedAppSceneViewController），
// 卡片里再切一刀就是"弧度不一样"。后台期间临时清零，收尾恢复。
- (void)clearAncestorRoundingForTasks:(NSArray<UIView *> *)tasks {
    [self restoreAncestorRounding];
    self.clearedRadiusViews = [NSMutableArray array];
    self.clearedRadiusValues = [NSMutableArray array];
    for (UIView *task in tasks) {
        for (UIView *view = task.superview; view && view != self && view.window;
             view = view.superview) {
            if (view != task && !CGRectIsEmpty(view.bounds) &&
                view.layer.cornerRadius > 0.5 && view.layer.masksToBounds) {
                if (![self.clearedRadiusViews containsObject:view]) {
                    [self.clearedRadiusViews addObject:view];
                    [self.clearedRadiusValues addObject:@(view.layer.cornerRadius)];
                    view.layer.cornerRadius = 0;
                }
            }
            if (view == view.window) break;
        }
    }
}

- (void)restoreAncestorRounding {
    for (NSUInteger index = 0; index < self.clearedRadiusViews.count; index++) {
        UIView *view = self.clearedRadiusViews[index];
        NSNumber *value = index < self.clearedRadiusValues.count ? self.clearedRadiusValues[index] : nil;
        if (view && value) view.layer.cornerRadius = value.doubleValue;
    }
    [self.clearedRadiusViews removeAllObjects];
    [self.clearedRadiusValues removeAllObjects];
}

// 任务全屏参考尺寸（v1.0.211）：一律以宿主任务容器的 bounds 为准；task.bounds 可能被
// 宿主或历史 transform/frame 混写污染（2820×6128 一类），不能拿它换算卡片缩放。
- (CGSize)fullscreenSizeForTask:(UIView *)task {
    UIView *stage = task.superview;
    CGSize size = stage ? stage.bounds.size : CGSizeZero;
    if (size.width < 1 || size.height < 1) size = task.bounds.size;
    if (size.width < 1 || size.height < 1) return CGSizeZero;
    return size;
}


// 后台页期间把场景里所有可交互窗口（overlay、边缘窗口、系统弹窗层除外）整体关掉交互。
// 参考项目靠独立 OverviewWindow 做到这点；客应用可能挂在任何窗口上，所以整场景扫一遍。
- (void)installTouchProbesForTasks:(NSArray<UIView *> *)tasks {
    if (!self.probeRecognizers) self.probeRecognizers = [NSMutableArray array];
    for (LCOSPassiveTouchProbe *probe in self.probeRecognizers) [probe.view removeGestureRecognizer:probe];
    [self.probeRecognizers removeAllObjects];
    for (UIView *task in tasks) {
        NSMutableArray<UIView *> *hosts = [NSMutableArray array];
        if (task.superview) [hosts addObject:task.superview];
        [hosts addObject:task];
        for (UIView *host in hosts) {
            LCOSPassiveTouchProbe *probe = [[LCOSPassiveTouchProbe alloc] init];
            [host addGestureRecognizer:probe];
            [self.probeRecognizers addObject:probe];
        }
    }
}

- (void)blockTaskWindowsForTasks:(NSArray<UIView *> *)tasks {
    [self restoreBlockedWindows];
    // 窗口级门禁立即生效：从这一刻起，任何非 LCOS 窗口的 hitTest 都返回 nil，
    // 不再依赖"这份清单有没有扫到那个窗口"。
    LCOSBackgroundGateActive = YES;
    // 客应用在别的进程里：宿主开始发心跳，那边收到后把自己的窗口也关上。
    LCOSBackgroundGateHeartbeatBegin();
    self.blockedWindows = [NSMutableArray array];
    self.blockedWindowValues = [NSMutableArray array];
    self.blockedContainers = [NSMutableArray array];
    self.blockedContainerValues = [NSMutableArray array];
    self.touchCurtains = [NSMutableArray array];
    [self refreshWindowBlockingForTasks:tasks];
    // 全部已连接场景的窗口清单：下次若再出现"卡片还能操作"，一眼就能看出触摸可能落在哪一层。
    NSMutableString *list = [NSMutableString string];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            [list appendFormat:@"%@:%.0f:%d:%.2f ", NSStringFromClass(window.class),
                window.windowLevel, window.userInteractionEnabled ? 1 : 0, window.alpha];
        }
    }
    NSMutableString *containerList = [NSMutableString string];
    for (UIView *container in self.blockedContainers) {
        [containerList appendFormat:@"%@:%d ", NSStringFromClass(container.class),
            container.userInteractionEnabled ? 1 : 0];
    }
    NSMutableString *curtainList = [NSMutableString string];
    for (LCOSBackgroundCurtain *curtain in self.touchCurtains) {
        [curtainList appendFormat:@"%@:%@ ", NSStringFromClass(curtain.window.class),
            NSStringFromCGRect(curtain.frame)];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG gate windows=%lu containers=[%@] curtain=%lu frames=[%@] scene=[%@]",
        (unsigned long)self.blockedWindows.count, containerList,
        (unsigned long)self.touchCurtains.count, curtainList, list]];
    // 后台期间每 0.12 秒巡检一次：宿主随时可能把应用层挂回来、或换一个窗口挂任务，
    // 只做一次的话，幕会被压住、新窗口也没有门，"卡片还能操作"就是这样发生的。
    [self.curtainTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.curtainTimer = [NSTimer scheduledTimerWithTimeInterval:0.12 repeats:YES block:^(NSTimer *timer) {
        LCOSBackgroundView *view = weakSelf;
        if (!view) return;
        [view refreshWindowBlockingForTasks:view.taskViews];
    }];
}

// 门禁巡检：关窗口 + 宿主转发容器交互，并给每个含任务的窗口各放一块幕。幂等，可每 0.12 秒跑一次。
- (void)refreshWindowBlockingForTasks:(NSArray<UIView *> *)tasks {
    if (!self.blockedWindows) self.blockedWindows = [NSMutableArray array];
    if (!self.blockedWindowValues) self.blockedWindowValues = [NSMutableArray array];
    if (!self.blockedContainers) self.blockedContainers = [NSMutableArray array];
    if (!self.blockedContainerValues) self.blockedContainerValues = [NSMutableArray array];
    if (!self.touchCurtains) self.touchCurtains = [NSMutableArray array];
    NSMutableArray<UIWindow *> *candidates = [NSMutableArray array];
    // 所有已连接场景的窗口，不只当前 scene：客应用的输入转发层可能挂在别的场景里。
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        [candidates addObjectsFromArray:((UIWindowScene *)scene).windows];
    }
    for (UIView *task in tasks) {
        UIWindow *window = task.window;
        if (window && ![candidates containsObject:window]) [candidates addObject:window];
    }
    NSUInteger beforeWindows = self.blockedWindows.count;
    for (UIWindow *window in candidates) {
        if (!window || window == self.window) continue;
        if ([NSStringFromClass(window.class) containsString:@"LCOSEdgeWindow"]) continue;
        if (window.windowLevel >= UIWindowLevelAlert - 0.5) continue;
        // 不再跳过 hidden / alpha<0.01：这类窗口随时会被宿主重新显示，
        // 那一瞬间如果没被记进 blockedWindows，应用就重新拿到手指。
        if (![self.blockedWindows containsObject:window]) {
            [self.blockedWindows addObject:window];
            [self.blockedWindowValues addObject:@(window.userInteractionEnabled)];
        }
        if (window.userInteractionEnabled) window.userInteractionEnabled = NO;
    }
    // 宿主转发层：任务视图的父视图（VirtualWindowsHostView 一类）。它才是把手指
    // 送进客进程的那一层，窗口被宿主重新抬起时它也要保持关闭。
    NSUInteger beforeContainers = self.blockedContainers.count;
    for (UIView *task in tasks) {
        UIView *container = task.superview;
        if (!container || container == self.window) continue;
        if ([tasks containsObject:container]) continue;
        if (![self.blockedContainers containsObject:container]) {
            [self.blockedContainers addObject:container];
            [self.blockedContainerValues addObject:@(container.userInteractionEnabled)];
        }
        if (container.userInteractionEnabled) container.userInteractionEnabled = NO;
    }
    // 第三道门：手势识别器。窗口 interaction 只挡住"新的命中"，而已挂在窗口或
    // 容器上的转发手势照样能拿到手指，把触摸送进应用进程——这是前几版所有窗口都关了、
    // 日志却全是 -> switcher 时，应用还能动的唯一物理条件。
    if (!self.blockedRecognizers) self.blockedRecognizers = [NSMutableArray array];
    if (!self.blockedRecognizerValues) self.blockedRecognizerValues = [NSMutableArray array];
    NSMutableArray<UIView *> *recognizerHosts = [NSMutableArray array];
    [recognizerHosts addObjectsFromArray:self.blockedWindows];
    [recognizerHosts addObjectsFromArray:self.blockedContainers];
    [recognizerHosts addObjectsFromArray:tasks];
    NSMutableArray<NSString *> *inventory = [NSMutableArray array];
    NSUInteger beforeRecognizers = self.blockedRecognizers.count;
    for (UIView *host in recognizerHosts) {
        if (!host || host == self) continue;
        for (UIGestureRecognizer *recognizer in host.gestureRecognizers) {
            if ([recognizer isKindOfClass:LCOSPassiveTouchProbe.class]) continue;
            if (![self.blockedRecognizers containsObject:recognizer]) {
                [self.blockedRecognizers addObject:recognizer];
                [self.blockedRecognizerValues addObject:@(recognizer.enabled)];
                [inventory addObject:[NSString stringWithFormat:@"%@:%@", NSStringFromClass(recognizer.class),
                    NSStringFromClass([recognizer.delegate class])]];
            }
            if (recognizer.enabled) recognizer.enabled = NO;
        }
    }
    if (self.blockedRecognizers.count > beforeRecognizers) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG fwd disabled=+%lu gr=[%@] hosts=%lu",
            (unsigned long)(self.blockedRecognizers.count - beforeRecognizers),
            [inventory componentsJoinedByString:@" "], (unsigned long)recognizerHosts.count]];
    }
    // 第四道门：任务视图层树命中。托管场景在 Core Animation 层（CALayerHost）就能拿到触摸，
    // 关窗口/容器/识别器/盖幕都绕不过它；把 task.layer 整棵子树的 allowsHitTesting 关掉，
    // 卡片区触摸才会和空白区一样落到宿主 switcher。
    if (!self.blockedLayers) self.blockedLayers = [NSMutableArray array];
    if (!self.blockedLayerValues) self.blockedLayerValues = [NSMutableArray array];
    if (!self.blockedLayerSet) self.blockedLayerSet = [NSHashTable hashTableWithOptions:NSHashTableObjectPointerPersonality];
    // v1.0.223 流畅度：0.12s 巡检不再递归整棵层树（312 层×分配），只重申已记录层；
    // 每 8 次（约 1s）或首次才全量补扫新挂出的 CALayerHost。
    self.layerSweepCount += 1;
    BOOL fullLayerSweep = (self.blockedLayers.count == 0 || (self.layerSweepCount % 8) == 1);
    if (fullLayerSweep) {
        NSUInteger beforeLayers = self.blockedLayers.count;
        NSMutableArray<NSString *> *layerClasses = [NSMutableArray array];
        for (UIView *task in tasks) {
            if (!task || task == self) continue;
            LCOSBackgroundCollectBlockedLayers(task.layer, self.blockedLayers, self.blockedLayerValues,
                                               self.blockedLayerSet, layerClasses);
        }
        if (self.blockedLayers.count > beforeLayers) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG layer hit disabled=+%lu total=%lu classes=[%@]",
                (unsigned long)(self.blockedLayers.count - beforeLayers),
                (unsigned long)self.blockedLayers.count,
                [layerClasses componentsJoinedByString:@" "]]];
        }
    } else {
        for (CALayer *layer in self.blockedLayers) {
            if (LCOSBackgroundLayerAllowsHitTesting(layer)) LCOSBackgroundLayerSetAllowsHitTesting(layer, NO);
        }
    }

    // 第二道门：每个含任务的窗口各放一块全屏触摸幕。
    // 以前只盖第一张卡所在的窗口：宿主把任务挂到另一个窗口时，那个窗口没有任何门。
    NSMutableArray<UIWindow *> *taskWindows = [NSMutableArray array];
    for (UIView *task in tasks) {
        UIWindow *window = task.window;
        if (!window || window == self.window) continue;
        if (window.windowLevel >= UIWindowLevelAlert - 0.5) continue;
        if (![taskWindows containsObject:window]) [taskWindows addObject:window];
    }
    // 父视图没了的幕先摘掉（窗口销毁、root 换掉），下面按需重建。
    NSMutableArray<LCOSBackgroundCurtain *> *dead = [NSMutableArray array];
    for (LCOSBackgroundCurtain *curtain in self.touchCurtains) {
        if (!curtain.superview || !curtain.window) [dead addObject:curtain];
    }
    for (LCOSBackgroundCurtain *curtain in dead) {
        [curtain removeFromSuperview];
        [self.touchCurtains removeObject:curtain];
    }
    for (UIWindow *window in taskWindows) {
        // 幕直接挂在窗口上，不挂 rootViewController.view：宿主就是往 root 里插视图的，
        // 挂在 root 里 120ms 就会被压到下面（日志 BG curtain refront 的成因）。
        UIView *root = window;
        LCOSBackgroundCurtain *curtain = nil;
        for (LCOSBackgroundCurtain *candidate in self.touchCurtains) {
            if (candidate.superview == root || candidate.window == window) { curtain = candidate; break; }
        }
        if (!curtain) {
            curtain = [[LCOSBackgroundCurtain alloc] initWithFrame:root.bounds];
            [self.touchCurtains addObject:curtain];
        }
        curtain.backgroundColor = UIColor.clearColor;
        curtain.userInteractionEnabled = YES;
        curtain.frame = root.bounds;
        curtain.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        if (curtain.superview != root) {
            [curtain removeFromSuperview];
            [root addSubview:curtain];
        }
        UIView *above = root.subviews.lastObject;
        if (above != curtain) {
            [root bringSubviewToFront:curtain];
            // 宿主往幕上面又插了视图——这就是"卡片还能操作"的物理条件。
            // 必须在提层之前读 above，否则永远打印成幕自己。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG curtain refront window=%@ above=%@ interaction=%d",
                NSStringFromClass(window.class),
                above ? NSStringFromClass(above.class) : @"nil",
                above ? (above.userInteractionEnabled ? 1 : 0) : -1]];
        }
    }
    if (self.blockedWindows.count > beforeWindows || self.blockedContainers.count > beforeContainers) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG gate reblock windows=%lu (+%lu) containers=%lu (+%lu)",
            (unsigned long)self.blockedWindows.count,
            (unsigned long)(self.blockedWindows.count - beforeWindows),
            (unsigned long)self.blockedContainers.count,
            (unsigned long)(self.blockedContainers.count - beforeContainers)]];
    }
}

// 把每块幕重新提到它所在窗口的最上层（幂等）：不重建、不重插，只调层级。
- (void)reassertTouchCurtain {
    for (LCOSBackgroundCurtain *curtain in self.touchCurtains) {
        UIView *superview = curtain.superview;
        if (!superview) continue;
        if (superview.subviews.lastObject != curtain) [superview bringSubviewToFront:curtain];
    }
}

- (void)restoreBlockedWindows {
    [self.curtainTimer invalidate];
    self.curtainTimer = nil;
    for (LCOSBackgroundCurtain *curtain in self.touchCurtains) [curtain removeFromSuperview];
    [self.touchCurtains removeAllObjects];
    for (NSUInteger index = 0; index < self.blockedContainers.count; index++) {
        UIView *container = self.blockedContainers[index];
        NSNumber *value = index < self.blockedContainerValues.count ? self.blockedContainerValues[index] : nil;
        if (container) container.userInteractionEnabled = value ? value.boolValue : YES;
    }
    [self.blockedContainers removeAllObjects];
    [self.blockedContainerValues removeAllObjects];
    for (NSUInteger index = 0; index < self.blockedWindows.count; index++) {
        UIWindow *window = self.blockedWindows[index];
        NSNumber *value = index < self.blockedWindowValues.count ? self.blockedWindowValues[index] : nil;
        if (window) window.userInteractionEnabled = value ? value.boolValue : YES;
    }
    [self.blockedWindows removeAllObjects];
    [self.blockedWindowValues removeAllObjects];
    for (NSUInteger index = 0; index < self.blockedRecognizers.count; index++) {
        UIGestureRecognizer *recognizer = self.blockedRecognizers[index];
        NSNumber *value = index < self.blockedRecognizerValues.count ? self.blockedRecognizerValues[index] : nil;
        if (recognizer) recognizer.enabled = value ? value.boolValue : YES;
    }
    [self.blockedRecognizers removeAllObjects];
    [self.blockedRecognizerValues removeAllObjects];
    NSUInteger restoredLayers = 0;
    for (NSUInteger index = 0; index < self.blockedLayers.count; index++) {
        CALayer *layer = self.blockedLayers[index];
        NSNumber *value = index < self.blockedLayerValues.count ? self.blockedLayerValues[index] : nil;
        if (layer && value) {
            LCOSBackgroundLayerSetAllowsHitTesting(layer, value.boolValue);
            restoredLayers += 1;
        }
    }
    [self.blockedLayers removeAllObjects];
    [self.blockedLayerValues removeAllObjects];
    [self.blockedLayerSet removeAllObjects];
    self.layerSweepCount = 0;
    if (restoredLayers > 0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG layer hit restored layers=%lu t=%.3f", (unsigned long)restoredLayers, CACurrentMediaTime()]];
    }
    for (LCOSPassiveTouchProbe *probe in self.probeRecognizers) [probe.view removeGestureRecognizer:probe];
    [self.probeRecognizers removeAllObjects];
    LCOSBackgroundGateActive = NO;
    LCOSBackgroundGateHeartbeatEnd();
}


#pragma mark - 卡片装配

- (void)resetInteractionState {
    self.touchActive = NO;
    self.ignoreTouch = NO;
    self.axisLocked = NO;
    self.deckDragging = NO;
    self.activeTouchCard = nil;
    self.draggedPlacement = nil;
    self.cardSpringActive = NO;
    self.reflowActive = NO;
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    [self resetDragVisualState];
    self.trackFingerX = 0.0;
    self.trackFingerY = 0.0;
    for (LCOSCardPlacement *placement in self.placements) {
        placement.reflowFromRectValid = NO;
    }
    self.closingActive = NO;
    self.closingPlacement = nil;
    self.activationActive = NO;
    self.activationFocus = nil;
    self.touchStartU = 0.0;
    [self.samplePoints removeAllObjects];
    [self.sampleTimes removeAllObjects];
    self.needsRender = NO;
    self.pendingLabelRestore = nil;
}

- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews {
    NSMutableArray<UIView *> *validTasks = [NSMutableArray array];
    for (UIView *task in taskViews) {
        if ([task isKindOfClass:UIView.class] && task.superview) [validTasks addObject:task];
    }
    [self teardownPlacements];
    self.taskViews = [validTasks copy];
    [self resetInteractionState];
    // 应用进入时 shell 在 setLiveTaskViews 之前把当前应用写进 entryTask：
    // 它的手势尺寸/位置就是进场起点，只有它保留 transform，其余任务归一到全屏。
    UIView *entryTask = self.entryTask;
    for (UIView *task in validTasks) {
        CGSize full = [self fullscreenSizeForTask:task];
        if (full.width > 1 && full.height > 1) {
            task.bounds = CGRectMake(0, 0, full.width, full.height);
        }
        if (task != entryTask) {
            task.transform = CGAffineTransformIdentity;
            CGPoint stageCenter = CGPointMake(CGRectGetMidX(task.superview.bounds),
                                              CGRectGetMidY(task.superview.bounds));
            task.center = stageCenter;
        }
    }
    // 焦点：应用进入用普通态（最新那张的左边一张在 3 号位，当前应用在 +1 槽）；
    // 桌面进入直接就是收拢态（焦点是最后一张：1 号贴左缘、2 号露 13pt、焦点居中）。
    if (self.taskViews.count <= 1) self.focusIndex = 0;
    else self.focusIndex = self.desktopEntry ? self.taskViews.count - 1 : self.taskViews.count - 2;
    self.compactness = (self.desktopEntry && self.taskViews.count >= 3) ? 1.0 : 0.0;
    self.deckPos = (CGFloat)self.focusIndex;
    UIView *commonHost = [self commonHostForTasks:validTasks];
    self.taskHost = (commonHost && commonHost != self) ? commonHost : nil;
    [self clearAncestorRoundingForTasks:validTasks];
    [self blockTaskWindowsForTasks:validTasks];
    [self installTouchProbesForTasks:validTasks];
    BOOL siblingLabels = (self.taskHost != nil);
    for (UIView *task in validTasks) {
        if (task.superview != self.taskHost) { siblingLabels = NO; break; }
    }
    for (UIView *task in validTasks) {
        LCOSCardPlacement *placement = [[LCOSCardPlacement alloc] init];
        placement.task = task;
        placement.wasHidden = task.hidden;
        placement.wasAlpha = task.alpha;
        placement.wasInteractive = task.userInteractionEnabled;
        placement.wasZ = task.layer.zPosition;
        placement.lastLabelWidth = -1;
        placement.closeAlpha = 1.0;
        if (task == entryTask) {
            // v1.0.223：只记录当前应用的进场起点，最终模型渲染后再用 CAKeyframeAnimation 从起点动画到终点。
            CGFloat startScale = task.transform.a;
            CGFloat startAlpha = task.alpha;
            placement.entryActive = NO;
            placement.entryStartCenter = task.center;
            placement.entryStartScale = (isfinite(startScale) && startScale > 0.02)
                ? MIN(startScale, 1.2) : 1.0;
            placement.entryStartAlpha = isfinite(startAlpha)
                ? MAX(0.0, MIN(1.0, startAlpha)) : 1.0;
            placement.entryDuration = 0.40;
            placement.entryStartTime = 0;
        }
        UIView *shield = [[UIView alloc] initWithFrame:CGRectZero];
        shield.backgroundColor = UIColor.clearColor;
        shield.userInteractionEnabled = YES;
        CGSize full = [self fullscreenSizeForTask:task];
        placement.cachedFullSize = full;
        if (full.width > 1 && full.height > 1) {
            shield.layer.bounds = CGRectMake(0, 0, full.width, full.height);
        }
        [task.superview insertSubview:shield atIndex:0];
        placement.shield = shield;
        LCOSCardBadge *badge = [self badgeForTask:task];
        if (badge) {
            if (siblingLabels) [self.taskHost insertSubview:badge atIndex:0];
            else [self addSubview:badge];
            placement.label = badge;
        }
        [self.placements addObject:placement];
        // 后台里卡片就是应用本身：保持绘制，只关掉交互（几何/透明度由 layer 逐帧写）。
        task.hidden = NO;
        task.alpha = 1;
        task.userInteractionEnabled = NO;
    }
    self.emptyLabel.hidden = self.taskViews.count > 0;
    // v1.0.223：模型直接落到终点并发一次最终几何；进场动画由 animateDeckEntryFromLeft /
    // animateEntryForTask 用 CAKeyframeAnimation 从屏幕左缘外的起点插值（渲染服务器执行），不逐帧写 layer。
    [self renderCards];
    [self startMotion];
}

- (LCOSCardBadge *)badgeForTask:(UIView *)task {
    if (!self.taskInfoProvider) return nil;
    NSDictionary *info = nil;
    @try { info = self.taskInfoProvider(task); } @catch (NSException *exception) { info = nil; }
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
    UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
    if (!name.length && !icon) return nil;
    LCOSCardBadge *badge = [[LCOSCardBadge alloc] initWithFrame:CGRectZero];
    // 初始不可见：等 renderCards 按卡片位置写完 layer/alpha 再显示，避免一帧落在左上角。
    badge.alpha = 0;
    [badge applyName:name icon:icon];
    return badge;
}

- (void)refreshCardBadges {
    // 应用索引是延后建的：出场时可能还没拿到名称/图标，这里补齐并更新。
    BOOL siblingLabels = (self.taskHost != nil);
    for (LCOSCardPlacement *placement in self.placements) {
        UIView *task = placement.task;
        if (!task) continue;
        if (placement.label) {
            NSDictionary *info = nil;
            @try { info = self.taskInfoProvider ? self.taskInfoProvider(task) : nil; } @catch (NSException *exception) { info = nil; }
            NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
            UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
            [placement.label applyName:name icon:icon];
            placement.lastLabelWidth = -1;
            continue;
        }
        LCOSCardBadge *badge = [self badgeForTask:task];
        if (!badge) continue;
        if (siblingLabels && task.superview == self.taskHost) [self.taskHost insertSubview:badge atIndex:0];
        else [self addSubview:badge];
        placement.label = badge;
        placement.lastLabelWidth = -1;
    }
    [self renderCards];
}

#pragma mark - 槽位表（连续）

// 四种形态：普通态 / 收缩态 / 2 张态 / 1 张态。
- (NSString *)poseName {
    NSUInteger count = self.placements.count;
    if (count <= 1) return @"single";
    if (count == 2) return @"double";
    if (self.compactness > 1.001) return @"fold";
    return self.compactness > 0.5 ? @"compact" : @"normal";
}

- (CGFloat)poseCenterX {
    return (self.bounds.size.width - [self cardWidth]) / 2.0;
}

// 整数槽位是锚点（d = -3 … +2），整数之间线性插值。位置和尺寸都由这一个连续量
// 求出来，所以跟手是连续的：不再"当前槽位 → 目标槽位"两档插值（那只够翻一张）。
- (CGFloat)interpolateAnchor:(const CGFloat *)anchors delta:(CGFloat)delta {
    if (delta <= -3.0) return anchors[0];
    if (delta >= 2.0) return anchors[5];
    CGFloat position = delta + 3.0;
    NSInteger lower = (NSInteger)floor(position);
    if (lower < 0) lower = 0;
    if (lower > 4) lower = 4;
    CGFloat t = position - (CGFloat)lower;
    return anchors[lower] + (anchors[lower + 1] - anchors[lower]) * t;
}

// 锚点表在 delta = -3 … +2 之间线性插值。普通态和收缩态是两张表，按 compactness
// 线性混合——形态全程连续，拖动、吸附、换姿态都只改这两个标量。
- (CGFloat)normalSlotXForAnchoredDelta:(CGFloat)anchored {
    CGFloat width = self.bounds.size.width;
    // 普通态：1 号 0、2 号 0.10W−18、3 号 0.20W+18、4 号 0.68W+36。
    CGFloat anchors[6];
    anchors[0] = -width;
    anchors[1] = 0.0;
    anchors[2] = width * kLCOSSlotRatios[1] + kLCOSSlotOffsets[1];
    anchors[3] = width * kLCOSSlotRatios[2] + kLCOSSlotOffsets[2];
    anchors[4] = width * kLCOSSlotRatios[3] + kLCOSSlotOffsets[3];
    anchors[5] = width * 2.0;
    return [self interpolateAnchor:anchors delta:anchored];
}

- (CGFloat)compactSlotXForAnchoredDelta:(CGFloat)anchored {
    CGFloat width = self.bounds.size.width;
    CGFloat center = [self poseCenterX];
    // 收缩态：1 号贴左缘、2 号露 13pt、焦点居中，右边那张叠在焦点下面。
    CGFloat anchors[6];
    anchors[0] = -width;
    anchors[1] = 0.0;
    anchors[2] = kLCOSCompactMiddleX;
    anchors[3] = center;
    anchors[4] = center;
    anchors[5] = width * 2.0;
    return [self interpolateAnchor:anchors delta:anchored];
}

- (CGFloat)deckSlotXForDelta:(CGFloat)delta compactness:(CGFloat)compactness {
    CGFloat width = self.bounds.size.width;
    if (width < 1) return 0.0;
    CGFloat center = [self poseCenterX];
    NSUInteger count = self.placements.count;
    if (count <= 1) {
        // 1 张态：恒居中（没有可翻的卡，横向拖动只剩橡皮筋的阻尼）。
        return center;
    }
    if (count == 2) {
        // 2 张态：左位 = 槽 6（13）；焦点位 = 8=0=7（居中 70.18）；右位 = 槽 9（center+229.2）。
        CGFloat spacing = width * 0.48 + 18.0;
        CGFloat anchors[6];
        anchors[0] = -width;
        anchors[1] = center - spacing * 2.0;
        anchors[2] = kLCOSCompactMiddleX;
        anchors[3] = center;
        anchors[4] = center + spacing;
        anchors[5] = width * 2.0;
        return [self interpolateAnchor:anchors delta:delta];
    }
    // 左端钉住：delta 小于 -2 的卡停在 1 号位淡出，不跟着整排继续往左滑。
    CGFloat anchored = MAX(-2.0, delta);
    CGFloat normalX = [self normalSlotXForAnchoredDelta:anchored];
    if (compactness <= 0.0001) return normalX;
    CGFloat compactX = [self compactSlotXForAnchoredDelta:anchored];
    return normalX + (compactX - normalX) * MIN(1.0, compactness);
}

// 槽位高度增量（pt）：1 号位最小、4 号位最大，中间线性过渡。
- (CGFloat)deckSlotHeightForDelta:(CGFloat)delta {
    const CGFloat anchors[6] = {
        kLCOSSizeDeltas[0], kLCOSSizeDeltas[0], kLCOSSizeDeltas[1],
        kLCOSSizeDeltas[2], kLCOSSizeDeltas[3], kLCOSSizeDeltas[3]
    };
    return [self interpolateAnchor:anchors delta:delta];
}

// 槽位透明度：1 号位 80%、其余 100%；更左（被盖住）和更右（屏外）淡到 0。
// 两侧都用 0.4–0.7 卡的过渡带淡出，不再在 -2.7 / +1.4 上硬切（硬切会闪一下）。
- (CGFloat)deckSlotAlphaForDelta:(CGFloat)delta {
    if (self.placements.count <= 2) return 1.0;
    if (delta >= 1.0) {
        CGFloat fade = 1.0 - (delta - 1.0) / 0.4;
        return MAX(0.0, MIN(1.0, fade));
    }
    if (delta <= -2.0) {
        CGFloat fade = 1.0 - (-delta - 2.0) / 0.7;
        return 0.8 * MAX(0.0, MIN(1.0, fade));
    }
    CGFloat slot = MAX(0.0, MIN(1.0, delta + 2.0));
    return 0.8 + 0.2 * slot;
}

- (CGFloat)alphaForDelta:(CGFloat)delta rect:(CGRect)rect {
    (void)rect;
    return [self deckSlotAlphaForDelta:delta];
}

// 一页 = 0.78 张卡宽（440 屏约 233.72pt）；只用于松手惯性换算（0.499s × 速度 / 一页 = 还要滑几页）。
- (CGFloat)deckPageDistance {
    return MAX(110.0, [self cardWidth] * 0.78);
}

#pragma mark - 连续状态（普通 0…maxPos，收缩态 maxPos…maxPos+1）

- (CGFloat)maxDeckU {
    NSUInteger count = self.placements.count;
    if (count <= 1) return 0.0;
    if (count == 2) return 1.0;
    return (CGFloat)count + 1.0; // maxPos + 1 收缩态 + 1 折叠段
}

- (CGFloat)currentDeckU {
    NSUInteger count = self.placements.count;
    if (count >= 3 && self.compactness > 0.0001) {
        return (CGFloat)(count - 1) + MAX(0.0, MIN(2.0, self.compactness));
    }
    return self.deckPos;
}

- (NSUInteger)indexOfPlacement:(LCOSCardPlacement *)placement {
    if (!placement) return NSNotFound;
    NSUInteger index = [self.placements indexOfObjectIdenticalTo:placement];
    return index;
}



#pragma mark - 唯一驱动与输入

- (void)startMotion {
    if (self.motionLink || !self.window) return;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(motionTick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.motionLink = link;
}

- (void)stopMotion {
    [self.motionLink invalidate];
    self.motionLink = nil;
}

- (void)requestRender {
    if (self.presentingTask) return;
    [self renderCards];
}

- (void)finishEntryImmediately {
    BOOL hadEntry = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.entryActive) {
            LCOSRemoveAnimationsWithPrefix(placement.task.layer, kLCOSAnimEntryPrefix);
            if (placement.label) LCOSRemoveAnimationsWithPrefix(placement.label.layer, kLCOSAnimEntryPrefix);
            placement.entryActive = NO;
            hadEntry = YES;
        }
    }
    if (hadEntry) [self requestRender];
}
- (void)cancelCardSpring {
    LCOSCardPlacement *placement = self.draggedPlacement;
    if (placement && placement.closedAway) {
        self.cardSpringActive = NO;
        self.draggedPlacement = nil;
        return;
    }
    BOOL had = self.cardSpringActive || (placement && (fabs(placement.dragOffsetY) > 0.001 || placement.labelLifted));
    if (placement) {
        placement.dragOffsetY = 0;
        placement.labelLifted = NO;
        placement.closeAlpha = 1.0;
        placement.hasLabelSnapshot = NO;
    }
    self.cardSpringActive = NO;
    self.draggedPlacement = nil;
    self.dragPreviewValid = NO;
    self.dragPreviewProgress = 0.0;
    self.dragPreviewFromProgress = 0.0;
    if (had) [self requestRender];
}

- (void)cancelClosing {
    if (!self.closingActive && !self.closingPlacement) return;
    LCOSCardPlacement *placement = self.closingPlacement;
    if (placement) {
        placement.dragOffsetY = 0;
        placement.labelLifted = NO;
        placement.closeAlpha = 1.0;
    }
    if (self.draggedPlacement == placement) self.draggedPlacement = nil;
    self.closingActive = NO;
    self.closingPlacement = nil;
    [self requestRender];
}

- (void)resetActiveTouchWithoutAnimation {
    self.touchActive = NO;
    self.ignoreTouch = NO;
    self.axisLocked = NO;
    self.deckDragging = NO;
    self.activeTouchCard = nil;
    [self resetDragVisualState];
    self.trackFingerX = 0.0;
    self.trackFingerY = 0.0;
    [self clearSamples];
}

- (void)clearSamples {
    [self.samplePoints removeAllObjects];
    [self.sampleTimes removeAllObjects];
}

- (void)recordSample:(CGPoint)point time:(CFTimeInterval)time {
    if (!self.samplePoints) self.samplePoints = [NSMutableArray array];
    if (!self.sampleTimes) self.sampleTimes = [NSMutableArray array];
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    [self.samplePoints addObject:[NSValue valueWithCGPoint:point]];
    [self.sampleTimes addObject:@(stamp)];
    while (self.sampleTimes.count > 1 &&
           stamp - self.sampleTimes.firstObject.doubleValue > 0.2) {
        [self.sampleTimes removeObjectAtIndex:0];
        [self.samplePoints removeObjectAtIndex:0];
    }
    while (self.sampleTimes.count > 24) {
        [self.sampleTimes removeObjectAtIndex:0];
        [self.samplePoints removeObjectAtIndex:0];
    }
}

// 松手速度（屏幕坐标）：取离现在最近、且已过约 80ms 的采样当基准；窗口上限 120ms。
// 至少 2 个样本且跨度 ≥30ms 才给速度，否则为 0，避免单样本/超短间隔把速度放大。
- (CGPoint)velocityToPoint:(CGPoint)point time:(CFTimeInterval)time {
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    NSUInteger count = MIN(self.samplePoints.count, self.sampleTimes.count);
    if (count < 2) return CGPointZero;
    CGPoint base = point;
    CFTimeInterval baseTime = stamp;
    BOOL found = NO;
    for (NSInteger i = (NSInteger)count - 1; i >= 0; i--) {
        CFTimeInterval sampleTime = self.sampleTimes[(NSUInteger)i].doubleValue;
        CFTimeInterval age = stamp - sampleTime;
        if (age <= 0.0) continue;
        base = self.samplePoints[(NSUInteger)i].CGPointValue;
        baseTime = sampleTime;
        found = YES;
        if (age >= 0.08) break;
    }
    if (!found) return CGPointZero;
    CFTimeInterval span = stamp - baseTime;
    if (span < 0.03) return CGPointZero;
    CFTimeInterval dt = MIN(0.12, span);
    CGPoint velocity = CGPointMake((point.x - base.x) / dt, (point.y - base.y) / dt);
    velocity.x = MAX(-3000.0, MIN(3000.0, velocity.x));
    velocity.y = MAX(-3000.0, MIN(3000.0, velocity.y));
    return velocity;
}

// 唯一动画驱动；进场、吸附、回弹、收起、补位、松手过渡都在这条表上逐帧写 layer。
- (void)motionTick:(CADisplayLink *)link {
    (void)link;
    if (!self.window) {
        [self stopMotion];
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    // 退场也把 presentingTask 置 YES 压住 layout/渲染，必须先判 exiting，否则退场动画永远不推进。
    if (self.exiting) {
        [self tickExit:now];
        return;
    }
    if (self.presentingTask) {
        if (self.activationActive) [self tickActivation:now];
        return;
    }
    BOOL needsRender = self.needsRender;
    self.needsRender = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        if (!placement.entryActive) continue;
        if (placement.entryStartTime <= 0) continue;
        NSTimeInterval t = (now - placement.entryStartTime) / MAX(0.001, placement.entryDuration);
        if (t >= 1.0) placement.entryActive = NO;
    }
    if (self.deckSettleActive) {
        // 松手/回弹由 CAKeyframeAnimation 在渲染服务器插值；这里只等时长到点收尾日志，不逐帧渲染。
        NSTimeInterval t = (now - self.deckSettleStartTime) / MAX(0.001, self.deckSettleDuration);
        if (t >= 1.0) {
            self.deckSettleActive = NO;
            self.deckSettleSpringActive = NO;
            self.deckSettleLeftSpringActive = NO;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG deck settle end pos=%.2f compact=%.2f t=%.3f",
                self.deckPos, self.compactness, now]];
            needsRender = YES;
        }
    }
    if (self.cardSpringActive) {
        LCOSCardPlacement *placement = self.draggedPlacement;
        if (!placement) {
            self.cardSpringActive = NO;
        } else {
            NSTimeInterval t = (now - self.cardSpringStartTime) / 0.45;
            if (t >= 1.0) {
                placement.dragOffsetY = 0;
                placement.labelLifted = NO;
                self.cardSpringActive = NO;
                self.draggedPlacement = nil;
                self.dragPreviewProgress = 0.0;
                self.dragPreviewFromProgress = 0.0;
                self.dragPreviewValid = NO;
                self.pendingLabelRestore = placement;
                needsRender = YES;
            } else {
                CGFloat eased = 1.0 - pow(1.0 - MAX(0.0, t), 3.0);
                placement.dragOffsetY = self.cardSpringFromY * (1.0 - eased);
                if (self.dragPreviewValid) {
                    self.dragPreviewProgress = self.dragPreviewFromProgress * (1.0 - eased);
                }
                needsRender = YES;
            }
        }
    }
    if (self.closingActive) {
        needsRender = YES;
        [self tickClosing:now];
    }
    if (self.reflowActive) {
        NSTimeInterval t = (now - self.reflowStartTime) / MAX(0.001, self.reflowDuration);
        if (t >= 1.0) {
            // v1.0.215：补位由 renderCards 按 per-placement from→to rect 混合完成；这里只收尾并记录判据。
            self.reflowActive = NO;
            for (LCOSCardPlacement *placement in self.placements) placement.reflowFromRectValid = NO;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG reflow end remain=%lu focus=%ld t=%.3f",
                (unsigned long)self.placements.count, (long)self.focusIndex, now]];
        }
        needsRender = YES;
    }
    if (needsRender || self.needsRender) [self renderCards];
    LCOSCardPlacement *pendingRestore = self.pendingLabelRestore;
    self.pendingLabelRestore = nil;
    if (pendingRestore && !pendingRestore.closedAway && !pendingRestore.labelLifted) {
        [self restoreLabelAlphaForPlacement:pendingRestore];
    }
}

- (void)tickClosing:(CFTimeInterval)now {
    LCOSCardPlacement *placement = self.closingPlacement;
    if (!placement) {
        self.closingActive = NO;
        return;
    }
    NSTimeInterval t = (now - self.closingStartTime) / 0.22;
    if (t < 1.0) {
        CGFloat eased = (t < 0.5) ? (CGFloat)(2.0 * t * t)
                                   : (CGFloat)(1.0 - pow(-2.0 * t + 2.0, 2.0) / 2.0);
        placement.dragOffsetY = self.closingStartOffset + (self.closingTargetOffset - self.closingStartOffset) * eased;
        placement.closeAlpha = 1.0 - eased;
        if (self.dragPreviewValid) {
            self.dragPreviewProgress = self.closingPreviewFromProgress + (1.0 - self.closingPreviewFromProgress) * eased;
        }
        return;
    }
    placement.dragOffsetY = self.closingTargetOffset;
    placement.closeAlpha = 0.0;
    if (self.dragPreviewValid) self.dragPreviewProgress = 1.0;
    self.closingActive = NO;
    self.closingPlacement = nil;
    UIView *task = placement.task;
    BOOL closed = self.onCloseTask ? self.onCloseTask(task) : NO;
    if (closed) {
        // 宿主已确认退出：卡片留在屏外淡出状态，等宿主 removeTaskFromCards / 退场统一收尾。
        placement.closedAway = YES;
        placement.closedOffsetY = self.closingTargetOffset;
        placement.labelLifted = YES;
        placement.hasLabelSnapshot = NO;
        self.draggedPlacement = nil;
    } else {
        placement.closedAway = NO;
        placement.dragOffsetY = 0;
        placement.labelLifted = NO;
        placement.closeAlpha = 1.0;
        placement.hasLabelSnapshot = NO;
        self.draggedPlacement = nil;
        self.dragPreviewValid = NO;
        self.dragPreviewProgress = 0.0;
        self.dragPreviewFromProgress = 0.0;
        self.pendingLabelRestore = placement;
    }
}
- (void)tickActivation:(CFTimeInterval)now {
    LCOSCardPlacement *focus = self.activationFocus;
    if (!focus || !focus.activating) {
        self.activationActive = NO;
        return;
    }
    NSTimeInterval elapsed = now - self.activationStartTime;
    if (elapsed < 0.30) return;
    UIView *task = focus.task;
    self.activationActive = NO;
    if (self.onTaskReachedFullscreen) self.onTaskReachedFullscreen(task);
    [self restoreTaskGeometry];
    [self removeFromSuperview];
    self.presentingTask = NO;
    if (self.onTaskPresented) self.onTaskPresented(task);
}
- (void)tickExit:(CFTimeInterval)now {
    if (self.exitCompletionCalled) return;
    NSTimeInterval elapsed = now - self.exitStartTime;
    if (elapsed >= self.exitLongestDuration + 0.02) {
        self.exitCompletionCalled = YES;
        void (^completion)(void) = self.exitCompletion;
        self.exitCompletion = nil;
        if (completion) completion();
    }
}
- (CGFloat)speedFactorForDelta:(NSInteger)delta {
    switch (delta) {
        case 1: return 1.4;
        case 0: return 1.0;
        case -1: return 0.75;
        case -2: return 0.55;
        default: return 0.45;
    }
}

// 卡片矩形：完全由连续状态 (deckPos, compactness) 求出来（index − deckPos 就是浮点 delta）。
// 位置、尺寸都是同一个量的函数，拖动、吸附、连翻、两端橡皮筋共用同一条路径。
- (CGRect)cardRectForIndex:(NSUInteger)index deckPos:(CGFloat)deckPos compactness:(CGFloat)compactness {
    CGFloat width = self.bounds.size.width;
    CGFloat heightBase = self.bounds.size.height;
    CGFloat baseHeight = [self cardHeight];
    if (width < 1 || baseHeight < 1) return CGRectZero;
    CGFloat d = (CGFloat)index - deckPos;
    CGFloat height = MAX(80.0, baseHeight + [self deckSlotHeightForDelta:d]);
    CGFloat cardWidth = height * width / MAX(1.0, heightBase);
    CGFloat x = [self deckSlotXForDelta:d compactness:compactness];
    CGFloat y = heightBase * kLCOSCardCenterY - height / 2.0;
    if (self.placements.count >= 3 && compactness > 1.0) {
        // v1.0.220 折叠段（收缩态继续左滑）：每张卡从当前收缩槽位连续插到“叠到槽 5、旧 5 号大小”：
        // 5 淡出、6 从 13→0 并缩到 −20、7 从 70.18→0 并缩到 −20；终点三张同槽同位，只露最上层 7。
        CGFloat t = MIN(1.0, MAX(0.0, compactness - 1.0));
        CGFloat stackHeight = MAX(80.0, baseHeight + [self deckSlotHeightForDelta:-2.0]);
        CGFloat stackWidth = stackHeight * width / MAX(1.0, heightBase);
        CGFloat stackY = heightBase * kLCOSCardCenterY - stackHeight / 2.0;
        return CGRectMake(x * (1.0 - t),
                          y * (1.0 - t) + stackY * t,
                          cardWidth * (1.0 - t) + stackWidth * t,
                          height * (1.0 - t) + stackHeight * t);
    }
    return CGRectMake(x, y, cardWidth, height);
}

// 叠堆后的贴边缩小：保持左缘与垂直中心，只缩尺寸。
- (CGRect)stackShrunkenRect:(CGRect)rect {
    if (self.stackShrink <= 0.001) return rect;
    CGFloat progress = MAX(0.0, MIN(1.0, self.stackShrink));
    CGFloat scale = 1.0 - kLCOSStackShrinkMaxScale * progress;
    CGFloat newWidth = rect.size.width * scale;
    CGFloat newHeight = rect.size.height * scale;
    return CGRectMake(rect.origin.x,
                      rect.origin.y + (rect.size.height - newHeight) / 2.0,
                      newWidth, newHeight);
}

- (CGRect)displayRectForIndex:(NSUInteger)index {
    if (index >= self.placements.count) return CGRectZero;
    if (self.deckDragging) {
        // v1.0.223：0…maxU 内只走槽位布局；左端越界（p<0）恢复 v1.0.221 手感：锚点卡 1:1 跟手、
        // 其余卡叠橡皮筋 deckOverscrollX（回弹改由 0.80s smoothstep 单独放慢）。
        NSUInteger count = self.placements.count;
        BOOL foldStage = (count >= 3 && self.compactness > 1.0);
        BOOL overscroll = self.deckOverscrollX > 0.001;
        if (overscroll && self.springAnchorValid &&
            (NSInteger)index == (NSInteger)self.springAnchorIndex) {
            CGFloat pageDistance = MAX(1.0, [self deckPageDistance]);
            CGRect rect = [self cardRectForIndex:index deckPos:0.0 compactness:0.0];
            rect.origin.x += self.trackFingerX - self.touchStartU * pageDistance;
            return rect;
        }
        CGRect rect = [self cardRectForIndex:index deckPos:self.deckPos compactness:self.compactness];
        if (overscroll) rect.origin.x += self.deckOverscrollX;
        if (foldStage) rect = [self stackShrunkenRect:rect];
        return rect;
    }
    CGRect baseRect = [self cardRectForIndex:index deckPos:self.deckPos compactness:self.compactness];
    if (self.dragPreviewValid && self.placements.count > 1 &&
        self.placements[index] != self.draggedPlacement) {
        // v1.0.223 上滑补位预览：邻卡按拖动进度向“移除该卡后的槽位”靠拢；下滑/回落进度归零即退回原位。
        CGFloat p = MAX(0.0, MIN(1.0, self.dragPreviewProgress));
        CGFloat eased = p * p * (3.0 - 2.0 * p);
        if (eased > 0.0001) {
            NSUInteger remaining = self.placements.count - 1;
            NSUInteger previewIndex = index > self.dragPreviewRemovedIndex ? index - 1 : index;
            if (previewIndex >= remaining) previewIndex = remaining - 1;
            CGRect targetRect = [self cardRectForIndex:previewIndex
                                               deckPos:(CGFloat)self.dragPreviewFocus
                                           compactness:self.dragPreviewCompactness];
            return LCOSRectLerp(baseRect, targetRect, eased);
        }
    }
    return baseRect;
}

- (void)applyDeckU:(CGFloat)u overscroll:(CGFloat)overscroll {
    NSUInteger count = self.placements.count;
    CGFloat maxPos = MAX(0.0, (CGFloat)count - 1.0);
    CGFloat maxU = [self maxDeckU];
    u = MAX(0.0, MIN(maxU, u));
    if (count >= 3 && u > maxPos) {
        self.deckPos = maxPos;
        self.compactness = MAX(0.0, MIN(2.0, u - maxPos));
    } else {
        self.deckPos = u;
        self.compactness = 0.0;
    }
    self.deckOverscrollX = overscroll;
}

// 拖动页位置 = 起手页 − 手指位移/一页距离（一页固定 233.72pt）。
// 普通 0…maxPos、收缩 maxPos…maxPos+1、折叠 maxPos+1…maxPos+2；只有最左端继续右拉才叠橡皮筋。
- (void)applyDeckProgressFromFinger {
    NSUInteger count = self.placements.count;
    if (count <= 1) return;
    CGFloat pageDistance = [self deckPageDistance];
    if (pageDistance < 1.0) pageDistance = 200.0;
    CGFloat maxU = [self maxDeckU];
    CGFloat rawPage = self.touchStartU - self.trackFingerX / pageDistance;
    if (rawPage < 0.0) {
        CGFloat boundaryFingerX = self.touchStartU * pageDistance;
        CGFloat excess = MAX(0.0, self.trackFingerX - boundaryFingerX);
        CGFloat softness = kLCOSOverscrollLimit / kLCOSOverscrollResistance;
        CGFloat over = kLCOSOverscrollLimit * (1.0 - 1.0 / (1.0 + excess / softness));
        self.deckPos = 0.0;
        self.compactness = 0.0;
        self.deckOverscrollX = over;
        self.stackShrink = 0.0;
        if (over > 0.001 && !self.overscrollActive) {
            self.overscrollActive = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG overscroll begin over=%.0f page=%.2f anchor=%ld t=%.3f", over, [self currentDeckU],
                (long)(self.springAnchorValid ? self.springAnchorIndex : -1), CACurrentMediaTime()]];
        } else if (over <= 0.001 && self.overscrollActive) {
            self.overscrollActive = NO;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG overscroll end page=%.2f t=%.3f", [self currentDeckU], CACurrentMediaTime()]];
        }
    } else {
        if (self.overscrollActive) {
            self.overscrollActive = NO;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG overscroll end page=%.2f t=%.3f", [self currentDeckU], CACurrentMediaTime()]];
        }
        [self applyDeckU:MIN(rawPage, maxU) overscroll:0.0];
        if (rawPage > maxU && self.placements.count >= 3) {
            CGFloat excess = MAX(0.0, (rawPage - maxU) * pageDistance);
            self.stackShrink = kLCOSStackShrinkMaxScale * (1.0 - exp(-excess / kLCOSStackShrinkSoftness));
        } else {
            self.stackShrink = 0.0;
        }
    }
}

- (void)applyTrackedFingerToCards {
    if (self.deckDragging) {
        [self applyDeckProgressFromFinger];
    } else if (self.draggedPlacement) {
        self.draggedPlacement.dragOffsetY = MAX(-800.0, MIN(800.0, self.trackFingerY));
        if (self.dragPreviewValid) {
            // 上滑超过 12pt 开始补位预览，160pt 到满；向上 p↑、向下回落 p↓。
            CGFloat p = MAX(0.0, MIN(1.0, (-self.draggedPlacement.dragOffsetY - 12.0) / 160.0));
            self.dragPreviewProgress = p;
        }
    }
}

- (void)resetDragVisualState {
    self.deckDragging = NO;
    self.springAnchorValid = NO;
    self.springAnchorIndex = -1;
    self.deckOverscrollX = 0.0;
    self.overscrollActive = NO;
    self.stackShrink = 0.0;
    self.dragPreviewValid = NO;
    self.dragPreviewProgress = 0.0;
    self.dragPreviewFromProgress = 0.0;
    self.closingPreviewFromProgress = 0.0;
}

- (void)clearDeckSettleState {
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        LCOSRemoveAnimationsWithPrefix(placement.task.layer, kLCOSAnimSettlePrefix);
        if (placement.label) {
            LCOSRemoveAnimationsWithPrefix(placement.label.layer, kLCOSAnimSettlePrefix);
            LCOSRemoveAnimationsWithPrefix(placement.label.nameLabel.layer, kLCOSAnimSettlePrefix);
        }
    }
    [self resetDragVisualState];
}

- (void)beginDeckSettleToPage:(CGFloat)targetPage compactness:(CGFloat)targetCompact spring:(BOOL)spring leftSpring:(BOOL)leftSpring {
    NSUInteger count = self.placements.count;
    if (count == 0) return;
    // 先把释放瞬间的模型几何渲染出来并快照每张卡/标签/名字的当前 layer 值，作为 CA 起点。
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    [self renderCards];
    NSMutableArray<NSValue *> *fromTaskPositions = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSValue *> *fromTaskTransforms = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *fromTaskOpacities = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSValue *> *fromLabelPositions = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *fromLabelOpacities = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *fromNameOpacities = [NSMutableArray arrayWithCapacity:count];
    for (LCOSCardPlacement *placement in self.placements) {
        CALayer *taskLayer = placement.task.layer;
        [fromTaskPositions addObject:[NSValue valueWithCGPoint:taskLayer.position]];
        [fromTaskTransforms addObject:[NSValue valueWithCATransform3D:taskLayer.transform]];
        [fromTaskOpacities addObject:@(taskLayer.opacity)];
        if (placement.label) {
            [fromLabelPositions addObject:[NSValue valueWithCGPoint:placement.label.layer.position]];
            [fromLabelOpacities addObject:@(placement.label.layer.opacity)];
            [fromNameOpacities addObject:@(placement.label.nameLabel.layer.opacity)];
        } else {
            [fromLabelPositions addObject:[NSValue valueWithCGPoint:CGPointZero]];
            [fromLabelOpacities addObject:@0];
            [fromNameOpacities addObject:@0];
        }
    }
    self.springAnchorValid = NO;
    self.springAnchorIndex = -1;
    self.deckDragging = NO;
    self.deckOverscrollX = 0.0;
    self.overscrollActive = NO;
    self.stackShrink = 0.0;
    self.dragPreviewValid = NO;
    self.dragPreviewProgress = 0.0;
    self.dragPreviewFromProgress = 0.0;
    CGFloat maxPos = MAX(0.0, (CGFloat)count - 1.0);
    if (count >= 3 && targetCompact > 0.5) {
        self.deckPos = maxPos;
        self.compactness = 1.0;
    } else {
        self.deckPos = MAX(0.0, MIN(maxPos, targetPage));
        self.compactness = 0.0;
    }
    self.focusIndex = (NSUInteger)MAX(0, MIN((NSInteger)count - 1, (NSInteger)lround(self.deckPos)));
    // 最终模型先写好；动画只插值 presentation，动画结束即停在最终模型。
    [self renderCards];
    LCOSEaseKind ease = spring ? (leftSpring ? LCOSEaseKindSmoothstep : LCOSEaseKindSpring) : LCOSEaseKindOutCubic;
    NSTimeInterval duration = spring ? (leftSpring ? kLCOSLeftSpringSettleDuration : kLCOSSpringSettleDuration)
                                     : kLCOSDragSettleDuration;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < count; i++) {
        LCOSCardPlacement *placement = self.placements[i];
        CALayer *taskLayer = placement.task.layer;
        LCOSRemoveAnimationsWithPrefix(taskLayer, kLCOSAnimSettlePrefix);
        CGPoint fromPos = [fromTaskPositions[i] CGPointValue];
        CATransform3D fromT = [fromTaskTransforms[i] CATransform3DValue];
        CGFloat fromOpacity = fromTaskOpacities[i].doubleValue;
        if (fabs(fromPos.x - taskLayer.position.x) > 0.01 || fabs(fromPos.y - taskLayer.position.y) > 0.01) {
            [taskLayer addAnimation:LCOSKeyframePosition(fromPos, taskLayer.position, duration, ease, 20)
                             forKey:@"lcos.settle.position"];
        }
        CGFloat fromScale = fromT.m11;
        if (fabs(fromScale - taskLayer.transform.m11) > 0.0005) {
            [taskLayer addAnimation:LCOSKeyframeTransformScale(fromScale, taskLayer.transform.m11, duration, ease, 20)
                             forKey:@"lcos.settle.transform"];
        }
        if (fabs(fromOpacity - taskLayer.opacity) > 0.001) {
            [taskLayer addAnimation:LCOSKeyframeOpacity(fromOpacity, taskLayer.opacity, duration, ease, 20)
                             forKey:@"lcos.settle.opacity"];
        }
        LCOSCardBadge *label = placement.label;
        if (label) {
            CALayer *labelLayer = label.layer;
            LCOSRemoveAnimationsWithPrefix(labelLayer, kLCOSAnimSettlePrefix);
            CGPoint fromLabelPos = [fromLabelPositions[i] CGPointValue];
            if (fabs(fromLabelPos.x - labelLayer.position.x) > 0.01 || fabs(fromLabelPos.y - labelLayer.position.y) > 0.01) {
                [labelLayer addAnimation:LCOSKeyframePosition(fromLabelPos, labelLayer.position, duration, ease, 20)
                                  forKey:@"lcos.settle.label.position"];
            }
            CGFloat fromLabelOpacity = fromLabelOpacities[i].doubleValue;
            if (fabs(fromLabelOpacity - labelLayer.opacity) > 0.001) {
                [labelLayer addAnimation:LCOSKeyframeOpacity(fromLabelOpacity, labelLayer.opacity, duration, ease, 20)
                                  forKey:@"lcos.settle.label.opacity"];
            }
            CALayer *nameLayer = label.nameLabel.layer;
            LCOSRemoveAnimationsWithPrefix(nameLayer, kLCOSAnimSettlePrefix);
            CGFloat fromNameOpacity = fromNameOpacities[i].doubleValue;
            if (fabs(fromNameOpacity - nameLayer.opacity) > 0.001) {
                [nameLayer addAnimation:LCOSKeyframeOpacity(fromNameOpacity, nameLayer.opacity, duration, ease, 20)
                                 forKey:@"lcos.settle.name.opacity"];
            }
        }
    }
    [CATransaction commit];
    self.deckSettleActive = YES;
    self.deckSettleSpringActive = spring;
    self.deckSettleLeftSpringActive = spring && leftSpring;
    self.deckSettleStartTime = CACurrentMediaTime();
    self.deckSettleDuration = duration;
    [self startMotion];
}

#pragma mark - 布局与渲染

// 标签只按卡片矩形排版：图标常显（固定 30pt + 容器满宽），名字按 |delta| 连续淡入淡出；
// 层几何写 layer，不触发宿主容器 layout，也不再用 0.18s 独立 UIView 动画。
- (void)layoutLabelForPlacement:(LCOSCardPlacement *)placement
                           rect:(CGRect)rect
                          delta:(CGFloat)delta
                          alpha:(CGFloat)alpha {
    LCOSCardBadge *label = placement.label;
    if (!label) return;
    CGFloat labelWidth = MAX(60.0, rect.size.width - kLCOSLabelInset - 8.0);
    CGPoint origin = [self convertPoint:CGPointMake(rect.origin.x + kLCOSLabelInset,
                                                   rect.origin.y - kLCOSLabelGap)
                                toView:label.superview];
    if (fabs(labelWidth - placement.lastLabelWidth) > 0.01) {
        placement.lastLabelWidth = labelWidth;
        label.layer.bounds = CGRectMake(0, 0, labelWidth, 30);
        [label layoutForWidth:labelWidth];
    }
    CGPoint targetPosition = CGPointMake(origin.x + labelWidth / 2.0, origin.y + 15.0);
    if (!placement.hasLabelSnapshot ||
        fabs(targetPosition.x - placement.lastLabelPosition.x) > 0.01 ||
        fabs(targetPosition.y - placement.lastLabelPosition.y) > 0.01) {
        label.layer.position = targetPosition;
    }
    CGFloat focusAmount = MAX(0.0, MIN(1.0, 1.0 - fabs(delta)));
    CGFloat nameAlpha = focusAmount * focusAmount * (3.0 - 2.0 * focusAmount);
    if (!placement.hasLabelSnapshot || fabs(nameAlpha - placement.lastNameAlpha) > 0.001) {
        label.nameLabel.layer.opacity = nameAlpha;
        placement.lastNameAlpha = nameAlpha;
    }
    CGFloat labelOpacity = MAX(0.0, MIN(1.0, alpha));
    if (!placement.hasLabelSnapshot || fabs(labelOpacity - placement.lastLabelOpacity) > 0.001) {
        label.layer.opacity = labelOpacity;
        placement.lastLabelOpacity = labelOpacity;
    }
    placement.lastLabelPosition = targetPosition;
    placement.hasLabelSnapshot = YES;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [self reassertTouchCurtain];
    CGFloat height = self.bounds.size.height;
    self.emptyLabel.frame = CGRectMake(24, (height - 30) / 2, self.bounds.size.width - 48, 30);
    if (self.presentingTask) return;
    [self renderCards];
}

- (LCOSCardPlacement *)placementForTask:(UIView *)task {
    if (!task) return nil;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.task == task) return placement;
    }
    return nil;
}

- (LCOSCardPlacement *)placementAtPoint:(CGPoint)point {
    LCOSCardPlacement *hit = nil;
    NSInteger best = NSIntegerMin;
    for (LCOSCardPlacement *placement in self.placements) {
        CGRect rect = placement.cardRect;
        if (CGRectIsEmpty(rect) || !CGRectContainsPoint(rect, point)) continue;
        NSInteger z = (NSInteger)placement.task.layer.zPosition;
        if (z >= best) { best = z; hit = placement; }
    }
    return hit;
}

- (void)renderCards {
    if (self.presentingTask) return;
    if (self.bounds.size.width < 1 || self.bounds.size.height < 1) return;
    if (self.placements.count == 0) return;
    CFTimeInterval now = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        UIView *task = placement.task;
        if (!task.superview) continue;
        CGFloat delta = (CGFloat)index - self.deckPos;
        if (self.placements.count >= 3 && self.compactness > 1.0) {
            // 折叠段按 delta 位移算透明度/标签：5 号 −3 淡出，6 号 −2 到 80% 且与 7 号同叠槽 5、旧 5 号大小。
            delta -= (self.compactness - 1.0);
        }
        CGRect rect = [self displayRectForIndex:index];
        if (self.reflowActive && placement.reflowFromRectValid) {
            // 删卡补位：从删除前的视觉矩形平滑混到新槽位目标矩形（含锚点表切换/尺寸变化），避免首帧跳一槽。
            CGFloat t = (CGFloat)((now - self.reflowStartTime) / MAX(0.001, self.reflowDuration));
            rect = LCOSRectLerp(placement.reflowFromRect, rect, LCOSEaseInOutCubic(t));
        }
        placement.cardRect = rect;
        if (CGRectIsEmpty(rect)) continue;
        [self renderCard:placement index:index delta:delta rect:rect now:now];
    }
    [CATransaction commit];
    self.needsRender = NO;
    [self logCardGeometryIfNeeded];
}

- (void)renderCard:(LCOSCardPlacement *)placement index:(NSUInteger)index delta:(CGFloat)delta rect:(CGRect)rect now:(CFTimeInterval)now {
    (void)index;
    UIView *task = placement.task;
    if (!task.superview || CGRectIsEmpty(rect)) return;
    CGSize source = placement.cachedFullSize;
    if (source.width < 1 || source.height < 1) {
        source = [self fullscreenSizeForTask:task];
        placement.cachedFullSize = source;
    }
    if (source.width < 1 || source.height < 1) return;
    CGFloat finalScale = rect.size.height / source.height;
    if (!isfinite(finalScale) || finalScale < 0.02) return;
    CGPoint finalCenter = [self convertPoint:CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect))
                                      toView:task.superview];
    CGFloat finalAlpha = [self alphaForDelta:delta rect:rect];
    CGFloat scale = finalScale;
    CGPoint center = finalCenter;
    CGFloat alpha = finalAlpha;
    if (self.reflowActive && placement.reflowFromRectValid) {
        CGFloat t = (CGFloat)((now - self.reflowStartTime) / MAX(0.001, self.reflowDuration));
        alpha = placement.reflowFromAlpha + (finalAlpha - placement.reflowFromAlpha) * LCOSEaseInOutCubic(t);
    }
    if (placement.closedAway) {
        alpha = 0.0;
        center.y = finalCenter.y + placement.closedOffsetY;
    } else if (placement == self.draggedPlacement && fabs(placement.dragOffsetY) > 0.001) {
        center.y += placement.dragOffsetY;
    }
    if (self.closingActive && placement == self.closingPlacement) alpha *= placement.closeAlpha;
    if (!isfinite(scale) || scale < 0.02) return;
    BOOL hidden = (alpha <= 0.001);
    if (hidden && placement.lastCardHiddenApplied && placement.hasRenderedCard) return;
    CATransform3D transform = CATransform3DMakeScale(scale, scale, 1.0);
    CGFloat targetZ = 30.0 + delta;
    CGFloat targetOpacity = MAX(0.0, MIN(1.0, alpha));
    CGFloat radius = [self cardRadiusForScale:scale];
    BOOL centerChanged = !placement.hasRenderedCard ||
        fabs(center.x - placement.lastCardCenter.x) > 0.01 || fabs(center.y - placement.lastCardCenter.y) > 0.01;
    BOOL scaleChanged = !placement.hasRenderedCard || fabs(scale - placement.lastCardScale) > 0.0005;
    BOOL opacityChanged = !placement.hasRenderedCard || fabs(targetOpacity - placement.lastCardOpacity) > 0.001;
    BOOL zChanged = !placement.hasRenderedCard || fabs(targetZ - placement.lastCardZ) > 0.01;
    BOOL radiusChanged = !placement.hasRenderedCard || fabs(radius - placement.lastCardCornerRadius) > 0.01;
    CALayer *taskLayer = task.layer;
    if (centerChanged) taskLayer.position = center;
    if (scaleChanged) taskLayer.transform = transform;
    if (radiusChanged) taskLayer.cornerRadius = radius;
    if (!placement.hasRenderedCard) {
        taskLayer.cornerCurve = kCACornerCurveContinuous;
        taskLayer.masksToBounds = YES;
    }
    if (zChanged) taskLayer.zPosition = targetZ;
    if (opacityChanged) taskLayer.opacity = targetOpacity;
    placement.lastCardHiddenApplied = hidden;

    UIView *shield = placement.shield;
    if (shield.superview && (centerChanged || scaleChanged || zChanged)) {
        if (!CGRectEqualToRect(shield.layer.bounds, CGRectMake(0, 0, source.width, source.height))) {
            shield.layer.bounds = CGRectMake(0, 0, source.width, source.height);
        }
        shield.layer.position = center;
        shield.layer.transform = transform;
        shield.layer.zPosition = targetZ + 0.25;
    }

    LCOSCardBadge *label = placement.label;
    if (label) {
        if (!placement.labelLifted && !placement.closedAway) {
            CGRect intersection = CGRectIntersection(rect, self.bounds);
            BOOL onScreen = !CGRectIsNull(intersection) && intersection.size.width > 8.0;
            CGFloat labelAlpha = (onScreen && self.transitionProgress > 0)
                ? [self alphaForDelta:delta rect:rect] : 0.0;
            [self layoutLabelForPlacement:placement rect:rect delta:delta alpha:labelAlpha];
        } else {
            placement.hasLabelSnapshot = NO;
        }
        CGFloat labelZ = 1000.0 + delta;
        if (fabs(label.layer.zPosition - labelZ) > 0.01) label.layer.zPosition = labelZ;
    }
    placement.hasRenderedCard = YES;
    placement.lastCardCenter = center;
    placement.lastCardScale = scale;
    placement.lastCardCornerRadius = radius;
    placement.lastCardOpacity = targetOpacity;
    placement.lastCardZ = targetZ;
}
- (void)logCardGeometryIfNeeded {
    if (self.touchActive || self.draggedPlacement || self.cardSpringActive ||
        self.closingActive || self.reflowActive || self.deckSettleActive || self.activationActive ||
        self.exiting || self.presentingTask) return;
    if (self.focusIndex >= self.placements.count) return;
    LCOSCardPlacement *placement = self.placements[self.focusIndex];
    if (placement.entryActive) return;
    UIView *task = placement.task;
    CGSize full = [self fullscreenSizeForTask:task];
    CGFloat scale = (full.height > 1) ? placement.cardRect.size.height / full.height : 0.0;
    BOOL suspicious = CGRectIsEmpty(placement.cardRect) || !isfinite(scale) || scale < 0.05 || scale > 1.2;
    if (!suspicious && self.cardGeometryLogCount >= 6) return;
    if (self.cardGeometryLogCount >= 24) return;
    self.cardGeometryLogCount += 1;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG card rect=%@ scale=%.3f bad=%d taskBounds=%@ stage=%@ window=%d entry=%d t=%.3f",
        NSStringFromCGRect(placement.cardRect), scale, suspicious ? 1 : 0, NSStringFromCGRect(task.bounds),
        NSStringFromCGRect(task.superview ? task.superview.bounds : CGRectZero),
        task.window ? 1 : 0, placement.entryActive ? 1 : 0, CACurrentMediaTime()]];
}

- (void)setTransitionProgress:(CGFloat)progress {
    _transitionProgress = MAX(0, MIN(1, progress));
    [self renderCards];
}

#pragma mark - 收尾与激活

- (void)restoreTaskToCanonical:(UIView *)task placement:(LCOSCardPlacement *)placement {
    if (!task.superview) return;
    [task.layer removeAllAnimations];
    CGRect bounds = task.superview.bounds;
    task.layer.transform = CATransform3DIdentity;
    task.layer.bounds = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    task.layer.position = CGPointMake(CGRectGetMidX(bounds), CGRectGetMidY(bounds));
    task.layer.cornerRadius = 0;
    task.layer.masksToBounds = NO;
    task.layer.zPosition = placement ? placement.wasZ : 0;
    task.hidden = placement ? placement.wasHidden : NO;
    task.layer.opacity = placement ? placement.wasAlpha : 1.0;
    task.userInteractionEnabled = placement ? placement.wasInteractive : YES;
}

- (void)teardownPlacements {
    for (LCOSCardPlacement *placement in self.placements) {
        [placement.shield removeFromSuperview];
        [placement.label removeFromSuperview];
        [self restoreTaskToCanonical:placement.task placement:placement];
    }
    [self.placements removeAllObjects];
    [self restoreAncestorRounding];
    [self restoreBlockedWindows];
    self.taskHost = nil;
}

- (void)restoreTaskGeometry {
    [self stopMotion];
    [self.layer removeAllAnimations];
    [self teardownPlacements];
    [self resetInteractionState];
    self.entryTask = nil;
}

- (void)prepareForTaskActivation {
    [self finishEntryImmediately];
    for (LCOSCardPlacement *placement in self.placements) {
        LCOSRemoveAnimationsWithPrefix(placement.task.layer, kLCOSAnimSettlePrefix);
        if (placement.label) {
            LCOSRemoveAnimationsWithPrefix(placement.label.layer, kLCOSAnimSettlePrefix);
            LCOSRemoveAnimationsWithPrefix(placement.label.nameLabel.layer, kLCOSAnimSettlePrefix);
        }
    }
    [self cancelCardSpring];
    if (self.closingActive) [self cancelClosing];
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    [self resetDragVisualState];
    self.reflowActive = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        placement.reflowFromRectValid = NO;
    }
    [self resetActiveTouchWithoutAnimation];
    self.presentingTask = YES;
    [self.layer removeAllAnimations];
}

- (CGFloat)cardScaleForPlacement:(LCOSCardPlacement *)placement {
    UIView *task = placement.task;
    CGSize full = [self fullscreenSizeForTask:task];
    if (full.height < 1) return LCOSSwitcherCardScale;
    CGFloat scale = placement.cardRect.size.height / full.height;
    return (isfinite(scale) && scale > 0.02) ? scale : LCOSSwitcherCardScale;
}

- (void)activatePlacement:(LCOSCardPlacement *)placement {
    UIView *task = placement.task;
    if (!task || !task.superview) return;
    if (!self.onActivateTask || !self.onActivateTask(task)) return;
    // v1.0.204：卡片→全屏的几何变化之前先让客窗口圆角回到显示安全半径（本机 62、回退 44）并等回执。
    if (self.onTaskWillPresent) self.onTaskWillPresent(task);
    [self renderCards];
    [self prepareForTaskActivation];
    NSUInteger focusIndex = [self.placements indexOfObject:placement];
    if (focusIndex == NSNotFound) return;
    CGPoint stageCenter = [self convertPoint:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds))
                                      toView:task.superview];
    CGFloat focusStartScale = task.layer.transform.m11;
    if (!isfinite(focusStartScale) || focusStartScale < 0.02) focusStartScale = [self cardScaleForPlacement:placement];
    focusStartScale = MAX(0.02, focusStartScale);
    NSTimeInterval duration = 0.30;
    NSUInteger steps = 20;
    NSArray<NSNumber *> *times = LCOSKeyframeTimes(steps);
    CFTimeInterval now = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *item = self.placements[index];
        UIView *itemTask = item.task;
        if (!itemTask.superview) continue;
        NSInteger delta = (NSInteger)index - (NSInteger)focusIndex;
        CGPoint startCenter = itemTask.layer.position;
        CGFloat startScale = itemTask.layer.transform.m11;
        if (!isfinite(startScale) || startScale < 0.02) startScale = [self cardScaleForPlacement:item];
        startScale = MAX(0.02, startScale);
        CGFloat startAlpha = itemTask.layer.opacity;
        if (!isfinite(startAlpha)) startAlpha = 1.0;
        item.activating = YES;
        CGPoint labelStartPosition = CGPointZero;
        CGPoint labelStartInTaskSuperview = CGPointZero;
        CGFloat labelStartOpacity = 0.0;
        if (item.label) {
            labelStartPosition = item.label.layer.position;
            labelStartOpacity = item.label.layer.opacity;
            if (item.label.superview && itemTask.superview) {
                labelStartInTaskSuperview = [item.label.superview convertPoint:labelStartPosition toView:itemTask.superview];
            } else {
                labelStartInTaskSuperview = labelStartPosition;
            }
        }
        BOOL slideOut = (item != placement);
        CGPoint toCenter = stageCenter;
        CGFloat toScale = 1.0;
        CGFloat toAlpha = 1.0;
        if (slideOut) {
            CGFloat direction = delta < 0 ? -1.0 : 1.0;
            CGFloat travel = itemTask.superview.bounds.size.width * (1.05 + 0.10 * fabs((double)delta));
            toCenter = CGPointMake(startCenter.x + direction * travel, startCenter.y);
            // v1.0.223：横向滑出保持现状，只改缩放：两侧卡按焦点卡相同倍率放大。
            toScale = startScale * (1.0 / focusStartScale);
            toAlpha = 0.0;
            itemTask.layer.zPosition = direction > 0 ? (120.0 + (CGFloat)delta) : (30.0 + (CGFloat)delta);
        } else {
            itemTask.layer.zPosition = 100.0;
        }
        CGFloat relScaleEnd = toScale / startScale;
        CGPoint labelOffset = CGPointMake(labelStartInTaskSuperview.x - startCenter.x,
                                          labelStartInTaskSuperview.y - startCenter.y);
        CGPoint labelEndInTaskSuperview = CGPointMake(toCenter.x + labelOffset.x * relScaleEnd,
                                                       toCenter.y + labelOffset.y * relScaleEnd);
        CGPoint labelEndPosition = labelStartPosition;
        if (item.label && item.label.superview && itemTask.superview) {
            labelEndPosition = [itemTask.superview convertPoint:labelEndInTaskSuperview toView:item.label.superview];
        }
        CGFloat labelEndOpacity = item.label ? (slideOut
            ? (startAlpha > 0.02 ? labelStartOpacity * (toAlpha / startAlpha) : 0.0)
            : labelStartOpacity) : 0.0;
        // 最终模型
        itemTask.layer.position = toCenter;
        itemTask.layer.transform = CATransform3DMakeScale(toScale, toScale, 1.0);
        itemTask.layer.opacity = MAX(0.0, MIN(1.0, toAlpha));
        if (item.label) {
            item.label.layer.position = labelEndPosition;
            item.label.layer.transform = CATransform3DMakeScale(relScaleEnd, relScaleEnd, 1.0);
            item.label.layer.opacity = MAX(0.0, MIN(1.0, labelEndOpacity));
        }
        // 动画：焦点卡 center/scale 都 easeInOutCubic；两侧卡保持横向 easeInQuad 滑出、缩放用焦点卡 easeInOutCubic；
        // 两侧标签位置按“卡片中心 easeInQuad + 相对卡片缩放 easeInOutCubic”合成，随卡片缩放/淡出。
        LCOSEaseKind centerEase = slideOut ? LCOSEaseKindInQuad : LCOSEaseKindInOutCubic;
        LCOSEaseKind scaleEase = LCOSEaseKindInOutCubic;
        LCOSRemoveAnimationsWithPrefix(itemTask.layer, kLCOSAnimActivatePrefix);
        [itemTask.layer addAnimation:LCOSKeyframePosition(startCenter, toCenter, duration, centerEase, steps)
                              forKey:@"lcos.activate.position"];
        [itemTask.layer addAnimation:LCOSKeyframeTransformScale(startScale, toScale, duration, scaleEase, steps)
                              forKey:@"lcos.activate.transform"];
        if (fabs(startAlpha - toAlpha) > 0.001) {
            [itemTask.layer addAnimation:LCOSKeyframeOpacity(startAlpha, toAlpha, duration, centerEase, steps)
                                  forKey:@"lcos.activate.opacity"];
        }
        if (item.label) {
            CALayer *labelLayer = item.label.layer;
            LCOSRemoveAnimationsWithPrefix(labelLayer, kLCOSAnimActivatePrefix);
            NSMutableArray *labelPositions = [NSMutableArray arrayWithCapacity:steps + 1];
            NSMutableArray *labelOpacities = [NSMutableArray arrayWithCapacity:steps + 1];
            for (NSUInteger i = 0; i <= steps; i++) {
                CGFloat t = (CGFloat)i / (CGFloat)steps;
                CGFloat ec = LCOSEaseKindValue(centerEase, t);
                CGFloat es = LCOSEaseKindValue(scaleEase, t);
                CGPoint c = CGPointMake(startCenter.x + (toCenter.x - startCenter.x) * ec,
                                        startCenter.y + (toCenter.y - startCenter.y) * ec);
                CGFloat rel = 1.0 + (relScaleEnd - 1.0) * es;
                CGPoint lInTask = CGPointMake(c.x + labelOffset.x * rel, c.y + labelOffset.y * rel);
                CGPoint lPos = lInTask;
                if (item.label.superview && itemTask.superview) {
                    lPos = [itemTask.superview convertPoint:lInTask toView:item.label.superview];
                }
                [labelPositions addObject:[NSValue valueWithCGPoint:lPos]];
                CGFloat alpha = startAlpha + (toAlpha - startAlpha) * ec;
                CGFloat lAlpha = (startAlpha > 0.02) ? labelStartOpacity * (alpha / startAlpha)
                                                     : (slideOut ? 0.0 : labelStartOpacity);
                [labelOpacities addObject:@(MAX(0.0, MIN(1.0, lAlpha)))];
            }
            [labelLayer addAnimation:LCOSKeyframeValues(@"position", labelPositions, times, duration)
                              forKey:@"lcos.activate.label.position"];
            [labelLayer addAnimation:LCOSKeyframeTransformScale(1.0, relScaleEnd, duration, scaleEase, steps)
                              forKey:@"lcos.activate.label.transform"];
            if (fabs(labelStartOpacity - labelEndOpacity) > 0.001) {
                [labelLayer addAnimation:LCOSKeyframeValues(@"opacity", labelOpacities, times, duration)
                                  forKey:@"lcos.activate.label.opacity"];
            }
        }
    }
    [CATransaction commit];
    self.activationFocus = placement;
    self.activationStartTime = now;
    self.activationActive = YES;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Switcher: activate task (live view -> fullscreen)"];
    [self startMotion];
}
- (void)removeTaskFromCards:(UIView *)task {
    LCOSCardPlacement *placement = [self placementForTask:task];
    if (!placement) return;
    NSUInteger index = [self.placements indexOfObject:placement];
    NSUInteger oldFocus = self.focusIndex;
    [self finishEntryImmediately];
    [self cancelCardSpring];
    if (self.closingPlacement == placement) {
        self.closingActive = NO;
        self.closingPlacement = nil;
    }
    if (self.draggedPlacement == placement) self.draggedPlacement = nil;
    if (self.touchActive && (self.activeTouchCard == placement || self.draggedPlacement == placement)) {
        [self resetActiveTouchWithoutAnimation];
        self.deckSettleActive = NO;
        self.deckSettleSpringActive = NO;
        self.deckSettleLeftSpringActive = NO;
    }
    // v1.0.215：删除前记录每张剩余卡当前视觉矩形（若上一次补位未结束，cardRect 已是当前混合值，连续接管）。
    for (LCOSCardPlacement *other in self.placements) {
        if (other == placement) continue;
        other.reflowFromRect = other.cardRect;
        other.reflowFromRectValid = !CGRectIsEmpty(other.cardRect);
        other.reflowFromAlpha = other.task.layer.opacity;
    }
    [placement.shield removeFromSuperview];
    [placement.label removeFromSuperview];
    [self.placements removeObject:placement];
    NSMutableArray<UIView *> *tasks = [self.taskViews mutableCopy];
    [tasks removeObjectIdenticalTo:task];
    self.taskViews = [tasks copy];
    if (self.entryTask == task) self.entryTask = nil;
    // 补位规则（右锚），与旧实现一致：
    //   删焦点的左边 → 焦点前移一格，焦点那张不变；
    //   删焦点右边紧挨着那张（4 号）→ 焦点前进到最右，进入收缩态；
    //   删更右边（屏外）→ 不动。
    NSInteger newFocus = (NSInteger)oldFocus;
    if ((NSInteger)index < (NSInteger)oldFocus) {
        newFocus = (NSInteger)oldFocus - 1;
    } else if ((NSInteger)index == (NSInteger)oldFocus + 1) {
        newFocus = (NSInteger)self.placements.count - 1;
    } else if ((NSInteger)index == (NSInteger)oldFocus) {
        newFocus = (NSInteger)oldFocus - 1;
    }
    if (self.placements.count == 0) {
        newFocus = 0;
    } else {
        newFocus = MAX(0, MIN((NSInteger)self.placements.count - 1, newFocus));
    }
    CGFloat targetCompact = MAX(0.0, MIN(1.0, self.compactness));
    if ((NSInteger)index == (NSInteger)oldFocus + 1) targetCompact = 1.0;
    if (self.placements.count <= 2) targetCompact = 0.0;
    // v1.0.215：deckPos/compactness 直接落到终态，补位动画改由 renderCards 对每张卡从 reflowFromRect
    // 混合到目标 rect（0.40s easeInOutCubic）。右侧卡保持原地、左侧卡平滑右移一槽，不再首帧跳一槽。
    self.focusIndex = (NSUInteger)newFocus;
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    [self resetDragVisualState];
    self.reflowActive = YES;
    self.reflowStartTime = CACurrentMediaTime();
    self.reflowDuration = 0.40;
    self.deckPos = (CGFloat)newFocus;
    self.compactness = targetCompact;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG remove card animated remain=%lu focus=%ld pose=%@ removed=%lu toCompact=%.2f",
        (unsigned long)self.placements.count, (long)newFocus,
        [self poseName], (unsigned long)index, targetCompact]];
    // 被删掉的那张恢复宿主接手前的几何与交互，交给宿主自己收尾。
    [self restoreTaskToCanonical:task placement:placement];
    [self startMotion];
}

#pragma mark - 进场与退场

- (void)addSlideInAnimationForPlacement:(LCOSCardPlacement *)placement
                                  index:(NSUInteger)index
                            startCenter:(CGPoint)startCenter
                             startScale:(CGFloat)startScale
                            startAlpha:(CGFloat)startAlpha
                               duration:(NSTimeInterval)duration {
    (void)index;
    UIView *task = placement.task;
    if (!task.superview || duration <= 0.001) return;
    CALayer *taskLayer = task.layer;
    CGPoint finalPosition = taskLayer.position;
    CGFloat finalScale = taskLayer.transform.m11;
    if (!isfinite(finalScale) || finalScale < 0.02) finalScale = startScale;
    CGFloat finalAlpha = taskLayer.opacity;
    LCOSRemoveAnimationsWithPrefix(taskLayer, kLCOSAnimEntryPrefix);
    [taskLayer addAnimation:LCOSKeyframePosition(startCenter, finalPosition, duration, LCOSEaseKindOutCubic, 16)
                     forKey:@"lcos.entry.position"];
    [taskLayer addAnimation:LCOSKeyframeTransformScale(startScale, finalScale, duration, LCOSEaseKindOutCubic, 16)
                     forKey:@"lcos.entry.transform"];
    if (fabs(startAlpha - finalAlpha) > 0.001) {
        [taskLayer addAnimation:LCOSKeyframeOpacity(startAlpha, finalAlpha, duration, LCOSEaseKindOutCubic, 16)
                         forKey:@"lcos.entry.opacity"];
    }
    LCOSCardBadge *label = placement.label;
    if (label) {
        CALayer *labelLayer = label.layer;
        CGPoint finalLabelPosition = labelLayer.position;
        CGFloat finalLabelOpacity = labelLayer.opacity;
        CGPoint startLabelPosition = CGPointMake(finalLabelPosition.x + (startCenter.x - finalPosition.x),
                                                  finalLabelPosition.y + (startCenter.y - finalPosition.y));
        LCOSRemoveAnimationsWithPrefix(labelLayer, kLCOSAnimEntryPrefix);
        [labelLayer addAnimation:LCOSKeyframePosition(startLabelPosition, finalLabelPosition, duration,
                                                      LCOSEaseKindOutCubic, 16)
                          forKey:@"lcos.entry.label.position"];
        if (finalLabelOpacity > 0.001) {
            [labelLayer addAnimation:LCOSKeyframeOpacity(0.0, finalLabelOpacity, duration, LCOSEaseKindOutCubic, 16)
                              forKey:@"lcos.entry.label.opacity"];
        }
    }
    placement.entryActive = YES;
    placement.entryStartTime = CACurrentMediaTime();
    placement.entryDuration = duration;
}
- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius {
    (void)rect;
    (void)radius;
    LCOSCardPlacement *entry = [self placementForTask:task];
    if (!entry || !task.superview) {
        if (self.entryTask == task) self.entryTask = nil;
        return;
    }
    [self renderCards];
    if (entry.entryDuration > 0.001 && task.layer.opacity > 0.001) {
        [self addSlideInAnimationForPlacement:entry
                                        index:[self indexOfPlacement:entry]
                                  startCenter:entry.entryStartCenter
                                   startScale:entry.entryStartScale
                                  startAlpha:entry.entryStartAlpha
                                     duration:entry.entryDuration];
    }
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        if (placement == entry) continue;
        UIView *otherTask = placement.task;
        if (!otherTask.superview || otherTask.layer.opacity <= 0.001) continue;
        CGFloat delta = (CGFloat)index - (CGFloat)self.deckPos;
        CGRect finalRect = [self displayRectForIndex:index];
        if (CGRectIsEmpty(finalRect)) continue;
        CGSize full = placement.cachedFullSize;
        if (full.width < 1 || full.height < 1) full = [self fullscreenSizeForTask:otherTask];
        if (full.width < 1 || full.height < 1) continue;
        CGFloat finalScale = finalRect.size.height / full.height;
        if (!isfinite(finalScale) || finalScale < 0.02) continue;
        CGFloat startScale = finalScale * kLCOSEntryStartScale;
        CGFloat startWidth = finalRect.size.width * kLCOSEntryStartScale;
        CGPoint startCenterScreen = CGPointMake(-startWidth / 2.0 - kLCOSEntryStackGap * fabs((double)delta),
                                                CGRectGetMidY(finalRect));
        CGPoint startCenter = [self convertPoint:startCenterScreen toView:otherTask.superview];
        CGFloat speed = [self speedFactorForDelta:(NSInteger)delta];
        NSTimeInterval duration = MIN(0.56, 0.36 / MAX(0.2, speed));
        CGFloat finalAlpha = [self alphaForDelta:delta rect:finalRect];
        [self addSlideInAnimationForPlacement:placement
                                        index:index
                                  startCenter:startCenter
                                   startScale:startScale
                                  startAlpha:finalAlpha
                                     duration:duration];
    }
    self.entryTask = nil;
    [self startMotion];
}
- (void)animateDeckEntryFromLeft {
    if (self.placements.count == 0) return;
    [self renderCards];
    NSTimeInterval focusDuration = 0.36;
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        UIView *task = placement.task;
        if (!task.superview) continue;
        CGFloat delta = (CGFloat)index - (CGFloat)self.deckPos;
        CGRect finalRect = [self displayRectForIndex:index];
        if (CGRectIsEmpty(finalRect)) continue;
        CGSize full = placement.cachedFullSize;
        if (full.width < 1 || full.height < 1) full = [self fullscreenSizeForTask:task];
        if (full.width < 1 || full.height < 1) continue;
        CGFloat finalScale = finalRect.size.height / full.height;
        if (!isfinite(finalScale) || finalScale < 0.02) continue;
        CGFloat speed = [self speedFactorForDelta:(NSInteger)delta];
        NSTimeInterval duration = MIN(0.56, 0.36 / MAX(0.2, speed));
        if (index == self.focusIndex) focusDuration = duration;
        // 紧凑态被遮住/alpha=0 的卡只保留最终隐藏模型，不参与进场动画。
        if (task.layer.opacity <= 0.001) continue;
        CGFloat startScale = finalScale * kLCOSEntryStartScale;
        CGFloat startWidth = finalRect.size.width * kLCOSEntryStartScale;
        CGPoint startCenterScreen = CGPointMake(-startWidth / 2.0 - kLCOSEntryStackGap * fabs((double)delta),
                                                CGRectGetMidY(finalRect));
        CGPoint startCenter = [self convertPoint:startCenterScreen toView:task.superview];
        CGFloat finalAlpha = [self alphaForDelta:delta rect:finalRect];
        [self addSlideInAnimationForPlacement:placement
                                        index:index
                                  startCenter:startCenter
                                   startScale:startScale
                                  startAlpha:finalAlpha
                                     duration:duration];
    }
    CGFloat focusShift = 0.0;
    if (self.focusIndex < self.placements.count) {
        CGRect focusFinal = [self displayRectForIndex:self.focusIndex];
        focusShift = CGRectGetMidX(focusFinal) + focusFinal.size.width * kLCOSEntryStartScale / 2.0;
    }
    [self startMotion];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG entry start count=%lu focusShift=%.0f startScale=%.2f duration=%.2f t=%.3f",
        (unsigned long)self.placements.count, focusShift, kLCOSEntryStartScale, focusDuration, CACurrentMediaTime()]];
}
- (void)animateExitToLeftWithCompletion:(void (^)(void))completion {
    if (self.exiting) {
        if (completion) completion();
        return;
    }
    [self finishEntryImmediately];
    [self cancelCardSpring];
    if (self.closingActive) [self cancelClosing];
    [self resetActiveTouchWithoutAnimation];
    for (LCOSCardPlacement *placement in self.placements) {
        LCOSRemoveAnimationsWithPrefix(placement.task.layer, kLCOSAnimSettlePrefix);
        if (placement.label) {
            LCOSRemoveAnimationsWithPrefix(placement.label.layer, kLCOSAnimSettlePrefix);
            LCOSRemoveAnimationsWithPrefix(placement.label.nameLabel.layer, kLCOSAnimSettlePrefix);
        }
    }
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    self.deckOverscrollX = 0.0;
    [self renderCards];
    [self resetDragVisualState];
    self.reflowActive = NO;
    for (LCOSCardPlacement *placement in self.placements) placement.reflowFromRectValid = NO;
    NSTimeInterval longest = 0.20;
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat width = self.bounds.size.width;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        UIView *card = placement.task;
        if (!card || !card.superview) continue;
        NSInteger delta = (NSInteger)index - (NSInteger)self.focusIndex;
        LCOSRemoveAnimationsWithPrefix(card.layer, kLCOSAnimExitPrefix);
        if (placement.label) LCOSRemoveAnimationsWithPrefix(placement.label.layer, kLCOSAnimExitPrefix);
        // 只有 1–4 号这四张左移出屏；更左/更右的卡停在原地直接透明。
        if (delta < -2 || delta > 1) {
            card.layer.opacity = 0.0;
            if (placement.label) placement.label.layer.opacity = 0.0;
            continue;
        }
        CGFloat speed = [self speedFactorForDelta:delta];
        NSTimeInterval duration = MIN(0.45, 0.34 / MAX(0.2, speed));
        longest = MAX(longest, duration);
        CGPoint startPos = card.layer.position;
        CGFloat startOpacity = card.layer.opacity;
        CGPoint endPos = CGPointMake(startPos.x - (width + 260.0), startPos.y);
        // 点空白退场只左移出屏，不改卡片/标签透明度；最终模型写屏外坐标，动画在 CA。
        card.layer.position = endPos;
        card.layer.opacity = startOpacity;
        [card.layer addAnimation:LCOSKeyframePosition(startPos, endPos, duration, LCOSEaseKindInQuad, 16)
                          forKey:@"lcos.exit.position"];
        if (placement.label) {
            CALayer *labelLayer = placement.label.layer;
            CGPoint startLabelPos = labelLayer.position;
            CGFloat startLabelOpacity = labelLayer.opacity;
            CGPoint endLabelPos = CGPointMake(startLabelPos.x - (width + 260.0), startLabelPos.y);
            labelLayer.position = endLabelPos;
            labelLayer.opacity = startLabelOpacity;
            [labelLayer addAnimation:LCOSKeyframePosition(startLabelPos, endLabelPos, duration, LCOSEaseKindInQuad, 16)
                              forKey:@"lcos.exit.label.position"];
        }
    }
    [CATransaction commit];
    // 第一帧就通知外面：桌面页从现在开始 90% → 100%，和卡片同步。
    if (self.onExitBegan) self.onExitBegan(0.45);
    self.exiting = YES;
    self.presentingTask = YES;
    self.exitStartTime = now;
    self.exitLongestDuration = longest;
    self.exitCompletion = [completion copy];
    self.exitCompletionCalled = NO;
    [self startMotion];
}
- (void)fadeOutBackgroundWithCompletion:(void (^)(void))completion {
    if (self.exiting) {
        if (completion) completion();
        return;
    }
    [self finishEntryImmediately];
    [self cancelCardSpring];
    if (self.closingActive) [self cancelClosing];
    [self resetActiveTouchWithoutAnimation];
    for (LCOSCardPlacement *placement in self.placements) {
        LCOSRemoveAnimationsWithPrefix(placement.task.layer, kLCOSAnimSettlePrefix);
        if (placement.label) {
            LCOSRemoveAnimationsWithPrefix(placement.label.layer, kLCOSAnimSettlePrefix);
            LCOSRemoveAnimationsWithPrefix(placement.label.nameLabel.layer, kLCOSAnimSettlePrefix);
        }
    }
    self.deckSettleActive = NO;
    self.deckSettleSpringActive = NO;
    self.deckSettleLeftSpringActive = NO;
    self.deckOverscrollX = 0.0;
    [self renderCards];
    [self resetDragVisualState];
    self.reflowActive = NO;
    for (LCOSCardPlacement *placement in self.placements) placement.reflowFromRectValid = NO;
    CFTimeInterval now = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (LCOSCardPlacement *placement in self.placements) {
        UIView *card = placement.task;
        if (!card.superview) continue;
        LCOSRemoveAnimationsWithPrefix(card.layer, kLCOSAnimExitPrefix);
        CGFloat startOpacity = card.layer.opacity;
        card.layer.opacity = 0.0;
        if (startOpacity > 0.001) {
            [card.layer addAnimation:LCOSKeyframeOpacity(startOpacity, 0.0, 0.30, LCOSEaseKindOutCubic, 16)
                              forKey:@"lcos.exit.opacity"];
        }
        if (placement.label) {
            CALayer *labelLayer = placement.label.layer;
            LCOSRemoveAnimationsWithPrefix(labelLayer, kLCOSAnimExitPrefix);
            CGFloat startLabelOpacity = labelLayer.opacity;
            labelLayer.opacity = 0.0;
            if (startLabelOpacity > 0.001) {
                [labelLayer addAnimation:LCOSKeyframeOpacity(startLabelOpacity, 0.0, 0.30, LCOSEaseKindOutCubic, 16)
                                  forKey:@"lcos.exit.label.opacity"];
            }
        }
    }
    [CATransaction commit];
    if (self.onExitBegan) self.onExitBegan(0.30);
    self.exiting = YES;
    self.presentingTask = YES;
    self.exitStartTime = now;
    self.exitLongestDuration = 0.30;
    self.exitCompletion = [completion copy];
    self.exitCompletionCalled = NO;
    [self startMotion];
}
#pragma mark - 输入

- (BOOL)rejectsSettlingInput {
    if (self.presentedAt <= 0) return NO;
    if (CACurrentMediaTime() - self.presentedAt >= 0.12) return NO;
    if (!self.settlingLogged) {
        self.settlingLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Background: input ignored (settling)"];
    }
    return YES;
}

// 点击只认按下点命中的卡片（或按下点空白）；不再用终点重新命中，也不把未配对的 Ended 当点击。
- (void)performTapOnPlacement:(LCOSCardPlacement *)placement atPoint:(CGPoint)point {
    if (self.exiting || self.presentingTask) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG tap x=%.0f y=%.0f card=%d source=host t=%.3f",
        point.x, point.y, placement ? 1 : 0, CACurrentMediaTime()]];
    if (!placement) {
        // 点空白退出后台：卡片按各自速度滑出，背景淡化，完成后才回桌面。
        __weak typeof(self) weakSelf = self;
        [self animateExitToLeftWithCompletion:^{
            LCOSBackgroundView *strongSelf = weakSelf;
            if (strongSelf.onHome) strongSelf.onHome();
        }];
        return;
    }
    [self activatePlacement:placement];
}

#pragma mark - 宿主裸触摸（屏幕坐标，卡片与空白唯一输入路径）

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.touchActive) return; // 单指：已有触摸活动时忽略第二根/第二路
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseBegan point:point time:stamp];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!self.touchActive && !self.ignoreTouch) return;
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseMoved point:point time:stamp];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!self.touchActive && !self.ignoreTouch) return;
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseEnded point:point time:stamp];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!self.touchActive && !self.ignoreTouch) return;
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseCancelled point:point time:stamp];
}

// v1.0.220：后台页只吃宿主原始触摸（后台门禁关掉任务层树 allowsHitTesting，卡片/空白同路径）。
// 位移直接取屏幕坐标差，1:1；不再有客盾 local 闭环、参考帧、预测。
- (void)ingestTouchPhase:(LCOSBackgroundTouchPhase)phase
                   point:(CGPoint)point
                    time:(CFTimeInterval)time {
    if (!self.window) return;
    if (self.exiting || self.presentingTask) return;
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    if (self.ignoreTouch) {
        if (phase == LCOSBackgroundTouchPhaseBegan) {
            self.ignoreTouch = NO;
            self.touchActive = NO;
        } else {
            if (phase == LCOSBackgroundTouchPhaseEnded || phase == LCOSBackgroundTouchPhaseCancelled) {
                self.ignoreTouch = NO;
                self.touchActive = NO;
            }
            return;
        }
    }
    if (phase == LCOSBackgroundTouchPhaseBegan) {
        if (self.touchActive) [self resetActiveTouchWithoutAnimation];
        if ([self rejectsSettlingInput]) {
            self.ignoreTouch = YES;
            self.touchActive = NO;
            return;
        }
        // 手指落下：先把进场/回弹/收起收掉；松手过渡直接落到目标槽位，避免从半程状态起手。
        [self finishEntryImmediately];
        [self cancelCardSpring];
        if (self.closingActive || self.closingPlacement) [self cancelClosing];
        if (self.deckSettleActive) [self clearDeckSettleState];
        [self resetDragVisualState];
        self.trackFingerX = 0.0;
        self.trackFingerY = 0.0;
        self.touchStartU = [self currentDeckU];
        self.touchActive = YES;
        self.ignoreTouch = NO;
        self.axisLocked = NO;
        self.draggedPlacement = nil;
        self.activeTouchCard = [self placementAtPoint:point];
        self.touchOrigin = point;
        self.touchStartTime = stamp;
        [self clearSamples];
        [self recordSample:CGPointZero time:stamp];
        if (self.inputLogCount < 80) {
            self.inputLogCount += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG touch begin source=host x=%.0f y=%.0f card=%d page=%.2f t=%.3f",
                point.x, point.y, self.activeTouchCard ? 1 : 0, self.touchStartU, CACurrentMediaTime()]];
        }
        return;
    }
    if (!self.touchActive && !self.ignoreTouch) return;
    CGFloat dx = point.x - self.touchOrigin.x;
    CGFloat dy = point.y - self.touchOrigin.y;
    if (phase == LCOSBackgroundTouchPhaseMoved) {
        if (!self.touchActive) return;
        CFTimeInterval hostNow = CACurrentMediaTime();
        if (!self.axisLocked) {
            if (MAX(fabs(dx), fabs(dy)) < 6.0) return;
            if (![self lockAxisWithDX:dx dy:dy time:hostNow strict:YES]) return;
        }
        self.trackFingerX = dx;
        self.trackFingerY = dy;
        [self applyTrackedFingerToCards];
        [self recordSample:CGPointMake(dx, dy) time:stamp];
        // 拖动只置脏标记，由显示链接每帧统一 renderCards 一次（一次事件一次渲染会掉帧）。
        self.needsRender = YES;
        return;
    }
    // Ended / Cancelled
    if (!self.touchActive) {
        if (self.staleLogCount < 12) {
            self.staleLogCount += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG touch stale phase=%@ source=host t=%.3f",
                phase == LCOSBackgroundTouchPhaseEnded ? @"ended" : @"cancelled",
                CACurrentMediaTime()]];
        }
        return;
    }
    BOOL cancelled = (phase == LCOSBackgroundTouchPhaseCancelled);
    if (cancelled && !self.axisLocked) {
        self.touchActive = NO;
        self.ignoreTouch = NO;
        self.activeTouchCard = nil;
        [self resetDragVisualState];
        [self clearSamples];
        [self requestRender];
        return;
    }
    CFTimeInterval hostNow = CACurrentMediaTime();
    if (!cancelled && hypot(dx, dy) < 8.0 && (hostNow - self.touchStartTime) < 0.5) {
        // 点击：用按下点命中的卡片/空白，不用终点重新命中；若刚才微拖锁了轴，先复原。
        LCOSCardPlacement *tapCard = self.activeTouchCard;
        if (self.deckDragging) {
            [self applyDeckU:self.touchStartU overscroll:0.0];
        }
        LCOSCardPlacement *dragged = self.draggedPlacement;
        if (dragged) {
            dragged.dragOffsetY = 0;
            dragged.labelLifted = NO;
            dragged.closeAlpha = 1.0;
            self.pendingLabelRestore = dragged;
        }
        self.draggedPlacement = nil;
        self.cardSpringActive = NO;
        self.touchActive = NO;
        self.ignoreTouch = NO;
        self.axisLocked = NO;
        self.activeTouchCard = nil;
        self.trackFingerX = 0.0;
        self.trackFingerY = 0.0;
        [self resetDragVisualState];
        [self clearSamples];
        [self requestRender];
        [self performTapOnPlacement:tapCard atPoint:self.touchOrigin];
        return;
    }
    if (!self.axisLocked) {
        if (MAX(fabs(dx), fabs(dy)) >= 4.0) {
            [self lockAxisWithDX:dx dy:dy time:hostNow strict:NO];
        }
    }
    if (self.axisLocked) {
        self.trackFingerX = dx;
        self.trackFingerY = dy;
        [self applyTrackedFingerToCards];
        [self recordSample:CGPointMake(dx, dy) time:stamp];
    }
    CGPoint velocity = cancelled ? CGPointZero : [self velocityToPoint:CGPointMake(dx, dy) time:stamp];
    NSUInteger sampleCount = self.samplePoints.count;
    if (self.gestureEndLogCount < 80) {
        self.gestureEndLogCount += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG gesture end source=host trans=(%.0f,%.0f) samples=%lu v=(%.0f,%.0f) page=%.2f over=%.0f squeeze=%.2f cancelled=%d t=%.3f",
            dx, dy, (unsigned long)sampleCount, velocity.x, velocity.y,
            [self currentDeckU], self.deckOverscrollX, self.stackShrink,
            cancelled ? 1 : 0, CACurrentMediaTime()]];
    }
    LCOSCardPlacement *placement = self.draggedPlacement;
    BOOL deck = self.axisLocked && self.deckDragging;
    BOOL verticalCard = (placement != nil) && !deck;
    self.axisLocked = NO;
    self.touchActive = NO;
    self.ignoreTouch = NO;
    self.activeTouchCard = nil;
    if (!deck) {
        self.trackFingerX = 0.0;
        self.trackFingerY = 0.0;
    }
    [self clearSamples];
    if (deck) {
        [self settleDeckWithVelocity:velocity samples:sampleCount];
    } else if (verticalCard) {
        CGFloat velocityY = velocity.y;
        BOOL remove = !cancelled && (dy < -100 || velocityY < -800);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG card drag y=%.0f v=%.0f samples=%lu remove=%d preview=%.2f",
            dy, velocityY, (unsigned long)sampleCount, remove ? 1 : 0, self.dragPreviewProgress]];
        if (remove) {
            [self beginClosingPlacement:placement];
        } else if (fabs(placement.dragOffsetY) <= 0.001) {
            placement.dragOffsetY = 0;
            placement.labelLifted = NO;
            self.draggedPlacement = nil;
            self.dragPreviewValid = NO;
            self.dragPreviewProgress = 0.0;
            self.dragPreviewFromProgress = 0.0;
            [self scheduleLabelRestoreForPlacement:placement];
        } else {
            self.cardSpringActive = YES;
            self.cardSpringStartTime = CACurrentMediaTime();
            self.cardSpringFromY = placement.dragOffsetY;
            self.dragPreviewFromProgress = self.dragPreviewProgress;
        }
    }
    [self requestRender];
}

// 锁轴：Moved 阶段要求 6pt 且主轴占优（|dx|≥1.3|dy| 或反向）；Ended 兜底按主轴直接锁。
- (BOOL)lockAxisWithDX:(CGFloat)dx dy:(CGFloat)dy time:(CFTimeInterval)time strict:(BOOL)strict {
    if (self.axisLocked) return YES;
    CGFloat ax = fabs(dx);
    CGFloat ay = fabs(dy);
    if (strict && ax < ay * 1.3 && ay < ax * 1.3) return NO;
    BOOL horizontal = ax >= ay;
    self.axisLocked = YES;
    self.trackFingerX = 0.0;
    self.trackFingerY = 0.0;
    if (horizontal) {
        self.deckDragging = YES;
        self.draggedPlacement = nil;
        // v1.0.221 左端弹簧锚点（只在 p<0 越界时生效）：抓卡拖动=抓到那张；空白起手=按压点横向覆盖/
        // 最近的 page 0 可见卡。所有正常翻页/收缩↔普通/折叠段都不再抬起任何一张卡。
        NSInteger springIndex = -1;
        CGRect springRect = CGRectZero;
        BOOL haveCardAnchor = NO;
        if (self.activeTouchCard) {
            NSUInteger activeIndex = [self indexOfPlacement:self.activeTouchCard];
            if (activeIndex != NSNotFound) {
                CGRect rect = [self cardRectForIndex:activeIndex deckPos:0.0 compactness:0.0];
                CGFloat screenWidth = self.bounds.size.width;
                CGFloat visibleLeft = MAX(0.0, rect.origin.x);
                CGFloat visibleRight = MIN(screenWidth, CGRectGetMaxX(rect));
                if (!CGRectIsEmpty(rect) && visibleRight - visibleLeft >= 8.0) {
                    springIndex = (NSInteger)activeIndex;
                    springRect = rect;
                    haveCardAnchor = YES;
                }
            }
        }
        if (!haveCardAnchor) {
            CGFloat screenWidth = self.bounds.size.width;
            CGFloat bestDistance = CGFLOAT_MAX;
            for (NSUInteger i = 0; i < self.placements.count; i++) {
                CGFloat x = self.touchOrigin.x;
                // 用 page 0 的静止槽位挑锚点：左端弹簧发生时锚点一定在屏内可见。
                CGRect rect = [self cardRectForIndex:i deckPos:0.0 compactness:0.0];
                if (CGRectIsEmpty(rect)) continue;
                CGFloat visibleLeft = MAX(0.0, rect.origin.x);
                CGFloat visibleRight = MIN(screenWidth, CGRectGetMaxX(rect));
                if (visibleRight - visibleLeft < 8.0) continue;
                CGFloat distance = 0.0;
                if (x < visibleLeft) distance = visibleLeft - x;
                else if (x > visibleRight) distance = x - visibleRight;
                else {
                    // 落在可见范围内：按可见段中心距离选，避免两张卡重叠区永远选左边。
                    distance = fabs(x - (visibleLeft + visibleRight) / 2.0);
                }
                if (distance < bestDistance) {
                    bestDistance = distance;
                    springIndex = (NSInteger)i;
                    springRect = rect;
                }
            }
        }
        self.springAnchorIndex = springIndex;
        self.springAnchorValid = (springIndex >= 0 && !CGRectIsEmpty(springRect));
        self.deckOverscrollX = 0.0;
        self.overscrollActive = NO;
        self.stackShrink = 0.0;
    } else {
        self.deckDragging = NO;
        self.springAnchorValid = NO;
        self.springAnchorIndex = -1;
            LCOSCardPlacement *placement = self.activeTouchCard;
        if (!placement && self.placements.count > 0) {
            NSUInteger focus = MIN(self.focusIndex, self.placements.count - 1);
            placement = self.placements[focus];
        }
        if (placement) {
            self.draggedPlacement = placement;
            placement.dragOffsetY = 0;
            placement.labelLifted = YES;
            placement.hasLabelSnapshot = NO;
            [self prepareVerticalDragPreviewForPlacement:placement];
            if (placement.label) {
                [UIView animateWithDuration:0.18 delay:0
                     options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                                  animations:^{ placement.label.alpha = 0; }
                                  completion:nil];
            }
        } else {
            self.draggedPlacement = nil;
        }
    }
    if (self.gestureLogCount < 80) {
        self.gestureLogCount += 1;
        NSString *axis = horizontal ? @"deck" : @"card";
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG gesture lock axis=%@ trans=(%.0f,%.0f) delay=%.0fms page=%.2f t=%.3f",
            axis, dx, dy, (time - self.touchStartTime) * 1000.0,
            [self currentDeckU], CACurrentMediaTime()]];
    }
    return YES;
}

- (void)prepareVerticalDragPreviewForPlacement:(LCOSCardPlacement *)placement {
    self.dragPreviewValid = NO;
    self.dragPreviewProgress = 0.0;
    self.dragPreviewFromProgress = 0.0;
    if (!placement || self.placements.count <= 1) return;
    NSUInteger index = [self indexOfPlacement:placement];
    if (index == NSNotFound) return;
    NSUInteger count = self.placements.count;
    NSUInteger remaining = count - 1;
    NSInteger oldFocus = (NSInteger)self.focusIndex;
    NSInteger newFocus = oldFocus;
    if ((NSInteger)index < oldFocus) newFocus = oldFocus - 1;
    else if ((NSInteger)index == oldFocus + 1) newFocus = (NSInteger)remaining - 1;
    else if ((NSInteger)index == oldFocus) newFocus = oldFocus - 1;
    newFocus = (remaining == 0) ? 0 : MAX(0, MIN((NSInteger)remaining - 1, newFocus));
    CGFloat targetCompact = MAX(0.0, MIN(1.0, self.compactness));
    if ((NSInteger)index == oldFocus + 1) targetCompact = 1.0;
    if (remaining <= 2) targetCompact = 0.0;
    self.dragPreviewValid = YES;
    self.dragPreviewRemovedIndex = index;
    self.dragPreviewFocus = newFocus;
    self.dragPreviewCompactness = targetCompact;
    self.dragPreviewProgress = 0.0;
}

- (void)settleDeckWithVelocity:(CGPoint)velocity samples:(NSUInteger)samples {
    NSUInteger count = self.placements.count;
    if (count == 0) return;
    CGFloat maxPos = MAX(0.0, (CGFloat)count - 1.0);
    CGFloat page = [self currentDeckU];
    CGFloat pageDistance = [self deckPageDistance];
    if (pageDistance < 1.0) pageDistance = 200.0;
    BOOL leftOverscroll = (self.deckOverscrollX > 0.001 && page <= 0.001);
    BOOL inFold = (count >= 3 && page > maxPos + 1.001);
    CGFloat foldProgress = inFold ? MAX(0.0, MIN(1.0, page - (maxPos + 1.0))) : 0.0;
    CGFloat targetPage = 0.0;
    CGFloat targetCompact = 0.0;
    CGFloat targetFloat = page;
    BOOL springReturn = NO;
    if (count <= 1) {
        targetPage = 0.0;
        targetCompact = 0.0;
    } else if (leftOverscroll) {
        // 最左端继续右拉：橡皮筋回端点（两张态即 8,9），用弹簧回弹。
        targetPage = 0.0;
        targetCompact = 0.0;
        springReturn = YES;
    } else if (count == 2) {
        // 两张态只有两个静止位置：8,9（page 0）与 6,7（page 1）。
        CGFloat coast = velocity.x * kLCOSMomentumCoastSeconds / pageDistance;
        targetFloat = MAX(0.0, MIN(maxPos, page - coast));
        NSInteger targetInt = (NSInteger)lround(targetFloat);
        if (fabs(velocity.x) >= kLCOSFlickMinVelocity) {
            NSInteger startInt = (NSInteger)lround(MAX(0.0, MIN(maxPos, self.touchStartU)));
            NSInteger dir = velocity.x < 0.0 ? 1 : -1;
            if ((dir > 0 && targetInt <= startInt) || (dir < 0 && targetInt >= startInt)) {
                targetInt = startInt + dir;
            }
            targetInt = MAX(0, MIN((NSInteger)maxPos, targetInt));
        }
        targetPage = (CGFloat)MAX(0, MIN((NSInteger)maxPos, targetInt));
        targetCompact = 0.0;
    } else {
        // count ≥ 3：普通 0…normalMax、收缩 maxPos+1、折叠 maxPos+1…maxPos+2。
        CGFloat normalMax = (count >= 4) ? (CGFloat)((NSInteger)maxPos - 1) : maxPos;
        CGFloat compactU = maxPos + 1.0;
        if (inFold) {
            // 收缩态继续左滑：按普通翻页处理——过半页或左甩去普通 4 槽，否则回弹收缩 5,6,7。
            BOOL leave = (foldProgress >= 0.5) || (velocity.x <= -kLCOSFlickMinVelocity);
            if (leave) {
                targetPage = normalMax;
                targetCompact = 0.0;
            } else {
                targetPage = maxPos;
                targetCompact = 1.0;
                springReturn = YES;
            }
            targetFloat = page;
        } else {
            BOOL startedCompact = (self.touchStartU > maxPos + 0.001);
            CGFloat coast = velocity.x * kLCOSMomentumCoastSeconds / pageDistance;
            CGFloat rawTarget = page - coast;
            targetFloat = rawTarget;
            CGFloat clamped = MAX(0.0, MIN(compactU, rawTarget));
            if (startedCompact) {
                if (velocity.x > 0.0) {
                    // 收缩态右滑：慢拖过半页（或快甩）才回普通 4 槽；小抖动回弹收缩。
                    if (rawTarget > compactU - 0.5 && fabs(velocity.x) < kLCOSFlickMinVelocity) {
                        targetPage = maxPos;
                        targetCompact = 1.0;
                    } else {
                        NSInteger d = (NSInteger)lround(MAX(0.0, MIN(normalMax, rawTarget)));
                        if (fabs(velocity.x) >= kLCOSFlickMinVelocity && d >= (NSInteger)maxPos) {
                            d = (NSInteger)maxPos - 1;
                        }
                        d = MAX(0, MIN((NSInteger)normalMax, d));
                        targetPage = (CGFloat)d;
                        targetCompact = 0.0;
                    }
                } else {
                    targetPage = maxPos;
                    targetCompact = 1.0;
                }
            } else {
                NSInteger targetInt = (NSInteger)lround(clamped);
                NSInteger startInt = (NSInteger)lround(MAX(0.0, MIN(maxPos, self.touchStartU)));
                if (fabs(velocity.x) >= kLCOSFlickMinVelocity) {
                    NSInteger dir = velocity.x < 0.0 ? 1 : -1;
                    if ((dir > 0 && targetInt <= startInt) || (dir < 0 && targetInt >= startInt)) {
                        targetInt = startInt + dir;
                    }
                    targetInt = MAX(0, MIN((NSInteger)compactU, targetInt));
                }
                if (targetInt >= (NSInteger)maxPos && velocity.x <= 0.0) {
                    targetPage = maxPos;
                    targetCompact = 1.0;
                } else {
                    NSInteger d = MAX(0, MIN((NSInteger)normalMax, targetInt));
                    targetPage = (CGFloat)d;
                    targetCompact = 0.0;
                }
            }
        }
    }
    targetPage = MAX(0.0, MIN(maxPos, targetPage));
    if (count < 3) targetCompact = 0.0;
    if (count >= 3 && targetCompact > 0.5 && !leftOverscroll) {
        // 收缩态（含折叠回弹）回到收缩落点：从释放快照用临界阻尼弹簧回原位。
        springReturn = YES;
    }
    if (self.stackShrink > 0.001) {
        // 从右端挤压状态释放（含落普通 4 槽）：也用临界阻尼弹簧平滑卸掉挤压位移。
        springReturn = YES;
    }
    self.deckDragging = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG deck settle pageStart=%.2f page=%.2f targetFloat=%.2f targetPage=%.2f toCompact=%.2f fold=%.2f squeeze=%.2f v=%.0f samples=%lu count=%lu pose=%@ over=%.0f leftOver=%d rightOver=%d spring=%d leftSpring=%d t=%.3f",
        self.touchStartU, page, targetFloat, targetPage, targetCompact, foldProgress, self.stackShrink, velocity.x,
        (unsigned long)samples, (unsigned long)count, [self poseName], self.deckOverscrollX,
        leftOverscroll ? 1 : 0, inFold ? 1 : 0, springReturn ? 1 : 0, leftOverscroll ? 1 : 0, CACurrentMediaTime()]];
    [self beginDeckSettleToPage:targetPage compactness:targetCompact spring:springReturn leftSpring:leftOverscroll];
}

- (void)beginClosingPlacement:(LCOSCardPlacement *)placement {
    self.closingActive = YES;
    self.closingPlacement = placement;
    self.closingStartTime = CACurrentMediaTime();
    self.closingStartOffset = placement.dragOffsetY;
    self.closingTargetOffset = placement.dragOffsetY - 140.0;
    placement.closeAlpha = 1.0;
    placement.closedAway = NO;
    self.closingPreviewFromProgress = self.dragPreviewValid ? self.dragPreviewProgress : 0.0;
    self.draggedPlacement = placement;
    [self startMotion];
}

// 松手/收尾取消后标签淡回：先让本次渲染把 label 模型值写好，再从 0 淡回目标值。
- (void)scheduleLabelRestoreForPlacement:(LCOSCardPlacement *)placement {
    if (!placement) return;
    if (self.presentingTask) {
        self.pendingLabelRestore = placement;
        self.needsRender = YES;
        return;
    }
    [self renderCards];
    [self restoreLabelAlphaForPlacement:placement];
}

- (void)restoreLabelAlphaForPlacement:(LCOSCardPlacement *)placement {
    LCOSCardBadge *label = placement.label;
    if (!label) return;
    placement.hasLabelSnapshot = NO;
    CGFloat target = label.alpha;
    label.alpha = 0;
    [UIView animateWithDuration:0.18 delay:0
         options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{ label.alpha = target; }
                      completion:nil];
}

- (void)dealloc {
    // 兜底：任何一条少见的收尾路径漏了 teardown，也不能把门禁留在打开状态，
    // 否则应用会永久收不到手指。
    [self stopMotion];
    [self teardownPlacements];
    LCOSBackgroundGateActive = NO;
    [self restoreBlockedWindows];
}

@end
