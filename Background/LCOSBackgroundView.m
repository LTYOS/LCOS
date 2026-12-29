#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import "LCOSTaskRegistry.h"
#import "LCOSAppModel.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

/// 由 LCOSCore+Window 的窗口级门禁维护：后台在台上时任何非 LCOS 窗口都不接受触摸。
extern BOOL LCOSBackgroundGateActive;
/// 跨进程门禁心跳：客应用在别的进程里，宿主进后台时通知它关掉自己的窗口。
FOUNDATION_EXPORT void LCOSBackgroundGateHeartbeatBegin(void);
FOUNDATION_EXPORT void LCOSBackgroundGateHeartbeatEnd(void);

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
// 普通态最右继续左划、收缩态最右右划：这一段位移（pt）负责把形态从 0 推到 1 或拉回 0。
// 形态是连续量，中途不换锚点表，所以不会"收缩态右滑进普通态时各滑各的"。
static const CGFloat kLCOSCompactTravel = 80.0;

#pragma mark - 卡片上方的图标与名称

@interface LCOSCardBadge : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, assign) BOOL showsName;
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
    // 名字是索引建好后才补上的：第一次拿到时先压成透明，交给 layout 的 0.18 秒淡入，
    // 避免"本来是空的、突然整行字出现"的那一下闪。
    BOOL gainingName = (self.nameLabel.text.length == 0 && name.length > 0);
    self.nameLabel.text = name;
    if (gainingName) self.nameLabel.alpha = 0;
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
/// 卡片位（后台页坐标）与任务在父视图里的落位中心。
@property (nonatomic, assign) CGRect cardRect;
@property (nonatomic, assign) CGPoint baseCenter;
@property (nonatomic, assign) BOOL wasHidden;
@property (nonatomic, assign) BOOL wasInteractive;
@property (nonatomic, assign) BOOL wasMasksToBounds;
@property (nonatomic, assign) CGFloat wasAlpha;
@property (nonatomic, assign) CGFloat wasRadius;
@property (nonatomic, assign) CGFloat wasZ;
/// 上一次布局时的相对序号：只在焦点真正变化时播名字淡入淡出。
@property (nonatomic, assign) NSInteger lastDelta;
/// 这张卡对应应用的哈希：客进程回传触摸时用它认出是哪一张。
@property (nonatomic, assign) uint32_t appHash;
/// 进场段：从 entryStartCenter 等比过渡到卡片位；entryStartTime=0 表示尚未起播（停在起点）。
@property (nonatomic, assign) BOOL entryActive;
@property (nonatomic, assign) CGPoint entryStartCenter;
@property (nonatomic, assign) CGFloat entryStartScale;
@property (nonatomic, assign) CGFloat entryStartAlpha;
@property (nonatomic, assign) NSTimeInterval entryDuration;
@property (nonatomic, assign) CFTimeInterval entryStartTime;
/// 垂直拖动时这张卡的 y 位移（父视图坐标）；松手后由统一的 CADisplayLink 弹簧回 0。
@property (nonatomic, assign) CGFloat dragOffsetY;
/// 被手指拎起期间标签收掉，落位后再淡回。
@property (nonatomic, assign) BOOL labelLifted;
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

// 纯高斯模糊、不带系统灰色调（和 UI/LCOSDock.m 的旧系统回退路径、UI/LCOSLauncherView.m 同一套写法）。
@interface UICustomBlurEffect : UIBlurEffect
+ (instancetype)effectWithBlurRadius:(CGFloat)radius;
@end

@interface LCOSBackgroundView () <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSArray<UIView *> *taskViews;
@property (nonatomic, strong) NSMutableArray<LCOSCardPlacement *> *placements;
@property (nonatomic, assign) NSUInteger focusIndex;
@property (nonatomic, assign) CGFloat transitionProgress;
/// 整排当前位置（单位：卡数，0…count-1 连续）。拖动和吸附都只改这一个值：
/// 不再"松手先把位移归零、再动画到新焦点"，所以连续快划不会被中途打断，也不会跳。
@property (nonatomic, assign) CGFloat deckPos;
/// 本次手势起手时的位置。
@property (nonatomic, assign) CGFloat deckStartPos;
/// 本次吸附的目标位置。
@property (nonatomic, assign) CGFloat deckTargetPos;
/// 唯一动画驱动：进场、整排吸附、垂直松手回弹都走这一条显示链接，禁止再叠 UIView/CA 动画。
@property (nonatomic, strong) CADisplayLink *motionLink;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, assign) BOOL dragAxisUndecided;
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
@property (nonatomic, weak) LCOSCardPlacement *draggedPlacement;
/// 垂直松手回弹：从 cardSpringFromY 缓回 0（0.45s ease-out）。
@property (nonatomic, assign) BOOL cardSpringActive;
@property (nonatomic, assign) CFTimeInterval cardSpringStartTime;
@property (nonatomic, assign) CGFloat cardSpringFromY;
/// 收尾窗口只记一次日志，避免拖动时刷屏。
@property (nonatomic, assign) BOOL settlingLogged;
/// 任务窗口里的全屏触摸幕：后台期间盖住应用，任何视图标志被恢复都绕不过它。
/// 每个含任务的窗口各一块：宿主可能把任务挂到别的窗口，只盖第一张卡所在的窗口会漏。
@property (nonatomic, strong) NSMutableArray<LCOSBackgroundCurtain *> *touchCurtains;
/// 后台期间定时把幕重新置顶：宿主可能把应用层重新挂到窗口最上面。
@property (nonatomic, strong) NSTimer *curtainTimer;
/// 应用窗口/容器/任务视图上的手势识别器：hitTest 之外唯一能把手指送进应用的路，
/// 后台期间统一关掉，退出后台逐个恢复原值。
@property (nonatomic, strong) NSMutableArray<UIGestureRecognizer *> *blockedRecognizers;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *blockedRecognizerValues;
/// 应用侧探针（永不开始），只用来证明手指有没有到过应用层。
@property (nonatomic, strong) NSMutableArray<LCOSPassiveTouchProbe *> *probeRecognizers;
/// 退场中：卡片/背景只淡出一次。
@property (nonatomic, assign) BOOL exiting;
/// 形态是一个连续量，不再是一张整表切换的开关：
/// 0 = 普通态（1、2、3、4 号位铺开），1 = 收缩态（1 号贴左缘、2 号露 13pt、焦点居中）。
/// 普通态在最右继续左划把它推到 1，收缩态在最右右划把它拉回 0——中途一直跟手，
/// 松手才吸附。1.0.157 在 settle 里硬切 compactMode，整张锚点表当场换掉，
/// 所以"收缩态右滑进普通态时卡片各滑各的"。
@property (nonatomic, assign) CGFloat compactness;
@property (nonatomic, assign) CGFloat compactnessStart;
@property (nonatomic, assign) CGFloat compactnessTarget;
/// 跨进程触摸桥的一次触摸状态。客进程事件先进 pending，由显示链接每帧只取最后一个点，
/// 和宿主 UIPan 一样按帧推进，不再逐条事件直接改布局。
@property (nonatomic, assign) BOOL relayActive;
@property (nonatomic, weak) LCOSCardPlacement *relayPlacement;
@property (nonatomic, assign) CGPoint relayStart;
@property (nonatomic, assign) CGPoint relayLast;
@property (nonatomic, assign) CFTimeInterval relayStartTime;
@property (nonatomic, assign) CFTimeInterval relayLastTime;
@property (nonatomic, assign) BOOL relayMovePending;
@property (nonatomic, assign) CGPoint relayPendingPoint;
@property (nonatomic, assign) CFTimeInterval relayPendingTime;
/// 最近 0.12s 的 relay 采样点：松手速度按时间窗算，不再拿最后两点除 0.016s 放大。
@property (nonatomic, strong) NSMutableArray<NSValue *> *relaySamplePoints;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *relaySampleTimes;
@property (nonatomic, assign) NSUInteger relayMoveCount;
/// 本实例已打的卡片几何判据条数（替代 static 计数，避免被早先会话耗尽）。
@property (nonatomic, assign) NSUInteger cardGeometryLogCount;
- (UIView *)commonHostForTasks:(NSArray<UIView *> *)tasks;
- (LCOSCardBadge *)badgeForTask:(UIView *)task;
- (void)layoutCards;
/// 连续槽位：delta 是浮点卡数（index - deckPos），在两档锚点之间线性插值。
- (CGFloat)deckSlotXForDelta:(CGFloat)delta;
- (CGFloat)deckSlotHeightForDelta:(CGFloat)delta;
- (CGFloat)deckSlotAlphaForDelta:(CGFloat)delta;
- (CGFloat)speedFactorForDelta:(NSInteger)delta;
/// 当前形态：普通态 / 收缩态 / 2 张态 / 1 张态（标签和日志共用）。
- (NSString *)poseName;
- (void)animateExitToLeftWithCompletion:(void (^)(void))completion;
- (void)clearAncestorRoundingForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreAncestorRounding;
/// 任务的全屏参考尺寸：宿主任务容器 bounds 优先，不用会被 transform/frame 混写污染的 task.bounds。
- (CGSize)fullscreenSizeForTask:(UIView *)task;
- (CGFloat)aspectForTask:(UIView *)task;
- (uint32_t)appHashForTask:(UIView *)task;
- (void)handleDragState:(UIGestureRecognizerState)state translation:(CGPoint)translation velocity:(CGPoint)velocity location:(CGPoint)location;
- (void)handleTapAtPoint:(CGPoint)point;
- (void)blockTaskWindowsForTasks:(NSArray<UIView *> *)tasks;
/// 应用侧探针：挂在任务视图和它的父容器上，只记录、不抢触摸。
- (void)installTouchProbesForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreBlockedWindows;
- (LCOSCardPlacement *)placementForTask:(UIView *)task;
- (LCOSCardPlacement *)placementAtPoint:(CGPoint)point;
- (void)applyCardRect:(CGRect)rect delta:(CGFloat)delta toPlacement:(LCOSCardPlacement *)placement;
- (void)logCardGeometryIfNeeded;
- (void)teardownPlacements;
- (void)animateOtherCardsOutForActivation:(LCOSCardPlacement *)focus;
- (void)settleDeckWithTranslation:(CGPoint)translation velocity:(CGPoint)velocity;
/// 一页的拖动距离：按卡宽归一，而不是按两个槽位之差（那只有 80pt，一碰就翻页）。
- (CGFloat)deckPageDistance;
/// 卡片透明度：按连续槽位求值（1 号位 80%、其余 100%、屏外 0）。
- (CGFloat)alphaForDelta:(CGFloat)delta rect:(CGRect)rect;
/// 吸附：把 deckPos 和形态一起逐帧推向目标（唯一显示链接驱动，新手势可中途接管）。
- (void)beginDeckSettleTo:(CGFloat)target compactness:(CGFloat)compactnessTarget;
- (void)startMotion;
- (void)stopMotion;
- (void)motionTick:(CADisplayLink *)link;
/// 拖动/退场/激活起手前把进场段直接落定，保证后续手势只写一套状态。
- (void)finishEntryImmediately;
/// 取消垂直回弹并把卡放回卡片位。
- (void)cancelCardSpring;
/// 进程桥 pending 点按帧消费；ended/cancelled 时先同步消费最后一个点再收尾。
- (void)applyPendingRelayMove;
/// 记录 relay 采样点并按 80–120ms 时间窗算松手速度（v1.0.212）。
- (void)recordRelaySampleForPoint:(CGPoint)point time:(CFTimeInterval)time;
- (CGPoint)relayVelocityToPoint:(CGPoint)point time:(CFTimeInterval)time;
/// 给一张非焦点卡准备从左侧滑入的进场段（起点由最终卡片位左移得到）。
- (void)prepareSlideInForPlacement:(LCOSCardPlacement *)placement index:(NSUInteger)index atTime:(CFTimeInterval)now;
/// 端点橡皮筋：越界位移按 0.45 收窄，松手弹回。
- (CGFloat)rubberDeckPos:(CGFloat)pos;
/// 标签与卡片用同一份矩形排版：拖动、吸附、进场、退场全部走它。
- (void)layoutLabelForPlacement:(LCOSCardPlacement *)placement
                           rect:(CGRect)rect
                          delta:(CGFloat)delta
                          alpha:(CGFloat)alpha;
/// 把触摸幕重新提到任务窗口最上层（后台期间每 0.25 秒一次）。
- (void)reassertTouchCurtain;
/// 门禁巡检：关窗口交互 + 每个含任务的窗口各一块幕（幂等）。
- (void)refreshWindowBlockingForTasks:(NSArray<UIView *> *)tasks;
/// 标签淡入（上下滑回位后调用）：先把 alpha 压到 0，再淡回布局算出的值。
- (void)restoreLabelAlphaForPlacement:(LCOSCardPlacement *)placement;
@end

@implementation LCOSBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.taskViews = @[];
        self.placements = [NSMutableArray array];
        self.emptyLabel = [[UILabel alloc] init];
        self.emptyLabel.text = @"没有正在运行的 App";
        self.emptyLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
        self.emptyLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        self.emptyLabel.textAlignment = NSTextAlignmentCenter;
        self.emptyLabel.hidden = YES;
        [self addSubview:self.emptyLabel];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        tap.delegate = self;
        [self addGestureRecognizer:tap];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        pan.delegate = self;
        [self addGestureRecognizer:pan];
    }
    return self;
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

// 卡片统一按后台页的宽高比算。任务窗口的几何并不统一（全屏 440×956、窗口化
// 404.8×879.5 甚至更小），按各自 bounds 算会让同一排卡片高矮不一，看起来就是
// "卡片偶尔变短"。
- (CGFloat)aspectForTask:(UIView *)task {
    (void)task;
    CGFloat width = self.bounds.size.width;
    if (width < 1) return 0.0;
    return self.bounds.size.height / width;
}

// 应用的哈希（FNV-1a 32），和客进程那条回传路径用同一个算法。
static uint32_t LCOSBridgeHashString(NSString *text) {
    if (!text.length) return 0;
    uint32_t hash = 2166136261u;
    const char *bytes = text.UTF8String;
    for (size_t index = 0; bytes && bytes[index]; index++) {
        hash ^= (uint32_t)(unsigned char)bytes[index];
        hash *= 16777619u;
    }
    return hash;
}

- (uint32_t)appHashForTask:(UIView *)task {
    LCOSAppModel *app = nil;
    @try { app = [[LCOSTaskRegistry shared] appModelForTask:task]; } @catch (NSException *exception) { app = nil; }
    return LCOSBridgeHashString(app.bundleIdentifier);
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
    for (LCOSPassiveTouchProbe *probe in self.probeRecognizers) [probe.view removeGestureRecognizer:probe];
    [self.probeRecognizers removeAllObjects];
    LCOSBackgroundGateActive = NO;
    LCOSBackgroundGateHeartbeatEnd();
}

#pragma mark - 卡片装配

- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews {
    NSMutableArray<UIView *> *validTasks = [NSMutableArray array];
    for (UIView *task in taskViews) {
        if ([task isKindOfClass:UIView.class] && task.superview) [validTasks addObject:task];
    }
    [self teardownPlacements];
    [self stopMotion];
    self.taskViews = [validTasks copy];
    self.deckDragging = NO;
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
    // 只有桌面进入才是收缩态；从应用进入一律普通态，删卡后由 removeTaskFromCards 决定，
    // 翻页后由 settleDeck 按新焦点重算。形态是连续量，起始值直接落到位。
    self.compactness = (self.desktopEntry && self.taskViews.count >= 3) ? 1.0 : 0.0;
    self.compactnessStart = self.compactness;
    self.compactnessTarget = self.compactness;
    // 连续位置从当前焦点起步：之后拖动、吸附、连翻都只改 deckPos。
    self.deckPos = (CGFloat)self.focusIndex;
    self.deckStartPos = self.deckPos;
    self.deckTargetPos = self.deckPos;
    // 后台背景由桌面页自己那层模糊负责（v1.0.183 起宿主里不再装第二层），
    // 这里只记住任务宿主：卡片左上角的标签要插进同一个宿主，坐标才对得上。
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
        placement.appHash = [self appHashForTask:task];
        placement.wasHidden = task.hidden;
        placement.wasAlpha = task.alpha;
        placement.wasInteractive = task.userInteractionEnabled;
        placement.wasRadius = task.layer.cornerRadius;
        placement.wasZ = task.layer.zPosition;
        placement.wasMasksToBounds = task.layer.masksToBounds;
        if (task == entryTask) {
            CGFloat startScale = task.transform.a;
            CGFloat startAlpha = task.alpha;
            placement.entryActive = YES;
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
        // 只吸触摸、不带任何手势：就算 overlay 让路，手指也落不到应用上。
        shield.userInteractionEnabled = YES;
        [task.superview insertSubview:shield atIndex:0];
        placement.shield = shield;

        LCOSCardBadge *badge = [self badgeForTask:task];
        if (badge) {
            if (siblingLabels) [self.taskHost insertSubview:badge atIndex:0];
            else [self addSubview:badge];
            placement.label = badge;
        }
        [self.placements addObject:placement];
        // 后台里卡片就是应用本身：保持绘制，只关掉交互。
        task.hidden = NO;
        task.alpha = 1;
        task.userInteractionEnabled = NO;
    }
    self.emptyLabel.hidden = self.taskViews.count > 0;
    [self layoutCards];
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
    // 初始不可见：等 layoutCards 按卡片位置写完 frame/alpha 再显示，避免一帧落在左上角。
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
            continue;
        }
        LCOSCardBadge *badge = [self badgeForTask:task];
        if (!badge) continue;
        if (siblingLabels && task.superview == self.taskHost) [self.taskHost insertSubview:badge atIndex:0];
        else [self addSubview:badge];
        placement.label = badge;
    }
    [self layoutCards];
}

#pragma mark - 槽位表（连续）

// 四种形态：普通态 / 收缩态 / 2 张态 / 1 张态。
- (NSString *)poseName {
    NSUInteger count = self.placements.count;
    if (count <= 1) return @"single";
    if (count == 2) return @"double";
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
- (CGFloat)deckSlotXForDelta:(CGFloat)delta {
    CGFloat width = self.bounds.size.width;
    if (width < 1) return 0.0;
    CGFloat center = [self poseCenterX];
    NSUInteger count = self.placements.count;
    CGFloat anchors[6];
    if (count <= 1) {
        // 1 张态：恒居中（没有可翻的卡，横向拖动只剩橡皮筋的阻尼）。
        return center;
    }
    if (count == 2) {
        // 2 张态：焦点居中，另一张在左右各一个卡距（0.48 屏宽 + 18pt，
        // 与 3、4 号位之间那 229pt 同距），3 号居中、4 号同步左移。
        CGFloat spacing = width * 0.48 + 18.0;
        anchors[0] = -width;
        anchors[1] = center - spacing * 2.0;
        anchors[2] = center - spacing;
        anchors[3] = center;
        anchors[4] = center + spacing;
        anchors[5] = width * 2.0;
        return [self interpolateAnchor:anchors delta:delta];
    }
    // 左端钉住：delta 小于 -2 的卡停在 1 号位淡出，不再跟着整排继续往左滑。
    // 1.0.157 在这里直接取 -3 号锚点（-屏宽），所以拖一下就"1 号位也跟着滑"。
    CGFloat anchored = MAX(-2.0, delta);
    // 普通态：1 号 0、2 号 0.10W−18、3 号 0.20W+18、4 号 0.68W+36。
    anchors[0] = -width;
    anchors[1] = 0.0;
    anchors[2] = width * kLCOSSlotRatios[1] + kLCOSSlotOffsets[1];
    anchors[3] = width * kLCOSSlotRatios[2] + kLCOSSlotOffsets[2];
    anchors[4] = width * kLCOSSlotRatios[3] + kLCOSSlotOffsets[3];
    anchors[5] = width * 2.0;
    CGFloat normalX = [self interpolateAnchor:anchors delta:anchored];
    if (self.compactness <= 0.0001) return normalX;
    // 收缩态：1 号贴左缘、2 号露 13pt、焦点居中，右边那张叠在焦点下面。
    anchors[0] = -width;
    anchors[1] = 0.0;
    anchors[2] = kLCOSCompactMiddleX;
    anchors[3] = center;
    anchors[4] = center;
    anchors[5] = width * 2.0;
    CGFloat compactX = [self interpolateAnchor:anchors delta:anchored];
    return normalX + (compactX - normalX) * self.compactness;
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

// 一页的拖动距离 = 0.78 张卡宽（440 屏约 234pt）。比上一版（0.9）短一点，
// 卡片跟手更快；乘以 1.08 的手势增益后，一根手指走完一屏正好翻一张多一点。
- (CGFloat)deckPageDistance {
    return MAX(110.0, [self cardWidth] * 0.78);
}

// 端点橡皮筋：越界位移按 0.45 收窄，松手弹回。
- (CGFloat)rubberDeckPos:(CGFloat)pos {
    CGFloat maxPos = MAX(0.0, (CGFloat)self.placements.count - 1.0);
    if (pos < 0.0) return pos * 0.45;
    if (pos > maxPos) return maxPos + (pos - maxPos) * 0.45;
    return pos;
}

// 唯一动画驱动（v1.0.211）：进场、整排吸附、垂直松手回弹都在这条 CADisplayLink 上
// 逐帧写 model，不再叠 UIView/CA 动画。以前拖动卡片时旧回弹/进场动画还在按旧终点写
// presentation、和手势写 model 互相拉扯，就是"卡片位置来回跳"的根。
- (void)startMotion {
    if (self.motionLink) return;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(motionTick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.motionLink = link;
}

- (void)stopMotion {
    [self.motionLink invalidate];
    self.motionLink = nil;
}

- (void)beginDeckSettleTo:(CGFloat)target compactness:(CGFloat)compactnessTarget {
    self.deckTargetPos = target;
    self.compactnessTarget = compactnessTarget;
    [self startMotion];
}

- (void)finishEntryImmediately {
    BOOL hadEntry = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.entryActive) {
            placement.entryActive = NO;
            hadEntry = YES;
        }
    }
    if (hadEntry) [self layoutCards];
}

- (void)cancelCardSpring {
    LCOSCardPlacement *placement = self.draggedPlacement;
    BOOL had = self.cardSpringActive || (placement && (fabs(placement.dragOffsetY) > 0.001 || placement.labelLifted));
    if (placement) {
        placement.dragOffsetY = 0;
        placement.labelLifted = NO;
    }
    self.cardSpringActive = NO;
    self.draggedPlacement = nil;
    if (had && !self.presentingTask) [self layoutCards];
}

// 记录最近 0.2s 的 relay 采样，供松手速度按 80–120ms 时间窗计算（v1.0.212）。
- (void)recordRelaySampleForPoint:(CGPoint)point time:(CFTimeInterval)time {
    if (!self.relaySamplePoints) self.relaySamplePoints = [NSMutableArray array];
    if (!self.relaySampleTimes) self.relaySampleTimes = [NSMutableArray array];
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    [self.relaySamplePoints addObject:[NSValue valueWithCGPoint:point]];
    [self.relaySampleTimes addObject:@(stamp)];
    while (self.relaySampleTimes.count > 1 &&
           stamp - self.relaySampleTimes.firstObject.doubleValue > 0.2) {
        [self.relaySampleTimes removeObjectAtIndex:0];
        [self.relaySamplePoints removeObjectAtIndex:0];
    }
    while (self.relaySampleTimes.count > 16) {
        [self.relaySampleTimes removeObjectAtIndex:0];
        [self.relaySamplePoints removeObjectAtIndex:0];
    }
}

- (CGPoint)relayVelocityToPoint:(CGPoint)point time:(CFTimeInterval)time {
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    CGPoint base = point;
    CFTimeInterval baseTime = stamp;
    if (self.relaySamplePoints.count && self.relaySampleTimes.count == self.relaySamplePoints.count) {
        NSUInteger index = self.relaySamplePoints.count;
        for (NSInteger i = (NSInteger)self.relaySampleTimes.count - 1; i >= 0; i--) {
            CFTimeInterval sampleTime = self.relaySampleTimes[(NSUInteger)i].doubleValue;
            CFTimeInterval age = stamp - sampleTime;
            if (age <= 0.0) continue;
            index = (NSUInteger)i;
            if (age >= 0.08) break;   // 取离现在最近、且已过约 80ms 的采样当基准
        }
        if (index < self.relaySamplePoints.count) {
            base = self.relaySamplePoints[index].CGPointValue;
            baseTime = self.relaySampleTimes[index].doubleValue;
        }
    }
    CFTimeInterval dt = MAX(0.016, MIN(0.12, stamp - baseTime));
    CGPoint velocity = CGPointMake((point.x - base.x) / dt, (point.y - base.y) / dt);
    velocity.x = MAX(-3000.0, MIN(3000.0, velocity.x));
    velocity.y = MAX(-3000.0, MIN(3000.0, velocity.y));
    return velocity;
}

// 进程桥的移动事件按帧只在 motionTick 里消费最后一次点，和宿主 UIPan 一样一帧一算。
- (void)applyPendingRelayMove {
    if (!self.relayMovePending) return;
    self.relayMovePending = NO;
    if (!self.relayActive) return;
    CFTimeInterval now = CACurrentMediaTime();
    CGPoint point = self.relayPendingPoint;
    CFTimeInterval time = self.relayPendingTime;
    CGPoint translation = CGPointMake(point.x - self.relayStart.x, point.y - self.relayStart.y);
    CGPoint velocity = [self relayVelocityToPoint:point time:time];
    [self recordRelaySampleForPoint:point time:time];
    self.relayMoveCount += 1;
    self.relayLast = point;
    self.relayLastTime = time > 0 ? time : now;
    [self handleDragState:UIGestureRecognizerStateChanged translation:translation velocity:velocity location:point];
}

- (void)prepareSlideInForPlacement:(LCOSCardPlacement *)placement index:(NSUInteger)index atTime:(CFTimeInterval)now {
    UIView *task = placement.task;
    if (!task.superview) return;
    CGFloat delta = (CGFloat)index - (CGFloat)self.focusIndex;
    CGRect finalRect = [self cardRectForDelta:delta index:index task:task];
    if (CGRectIsEmpty(finalRect)) return;
    CGSize full = [self fullscreenSizeForTask:task];
    if (full.width < 1 || full.height < 1) return;
    CGPoint finalCenter = [self convertPoint:CGPointMake(CGRectGetMidX(finalRect), CGRectGetMidY(finalRect))
                                      toView:task.superview];
    CGFloat finalScale = finalRect.size.height / full.height;
    if (!isfinite(finalScale) || finalScale < 0.02) return;
    CGFloat finalAlpha = [self alphaForDelta:delta rect:finalRect];
    CGFloat shift = self.bounds.size.width * 0.55 + 80.0 * fabs((double)delta);
    CGFloat speed = [self speedFactorForDelta:(NSInteger)delta];
    placement.entryActive = YES;
    placement.entryStartCenter = CGPointMake(finalCenter.x - shift, finalCenter.y);
    placement.entryStartScale = finalScale;
    placement.entryStartAlpha = finalAlpha;
    placement.entryDuration = MIN(0.56, 0.36 / MAX(0.2, speed));
    placement.entryStartTime = now;
}

// v1.0.212：relay 拖动期间显示链接只做事件泵。以前同一帧里先跟手改 deckPos，
// 紧接着 deck 吸附段又用起手时的 deckTargetPos 把 deckPos 拉回去，卡片左右来回跳；
// 空白区不走 motionTick 所以没有这个问题。垂直拖卡、松手 spring、吸附都等拖动结束后再跑。
- (void)motionTick:(CADisplayLink *)link {
    CFTimeInterval now = CACurrentMediaTime();
    if (self.relayMovePending) [self applyPendingRelayMove];
    if (self.relayActive || self.deckDragging) return;
    if (self.draggedPlacement && !self.cardSpringActive) {
        // 垂直拖动中（宿主 pan 路径本来就不跑链接）或上滑关闭的 UIView 动画期间：停表。
        [self stopMotion];
        return;
    }
    BOOL entryRunning = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        if (!placement.entryActive) continue;
        if (placement.entryStartTime <= 0) {
            entryRunning = YES;
            continue;
        }
        NSTimeInterval t = (now - placement.entryStartTime) / MAX(0.001, placement.entryDuration);
        if (t >= 1.0) {
            placement.entryActive = NO;
            entryRunning = YES;   // 本帧再把最终位置落一次，下一帧才停表
        } else {
            entryRunning = YES;
        }
    }
    CFTimeInterval dt = link.duration > 0 ? link.duration : (1.0 / 60.0);
    CGFloat step = MIN(0.55, MAX(0.08, 13.0 * dt));
    CGFloat remaining = self.deckTargetPos - self.deckPos;
    CGFloat compactRemaining = self.compactnessTarget - self.compactness;
    BOOL deckRunning = (fabs(remaining) > 0.004 || fabs(compactRemaining) > 0.004);
    if (deckRunning) {
        self.deckPos += remaining * step;
        self.compactness += compactRemaining * step;
        if (fabs(self.deckTargetPos - self.deckPos) <= 0.004) self.deckPos = self.deckTargetPos;
        if (fabs(self.compactnessTarget - self.compactness) <= 0.004) self.compactness = self.compactnessTarget;
    }
    BOOL springRunning = NO;
    LCOSCardPlacement *springPlacement = self.draggedPlacement;
    if (self.cardSpringActive && springPlacement) {
        NSTimeInterval t = (now - self.cardSpringStartTime) / 0.45;
        if (t >= 1.0) {
            springPlacement.dragOffsetY = 0;
            springPlacement.labelLifted = NO;
            self.cardSpringActive = NO;
            self.draggedPlacement = nil;
            [self layoutCards];
            [self restoreLabelAlphaForPlacement:springPlacement];
        } else {
            CGFloat eased = 1.0 - pow(1.0 - MAX(0.0, t), 3.0);
            springPlacement.dragOffsetY = self.cardSpringFromY * (1.0 - eased);
            springRunning = YES;
        }
    }
    if (entryRunning || deckRunning || springRunning || self.relayMovePending) [self layoutCards];
    BOOL more = entryRunning || deckRunning || springRunning || self.relayActive || self.relayMovePending;
    if (!more) [self stopMotion];
}

// 每张卡的速度系数：越上层越快，越下层越慢（手风琴、进场、退场共用）。
- (CGFloat)speedFactorForDelta:(NSInteger)delta {
    switch (delta) {
        case 1: return 1.4;
        case 0: return 1.0;
        case -1: return 0.75;
        case -2: return 0.55;
        default: return 0.45;
    }
}

// 卡片矩形：完全由连续位置 deckPos 求出来（index − deckPos 就是浮点 delta）。
// 位置、尺寸都是同一个量的函数，拖动、吸附、连翻、端点橡皮筋共用同一条路径。
- (CGRect)cardRectForDelta:(CGFloat)delta index:(NSUInteger)index task:(UIView *)task {
    (void)delta;
    CGFloat width = self.bounds.size.width;
    CGFloat baseHeight = [self cardHeight];
    if (width < 1 || baseHeight < 1) return CGRectZero;
    CGFloat screenAspect = self.bounds.size.height / MAX(1.0, width);
    CGFloat taskAspect = MAX(0.01, [self aspectForTask:task]);
    CGFloat aspectFactor = taskAspect / MAX(0.01, screenAspect);
    CGFloat d = (CGFloat)index - self.deckPos;
    CGFloat height = MAX(80.0, (baseHeight + [self deckSlotHeightForDelta:d]) * aspectFactor);
    CGFloat cardWidth = height / taskAspect;
    CGFloat x = [self deckSlotXForDelta:d];
    CGFloat y = self.bounds.size.height * kLCOSCardCenterY - height / 2.0;
    return CGRectMake(x, y, cardWidth, height);
}

#pragma mark - 布局

// 标签的唯一排版入口：卡片矩形 → 标签矩形。焦点卡显示图标 + 名称，
// 其余卡只露图标；名字用 alpha 淡入淡出，不靠 hidden 硬切。
- (void)layoutLabelForPlacement:(LCOSCardPlacement *)placement
                           rect:(CGRect)rect
                          delta:(CGFloat)delta
                          alpha:(CGFloat)alpha {
    LCOSCardBadge *label = placement.label;
    if (!label) return;
    BOOL focus = fabs(delta) < 0.5;
    label.showsName = focus;
    CGFloat labelWidth = MAX(60.0, rect.size.width - kLCOSLabelInset - 8.0);
    CGPoint origin = [self convertPoint:CGPointMake(rect.origin.x + kLCOSLabelInset,
                                                   rect.origin.y - kLCOSLabelGap)
                                toView:label.superview];
    label.frame = CGRectMake(origin.x, origin.y, focus ? labelWidth : 26.0, 30);
    [label layoutForWidth:label.frame.size.width];
    CGFloat nameAlpha = focus ? 1.0 : 0.0;
    if (fabs(label.nameLabel.alpha - nameAlpha) > 0.02) {
        [UIView animateWithDuration:0.18 delay:0
            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ label.nameLabel.alpha = nameAlpha; }
                         completion:nil];
    } else {
        label.nameLabel.alpha = nameAlpha;
    }
    // 标签透明度由统一布局每帧直接写（进场/拖动/吸附走同一条显示链接），
    // 不能再给 alpha 叠 UIView 动画，否则会和逐帧写 model 互相拉扯。
    label.alpha = MAX(0.0, MIN(1.0, alpha));
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self reassertTouchCurtain];
    CGFloat height = self.bounds.size.height;
    self.emptyLabel.frame = CGRectMake(24, (height - 30) / 2, self.bounds.size.width - 48, 30);
    if (self.presentingTask) return;
    [self layoutCards];
}

- (LCOSCardPlacement *)placementForTask:(UIView *)task {
    if (!task) return nil;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.task == task) return placement;
    }
    return nil;
}

- (void)layoutCards {
    if (self.presentingTask) return;
    CGFloat width = self.bounds.size.width;
    if (width < 1 || self.bounds.size.height < 1) return;
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        CGFloat delta = (CGFloat)index - self.deckPos;
        CGRect rect = [self cardRectForDelta:delta index:index task:placement.task];
        placement.cardRect = rect;
        if (!placement.task.superview || CGRectIsEmpty(rect)) continue;
        [self applyCardRect:rect delta:delta toPlacement:placement];
    }
    [self logCardGeometryIfNeeded];
}

- (void)applyCardRect:(CGRect)rect delta:(CGFloat)delta toPlacement:(LCOSCardPlacement *)placement {
    UIView *task = placement.task;
    if (!task.superview || CGRectIsEmpty(rect)) return;
    // 全屏参考尺寸取宿主任务容器 bounds（不是可能被写坏的 task.bounds）。
    CGSize source = [self fullscreenSizeForTask:task];
    if (source.width < 1 || source.height < 1) return;
    // 以高度为准铺满：卡片矩形本来就是按竖屏宽高比算的，高度一比就同时决定了宽度。
    CGFloat finalScale = rect.size.height / source.height;
    if (!isfinite(finalScale) || finalScale < 0.02) return;
    CGPoint finalCenter = [self convertPoint:CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect))
                                      toView:task.superview];
    CGFloat finalAlpha = [self alphaForDelta:delta rect:rect];
    CGFloat scale = finalScale;
    CGPoint center = finalCenter;
    CGFloat alpha = finalAlpha;
    CGFloat entryEased = 1.0;
    if (placement.entryActive) {
        CGFloat progress = 0.0;
        if (placement.entryStartTime > 0) {
            progress = (CGFloat)((CACurrentMediaTime() - placement.entryStartTime) /
                                 MAX(0.001, placement.entryDuration));
        }
        progress = MAX(0.0, MIN(1.0, progress));
        entryEased = 1.0 - pow(1.0 - progress, 3.0);
        center = CGPointMake(placement.entryStartCenter.x + (finalCenter.x - placement.entryStartCenter.x) * entryEased,
                             placement.entryStartCenter.y + (finalCenter.y - placement.entryStartCenter.y) * entryEased);
        scale = placement.entryStartScale + (finalScale - placement.entryStartScale) * entryEased;
        alpha = placement.entryStartAlpha + (finalAlpha - placement.entryStartAlpha) * entryEased;
    }
    if (placement == self.draggedPlacement && fabs(placement.dragOffsetY) > 0.001) {
        center.y += placement.dragOffsetY;
    }
    if (!isfinite(scale) || scale < 0.02) return;
    placement.baseCenter = finalCenter;
    task.transform = CGAffineTransformMakeScale(scale, scale);
    task.center = center;
    task.layer.cornerRadius = [self cardRadiusForScale:scale];
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.layer.zPosition = 30.0 + delta;
    // 后台里卡片就是应用本身：每次布局都重申一次只读，不让别处的修复闭包改回来。
    task.userInteractionEnabled = NO;
    // 透明度按位置求值：1 号位 80%、2 号位起 100%；左滑被盖住的那张随进度淡出。
    task.alpha = MAX(0.0, MIN(1.0, alpha));

    UIView *shield = placement.shield;
    if (shield.superview) {
        CGSize taskSize = task.bounds.size;
        if (taskSize.width < 1 || taskSize.height < 1) taskSize = source;
        shield.bounds = CGRectMake(0, 0, taskSize.width, taskSize.height);
        shield.center = center;
        shield.transform = task.transform;
        shield.layer.zPosition = 30.0 + delta + 0.25;
    }

    LCOSCardBadge *label = placement.label;
    if (label) {
        if (!placement.labelLifted) {
            // 标签与卡片用同一份矩形排版：拖动、吸附、进场、退场都走这一条路径。
            CGRect intersection = CGRectIntersection(rect, self.bounds);
            BOOL onScreen = !CGRectIsNull(intersection) && intersection.size.width > 8.0;
            CGFloat labelAlpha = (onScreen && self.transitionProgress > 0)
                ? [self alphaForDelta:delta rect:rect] : 0.0;
            // 进场段：标签跟着卡片的位移一起走，并按同一进度淡入，不再停在起点后瞬间跳位。
            labelAlpha *= entryEased;
            [self layoutLabelForPlacement:placement rect:rect delta:delta alpha:labelAlpha];
            if (fabs(entryEased - 1.0) > 0.001) {
                CGPoint offset = CGPointMake(center.x - finalCenter.x, center.y - finalCenter.y);
                label.center = CGPointMake(label.center.x + offset.x, label.center.y + offset.y);
            }
        }
        // 标签排在整排卡片之上：卡片互相压住时图标仍然连成一行；
        // 手指拎起某张卡时该卡标签收掉，卡片盖住画面。
        label.layer.zPosition = 1000.0 + delta;
    }
}

// 判据日志：中心卡的实际矩形/缩放与参考尺寸。稳定布局前 6 条 + 任何异常几何必打，
// 每实例最多 24 条（v1.0.212：不再用 static 计数，避免被早先会话耗尽）。
- (void)logCardGeometryIfNeeded {
    if (self.deckDragging || self.draggedPlacement || self.cardSpringActive) return;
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
    [self layoutCards];
}

#pragma mark - 收尾与激活

- (void)teardownPlacements {
    for (LCOSCardPlacement *placement in self.placements) {
        [placement.shield removeFromSuperview];
        [placement.label removeFromSuperview];
        UIView *task = placement.task;
        if (task.superview) {
            // 一切收尾都归一成全屏：应用被宿主临时缩放/放大的几何不能带回来。
            task.transform = CGAffineTransformIdentity;
            task.frame = task.superview.bounds;
            task.layer.cornerRadius = 0;
            task.layer.masksToBounds = NO;
            task.layer.zPosition = placement.wasZ;
            task.hidden = placement.wasHidden;
            task.alpha = placement.wasAlpha;
            task.userInteractionEnabled = placement.wasInteractive;
        }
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
    self.draggedPlacement = nil;
    self.cardSpringActive = NO;
    self.relayActive = NO;
    self.relayMovePending = NO;
    self.relayPlacement = nil;
    self.relayMoveCount = 0;
    [self.relaySamplePoints removeAllObjects];
    [self.relaySampleTimes removeAllObjects];
    self.deckDragging = NO;
    self.deckTargetPos = self.deckPos;
    self.entryTask = nil;
}

- (void)prepareForTaskActivation {
    [self stopMotion];
    [self finishEntryImmediately];
    [self cancelCardSpring];
    self.presentingTask = YES;
    [self.layer removeAllAnimations];
}

- (void)removeTaskFromCards:(UIView *)task {
    LCOSCardPlacement *placement = [self placementForTask:task];
    if (!placement) return;
    NSUInteger index = [self.placements indexOfObject:placement];
    NSUInteger oldFocus = self.focusIndex;
    [placement.shield removeFromSuperview];
    [placement.label removeFromSuperview];
    [self.placements removeObject:placement];
    NSMutableArray<UIView *> *tasks = [self.taskViews mutableCopy];
    [tasks removeObjectIdenticalTo:task];
    self.taskViews = [tasks copy];
    if (self.entryTask == task) self.entryTask = nil;
    // 补位规则（右锚）：
    //   删焦点的左边 → 焦点前移一格，焦点那张不变；
    //   删焦点右边紧挨着那张（4 号）→ 焦点前进到最右，进入收缩态；
    //   删更右边（屏外）→ 不动。
    NSInteger newFocus = (NSInteger)oldFocus;
    if ((NSInteger)index < (NSInteger)oldFocus) {
        newFocus = (NSInteger)oldFocus - 1;
    } else if ((NSInteger)index == (NSInteger)oldFocus + 1) {
        newFocus = (NSInteger)self.placements.count - 1;
        // 删掉 4 号才进收缩态；删其他卡保持普通态，由左侧卡片右移补位。
        self.compactness = 1.0;
        self.compactnessTarget = 1.0;
    } else if ((NSInteger)index == (NSInteger)oldFocus) {
        newFocus = (NSInteger)oldFocus - 1;
    }
    if (self.placements.count == 0) {
        newFocus = 0;
    } else {
        newFocus = MAX(0, MIN((NSInteger)self.placements.count - 1, newFocus));
    }
    self.focusIndex = (NSUInteger)newFocus;
    // 补位后整排按"剩余数量对应的姿态"重排：2 张就是 2 张态（焦点居中、另一张同步左移），
    // 1 张居中；3 张只有删掉 4 号才进收缩态，其余是普通态的 2、3、4 位。
    [self stopMotion];
    [self finishEntryImmediately];
    [self cancelCardSpring];
    self.deckPos = (CGFloat)newFocus;
    self.deckTargetPos = self.deckPos;
    // 其余卡片缓慢归位，绝不整排重建——上一版重建就是"其他卡片直接闪现过去"。
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG remove card animated remain=%lu focus=%ld pose=%@ removed=%lu",
        (unsigned long)self.placements.count, (long)newFocus,
        [self poseName], (unsigned long)index]];
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.45 delay:0
         options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{ [weakSelf layoutCards]; }
                      completion:nil];
    // 被删掉的那张恢复宿主接手前的几何与交互，交给宿主自己收尾。
    [task.layer removeAllAnimations];
    if (task.superview) {
        task.transform = CGAffineTransformIdentity;
        task.frame = task.superview.bounds;
        task.layer.cornerRadius = 0;
        task.layer.masksToBounds = NO;
        task.layer.zPosition = placement.wasZ;
        task.hidden = placement.wasHidden;
        task.alpha = placement.wasAlpha;
        task.userInteractionEnabled = placement.wasInteractive;
    }
}

#pragma mark - 进场

- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius {
    (void)rect;
    (void)radius;
    LCOSCardPlacement *entry = [self placementForTask:task];
    if (!entry || !task.superview) {
        // 找不到这张卡也必须把 entryTask 清掉，不能让后续 layout 一直停在进场的起点尺寸。
        if (self.entryTask == task) self.entryTask = nil;
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (entry.entryActive) {
        entry.entryStartTime = now;
    } else {
        // setLiveTaskViews 没准备到（例如卡的父视图刚就绪）：现场补一份起点，不让卡跳到终点。
        CGFloat startScale = task.transform.a;
        entry.entryActive = YES;
        entry.entryStartCenter = task.center;
        entry.entryStartScale = (isfinite(startScale) && startScale > 0.02) ? MIN(startScale, 1.2) : 1.0;
        entry.entryStartAlpha = isfinite(task.alpha) ? MAX(0.0, MIN(1.0, task.alpha)) : 1.0;
        entry.entryDuration = 0.40;
        entry.entryStartTime = now;
    }
    // 其余卡片按各自速度从左侧滑入；全部由同一条显示链接驱动（v1.0.211）。
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        if (placement == entry) continue;
        [self prepareSlideInForPlacement:placement index:index atTime:now];
    }
    self.entryTask = nil;
    [self startMotion];
}

- (void)animateDeckEntryFromLeft {
    if (self.placements.count == 0) return;
    [self layoutCards];
    CFTimeInterval now = CACurrentMediaTime();
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        [self prepareSlideInForPlacement:self.placements[index] index:index atTime:now];
    }
    [self startMotion];
}

// 退出后台（点空白）：卡片按各自速度比例快速从屏幕左侧滑出，背景同步淡化。
- (void)animateExitToLeftWithCompletion:(void (^)(void))completion {
    [self stopMotion];
    [self finishEntryImmediately];
    [self cancelCardSpring];
    [self layoutCards];
    CGFloat width = self.bounds.size.width;
    NSTimeInterval longest = 0.20;
    // 第一帧就通知外面：桌面页从现在开始 90% → 100%，和卡片同步。
    if (self.onExitBegan) self.onExitBegan(0.45);
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        UIView *card = placement.task;
        if (!card || !card.superview) continue;
        NSInteger delta = (NSInteger)index - (NSInteger)self.focusIndex;
        // 只有 1–4 号这四张左移出屏。1 号下层和 4 号上层停在各自位置直接透明：
        // 它们本来就离屏，一旦跟着减 (width+260) 就会被拉进画面，
        // 点空白收起后台时看到"4 号上层还有卡"就是这个原因。
        if (delta < -2 || delta > 1) {
            card.alpha = 0;
            placement.label.alpha = 0;
            continue;
        }
        CGFloat speed = [self speedFactorForDelta:delta];
        NSTimeInterval duration = MIN(0.45, 0.34 / MAX(0.2, speed));
        longest = MAX(longest, duration);
        CGPoint center = card.center;
        LCOSCardBadge *label = placement.label;
        CGPoint labelCenter = label.center;
        // 标签和卡片走同一段位移、同一条曲线：以前只把标签 alpha 打到 0，
        // 卡片滑走、标签原地淡掉，看着就是"标签没跟着退场"。
        [UIView animateWithDuration:duration delay:0
             options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                          animations:^{
            card.center = CGPointMake(center.x - (width + 260.0), center.y);
            card.alpha = 0;
            if (label) {
                label.center = CGPointMake(labelCenter.x - (width + 260.0), labelCenter.y);
                label.alpha = 0;
            }
        } completion:nil];
    }
    // 期间不要再被 layoutSubviews 把卡片拉回原位；等最慢的那张飞出去再收尾。
    self.presentingTask = YES;
    self.exiting = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((longest + 0.02) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSBackgroundView *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (completion) completion();
    });
}

// 统一退场：卡片和背景一起淡出，不再瞬间消失。
// 点空白、上滑退出最后一个应用、后台右滑回桌面都走这里。
- (void)fadeOutBackgroundWithCompletion:(void (^)(void))completion {
    if (self.exiting) {
        if (completion) completion();
        return;
    }
    [self stopMotion];
    [self finishEntryImmediately];
    [self cancelCardSpring];
    self.exiting = YES;
    self.presentingTask = YES;
    if (self.onExitBegan) self.onExitBegan(0.30);
    for (LCOSCardPlacement *placement in [self.placements copy]) {
        [UIView animateWithDuration:0.30 delay:0
             options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                          animations:^{
            placement.task.alpha = 0;
            placement.label.alpha = 0;
        } completion:nil];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.32 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSBackgroundView *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (completion) completion();
    });
}

#pragma mark - 输入

// 后台页每次触摸落在哪个视图：验收时能直接看出 overlay 有没有被绕过。
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *target = [super hitTest:point withEvent:event];
    if (event && event.type == UIEventTypeTouches) {
        static NSUInteger LCOSBackgroundHitLogs = 0;
        if (LCOSBackgroundHitLogs < 400) {
            LCOSBackgroundHitLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG touch x=%.0f y=%.0f hit=%@", point.x, point.y,
                target ? NSStringFromClass(target.class) : @"nil"]];
        }
    }
    return target;
}

- (BOOL)rejectsSettlingInput {
    if (self.presentedAt <= 0) return NO;
    if (CACurrentMediaTime() - self.presentedAt >= 0.12) return NO;
    if (!self.settlingLogged) {
        self.settlingLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Background: input ignored (settling)"];
    }
    return YES;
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

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    [self handleTapAtPoint:[gesture locationInView:self]];
}

- (void)handleTapAtPoint:(CGPoint)tapPoint {
    if ([self rejectsSettlingInput]) return;
    LCOSCardPlacement *placement = [self placementAtPoint:tapPoint];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG tap x=%.0f y=%.0f card=%d", tapPoint.x, tapPoint.y, placement ? 1 : 0]];
    if (!placement) {
        // 点空白退出后台：卡片按各自速度滑出，背景淡化，完成后才回桌面。
        __weak typeof(self) weakSelf = self;
        [self animateExitToLeftWithCompletion:^{
            LCOSBackgroundView *strongSelf = weakSelf;
            if (strongSelf.onHome) strongSelf.onHome();
        }];
        return;
    }
    UIView *task = placement.task;
    if (!self.onActivateTask || !self.onActivateTask(task)) return;
    // v1.0.204：卡片→全屏的几何变化之前先让客窗口圆角回到显示安全半径（设备默认圆角，本机 62、回退 44）并等回执。
    if (self.onTaskWillPresent) self.onTaskWillPresent(task);
    [self prepareForTaskActivation];
    [self animateOtherCardsOutForActivation:placement];
    // 这一张的标签在卡片放大时留在原地会浮在半空，一并收掉。
    [UIView animateWithDuration:0.15 animations:^{ placement.label.alpha = 0; }];
    CGPoint center = [self convertPoint:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds)) toView:task.superview];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Switcher: activate task (live view -> fullscreen)"];
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        task.transform = CGAffineTransformIdentity;
        task.center = center;
        task.alpha = 1.0;
        // v1.0.209：缩放期间不改圆角，卡片圆角半径整段保持不变；
        // 全屏完成点在下方 completion 里先写客圆角 0，再由 restoreTaskGeometry 撤卡片遮罩。
        task.layer.zPosition = 100;
    } completion:^(BOOL finished) {
        LCOSBackgroundView *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.onTaskReachedFullscreen) strongSelf.onTaskReachedFullscreen(task);
        [strongSelf restoreTaskGeometry];
        [strongSelf removeFromSuperview];
        strongSelf.presentingTask = NO;
        if (strongSelf.onTaskPresented) strongSelf.onTaskPresented(task);
    }];
}

// 点卡片回应用：焦点卡放大到全屏的同时，其余卡片一起放大并向两侧滑出屏幕。
// 点 3 号时 1、2 号左移，4 号右移；越远的卡移动距离越大，看起来是整排被"推开"。
- (void)animateOtherCardsOutForActivation:(LCOSCardPlacement *)focus {
    NSInteger focusIndex = (NSInteger)[self.placements indexOfObject:focus];
    for (LCOSCardPlacement *other in self.placements) {
        if (other == focus || !other.task.superview) continue;
        NSInteger index = (NSInteger)[self.placements indexOfObject:other];
        NSInteger delta = index - focusIndex;
        CGFloat source = MAX(1.0, other.task.bounds.size.width);
        CGFloat current = other.cardRect.size.width > 1 ? other.cardRect.size.width / source : LCOSSwitcherCardScale;
        CGFloat grown = current * 1.45;
        CGFloat direction = delta < 0 ? -1.0 : 1.0;
        CGFloat travel = other.task.superview.bounds.size.width * (1.05 + 0.10 * fabs((double)delta));
        CGPoint target = CGPointMake(other.task.center.x + direction * travel, other.task.center.y);
        // 放大那张卡被抬到 z=100。右侧的卡必须压在它上面滑出去（iOS 就是这样），
        // 否则用户看到的是"右侧卡先钻到应用下面，再从下面往右移"。
        other.task.layer.zPosition = direction > 0 ? (120.0 + (CGFloat)delta) : (30.0 + (CGFloat)delta);
        other.label.alpha = 0;
        [UIView animateWithDuration:0.30 delay:0
             options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                          animations:^{
            other.task.transform = CGAffineTransformMakeScale(grown, grown);
            other.task.center = target;
            other.task.alpha = 0;
        } completion:nil];
    }
}

#pragma mark - 折叠拖动

- (void)settleDeckWithTranslation:(CGPoint)translation velocity:(CGPoint)velocity {
    (void)translation;
    NSInteger count = (NSInteger)self.placements.count;
    CGFloat maxPos = MAX(0.0, (CGFloat)count - 1.0);
    CGFloat page = [self deckPageDistance];
    if (page < 1.0) page = 200.0;
    // 速度预测：快甩按速度再多翻，最多 1.2 张。1.0.157 没有上限，加上跨进程回传
    // 的假速度（±6000），轻轻一划就预测出两页多，然后被橡皮筋拉回来——"回弹"。
    CGFloat prediction = velocity.x * 0.16 / page;
    prediction = MAX(-1.2, MIN(1.2, prediction));
    CGFloat predicted = self.deckPos - prediction;
    predicted = MAX(0.0, MIN(maxPos, predicted));
    NSInteger target = (NSInteger)lround(predicted);
    if (target < 0) target = 0;
    if (target > (NSInteger)maxPos) target = (NSInteger)maxPos;
    // 形态吸附：形态是连续量，过半才收/展；焦点已经离开最右那张时收缩态没有意义。
    CGFloat compactTarget = self.compactness >= 0.35 ? 1.0 : 0.0;
    if (target < (NSInteger)maxPos) compactTarget = 0.0;
    self.deckDragging = NO;
    self.focusIndex = (NSUInteger)target;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG deck settle pos=%.2f -> %ld v=%.0f count=%ld pose=%@ compact=%.2f",
        self.deckPos, (long)target, velocity.x, (long)count,
        [self poseName], self.compactness]];
    [self beginDeckSettleTo:(CGFloat)target compactness:compactTarget];
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    // 手势与跨进程回传共用同一套状态机：空白处手指走这里，卡片上的手指走 relay。
    [self handleDragState:gesture.state
             translation:[gesture translationInView:self]
                velocity:[gesture velocityInView:self]
                location:[gesture locationInView:self]];
}

- (void)handleDragState:(UIGestureRecognizerState)state
            translation:(CGPoint)translation
               velocity:(CGPoint)velocity
               location:(CGPoint)location {
    if ([self rejectsSettlingInput]) return;
    if (state == UIGestureRecognizerStateBegan) {
        // 手指落下：先把进场落定、回弹收掉、在途 UIView 动画撤掉，再接管整排/单卡。
        // v1.0.211：以前只停 deck 显示链接，旧回弹/进场动画继续写 presentation，
        // 和手势写 model 互相拉扯，表现就是卡片位置来回跳。
        [self stopMotion];
        [self finishEntryImmediately];
        [self cancelCardSpring];
        for (LCOSCardPlacement *placement in self.placements) {
            [placement.task.layer removeAllAnimations];
            [placement.label.layer removeAllAnimations];
            [placement.shield.layer removeAllAnimations];
        }
        self.deckTargetPos = self.deckPos;
        self.deckStartPos = self.deckPos;
        self.compactnessTarget = self.compactness;
        self.compactnessStart = self.compactness;
        self.dragAxisUndecided = YES;
        self.deckDragging = NO;
        self.draggedPlacement = nil;
        return;
    }
    if (self.dragAxisUndecided) {
        // v1.0.212：首帧 4pt 就定轴会被横向抖动误锁成 deck；拖动中要求 10pt 且两轴差 ≥2pt，
        // 松手/取消时仍允许 4pt 短滑判定。
        BOOL released = (state == UIGestureRecognizerStateEnded || state == UIGestureRecognizerStateCancelled);
        CGFloat threshold = released ? 4.0 : 10.0;
        if (fabs(translation.x) < threshold && fabs(translation.y) < threshold) return;
        if (!released && fabs(fabs(translation.x) - fabs(translation.y)) < 2.0) return;
        self.dragAxisUndecided = NO;
        self.deckDragging = fabs(translation.x) > fabs(translation.y);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG drag axis=%@ t=(%.0f,%.0f) pos=%.2f compact=%.2f", self.deckDragging ? @"deck" : @"vertical",
            translation.x, translation.y, self.deckPos, self.compactness]];
        if (self.deckDragging) {
            self.deckStartPos = self.deckPos;
            self.compactnessStart = self.compactness;
        } else {
            // 跨进程触摸桥已经按起手 hash 认准了这张卡，不再按屏幕点二次命中；
            // 空白区（宿主 UIPan）才需要按点找卡。
            LCOSCardPlacement *placement = (self.relayActive && self.relayPlacement)
                ? self.relayPlacement : [self placementAtPoint:location];
            if (!placement) return;
            self.draggedPlacement = placement;
            placement.dragOffsetY = 0;
            placement.labelLifted = YES;
            [UIView animateWithDuration:0.18 delay:0
                 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                              animations:^{ placement.label.alpha = 0; }
                              completion:nil];
        }
    }
    if (self.deckDragging) {
        if (state == UIGestureRecognizerStateChanged) {
            CGFloat page = [self deckPageDistance];
            if (page < 1.0) page = 200.0;
            CGFloat maxPos = MAX(0.0, (CGFloat)self.placements.count - 1.0);
            // 1.08 的手势增益：卡片跟手比 1:1 再快一点。
            CGFloat raw = self.deckStartPos - (translation.x * 1.08) / page;
            CGFloat travelPages = kLCOSCompactTravel / page;
            if (raw > maxPos) {
                // 最右继续左划 → 把越界量变成"收拢"：整排停在最右，形态 0→1。
                self.deckPos = maxPos;
                self.compactness = MAX(0.0, MIN(1.0, self.compactnessStart + (raw - maxPos) / travelPages));
            } else if (self.compactnessStart > 0.001) {
                // 收缩态右划 → 先把形态拉回普通态；形态走完之前整排不动位置，
                // 走完之后才从同一个位置继续翻回上一张（两段在 80pt 处接上，不跳）。
                CGFloat backPages = maxPos - raw;
                CGFloat unfoldPages = self.compactnessStart * travelPages;
                if (backPages <= unfoldPages && unfoldPages > 0.0001) {
                    self.deckPos = maxPos;
                    self.compactness = MAX(0.0, self.compactnessStart - backPages / travelPages);
                } else {
                    self.compactness = 0.0;
                    self.deckPos = [self rubberDeckPos:raw];
                }
            } else {
                self.deckPos = [self rubberDeckPos:raw];
            }
            [self layoutCards];
        } else {
            [self settleDeckWithTranslation:translation velocity:velocity];
        }
        return;
    }
    LCOSCardPlacement *placement = self.draggedPlacement;
    if (!placement || !placement.task.superview) return;
    UIView *task = placement.task;
    if (state == UIGestureRecognizerStateChanged) {
        placement.dragOffsetY = translation.y;
        [self layoutCards];
    } else if (state == UIGestureRecognizerStateEnded || state == UIGestureRecognizerStateCancelled) {
        CGFloat velocityY = velocity.y;
        BOOL remove = state == UIGestureRecognizerStateEnded &&
            (translation.y < -100 || velocityY < -800);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG card drag y=%.0f v=%.0f remove=%d", translation.y, velocityY, remove ? 1 : 0]];
        if (remove) {
            [UIView animateWithDuration:0.22 animations:^{
                task.center = CGPointMake(task.center.x, task.center.y - 140);
                task.alpha = 0;
                placement.label.alpha = 0;
            } completion:^(BOOL finished) {
                if (self.onCloseTask && self.onCloseTask(task)) return;
                placement.dragOffsetY = 0;
                placement.labelLifted = NO;
                task.alpha = 1;
                [self layoutCards];
                [self restoreLabelAlphaForPlacement:placement];
            }];
            return;
        }
        if (fabs(placement.dragOffsetY) <= 0.001) {
            placement.dragOffsetY = 0;
            placement.labelLifted = NO;
            [self layoutCards];
            [self restoreLabelAlphaForPlacement:placement];
            return;
        }
        // 松手回卡片位：统一显示链接按 0.45s ease-out 缓回 0，不再叠 UIView 弹簧动画。
        self.cardSpringActive = YES;
        self.cardSpringStartTime = CACurrentMediaTime();
        self.cardSpringFromY = placement.dragOffsetY;
        [self startMotion];
    }
}

#pragma mark - 跨进程触摸桥（卡片上的手指）

// 卡片上的手指落在客应用自己的窗口里，宿主视图接不到（1.0.153 日志：
// 空白处 -> LCOSPassThroughWindow，卡片区 -> 客进程 UIWindow）。
// 客进程把它接住后按阶段回传，这里换算成后台页坐标，喂给和空白处同一套状态机。
- (LCOSCardPlacement *)placementForHash:(uint32_t)hash {
    if (hash == 0) return nil;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.appHash == hash) return placement;
    }
    return nil;
}

// 客进程按"整个窗口"归一化 u/v（LCOSGuestTouchShield 除的是 window.bounds），宿主也必须
// 乘同一个尺寸。1.0.157 乘的是卡片矩形（299×651），卡片上的手指只有空白处的 0.681 倍，
// 速度按同一系数缩水，所以"卡片和空白处不统一、卡片划不动"。这里统一成屏幕坐标，
// 和空白处那条 UIPanGestureRecognizer 走同一套 handleDragState。
- (void)relayTouchPhase:(NSInteger)phase hash:(uint32_t)hash u:(CGFloat)u v:(CGFloat)v time:(CFTimeInterval)time {
    if (!self.window) return;
    CGSize size = self.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    CGPoint point = CGPointMake(MAX(0.0, MIN(1.0, u)) * size.width,
                                MAX(0.0, MIN(1.0, v)) * size.height);
    LCOSCardPlacement *placement = [self placementForHash:hash];
    BOOL byPoint = NO;
    if (!placement) {
        // 不在牌桌上的旧任务窗口也有接收层，hash 会对不上；按触点位置回落。
        placement = [self placementAtPoint:point];
        byPoint = (placement != nil);
    }
    if (phase == 0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG relay touch hash=%u card=%d fallback=%d u=%.2f v=%.2f t=%.3f",
            hash, placement ? 1 : 0, byPoint ? 1 : 0, u, v, time]];
    }
    if (!placement) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (phase == 0) {
        if ([self rejectsSettlingInput]) {
            self.relayActive = NO;
            self.relayPlacement = nil;
            return;
        }
        self.relayActive = YES;
        self.relayPlacement = placement;
        self.relayStart = point;
        self.relayLast = point;
        self.relayStartTime = time > 0 ? time : now;
        self.relayLastTime = self.relayStartTime;
        self.relayMovePending = NO;
        self.relayMoveCount = 0;
        [self.relaySamplePoints removeAllObjects];
        [self.relaySampleTimes removeAllObjects];
        [self recordRelaySampleForPoint:point time:self.relayStartTime];
        [self handleDragState:UIGestureRecognizerStateBegan translation:CGPointZero velocity:CGPointZero location:point];
        // Began 里停掉了旧驱动；客进程的移动事件要由显示链接按帧消费。
        [self startMotion];
        return;
    }
    if (!self.relayActive) return;
    if (phase == 1) {
        // 只记每帧最后一个点，真正布局在 motionTick 里做（和宿主 UIPan 同节奏）。
        self.relayPendingPoint = point;
        self.relayPendingTime = time;
        self.relayMovePending = YES;
        [self startMotion];
        return;
    }
    // 结束/取消：先同步消费最后一个 pending 点，再用 80–120ms 采样窗算松手速度。
    CGPoint translation = CGPointMake(point.x - self.relayStart.x, point.y - self.relayStart.y);
    if (self.relayMovePending) [self applyPendingRelayMove];
    CGPoint velocity = [self relayVelocityToPoint:point time:time];
    static NSUInteger LCOSRelayPhaseEndLogs = 0;
    if (LCOSRelayPhaseEndLogs < 80) {
        LCOSRelayPhaseEndLogs += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG relay end phase=%ld trans=(%.0f,%.0f) vel=(%.0f,%.0f) moves=%lu t=%.3f",
            (long)phase, translation.x, translation.y, velocity.x, velocity.y,
            (unsigned long)self.relayMoveCount, CACurrentMediaTime()]];
    }
    self.relayActive = NO;
    self.relayMovePending = NO;
    self.relayPlacement = nil;
    if (phase == 3) {
        [self handleDragState:UIGestureRecognizerStateCancelled translation:translation velocity:CGPointZero location:point];
        return;
    }
    // 位移很小、时间很短：按点击处理（点卡片回到该应用）。
    if (hypot(translation.x, translation.y) < 8.0 && (now - self.relayStartTime) < 0.5) {
        [self cancelCardSpring];
        self.dragAxisUndecided = NO;
        self.deckDragging = NO;
        self.draggedPlacement = nil;
        [self handleTapAtPoint:self.relayStart];
        return;
    }
    [self handleDragState:UIGestureRecognizerStateEnded translation:translation velocity:velocity location:point];
}

- (void)restoreLabelAlphaForPlacement:(LCOSCardPlacement *)placement {
    LCOSCardBadge *label = placement.label;
    if (!label) return;
    CGFloat target = label.alpha;
    label.alpha = 0;
    [UIView animateWithDuration:0.18 delay:0
         options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{ label.alpha = target; }
                      completion:nil];
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    return YES;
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
