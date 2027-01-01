#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSTaskRegistry.h"
#import "LCOSAppModel.h"
#import "LCOSBackgroundTouchBridge.h"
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
// v1.0.218 触摸桥：绝对位移测量（自己的位移历史 + 客盾 local 误差）+ 有界延迟预测；不再对误差积分。
// 预测上限/衰减：延迟最多补 120ms、最多补 60pt，速度 <80pt/s 不预测；无新事件 35ms 后 30ms 内把预测衰减回实测。
static const CGFloat kLCOSDragPredictMaxLatency = 0.12;
static const CGFloat kLCOSDragPredictMaxOffset = 60.0;
static const CGFloat kLCOSDragPredictMinVelocity = 80.0;
static const CGFloat kLCOSDragPredictDecayDelay = 0.035;
static const CGFloat kLCOSDragPredictDecaySpan = 0.030;
static const NSUInteger kLCOSDragGeomHistorySize = 12;
// 松手惯性：主人确认先按 0.30s 滑行时间常数（v×0.30/233.72 页），左右同式、慢拖最近页、快甩至少一张。
static const CGFloat kLCOSMomentumCoastSeconds = 0.30;
static const CGFloat kLCOSFlickMinVelocity = 300.0;
// 两端越界橡皮筋：阻尼 0.45，最大拉伸 200pt。
static const CGFloat kLCOSOverscrollResistance = 0.45;
static const CGFloat kLCOSOverscrollLimit = 200.0;
// 松手/换页统一从释放瞬间的卡片 rect/alpha 用 0.35s easeOut 混合到目标槽位。
static const CGFloat kLCOSDragSettleDuration = 0.35;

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

static inline CGFloat LCOSEaseOutCubic(CGFloat t) {
    t = MAX(0.0, MIN(1.0, t));
    return 1.0 - pow(1.0 - t, 3.0);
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
/// 卡片位（后台页坐标）。
@property (nonatomic, assign) CGRect cardRect;
/// 这张卡对应应用的哈希：客盾桥用 hash 找到来源卡片，再按该卡片当前渲染的 center/scale 还原屏幕坐标。
@property (nonatomic, assign) uint32_t appHash;
@property (nonatomic, assign) BOOL wasHidden;
@property (nonatomic, assign) BOOL wasInteractive;
@property (nonatomic, assign) CGFloat wasAlpha;
@property (nonatomic, assign) CGFloat wasZ;
/// 标签最近一次排版宽度：宽度变化才重排内部子视图。
@property (nonatomic, assign) CGFloat lastLabelWidth;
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
@property (nonatomic, assign) BOOL activationSlideOut;
@property (nonatomic, assign) CGPoint activateFromCenter;
@property (nonatomic, assign) CGPoint activateToCenter;
@property (nonatomic, assign) CGFloat activateFromScale;
@property (nonatomic, assign) CGFloat activateToScale;
@property (nonatomic, assign) CGFloat activateFromAlpha;
@property (nonatomic, assign) CGFloat activateToAlpha;
/// 退场：卡片滑出/整体淡出。
@property (nonatomic, assign) BOOL exitMoving;
@property (nonatomic, assign) CGPoint exitFromCenter;
@property (nonatomic, assign) CGPoint exitFromLabelCenter;
@property (nonatomic, assign) CGFloat exitFromAlpha;
@property (nonatomic, assign) CGFloat exitFromLabelAlpha;
@property (nonatomic, assign) NSTimeInterval exitDuration;
/// 删卡补位：删除前这张卡的 cardRect（当前视觉位置），补位期间向新槽位目标 rect 混合。
@property (nonatomic, assign) CGRect reflowFromRect;
@property (nonatomic, assign) BOOL reflowFromRectValid;
@property (nonatomic, assign) CGFloat reflowFromAlpha;
/// 手势松手：释放瞬间这张卡的视觉 rect/alpha，0.35s easeOut 混合到目标槽位。
@property (nonatomic, assign) CGRect dragSettleFromRect;
@property (nonatomic, assign) BOOL dragSettleFromRectValid;
@property (nonatomic, assign) CGFloat dragSettleFromAlpha;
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
/// 唯一动画/输入驱动：进场、整排吸附、垂直回弹、点卡放大、退场、删卡补位、桥轮询都在这一条上。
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
/// 应用侧探针（永不开始），只用来证明手指有没有到过应用层。
@property (nonatomic, strong) NSMutableArray<LCOSPassiveTouchProbe *> *probeRecognizers;
/// 退场中：卡片/背景只淡出一次。
@property (nonatomic, assign) BOOL exiting;
/// 形态是一个连续量：0 = 普通态，1 = 收缩态，1…2 = 收缩态继续左滑的折叠段（槽 5 固定、6 盖 5、7 盖 6）。
@property (nonatomic, assign) CGFloat compactness;
/// 左端越界拉伸（屏幕 pt，最左端继续右拉时为正）；只做视觉位移，不混进 deckPos。
@property (nonatomic, assign) CGFloat deckOverscrollX;
@property (nonatomic, assign) BOOL overscrollActive;
/// 桥拖动的被抓卡：起手静止 rect（拖动期间它按手指位移 1:1 平移且尺寸不变，松手再落槽）。
@property (nonatomic, assign) BOOL anchorLiftActive;
@property (nonatomic, assign) CGRect anchorStartRect;
@property (nonatomic, assign) CGFloat anchorWidth;
@property (nonatomic, assign) CGFloat anchorHeight;
@property (nonatomic, assign) CGFloat anchorStartDelta;
/// 本手势抓住的卡片下标与客盾本地锚点（u/v 归一化）。
@property (nonatomic, assign) NSUInteger anchorIndex;
@property (nonatomic, assign) BOOL anchorIndexValid;
@property (nonatomic, assign) CGFloat anchorLocalU;
@property (nonatomic, assign) CGFloat anchorLocalV;
/// 手势起手时的连续位置（普通 0…maxPos，收缩 maxPos…maxPos+1）。
@property (nonatomic, assign) CGFloat touchStartU;
/// 手指位移：trackFingerXY 是当前显示位移（桥=实测+有界预测，宿主=屏幕位移）；measured 是桥事件时刻的实测位移。
@property (nonatomic, assign) CGFloat trackFingerX;
@property (nonatomic, assign) CGFloat trackFingerY;
@property (nonatomic, assign) CGFloat measuredFingerX;
@property (nonatomic, assign) CGFloat measuredFingerY;
@property (nonatomic, assign) CGFloat lastMeasuredX;
@property (nonatomic, assign) CGFloat lastMeasuredY;
@property (nonatomic, assign) CFTimeInterval lastMeasuredTime;
@property (nonatomic, assign) CGFloat predictedExtraX;
@property (nonatomic, assign) CGFloat predictedExtraY;
@property (nonatomic, assign) CFTimeInterval lastBridgeCommitTime;
/// 桥拖动每帧渲染后的锚点卡实际位移历史（只记自己的位移，用于按触摸事件时间选几何参考）。
@property (nonatomic, strong) NSMutableArray<NSNumber *> *dragGeomTimes;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *dragGeomX;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *dragGeomY;
/// 本帧桥批内最后一条 Moved 的 local；批尾/Ended 提交一次。
@property (nonatomic, assign) BOOL bridgePendingMove;
@property (nonatomic, assign) CGFloat bridgePendingU;
@property (nonatomic, assign) CGFloat bridgePendingV;
@property (nonatomic, assign) CFTimeInterval bridgePendingTime;
/// 横向松手过渡：释放快照 → 目标槽位 0.35s easeOut 混合。
@property (nonatomic, assign) BOOL deckSettleActive;
@property (nonatomic, assign) CFTimeInterval deckSettleStartTime;
@property (nonatomic, assign) NSTimeInterval deckSettleDuration;

// v1.0.213 统一输入状态机；v1.0.218 起桥输入按帧批处理 + 绝对位移测量（自己的位移历史 + 客盾误差，有界预测）。
@property (nonatomic, assign) BOOL touchActive;
@property (nonatomic, assign) BOOL ignoreTouch;
@property (nonatomic, assign) BOOL axisLocked;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, strong) LCOSCardPlacement *activeTouchCard;
@property (nonatomic, strong) NSMutableArray<NSValue *> *samplePoints;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *sampleTimes;
@property (nonatomic, assign) CGPoint touchOrigin;
@property (nonatomic, assign) CFTimeInterval touchStartTime;
@property (nonatomic, assign) BOOL batchingInput;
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
@property (nonatomic, assign) BOOL exitFadeMode;
@property (nonatomic, assign) CFTimeInterval exitStartTime;
@property (nonatomic, assign) NSTimeInterval exitLongestDuration;
@property (nonatomic, copy) void (^exitCompletion)(void);
@property (nonatomic, assign) BOOL exitCompletionCalled;
/// 本实例已打的判据条数（替代 static 计数，避免被早先会话耗尽）。
@property (nonatomic, assign) NSUInteger cardGeometryLogCount;
@property (nonatomic, assign) NSUInteger inputLogCount;
@property (nonatomic, assign) NSUInteger gestureLogCount;
@property (nonatomic, weak) LCOSCardPlacement *pendingLabelRestore;
/// 当前活动触摸来自客盾桥（YES）还是宿主裸触摸（NO）；两条来源互不串。
@property (nonatomic, assign) BOOL touchFromBridge;
/// 本实例判据日志计数（替代 static，避免早先会话耗尽）。
@property (nonatomic, assign) NSUInteger trackLogCount;
@property (nonatomic, assign) NSUInteger gestureTrackLogCount;
@property (nonatomic, assign) NSUInteger gestureEndLogCount;
@property (nonatomic, assign) NSUInteger staleLogCount;
@property (nonatomic, assign) NSUInteger sourceMismatchLogCount;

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
- (void)performTapOnPlacement:(LCOSCardPlacement *)placement atPoint:(CGPoint)point bridge:(BOOL)bridge;
- (uint32_t)appHashForTask:(UIView *)task;
- (LCOSCardPlacement *)placementForHash:(uint32_t)hash;
- (void)ingestBridgeBatch:(NSArray<NSDictionary *> *)batch;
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
- (void)commitBridgeDragForFrameWithLocalU:(CGFloat)localU localV:(CGFloat)localV eventTime:(CFTimeInterval)eventTime predict:(BOOL)predict;
- (CGPoint)bridgeLocalDisplacementU:(CGFloat)u v:(CGFloat)v;
- (void)lookupDragGeometryAtTime:(CFTimeInterval)eventTime outX:(CGFloat *)outX outY:(CGFloat *)outY;
- (void)recordDragGeometryAtTime:(CFTimeInterval)time;
- (void)clearDragGeometryHistory;
- (void)resetDragVisualState;
- (void)beginDeckSettleToPage:(CGFloat)targetPage compactness:(CGFloat)targetCompact;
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
                    time:(CFTimeInterval)time
                  bridge:(BOOL)bridge
                    hash:(uint32_t)hash
         bridgePlacement:(LCOSCardPlacement *)bridgePlacement
                  localU:(CGFloat)localU
                  localV:(CGFloat)localV;
- (BOOL)lockAxisWithDX:(CGFloat)dx dy:(CGFloat)dy time:(CFTimeInterval)time strict:(BOOL)strict;
- (void)beginClosingPlacement:(LCOSCardPlacement *)placement;
- (void)tickClosing:(CFTimeInterval)now;
- (void)tickActivation:(CFTimeInterval)now;
- (void)tickExit:(CFTimeInterval)now;
- (void)activatePlacement:(LCOSCardPlacement *)placement;
- (void)prepareSlideInForPlacement:(LCOSCardPlacement *)placement index:(NSUInteger)index atTime:(CFTimeInterval)now;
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

// 应用的哈希（FNV-1a 32），和客进程客盾写桥时的算法一致；桥按它找到来源卡片。
static uint32_t LCOSBackgroundBridgeHashString(NSString *text) {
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
    return LCOSBackgroundBridgeHashString(app.bundleIdentifier);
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

- (void)resetInteractionState {
    self.touchActive = NO;
    self.ignoreTouch = NO;
    self.axisLocked = NO;
    self.deckDragging = NO;
    self.activeTouchCard = nil;
    self.touchFromBridge = NO;
    self.draggedPlacement = nil;
    self.cardSpringActive = NO;
    self.reflowActive = NO;
    self.deckSettleActive = NO;
    [self resetDragVisualState];
    self.trackFingerX = 0.0;
    self.trackFingerY = 0.0;
    self.bridgePendingMove = NO;
    self.bridgePendingTime = 0.0;
    for (LCOSCardPlacement *placement in self.placements) {
        placement.reflowFromRectValid = NO;
        placement.dragSettleFromRectValid = NO;
    }
    self.closingActive = NO;
    self.closingPlacement = nil;
    self.activationActive = NO;
    self.activationFocus = nil;
    self.anchorIndexValid = NO;
    self.anchorLocalU = 0.0;
    self.anchorLocalV = 0.0;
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
        placement.appHash = [self appHashForTask:task];
        placement.lastLabelWidth = -1;
        placement.closeAlpha = 1.0;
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
        shield.userInteractionEnabled = YES;
        CGSize full = [self fullscreenSizeForTask:task];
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
        if (placement.appHash == 0) placement.appHash = [self appHashForTask:task];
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
    if (compactness <= 1.0) return normalX + (compactX - normalX) * compactness;
    // v1.0.218 折叠段（收缩态继续左滑）：槽 5 固定、6 从 13 滑到 0 盖 5、7 从中心滑到 13 盖 6。
    CGFloat foldX = [self compactSlotXForAnchoredDelta:MAX(-2.0, delta - 1.0)];
    return compactX + (foldX - compactX) * MIN(1.0, compactness - 1.0);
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
    if (self.batchingInput) {
        self.needsRender = YES;
        return;
    }
    [self renderCards];
}

- (void)finishEntryImmediately {
    BOOL hadEntry = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.entryActive) {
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
    }
    self.cardSpringActive = NO;
    self.draggedPlacement = nil;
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
    self.touchFromBridge = NO;
    self.axisLocked = NO;
    self.deckDragging = NO;
    self.activeTouchCard = nil;
    self.anchorIndexValid = NO;
    self.bridgePendingMove = NO;
    self.bridgePendingTime = 0.0;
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

// v1.0.213 起唯一动画/输入驱动；v1.0.216 起 settle 同时推进 deckPos/compactness/两端越界拉伸。
// 桥每帧轮询一次；进场、吸附、回弹、收起、补位都在这条表上逐帧写 layer。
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
    self.batchingInput = YES;
    self.needsRender = NO;
    NSMutableArray<NSDictionary *> *bridgeBatch = [NSMutableArray array];
    LCOSBackgroundTouchBridgeHostDrain(^(LCOSBackgroundTouchPhase phase, uint32_t hash, CGFloat u, CGFloat v, CFTimeInterval time, CGSize windowSize) {
        (void)windowSize;
        [bridgeBatch addObject:@{
            @"phase": @(phase),
            @"hash": @(hash),
            @"u": @(u),
            @"v": @(v),
            @"time": @(time),
        }];
    });
    if (bridgeBatch.count > 0) [self ingestBridgeBatch:bridgeBatch];
    self.batchingInput = NO;
    // 桥拖动停手后没有新事件：预测余量在 35ms 后 30ms 内衰减回实测，避免卡片停在手指前面。
    if (self.touchActive && self.touchFromBridge && self.axisLocked &&
        (fabs(self.predictedExtraX) > 0.01 || fabs(self.predictedExtraY) > 0.01)) {
        CFTimeInterval idle = now - self.lastBridgeCommitTime;
        CGFloat remain = 1.0;
        if (idle > kLCOSDragPredictDecayDelay) {
            remain = MAX(0.0, 1.0 - (idle - kLCOSDragPredictDecayDelay) / kLCOSDragPredictDecaySpan);
        }
        CGFloat targetX = self.measuredFingerX + self.predictedExtraX * remain;
        CGFloat targetY = self.measuredFingerY + self.predictedExtraY * remain;
        if (fabs(targetX - self.trackFingerX) > 0.01 || fabs(targetY - self.trackFingerY) > 0.01) {
            self.trackFingerX = targetX;
            self.trackFingerY = targetY;
            [self applyTrackedFingerToCards];
            self.needsRender = YES;
        }
        if (remain <= 0.0) {
            self.predictedExtraX = 0.0;
            self.predictedExtraY = 0.0;
        }
    }
    BOOL needsRender = self.needsRender;
    for (LCOSCardPlacement *placement in self.placements) {
        if (!placement.entryActive) continue;
        if (placement.entryStartTime <= 0) continue;
        NSTimeInterval t = (now - placement.entryStartTime) / MAX(0.001, placement.entryDuration);
        if (t >= 1.0) placement.entryActive = NO;
        needsRender = YES;
    }
    if (self.deckSettleActive) {
        NSTimeInterval t = (now - self.deckSettleStartTime) / MAX(0.001, self.deckSettleDuration);
        if (t >= 1.0) {
            self.deckSettleActive = NO;
            for (LCOSCardPlacement *placement in self.placements) placement.dragSettleFromRectValid = NO;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG deck settle end pos=%.2f compact=%.2f t=%.3f",
                self.deckPos, self.compactness, now]];
            needsRender = YES;
        } else {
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
                self.pendingLabelRestore = placement;
                needsRender = YES;
            } else {
                CGFloat eased = 1.0 - pow(1.0 - MAX(0.0, t), 3.0);
                placement.dragOffsetY = self.cardSpringFromY * (1.0 - eased);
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
        return;
    }
    placement.dragOffsetY = self.closingTargetOffset;
    placement.closeAlpha = 0.0;
    self.closingActive = NO;
    self.closingPlacement = nil;
    UIView *task = placement.task;
    BOOL closed = self.onCloseTask ? self.onCloseTask(task) : NO;
    if (closed) {
        // 宿主已确认退出：卡片留在屏外淡出状态，等宿主 removeTaskFromCards / 退场统一收尾。
        placement.closedAway = YES;
        placement.closedOffsetY = self.closingTargetOffset;
        placement.labelLifted = YES;
        self.draggedPlacement = nil;
    } else {
        placement.closedAway = NO;
        placement.dragOffsetY = 0;
        placement.labelLifted = NO;
        placement.closeAlpha = 1.0;
        self.draggedPlacement = nil;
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
    CGFloat t = (CGFloat)MAX(0.0, MIN(1.0, elapsed / 0.30));
    CGFloat easeInOut = (t < 0.5) ? (4.0 * t * t * t)
                                   : (1.0 - pow(-2.0 * t + 2.0, 3.0) / 2.0);
    CGFloat easeIn = t * t;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (LCOSCardPlacement *item in self.placements) {
        if (!item.activating) continue;
        UIView *task = item.task;
        if (!task.superview) continue;
        CGFloat e = item.activationSlideOut ? easeIn : easeInOut;
        CGPoint center = CGPointMake(item.activateFromCenter.x + (item.activateToCenter.x - item.activateFromCenter.x) * e,
                                     item.activateFromCenter.y + (item.activateToCenter.y - item.activateFromCenter.y) * e);
        CGFloat scale = item.activateFromScale + (item.activateToScale - item.activateFromScale) * e;
        CGFloat alpha = item.activateFromAlpha + (item.activateToAlpha - item.activateFromAlpha) * e;
        task.layer.position = center;
        task.layer.transform = CATransform3DMakeScale(scale, scale, 1.0);
        task.layer.opacity = MAX(0.0, MIN(1.0, alpha));
        if (item.label) {
            if (item.activationSlideOut) {
                item.label.layer.opacity = 0.0;
            } else {
                CGFloat labelT = (CGFloat)MAX(0.0, MIN(1.0, elapsed / 0.15));
                item.label.layer.opacity = MAX(0.0, 1.0 - labelT);
            }
        }
    }
    [CATransaction commit];
    if (t >= 1.0) {
        UIView *task = focus.task;
        self.activationActive = NO;
        if (self.onTaskReachedFullscreen) self.onTaskReachedFullscreen(task);
        [self restoreTaskGeometry];
        [self removeFromSuperview];
        self.presentingTask = NO;
        if (self.onTaskPresented) self.onTaskPresented(task);
    }
}

- (void)tickExit:(CFTimeInterval)now {
    if (self.exitCompletionCalled) return;
    NSTimeInterval elapsed = now - self.exitStartTime;
    CGFloat width = self.bounds.size.width;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (self.exitFadeMode) {
        CGFloat t = (CGFloat)MAX(0.0, MIN(1.0, elapsed / 0.30));
        CGFloat eased = 1.0 - pow(1.0 - t, 3.0);
        for (LCOSCardPlacement *placement in self.placements) {
            if (!placement.exitMoving) continue;
            UIView *card = placement.task;
            if (!card.superview) continue;
            card.layer.opacity = placement.exitFromAlpha * (1.0 - eased);
            if (placement.label) placement.label.layer.opacity = placement.exitFromLabelAlpha * (1.0 - eased);
        }
    } else {
        for (LCOSCardPlacement *placement in self.placements) {
            if (!placement.exitMoving) continue;
            UIView *card = placement.task;
            if (!card.superview) continue;
            CGFloat t = (CGFloat)MAX(0.0, MIN(1.0, elapsed / MAX(0.001, placement.exitDuration)));
            CGFloat eased = t * t;
            CGFloat dx = -(width + 260.0) * eased;
            card.layer.position = CGPointMake(placement.exitFromCenter.x + dx, placement.exitFromCenter.y);
            card.layer.opacity = placement.exitFromAlpha * (1.0 - eased);
            if (placement.label) {
                placement.label.layer.position = CGPointMake(placement.exitFromLabelCenter.x + dx, placement.exitFromLabelCenter.y);
                placement.label.layer.opacity = placement.exitFromLabelAlpha * (1.0 - eased);
            }
        }
    }
    [CATransaction commit];
    if (elapsed >= self.exitLongestDuration + 0.02) {
        self.exitCompletionCalled = YES;
        void (^completion)(void) = self.exitCompletion;
        self.exitCompletion = nil;
        if (completion) completion();
    }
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
    return CGRectMake(x, y, cardWidth, height);
}

- (CGRect)displayRectForIndex:(NSUInteger)index {
    if (index >= self.placements.count) return CGRectZero;
    if (self.deckDragging) {
        // v1.0.218：普通卡走连续槽位布局（p 连续），抓到的卡按手指 1:1 抬起（尺寸不变）；
        // 左端越界：已抬起的那张继续沿用起手 1:1 的边界位置再叠阻尼，其余卡叠 deckOverscrollX。
        CGFloat pageDistance = MAX(1.0, [self deckPageDistance]);
        BOOL overscroll = self.deckOverscrollX > 0.001;
        if (self.anchorLiftActive && (NSInteger)index == (NSInteger)self.anchorIndex) {
            CGRect rect = self.anchorStartRect;
            rect.origin.x += overscroll ? (self.touchStartU * pageDistance + self.deckOverscrollX) : self.trackFingerX;
            return rect;
        }
        CGRect rect = [self cardRectForIndex:index deckPos:self.deckPos compactness:self.compactness];
        if (overscroll) rect.origin.x += self.deckOverscrollX;
        return rect;
    }
    return [self cardRectForIndex:index deckPos:self.deckPos compactness:self.compactness];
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
        CGFloat excess = self.trackFingerX - boundaryFingerX;
        CGFloat over = MAX(0.0, MIN(kLCOSOverscrollLimit, excess * kLCOSOverscrollResistance));
        self.deckPos = 0.0;
        self.compactness = 0.0;
        self.deckOverscrollX = over;
        if (over > 0.001 && !self.overscrollActive) {
            self.overscrollActive = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG overscroll begin over=%.0f page=%.2f t=%.3f", over, [self currentDeckU], CACurrentMediaTime()]];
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
    }
}

- (void)applyTrackedFingerToCards {
    if (self.deckDragging) {
        [self applyDeckProgressFromFinger];
    } else if (self.draggedPlacement) {
        self.draggedPlacement.dragOffsetY = MAX(-800.0, MIN(800.0, self.trackFingerY));
    }
}

- (void)clearDragGeometryHistory {
    [self.dragGeomTimes removeAllObjects];
    [self.dragGeomX removeAllObjects];
    [self.dragGeomY removeAllObjects];
}

// 每帧渲染后记下“被抓卡自己的实际位移”：客盾 local 是系统按某一帧卡片几何换算出来的，
// 用事件时间在历史里找参考位移，绝对测量手指位移（不积分误差），从根上断开闭环。
- (void)recordDragGeometryAtTime:(CFTimeInterval)time {
    if (!self.touchActive || (!self.deckDragging && !self.draggedPlacement)) return;
    if (!self.dragGeomTimes) self.dragGeomTimes = [NSMutableArray array];
    if (!self.dragGeomX) self.dragGeomX = [NSMutableArray array];
    if (!self.dragGeomY) self.dragGeomY = [NSMutableArray array];
    CGFloat offX = 0.0;
    CGFloat offY = 0.0;
    if (self.deckDragging) {
        if (self.anchorLiftActive) {
            if (self.deckOverscrollX > 0.001) {
                CGFloat pageDistance = MAX(1.0, [self deckPageDistance]);
                offX = self.touchStartU * pageDistance + self.deckOverscrollX;
            } else {
                offX = self.trackFingerX;
            }
        } else if (self.deckOverscrollX > 0.001) {
            offX = self.deckOverscrollX;
        }
    } else if (self.draggedPlacement) {
        offY = self.draggedPlacement.dragOffsetY;
    }
    [self.dragGeomTimes addObject:@(time)];
    [self.dragGeomX addObject:@(offX)];
    [self.dragGeomY addObject:@(offY)];
    while (self.dragGeomTimes.count > kLCOSDragGeomHistorySize) {
        [self.dragGeomTimes removeObjectAtIndex:0];
        [self.dragGeomX removeObjectAtIndex:0];
        [self.dragGeomY removeObjectAtIndex:0];
    }
}

- (void)lookupDragGeometryAtTime:(CFTimeInterval)eventTime outX:(CGFloat *)outX outY:(CGFloat *)outY {
    if (outX) *outX = 0.0;
    if (outY) *outY = 0.0;
    NSUInteger n = MIN(self.dragGeomTimes.count, MIN(self.dragGeomX.count, self.dragGeomY.count));
    if (n == 0) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval lat = eventTime > 0.0 ? now - eventTime : 999.0;
    BOOL timeOK = eventTime > 0.0 && lat >= -0.02 && lat <= 0.15;
    if (timeOK) {
        for (NSInteger i = (NSInteger)n - 1; i >= 0; i--) {
            CFTimeInterval stamp = self.dragGeomTimes[(NSUInteger)i].doubleValue;
            if (stamp <= eventTime + 0.002) {
                if (outX) *outX = self.dragGeomX[(NSUInteger)i].doubleValue;
                if (outY) *outY = self.dragGeomY[(NSUInteger)i].doubleValue;
                return;
            }
        }
        return; // 事件早于本手势第一次拖动渲染：参考位移就是 0
    }
    // 时间戳不可用时用最近 3 帧均值，仍是有界绝对测量。
    NSUInteger start = n > 3 ? n - 3 : 0;
    CGFloat sumX = 0.0, sumY = 0.0;
    for (NSUInteger i = start; i < n; i++) {
        sumX += self.dragGeomX[i].doubleValue;
        sumY += self.dragGeomY[i].doubleValue;
    }
    CGFloat cnt = (CGFloat)(n - start);
    if (outX) *outX = sumX / cnt;
    if (outY) *outY = sumY / cnt;
}

- (void)resetDragVisualState {
    self.deckDragging = NO;
    self.anchorLiftActive = NO;
    self.anchorStartRect = CGRectZero;
    self.anchorStartDelta = 0.0;
    self.deckOverscrollX = 0.0;
    self.overscrollActive = NO;
    self.measuredFingerX = 0.0;
    self.measuredFingerY = 0.0;
    self.lastMeasuredX = 0.0;
    self.lastMeasuredY = 0.0;
    self.lastMeasuredTime = 0.0;
    self.predictedExtraX = 0.0;
    self.predictedExtraY = 0.0;
    self.lastBridgeCommitTime = 0.0;
    [self clearDragGeometryHistory];
}

- (CGPoint)bridgeLocalDisplacementU:(CGFloat)u v:(CGFloat)v {
    CGFloat width = self.anchorWidth > 1.0 ? self.anchorWidth : 1.0;
    CGFloat height = self.anchorHeight > 1.0 ? self.anchorHeight : 1.0;
    return CGPointMake((u - self.anchorLocalU) * width, (v - self.anchorLocalV) * height);
}

- (void)clearDeckSettleState {
    self.deckSettleActive = NO;
    [self resetDragVisualState];
    for (LCOSCardPlacement *placement in self.placements) {
        placement.dragSettleFromRectValid = NO;
    }
}

- (void)beginDeckSettleToPage:(CGFloat)targetPage compactness:(CGFloat)targetCompact {
    NSUInteger count = self.placements.count;
    if (count == 0) return;
    // 释放瞬间的视觉位置（含抓卡 1:1 抬起/左端橡皮筋）就是过渡起点，避免松手压缩跳变。
    for (NSUInteger i = 0; i < count; i++) {
        LCOSCardPlacement *placement = self.placements[i];
        CGRect rect = [self displayRectForIndex:i];
        placement.dragSettleFromRect = rect;
        placement.dragSettleFromRectValid = !CGRectIsEmpty(rect);
        placement.dragSettleFromAlpha = placement.task ? placement.task.layer.opacity : 1.0;
    }
    self.anchorLiftActive = NO;
    self.anchorStartRect = CGRectZero;
    self.deckDragging = NO;
    self.deckOverscrollX = 0.0;
    self.overscrollActive = NO;
    [self clearDragGeometryHistory];
    CGFloat maxPos = MAX(0.0, (CGFloat)count - 1.0);
    if (count >= 3 && targetCompact > 0.5) {
        self.deckPos = maxPos;
        self.compactness = 1.0;
    } else {
        self.deckPos = MAX(0.0, MIN(maxPos, targetPage));
        self.compactness = 0.0;
    }
    self.focusIndex = (NSUInteger)MAX(0, MIN((NSInteger)count - 1, (NSInteger)lround(self.deckPos)));
    self.deckSettleActive = YES;
    self.deckSettleStartTime = CACurrentMediaTime();
    self.deckSettleDuration = kLCOSDragSettleDuration;
    [self startMotion];
    [self requestRender];
}

// 一帧只调一次：批内所有桥记录先用同一份帧初几何做完门限/锁轴，这里用批内最后一条 local 提交一次。
// v1.0.218：位移 = 事件时刻自己的位移参考 + 客盾 local 误差（绝对测量，不积分误差）；横向再做有界延迟预测。
- (void)commitBridgeDragForFrameWithLocalU:(CGFloat)localU localV:(CGFloat)localV eventTime:(CFTimeInterval)eventTime predict:(BOOL)predict {
    self.bridgePendingMove = NO;
    if (!self.touchActive || !self.touchFromBridge || !self.axisLocked) return;
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat width = self.anchorWidth > 1.0 ? self.anchorWidth : 1.0;
    CGFloat height = self.anchorHeight > 1.0 ? self.anchorHeight : 1.0;
    CGFloat errX = (localU - self.anchorLocalU) * width;
    CGFloat errY = (localV - self.anchorLocalV) * height;
    CGFloat refX = 0.0, refY = 0.0;
    [self lookupDragGeometryAtTime:eventTime outX:&refX outY:&refY];
    CGFloat measuredX = refX + errX;
    CGFloat measuredY = refY + errY;
    self.measuredFingerX = measuredX;
    self.measuredFingerY = measuredY;
    CFTimeInterval lat = eventTime > 0.0 ? now - eventTime : -1.0;
    BOOL timeOK = eventTime > 0.0 && lat >= -0.02 && lat <= 0.15;
    CGFloat vx = 0.0, vy = 0.0;
    if (self.lastMeasuredTime > 0.0 && eventTime > self.lastMeasuredTime) {
        CFTimeInterval dt = eventTime - self.lastMeasuredTime;
        if (dt >= 0.004 && dt <= 0.12) {
            vx = (measuredX - self.lastMeasuredX) / dt;
            vy = (measuredY - self.lastMeasuredY) / dt;
            vx = MAX(-3000.0, MIN(3000.0, vx));
            vy = MAX(-3000.0, MIN(3000.0, vy));
        }
    }
    if (eventTime > 0.0) {
        self.lastMeasuredTime = eventTime;
        self.lastMeasuredX = measuredX;
        self.lastMeasuredY = measuredY;
    }
    CGFloat extraX = 0.0, extraY = 0.0;
    if (predict && timeOK) {
        CFTimeInterval useLat = MIN(MAX(0.0, lat), kLCOSDragPredictMaxLatency);
        if (self.deckDragging) {
            CGFloat leftBoundary = self.touchStartU * MAX(1.0, [self deckPageDistance]);
            // 接近/进入最左端橡皮筋时不做预测，避免把 0.45× 阻尼拉伸提前或来回跳。
            if (useLat > 0.0 && fabs(vx) >= kLCOSDragPredictMinVelocity && measuredX < leftBoundary - 80.0) {
                extraX = MAX(-kLCOSDragPredictMaxOffset, MIN(kLCOSDragPredictMaxOffset, vx * useLat));
            }
        } else if (self.draggedPlacement) {
            if (useLat > 0.0 && fabs(vy) >= kLCOSDragPredictMinVelocity) {
                extraY = MAX(-kLCOSDragPredictMaxOffset, MIN(kLCOSDragPredictMaxOffset, vy * useLat));
            }
        }
    }
    self.predictedExtraX = extraX;
    self.predictedExtraY = extraY;
    self.lastBridgeCommitTime = now;
    self.trackFingerX = measuredX + extraX;
    self.trackFingerY = measuredY + extraY;
    [self applyTrackedFingerToCards];
    CFTimeInterval sampleTime = eventTime > 0.0 ? eventTime : now;
    [self recordSample:CGPointMake(measuredX, measuredY) time:sampleTime];
    self.gestureTrackLogCount += 1;
    if (self.trackLogCount < 300 &&
        (self.gestureTrackLogCount <= 5 || lat > 0.08 || fabs(extraX) > 0.5 || fabs(extraY) > 0.5)) {
        self.trackLogCount += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG track n=%lu event=%.3f lat=%.1fms ref=(%.0f,%.0f) err=(%.0f,%.0f) D=(%.0f,%.0f) X=(%.0f,%.0f) v=(%.0f,%.0f) page=%.2f t=%.3f",
            (unsigned long)self.gestureTrackLogCount, eventTime, lat * 1000.0, refX, refY, errX, errY,
            measuredX, measuredY, self.trackFingerX, self.trackFingerY, vx, vy,
            [self currentDeckU], now]];
    }
    [self requestRender];
}

#pragma mark - 布局与渲染

// 标签只按卡片矩形排版：焦点卡显示图标+名称，其余卡只露图标；层几何写 layer，不触发宿主容器 layout。
- (void)layoutLabelForPlacement:(LCOSCardPlacement *)placement
                           rect:(CGRect)rect
                          delta:(CGFloat)delta
                          alpha:(CGFloat)alpha {
    LCOSCardBadge *label = placement.label;
    if (!label) return;
    BOOL focus = fabs(delta) < 0.5;
    CGFloat labelWidth = MAX(60.0, rect.size.width - kLCOSLabelInset - 8.0);
    CGFloat width = focus ? labelWidth : 26.0;
    CGPoint origin = [self convertPoint:CGPointMake(rect.origin.x + kLCOSLabelInset,
                                                   rect.origin.y - kLCOSLabelGap)
                                toView:label.superview];
    if (fabs(width - placement.lastLabelWidth) > 0.01) {
        placement.lastLabelWidth = width;
        label.layer.bounds = CGRectMake(0, 0, width, 30);
        [label layoutForWidth:width];
    }
    label.layer.position = CGPointMake(origin.x + width / 2.0, origin.y + 15.0);
    CGFloat nameAlpha = focus ? 1.0 : 0.0;
    if (fabs(label.nameLabel.alpha - nameAlpha) > 0.02) {
        [UIView animateWithDuration:0.18 delay:0
            options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                         animations:^{ label.nameLabel.alpha = nameAlpha; }
                         completion:nil];
    } else {
        label.nameLabel.alpha = nameAlpha;
    }
    label.layer.opacity = MAX(0.0, MIN(1.0, alpha));
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self reassertTouchCurtain];
    CGFloat height = self.bounds.size.height;
    self.emptyLabel.frame = CGRectMake(24, (height - 30) / 2, self.bounds.size.width - 48, 30);
    if (self.presentingTask) return;
    if (self.batchingInput) {
        // 一批桥记录消费期间只置标记，帧尾由 motionTick 统一 renderCards 一次。
        self.needsRender = YES;
        return;
    }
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
        if (self.deckDragging && self.anchorLiftActive &&
            (NSInteger)index == (NSInteger)self.anchorIndex) {
            // 抓起的卡保持起手槽位的透明度/层级/标签，随手指 1:1 走；松手落位时再跟目标槽位混合。
            delta = self.anchorStartDelta;
        }
        CGRect rect = [self displayRectForIndex:index];
        if (self.reflowActive && placement.reflowFromRectValid) {
            // 删卡补位：从删除前的视觉矩形平滑混到新槽位目标矩形（含锚点表切换/尺寸变化），避免首帧跳一槽。
            CGFloat t = (CGFloat)((now - self.reflowStartTime) / MAX(0.001, self.reflowDuration));
            rect = LCOSRectLerp(placement.reflowFromRect, rect, LCOSEaseInOutCubic(t));
        } else if (self.deckSettleActive && placement.dragSettleFromRectValid) {
            // 手势松手：从释放瞬间的视觉矩形 0.35s easeOut 混合到目标槽位，避免压缩跳变。
            CGFloat t = (CGFloat)((now - self.deckSettleStartTime) / MAX(0.001, self.deckSettleDuration));
            rect = LCOSRectLerp(placement.dragSettleFromRect, rect, LCOSEaseOutCubic(t));
        }
        placement.cardRect = rect;
        if (CGRectIsEmpty(rect)) continue;
        [self renderCard:placement index:index delta:delta rect:rect now:now];
    }
    [CATransaction commit];
    [self recordDragGeometryAtTime:now];
    self.needsRender = NO;
    [self logCardGeometryIfNeeded];
}

- (void)renderCard:(LCOSCardPlacement *)placement index:(NSUInteger)index delta:(CGFloat)delta rect:(CGRect)rect now:(CFTimeInterval)now {
    (void)index;
    UIView *task = placement.task;
    if (!task.superview || CGRectIsEmpty(rect)) return;
    CGSize source = [self fullscreenSizeForTask:task];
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
    } else if (self.deckSettleActive && placement.dragSettleFromRectValid) {
        CGFloat t = (CGFloat)((now - self.deckSettleStartTime) / MAX(0.001, self.deckSettleDuration));
        alpha = placement.dragSettleFromAlpha + (finalAlpha - placement.dragSettleFromAlpha) * LCOSEaseOutCubic(t);
    }
    CGFloat entryEased = 1.0;
    if (placement.entryActive) {
        CGFloat progress = 0.0;
        if (placement.entryStartTime > 0) {
            progress = (CGFloat)((now - placement.entryStartTime) /
                                 MAX(0.001, placement.entryDuration));
        }
        progress = MAX(0.0, MIN(1.0, progress));
        entryEased = 1.0 - pow(1.0 - progress, 3.0);
        center = CGPointMake(placement.entryStartCenter.x + (finalCenter.x - placement.entryStartCenter.x) * entryEased,
                             placement.entryStartCenter.y + (finalCenter.y - placement.entryStartCenter.y) * entryEased);
        scale = placement.entryStartScale + (finalScale - placement.entryStartScale) * entryEased;
        alpha = placement.entryStartAlpha + (finalAlpha - placement.entryStartAlpha) * entryEased;
    }
    if (placement.closedAway) {
        alpha = 0.0;
        center.y = finalCenter.y + placement.closedOffsetY;
    } else if (placement == self.draggedPlacement && fabs(placement.dragOffsetY) > 0.001) {
        center.y += placement.dragOffsetY;
    }
    if (self.closingActive && placement == self.closingPlacement) alpha *= placement.closeAlpha;
    if (!isfinite(scale) || scale < 0.02) return;
    CATransform3D transform = CATransform3DMakeScale(scale, scale, 1.0);
    task.layer.transform = transform;
    task.layer.position = center;
    task.layer.cornerRadius = [self cardRadiusForScale:scale];
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.layer.zPosition = 30.0 + delta;
    task.layer.opacity = MAX(0.0, MIN(1.0, alpha));
    // 后台里卡片就是应用本身：每次布局都重申一次只读，不让别处的修复闭包改回来。
    task.userInteractionEnabled = NO;

    UIView *shield = placement.shield;
    if (shield.superview) {
        if (!CGRectEqualToRect(shield.layer.bounds, CGRectMake(0, 0, source.width, source.height))) {
            shield.layer.bounds = CGRectMake(0, 0, source.width, source.height);
        }
        shield.layer.position = center;
        shield.layer.transform = transform;
        shield.layer.zPosition = 30.0 + delta + 0.25;
    }

    LCOSCardBadge *label = placement.label;
    if (label) {
        if (!placement.labelLifted && !placement.closedAway) {
            CGRect intersection = CGRectIntersection(rect, self.bounds);
            BOOL onScreen = !CGRectIsNull(intersection) && intersection.size.width > 8.0;
            CGFloat labelAlpha = (onScreen && self.transitionProgress > 0)
                ? [self alphaForDelta:delta rect:rect] : 0.0;
            labelAlpha *= entryEased;
            [self layoutLabelForPlacement:placement rect:rect delta:delta alpha:labelAlpha];
            if (fabs(entryEased - 1.0) > 0.001) {
                CGPoint offset = CGPointMake(center.x - finalCenter.x, center.y - finalCenter.y);
                label.layer.position = CGPointMake(label.layer.position.x + offset.x, label.layer.position.y + offset.y);
            }
        }
        label.layer.zPosition = 1000.0 + delta;
    }
}

// 判据日志：中心卡的实际矩形/缩放与参考尺寸。稳定布局前 6 条 + 任何异常几何必打，每实例最多 24 条。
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
    [self cancelCardSpring];
    if (self.closingActive) [self cancelClosing];
    self.deckSettleActive = NO;
    [self resetDragVisualState];
    self.reflowActive = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        placement.reflowFromRectValid = NO;
        placement.dragSettleFromRectValid = NO;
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
    // v1.0.204：卡片→全屏的几何变化之前先让客窗口圆角回到显示安全半径（设备默认圆角，本机 62、回退 44）并等回执。
    if (self.onTaskWillPresent) self.onTaskWillPresent(task);
    [self prepareForTaskActivation];
    NSUInteger focusIndex = [self.placements indexOfObject:placement];
    if (focusIndex == NSNotFound) return;
    CGPoint stageCenter = [self convertPoint:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds))
                                      toView:task.superview];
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
        CGFloat startAlpha = itemTask.layer.opacity;
        if (!isfinite(startAlpha)) startAlpha = 1.0;
        item.activating = YES;
        item.activateFromCenter = startCenter;
        item.activateFromScale = startScale;
        item.activateFromAlpha = startAlpha;
        if (item == placement) {
            item.activationSlideOut = NO;
            item.activateToCenter = stageCenter;
            item.activateToScale = 1.0;
            item.activateToAlpha = 1.0;
            itemTask.layer.zPosition = 100.0;
        } else {
            item.activationSlideOut = YES;
            CGFloat direction = delta < 0 ? -1.0 : 1.0;
            CGFloat travel = itemTask.superview.bounds.size.width * (1.05 + 0.10 * fabs((double)delta));
            item.activateToCenter = CGPointMake(startCenter.x + direction * travel, startCenter.y);
            item.activateToScale = startScale * 1.45;
            item.activateToAlpha = 0.0;
            itemTask.layer.zPosition = direction > 0 ? (120.0 + (CGFloat)delta) : (30.0 + (CGFloat)delta);
            if (item.label) item.label.layer.opacity = 0.0;
        }
    }
    [CATransaction commit];
    self.activationFocus = placement;
    self.activationStartTime = CACurrentMediaTime();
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
    [self resetDragVisualState];
    self.reflowActive = YES;
    self.reflowStartTime = CACurrentMediaTime();
    self.reflowDuration = 0.40;
    self.deckPos = (CGFloat)newFocus;
    self.compactness = targetCompact;
    for (LCOSCardPlacement *other in self.placements) {
        other.dragSettleFromRectValid = NO;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG remove card animated remain=%lu focus=%ld pose=%@ removed=%lu toCompact=%.2f",
        (unsigned long)self.placements.count, (long)newFocus,
        [self poseName], (unsigned long)index, targetCompact]];
    // 被删掉的那张恢复宿主接手前的几何与交互，交给宿主自己收尾。
    [self restoreTaskToCanonical:task placement:placement];
    [self startMotion];
}

#pragma mark - 进场与退场

- (void)prepareSlideInForPlacement:(LCOSCardPlacement *)placement index:(NSUInteger)index atTime:(CFTimeInterval)now {
    UIView *task = placement.task;
    if (!task.superview) return;
    CGFloat delta = (CGFloat)index - (CGFloat)self.deckPos;
    CGRect finalRect = [self displayRectForIndex:index];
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

- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius {
    (void)rect;
    (void)radius;
    LCOSCardPlacement *entry = [self placementForTask:task];
    if (!entry || !task.superview) {
        if (self.entryTask == task) self.entryTask = nil;
        return;
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (entry.entryActive) {
        entry.entryStartTime = now;
    } else {
        CGFloat startScale = task.layer.transform.m11;
        entry.entryActive = YES;
        entry.entryStartCenter = task.layer.position;
        entry.entryStartScale = (isfinite(startScale) && startScale > 0.02) ? MIN(startScale, 1.2) : 1.0;
        entry.entryStartAlpha = isfinite(task.layer.opacity) ? MAX(0.0, MIN(1.0, task.layer.opacity)) : 1.0;
        entry.entryDuration = 0.40;
        entry.entryStartTime = now;
    }
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        if (placement == entry) continue;
        [self prepareSlideInForPlacement:placement index:index atTime:now];
    }
    self.entryTask = nil;
    [self renderCards];
    [self startMotion];
}

- (void)animateDeckEntryFromLeft {
    if (self.placements.count == 0) return;
    [self renderCards];
    CFTimeInterval now = CACurrentMediaTime();
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        [self prepareSlideInForPlacement:self.placements[index] index:index atTime:now];
    }
    [self startMotion];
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
    self.deckOverscrollX = 0.0;
    // 先按当前补位/松手混合位置渲染并快照退场起点，再清混合标志，避免退场起手 snap。
    [self renderCards];
    self.deckSettleActive = NO;
    [self resetDragVisualState];
    self.reflowActive = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        placement.reflowFromRectValid = NO;
        placement.dragSettleFromRectValid = NO;
    }
    NSTimeInterval longest = 0.20;
    CFTimeInterval now = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        UIView *card = placement.task;
        if (!card || !card.superview) continue;
        NSInteger delta = (NSInteger)index - (NSInteger)self.focusIndex;
        // 只有 1–4 号这四张左移出屏；更左/更右的卡停在原地直接透明。
        if (delta < -2 || delta > 1) {
            card.layer.opacity = 0.0;
            placement.label.layer.opacity = 0.0;
            placement.exitMoving = NO;
            continue;
        }
        CGFloat speed = [self speedFactorForDelta:delta];
        NSTimeInterval duration = MIN(0.45, 0.34 / MAX(0.2, speed));
        longest = MAX(longest, duration);
        placement.exitMoving = YES;
        placement.exitFromCenter = card.layer.position;
        placement.exitFromAlpha = card.layer.opacity;
        placement.exitDuration = duration;
        if (placement.label) {
            placement.exitFromLabelCenter = placement.label.layer.position;
            placement.exitFromLabelAlpha = placement.label.layer.opacity;
        }
    }
    [CATransaction commit];
    // 第一帧就通知外面：桌面页从现在开始 90% → 100%，和卡片同步。
    if (self.onExitBegan) self.onExitBegan(0.45);
    self.exiting = YES;
    self.presentingTask = YES;
    self.exitFadeMode = NO;
    self.exitStartTime = now;
    self.exitLongestDuration = longest;
    self.exitCompletion = [completion copy];
    self.exitCompletionCalled = NO;
    [self startMotion];
}

// 统一退场：卡片和背景一起淡出，不再瞬间消失。点空白、上滑退出最后一个应用、后台右滑回桌面都走这里。
- (void)fadeOutBackgroundWithCompletion:(void (^)(void))completion {
    if (self.exiting) {
        if (completion) completion();
        return;
    }
    [self finishEntryImmediately];
    [self cancelCardSpring];
    if (self.closingActive) [self cancelClosing];
    [self resetActiveTouchWithoutAnimation];
    self.deckOverscrollX = 0.0;
    // 先按当前补位/松手混合位置渲染并快照退场起点，再清混合标志，避免退场起手 snap。
    [self renderCards];
    self.deckSettleActive = NO;
    [self resetDragVisualState];
    self.reflowActive = NO;
    for (LCOSCardPlacement *placement in self.placements) {
        placement.reflowFromRectValid = NO;
        placement.dragSettleFromRectValid = NO;
    }
    CFTimeInterval now = CACurrentMediaTime();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (LCOSCardPlacement *placement in self.placements) {
        placement.exitMoving = YES;
        placement.exitFromAlpha = placement.task.layer.opacity;
        placement.exitFromLabelAlpha = placement.label ? placement.label.layer.opacity : 0.0;
        placement.exitDuration = 0.30;
    }
    [CATransaction commit];
    if (self.onExitBegan) self.onExitBegan(0.30);
    self.exiting = YES;
    self.presentingTask = YES;
    self.exitFadeMode = YES;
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
- (void)performTapOnPlacement:(LCOSCardPlacement *)placement atPoint:(CGPoint)point bridge:(BOOL)bridge {
    if (self.exiting || self.presentingTask) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG tap x=%.0f y=%.0f card=%d source=%@ t=%.3f",
        point.x, point.y, placement ? 1 : 0, bridge ? @"bridge" : @"host", CACurrentMediaTime()]];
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

#pragma mark - 宿主裸触摸（屏幕坐标）

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.touchActive) return; // 单指：已有触摸活动时忽略第二根/第二路
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseBegan point:point time:stamp
                    bridge:NO hash:0 bridgePlacement:nil localU:0.0 localV:0.0];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.touchFromBridge) return;
    if (!self.touchActive && !self.ignoreTouch) return;
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseMoved point:point time:stamp
                    bridge:NO hash:0 bridgePlacement:nil localU:0.0 localV:0.0];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.touchFromBridge) return;
    if (!self.touchActive && !self.ignoreTouch) return;
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseEnded point:point time:stamp
                    bridge:NO hash:0 bridgePlacement:nil localU:0.0 localV:0.0];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.touchFromBridge) return;
    if (!self.touchActive && !self.ignoreTouch) return;
    UITouch *touch = touches.anyObject;
    if (!touch) return;
    CGPoint point = [touch locationInView:self];
    CFTimeInterval stamp = touch.timestamp > 0 ? touch.timestamp : CACurrentMediaTime();
    [self ingestTouchPhase:LCOSBackgroundTouchPhaseCancelled point:point time:stamp
                    bridge:NO hash:0 bridgePlacement:nil localU:0.0 localV:0.0];
}

#pragma mark - 触摸桥：按帧批处理 + 绝对位移测量

- (LCOSCardPlacement *)placementForHash:(uint32_t)hash {
    if (hash == 0) return nil;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.appHash == 0 && placement.task.superview) {
            // 应用索引晚到（后台刚展示的 0.35s 内）时按需补算，避免第一笔桥触摸找不到来源卡片。
            placement.appHash = [self appHashForTask:placement.task];
        }
        if (placement.appHash == hash && placement.task.superview) return placement;
    }
    return nil;
}

// v1.0.218：一帧 drain 出来的桥记录先全部收进 batch；批内 Moved 只记最后一条 local，
// 帧尾/Ended 提交一次。位移由 commitBridgeDragForFrame 绝对测量。
- (void)ingestBridgeBatch:(NSArray<NSDictionary *> *)batch {
    if (batch.count == 0) return;
    for (NSDictionary *record in batch) {
        if (!self.window || self.exiting || self.presentingTask) return;
        LCOSBackgroundTouchPhase phase = (LCOSBackgroundTouchPhase)[record[@"phase"] integerValue];
        uint32_t hash = [record[@"hash"] unsignedIntValue];
        CGFloat u = [record[@"u"] doubleValue];
        CGFloat v = [record[@"v"] doubleValue];
        CFTimeInterval time = [record[@"time"] doubleValue];
        if (phase != LCOSBackgroundTouchPhaseBegan && !self.touchActive && !self.ignoreTouch) {
            if (self.staleLogCount < 12) {
                self.staleLogCount += 1;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"BG bridge stale phase=%ld hash=%u t=%.3f",
                    (long)phase, hash, CACurrentMediaTime()]];
            }
            continue;
        }
        if (self.touchActive && !self.touchFromBridge) continue;
        LCOSCardPlacement *source = nil;
        if (phase == LCOSBackgroundTouchPhaseBegan) {
            source = [self placementForHash:hash];
            if (!source || !source.task.superview) {
                if (self.staleLogCount < 12) {
                    self.staleLogCount += 1;
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"BG bridge unmapped hash=%u local=(%.3f,%.3f) t=%.3f",
                        hash, u, v, CACurrentMediaTime()]];
                }
                continue;
            }
        }
        [self ingestTouchPhase:phase point:CGPointZero time:time bridge:YES hash:hash
               bridgePlacement:source localU:u localV:v];
    }
    if (self.touchActive && self.touchFromBridge && self.axisLocked && self.bridgePendingMove) {
        [self commitBridgeDragForFrameWithLocalU:self.bridgePendingU localV:self.bridgePendingV
                                       eventTime:self.bridgePendingTime predict:YES];
    }
}

// 统一输入：桥批内只存最后一条 local、帧级提交；宿主裸触摸直接用屏幕坐标位移。
// 两条来源共用同一套位移/速度/落点，桥的位移用“自己的位移历史 + local 误差”绝对测量，不做误差积分。
- (void)ingestTouchPhase:(LCOSBackgroundTouchPhase)phase
                   point:(CGPoint)point
                    time:(CFTimeInterval)time
                  bridge:(BOOL)bridge
                    hash:(uint32_t)hash
         bridgePlacement:(LCOSCardPlacement *)bridgePlacement
                  localU:(CGFloat)localU
                  localV:(CGFloat)localV {
    if (!self.window) return;
    if (self.exiting || self.presentingTask) return;
    CFTimeInterval stamp = time > 0 ? time : CACurrentMediaTime();
    if (self.ignoreTouch) {
        if (phase == LCOSBackgroundTouchPhaseBegan) {
            self.ignoreTouch = NO;
            self.touchActive = NO;
        } else {
            if (self.touchFromBridge != bridge) return;
            if (phase == LCOSBackgroundTouchPhaseEnded || phase == LCOSBackgroundTouchPhaseCancelled) {
                self.ignoreTouch = NO;
                self.touchActive = NO;
            }
            return;
        }
    }
    if (phase == LCOSBackgroundTouchPhaseBegan) {
        if (self.touchActive) {
            if (self.touchFromBridge != bridge) {
                if (self.sourceMismatchLogCount < 12) {
                    self.sourceMismatchLogCount += 1;
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"BG touch ignored source mismatch active=%@ new=%@ t=%.3f",
                        self.touchFromBridge ? @"bridge" : @"host", bridge ? @"bridge" : @"host",
                        CACurrentMediaTime()]];
                }
                return;
            }
            [self resetActiveTouchWithoutAnimation];
        }
        if ([self rejectsSettlingInput]) {
            self.ignoreTouch = YES;
            self.touchActive = NO;
            self.touchFromBridge = bridge;
            return;
        }
        // 手指落下：先把进场/回弹/收起收掉；松手过渡直接落到目标槽位，避免从半程状态起手。
        [self finishEntryImmediately];
        [self cancelCardSpring];
        if (self.closingActive || self.closingPlacement) [self cancelClosing];
        if (self.deckSettleActive) [self clearDeckSettleState];
        [self resetDragVisualState];
        self.bridgePendingMove = NO;
        self.bridgePendingTime = 0.0;
        self.trackFingerX = 0.0;
        self.trackFingerY = 0.0;
        self.gestureTrackLogCount = 0;
        self.touchStartU = [self currentDeckU];
        self.touchActive = YES;
        self.touchFromBridge = bridge;
        self.ignoreTouch = NO;
        self.axisLocked = NO;
        self.draggedPlacement = nil;
        self.activeTouchCard = bridge ? bridgePlacement : [self placementAtPoint:point];
        self.anchorIndexValid = NO;
        self.anchorStartRect = CGRectZero;
        self.anchorWidth = 0.0;
        self.anchorHeight = 0.0;
        self.anchorStartDelta = 0.0;
        self.anchorLocalU = localU;
        self.anchorLocalV = localV;
        if (self.activeTouchCard) {
            NSUInteger index = [self indexOfPlacement:self.activeTouchCard];
            if (index != NSNotFound) {
                self.anchorIndex = index;
                self.anchorIndexValid = YES;
            }
        }
        if (!self.anchorIndexValid && self.placements.count > 0) {
            // 宿主按在空白处：用当前焦点卡作整排参考（空白竖滑也拖这张焦点卡）。
            NSInteger ref = (NSInteger)lround(self.touchStartU);
            self.anchorIndex = (NSUInteger)MAX(0, MIN((NSInteger)self.placements.count - 1, ref));
            self.anchorIndexValid = YES;
        }
        CGPoint finger = point;
        if (self.anchorIndexValid) {
            CGRect rect = [self displayRectForIndex:self.anchorIndex];
            if (!CGRectIsEmpty(rect)) {
                self.anchorStartRect = rect;
                self.anchorWidth = rect.size.width;
                self.anchorHeight = rect.size.height;
                self.anchorStartDelta = (CGFloat)self.anchorIndex - self.deckPos;
                if (bridge) {
                    finger = CGPointMake(rect.origin.x + localU * rect.size.width,
                                         rect.origin.y + localV * rect.size.height);
                }
            }
        }
        if (bridge) {
            if (!self.anchorIndexValid) {
                self.touchActive = NO;
                self.touchFromBridge = NO;
                return;
            }
            self.touchStartTime = CACurrentMediaTime();
        } else {
            self.touchStartTime = stamp;
        }
        self.touchOrigin = finger;
        [self clearSamples];
        [self recordSample:CGPointZero time:stamp];
        if (self.inputLogCount < 80) {
            self.inputLogCount += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG touch begin source=%@ x=%.0f y=%.0f card=%d hash=%u anchor=(%.2f,%.2f) page=%.2f t=%.3f",
                bridge ? @"bridge" : @"host", finger.x, finger.y,
                self.activeTouchCard ? 1 : 0, hash, localU, localV, self.touchStartU, CACurrentMediaTime()]];
        }
        [self requestRender];
        return;
    }
    // 非 Began：来源必须与当前活动触摸一致，否则丢弃迟到/跨源事件。
    if (self.touchActive && self.touchFromBridge != bridge) return;
    if (!self.touchActive && !self.ignoreTouch) return;
    CGFloat dx = 0.0, dy = 0.0;
    if (bridge) {
        if (!self.anchorIndexValid || self.anchorIndex >= self.placements.count) return;
        CGPoint disp = [self bridgeLocalDisplacementU:localU v:localV];
        dx = disp.x;
        dy = disp.y;
    } else {
        dx = point.x - self.touchOrigin.x;
        dy = point.y - self.touchOrigin.y;
    }
    if (phase == LCOSBackgroundTouchPhaseMoved) {
        if (!self.touchActive) return;
        CFTimeInterval hostNow = CACurrentMediaTime();
        if (!self.axisLocked) {
            if (MAX(fabs(dx), fabs(dy)) < 6.0) return;
            if (![self lockAxisWithDX:dx dy:dy time:hostNow strict:YES]) return;
        }
        if (bridge) {
            // 批内只记最后一条 local；本帧不移动卡片、不记速度样本，等批尾/Ended 一次提交。
            self.bridgePendingMove = YES;
            self.bridgePendingU = localU;
            self.bridgePendingV = localV;
            self.bridgePendingTime = stamp;
        } else {
            self.trackFingerX = dx;
            self.trackFingerY = dy;
            self.measuredFingerX = dx;
            self.measuredFingerY = dy;
            [self applyTrackedFingerToCards];
            [self recordSample:CGPointMake(dx, dy) time:stamp];
            [self requestRender];
        }
        return;
    }
    // Ended / Cancelled
    if (!self.touchActive) {
        if (self.staleLogCount < 12) {
            self.staleLogCount += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG touch stale phase=%@ source=%@ t=%.3f",
                phase == LCOSBackgroundTouchPhaseEnded ? @"ended" : @"cancelled",
                bridge ? @"bridge" : @"host", CACurrentMediaTime()]];
        }
        return;
    }
    BOOL cancelled = (phase == LCOSBackgroundTouchPhaseCancelled);
    if (cancelled && !self.axisLocked) {
        self.touchActive = NO;
        self.ignoreTouch = NO;
        self.touchFromBridge = NO;
        self.activeTouchCard = nil;
        self.anchorIndexValid = NO;
        self.bridgePendingMove = NO;
        [self resetDragVisualState];
        [self clearSamples];
        [self requestRender];
        return;
    }
    // 已锁轴的桥手势先用 Ended 的 local 做一次最终实测（不预测）；否则卡已跟随手指，local 相对锚点≈0，会被误判成点击。
    BOOL endedCommitted = NO;
    if (bridge && self.axisLocked && !cancelled) {
        [self commitBridgeDragForFrameWithLocalU:localU localV:localV eventTime:stamp predict:NO];
        endedCommitted = YES;
    }
    CGFloat actualDx = dx;
    CGFloat actualDy = dy;
    if (bridge && self.axisLocked) {
        actualDx = self.measuredFingerX;
        actualDy = self.measuredFingerY;
    }
    CFTimeInterval hostNow = CACurrentMediaTime();
    if (!cancelled && hypot(actualDx, actualDy) < 8.0 && (hostNow - self.touchStartTime) < 0.5) {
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
        self.touchFromBridge = NO;
        self.axisLocked = NO;
        self.activeTouchCard = nil;
        self.anchorIndexValid = NO;
        self.bridgePendingMove = NO;
        self.trackFingerX = 0.0;
        self.trackFingerY = 0.0;
        [self resetDragVisualState];
        [self clearSamples];
        [self requestRender];
        [self performTapOnPlacement:tapCard atPoint:self.touchOrigin bridge:bridge];
        return;
    }
    if (!self.axisLocked) {
        if (MAX(fabs(actualDx), fabs(actualDy)) >= 4.0) {
            [self lockAxisWithDX:actualDx dy:actualDy time:hostNow strict:NO];
        }
    }
    if (bridge) {
        if (self.axisLocked && !cancelled && !endedCommitted) {
            // 锁轴发生在 Ended（此前 Moved 未过阈值）：用最终 local 实测一次。
            [self commitBridgeDragForFrameWithLocalU:localU localV:localV eventTime:stamp predict:NO];
            actualDx = self.measuredFingerX;
            actualDy = self.measuredFingerY;
        }
    } else if (self.axisLocked) {
        self.trackFingerX = actualDx;
        self.trackFingerY = actualDy;
        self.measuredFingerX = actualDx;
        self.measuredFingerY = actualDy;
        [self applyTrackedFingerToCards];
        [self recordSample:CGPointMake(actualDx, actualDy) time:stamp];
    }
    CGPoint finalDisp = CGPointMake(self.measuredFingerX, self.measuredFingerY);
    CGPoint velocity = cancelled ? CGPointZero : [self velocityToPoint:finalDisp time:stamp];
    NSUInteger sampleCount = self.samplePoints.count;
    CGFloat logDx = self.trackFingerX;
    CGFloat logDy = self.trackFingerY;
    if (bridge && self.axisLocked && !cancelled) {
        logDx = self.measuredFingerX;
        logDy = self.measuredFingerY;
    }
    if (self.gestureEndLogCount < 80) {
        self.gestureEndLogCount += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG gesture end source=%@ trans=(%.0f,%.0f) D=(%.0f,%.0f) samples=%lu v=(%.0f,%.0f) anchorErr=(%.2f,%.2f) page=%.2f over=%.0f cancelled=%d t=%.3f",
            bridge ? @"bridge" : @"host", logDx, logDy, self.measuredFingerX, self.measuredFingerY,
            (unsigned long)sampleCount, velocity.x, velocity.y,
            bridge ? localU - self.anchorLocalU : 0.0,
            bridge ? localV - self.anchorLocalV : 0.0, [self currentDeckU], self.deckOverscrollX,
            cancelled ? 1 : 0, CACurrentMediaTime()]];
    }
    LCOSCardPlacement *placement = self.draggedPlacement;
    BOOL deck = self.axisLocked && self.deckDragging;
    BOOL verticalCard = (placement != nil) && !deck;
    self.axisLocked = NO;
    self.touchActive = NO;
    self.ignoreTouch = NO;
    self.touchFromBridge = NO;
    self.activeTouchCard = nil;
    self.anchorIndexValid = NO;
    self.bridgePendingMove = NO;
    if (!deck) {
        self.trackFingerX = 0.0;
        self.trackFingerY = 0.0;
    }
    [self clearSamples];
    [self clearDragGeometryHistory];
    self.predictedExtraX = 0.0;
    self.predictedExtraY = 0.0;
    if (deck) {
        [self settleDeckWithVelocity:velocity samples:sampleCount];
    } else if (verticalCard) {
        CGFloat velocityY = velocity.y;
        BOOL remove = !cancelled && (logDy < -100 || velocityY < -800);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"BG card drag y=%.0f v=%.0f samples=%lu remove=%d",
            logDy, velocityY, (unsigned long)sampleCount, remove ? 1 : 0]];
        if (remove) {
            [self beginClosingPlacement:placement];
        } else if (fabs(placement.dragOffsetY) <= 0.001) {
            placement.dragOffsetY = 0;
            placement.labelLifted = NO;
            self.draggedPlacement = nil;
            [self scheduleLabelRestoreForPlacement:placement];
        } else {
            self.cardSpringActive = YES;
            self.cardSpringStartTime = CACurrentMediaTime();
            self.cardSpringFromY = placement.dragOffsetY;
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
    self.measuredFingerX = 0.0;
    self.measuredFingerY = 0.0;
    self.predictedExtraX = 0.0;
    self.predictedExtraY = 0.0;
    self.lastMeasuredTime = 0.0;
    self.lastBridgeCommitTime = 0.0;
    self.bridgePendingMove = NO;
    [self clearDragGeometryHistory];
    if (horizontal) {
        BOOL canLift = (self.touchFromBridge && self.anchorIndexValid &&
                        self.anchorIndex < self.placements.count);
        CGRect anchorRect = CGRectZero;
        if (canLift) {
            anchorRect = [self displayRectForIndex:self.anchorIndex];
            if (CGRectIsEmpty(anchorRect)) canLift = NO;
        }
        self.deckDragging = YES;
        self.draggedPlacement = nil;
        self.anchorLiftActive = canLift;
        if (canLift) {
            self.anchorStartRect = anchorRect;
            self.anchorWidth = anchorRect.size.width;
            self.anchorHeight = anchorRect.size.height;
            self.anchorStartDelta = (CGFloat)self.anchorIndex - self.deckPos;
        }
        self.deckOverscrollX = 0.0;
        self.overscrollActive = NO;
    } else {
        self.deckDragging = NO;
        self.anchorLiftActive = NO;
        LCOSCardPlacement *placement = self.activeTouchCard;
        if (!placement && self.placements.count > 0) {
            NSUInteger focus = MIN(self.focusIndex, self.placements.count - 1);
            placement = self.placements[focus];
        }
        if (placement) {
            self.draggedPlacement = placement;
            placement.dragOffsetY = 0;
            placement.labelLifted = YES;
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
    if (count <= 1) {
        targetPage = 0.0;
        targetCompact = 0.0;
    } else if (leftOverscroll) {
        // 最左端继续右拉：橡皮筋回端点（两张态即 8,9）。
        targetPage = 0.0;
        targetCompact = 0.0;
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
    self.deckDragging = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG deck settle pageStart=%.2f page=%.2f targetFloat=%.2f targetPage=%.2f toCompact=%.2f fold=%.2f v=%.0f samples=%lu count=%lu pose=%@ over=%.0f leftOver=%d rightOver=%d t=%.3f",
        self.touchStartU, page, targetFloat, targetPage, targetCompact, foldProgress, velocity.x,
        (unsigned long)samples, (unsigned long)count, [self poseName], self.deckOverscrollX,
        leftOverscroll ? 1 : 0, inFold ? 1 : 0, CACurrentMediaTime()]];
    [self beginDeckSettleToPage:targetPage compactness:targetCompact];
}

- (void)beginClosingPlacement:(LCOSCardPlacement *)placement {
    self.closingActive = YES;
    self.closingPlacement = placement;
    self.closingStartTime = CACurrentMediaTime();
    self.closingStartOffset = placement.dragOffsetY;
    self.closingTargetOffset = placement.dragOffsetY - 140.0;
    placement.closeAlpha = 1.0;
    placement.closedAway = NO;
    self.draggedPlacement = placement;
    [self startMotion];
}

// 松手/收尾取消后标签淡回：先让本次渲染把 label 模型值写好，再从 0 淡回目标值。
- (void)scheduleLabelRestoreForPlacement:(LCOSCardPlacement *)placement {
    if (!placement) return;
    if (self.batchingInput || self.presentingTask) {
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
