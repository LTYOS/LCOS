#pragma once

#import <UIKit/UIKit.h>
#import "LCOSShellController.h"
#import "LCOSNavigationBar.h"
#import "LCOSEdgeZone.h"
#import "LCOSBackgroundView.h"
#import "LCOSTaskRegistry.h"

@class LCOSLaunchCurtain;

@interface LCOSShellController ()
@property (nonatomic, assign) BOOL fromLCOS;
@property (nonatomic, assign) BOOL hasActiveTask;
@property (nonatomic, assign) BOOL isBackgroundVisible;
/// 淡出结束后真正的收尾（内部使用）。
- (void)finishHideBackground;
/// 正在淡出收尾：重复调用 hideBackground 不再叠加一次动画。
@property (nonatomic, assign) BOOL hidingBackground;
@property (nonatomic, weak) UIWindow *overlay;
@property (nonatomic, weak) UIView *launcherView;
@property (nonatomic, weak) UIView *navigationZone;
@property (nonatomic, weak) UIView *backgroundView;
@property (nonatomic, strong) LCOSNavigationBar *navigationBar;
@property (nonatomic, strong) UIView *taskStage;
@property (nonatomic, weak) UIView *activeTask;
@property (nonatomic, strong) LCOSBackgroundView *switcher;
/// 这次手势起手时装上背景层的那个任务宿主；取消或退出后台时从这里撤掉。
@property (nonatomic, weak) UIView *edgeBackdropHost;
/// 起手时被关掉交互的任务窗口。dwell 把后台拉起来的那根手指还在按着，
/// 起手就关窗，尾巴落不到应用上；后台呈现前先恢复，再由触摸幕统一接管。
@property (nonatomic, weak) UIWindow *edgeBlockedTaskWindow;
/// 撤掉背景层（取消、回桌面、退出后台）。
- (void)clearEdgeBackdrop;
@property (nonatomic, strong) NSMutableArray<UIVisualEffectView *> *hostBlurViews;
@property (nonatomic, strong) NSTimer *dwellTimer;
@property (nonatomic, assign) BOOL transitionActive;
/// 本次触摸是否还在手指下（Began..Ended）。转场自愈要用它区分"正在滑"和"卡住"。
@property (nonatomic, assign) BOOL edgeGestureActive;
/// 桌面无后台任务时按下边缘：整次手势都不响应。
@property (nonatomic, assign) BOOL edgeRejected;
/// 桌面没有后台任务时的边缘滑动：只缩放桌面页、不打开后台、不出模糊。
@property (nonatomic, assign) BOOL emptyDesktopSwipe;
/// 转场起手时间。超过 1 秒仍没有手势在飞，说明状态卡住了。
@property (nonatomic, assign) NSTimeInterval transitionArmedAt;
@property (nonatomic, assign) BOOL launchingBackground;
/// 这次手势是在后台页起手的。后台右滑回桌面只认这种手势：从应用里起手、
/// 中途被 dwell 带进后台的那一次，抬手不能当成"后台右滑"再关掉后台。
@property (nonatomic, assign) BOOL edgeStartedInBackground;
/// 这次手势已经出了结果（例如中途进入后台）。抬手时只做收尾，不再判第二次。
@property (nonatomic, assign) BOOL edgeGestureConsumed;
@property (nonatomic, assign) BOOL openingSwitcher;
/// 应用跟手缩放的进度：0 = 全屏，1 = 卡片位，1.5 = 卡片大小的 0.25 倍。
- (CGFloat)interactiveProgress;
@property (nonatomic, assign) BOOL dwellReached;
@property (nonatomic, assign) BOOL lastTaskIsBackground;
@property (nonatomic, assign) CGFloat startX;
@property (nonatomic, assign) CGFloat travel;
@property (nonatomic, assign) BOOL standardGuest;
/// 这一次 presentTask 来自后台卡片：任务几何已经在后台页开场前恢复好，
/// 不能再走"冷启动 0.92 → 1.0"的出场动画，否则应用会被放大一下。
@property (nonatomic, assign) BOOL returningFromSwitcher;
@property (nonatomic, assign) CGPoint dwellPoint;
@property (nonatomic, strong) NSMutableDictionary *taskState;
/// 出场放大：显示链接逐帧写几何。协调器、宿主布局、卡片收尾都会在 0.26 秒内写同一个视图，
/// 只有每帧自己重写目标值才不会被顶掉（UIView 动画块被打断就停在最后一帧）。
@property (nonatomic, strong) CADisplayLink *appearanceLink;
@property (nonatomic, weak) UIView *appearanceTask;
@property (nonatomic, assign) CFTimeInterval appearanceStartTime;
/// 上一帧的时刻。主线程被冷启动的工作占满时，用它算出卡顿时长。
@property (nonatomic, assign) CFTimeInterval appearanceLastTick;
/// 动画自己的累计时间（毫秒级累加，单帧封顶），卡顿时慢放而不是跳过一整段。
@property (nonatomic, assign) CFTimeInterval appearanceElapsed;
/// 真正画过的帧数（判据日志用：0 表示一帧都没播）。
@property (nonatomic, assign) NSUInteger appearanceTickCount;
/// 这一段的帧间隔判据：最差单帧间隔，以及超过 20ms（丢了至少一帧）的帧数。
/// 收尾时一起写日志——只有它能把"系统把显示链接按在 60Hz"和"主线程没跟上"分开。
@property (nonatomic, assign) CFTimeInterval appearanceWorstGap;
@property (nonatomic, assign) NSUInteger appearanceSlowFrames;
/// 上一帧的缓出进度 e。单帧步进封顶从这里算，60Hz 下每帧最多推进 0.055。
@property (nonatomic, assign) CGFloat appearanceLastEased;
/// 这一次是"等不到首帧"的兜底：从 0.92 居中快速淡入（0.18 秒），
/// 不再把一张白纸从图标位置放大。
@property (nonatomic, assign) BOOL appearanceFastFallback;
/// 连续几帧任务不在父视图上。宿主偶尔会短暂摘下任务，不能因此把动画当场收尾。
@property (nonatomic, assign) NSUInteger appearanceDetachedCount;
@property (nonatomic, assign) CGPoint appearanceFromCenter;
@property (nonatomic, assign) CGPoint appearanceToCenter;
@property (nonatomic, assign) CGFloat appearanceFromScale;
/// 出场圆角，单位是图层坐标：直接用屏幕物理圆角（≈55pt），整段缩放不再改。
/// 屏幕上的可见半径 = 它 × scale，落地时正好等于屏幕圆角。
@property (nonatomic, assign) CGFloat appearanceFromRadius;
/// 这次出场的目标客进程：圆角通知只发给它。优先 LCDataUUID（客进程 HOME 最后一段），
/// 没有时退回 pid（首帧上报前宿主已知）。bundle id 在 8 个客进程里是同一个值，不能用。
@property (nonatomic, copy) NSString *appearanceGuestIdentifier;
/// 出场动画的代次。每段动画 +1：4 秒兜底 / 1.2 秒看门狗只许收掉自己那一代，
/// 否则上一段动画挂的定时器会把刚起播的新动画当场收尾（真机上"点了没动画"）。
@property (nonatomic, assign) NSUInteger appearanceGeneration;
/// 这次收尾是谁触发的：complete / detached / watchdog / fallback-4s / superseded / task-gone。
@property (nonatomic, copy) NSString *appearanceFinishReason;
/// 冷启动占位卡（应用启动图）。只有"新窗口、还没首帧"那次出场才有：客进程里这时
/// 只有一张白纸，占位卡把 0.4–0.5 秒的客进程启动时间填上，点击当下就有画面在动。
@property (nonatomic, strong) LCOSLaunchCurtain *appearanceCurtainView;
/// 占位卡上场时刻（判据：从它上场到真画面接上用了多久）。
@property (nonatomic, assign) CFTimeInterval appearanceCurtainShownAt;
/// 首帧已经到、真画面开始交叉淡入：此时任务视图可以露，占位卡正在淡出。
@property (nonatomic, assign) BOOL appearanceCurtainRevealed;
/// 占位卡盖着的那个任务（任务退出时用它决定要不要撤卡）。
@property (nonatomic, weak) UIView *appearanceCurtainTask;
/// 点击那一刻占位卡已经走过的缓出进度（0–1）。显示链接第一帧把它 seed 进时间轴，
/// 冷启动的放大就能从"点击后 175ms 该在的位置"无缝接上，不会重新起一次动画。
@property (nonatomic, assign) CGFloat appearanceSeedEased;
/// v1.0.172：这一段出场用了宿主 layer 遮罩（只有拿不到客进程标识、圆角通道发不出去时
/// 才会用）。收尾时只清自己加的那一份，绝不碰客进程自己管的圆角。
@property (nonatomic, assign) BOOL appearanceHostMaskUsed;
/// 首帧已经到了、但缩放还没走完：先记下来，落地那一帧再换画面。
/// 在 85% 的位置把图标卡换成真画面，屏幕上是"半空中换一下、落地又变一下"。
@property (nonatomic, assign) BOOL appearancePendingReveal;
/// 占位卡自己的几何（宿主坐标）：起点是图标那个正方形，终点是任务父视图的整屏矩形。
/// 卡片按"矩形插值"长大（宽高各自线性），不是任务的等比 transform——参考 iOS 26 的卡
/// 在 37% 时是 163×354 而不是 72×157。
@property (nonatomic, assign) CGRect appearanceCurtainFromRect;
@property (nonatomic, assign) CGRect appearanceCurtainToRect;
/// 卡片圆角：图标的 20pt → 屏幕的 62pt，和矩形同一条曲线。
@property (nonatomic, assign) CGFloat appearanceCurtainFromRadius;
@property (nonatomic, assign) CGFloat appearanceCurtainToRadius;
- (void)scheduleNativeGeometryLockForTask:(UIView *)task;
/// 这一次 presentTask 的宿主激活已经在别处做过（注册表的 presentTaskIfReady）。
@property (nonatomic, assign) BOOL presentedAfterActivation;
- (void)presentTaskAlreadyActivated:(UIView *)task;
- (void)poseAppearanceForTask:(UIView *)task fromCenter:(CGPoint)center scale:(CGFloat)scale radius:(CGFloat)radius;
- (void)awaitAppearanceFirstFrameForTask:(UIView *)task;
/// 占位卡这条路：等真画面（首帧戳）到了再交叉淡入，兜底 2 秒。
- (void)awaitAppearanceContentForTask:(UIView *)task;
/// 按图标建占位卡，挂在任务同一父视图、任务的上一层，几何先对齐任务起播态。
- (void)attachAppearanceCurtainForTask:(UIView *)task model:(LCOSAppModel *)model;
/// 接管点击那一刻起播的占位卡：动画从它的进度接着走（overlay 里的卡由 tick 接过来）。
- (void)adoptAppearanceCurtain:(LCOSLaunchCurtain *)curtain
                       forTask:(UIView *)task
                      progress:(CGFloat)progress;
/// 首帧到：任务露出来，占位卡 0.12 秒淡出后移除。
- (void)revealAppearanceContentForTask:(UIView *)task;
/// 立刻撤掉占位卡（每一段新出场、回桌面、进后台、动画异常收尾都要调）。
- (void)removeAppearanceCurtain;
/// 按缓出值摆占位卡：宽高各自插值（正方形图标 → 全屏矩形），圆角 20→62，
/// 图标在前半段淡成黑底。0 = 起播态，1 = 全屏。
- (void)applyAppearanceCurtainGeometryEased:(CGFloat)e;
- (void)pollAppearanceFirstFrameForTask:(UIView *)task deadline:(CFTimeInterval)deadline polls:(NSUInteger)polls;
- (void)beginAppearancePresentationForTask:(UIView *)task contentReady:(BOOL)contentReady;
- (void)startAppearanceLinkForTask:(UIView *)task contentReady:(BOOL)contentReady;
- (void)appearanceTick:(CADisplayLink *)link;
/// 起播后挂 1.2 秒看门狗：显示链接被系统停掉时强制收尾，不留半透明半尺寸。
- (void)armAppearanceWatchdogForTask:(UIView *)task;
- (void)stopAppearanceZoom;
/// 带判据的收尾：reason 写进日志，用来定位"动画只播了几帧就结束"这类异常。
- (void)finishAppearanceZoomWithReason:(NSString *)reason;
/// "Home" 在 LCOS 里就是桌面：任务隐藏后必须重新挂回，否则落点是宿主原生界面。
- (void)restoreLCOShome;
/// 同上，但不立即重算穿透区域：调用方要在同一个 CATransaction 里完成翻面。
- (void)restoreLCOShomeRefreshingInteraction:(BOOL)refresh;
/// 桌面在 LCOS 前台且没有应用在舞台上：此时边缘手势进后台，不是"返回桌面"。
- (BOOL)isDesktopFrontmost;
/// 本 shell 此刻是否拥有前台（桌面、它的应用，或原生界面）。实时求值，不缓存。
- (BOOL)ownsForeground;
/// 导航条可见性：摸到就亮、1.5 秒后淡出。纯视觉，不读转场状态。实现在 +Navigation 里。
- (void)flashNavigationBar;
/// 日志前缀：LCOSShell / NativeShell。
- (NSString *)name;
- (LCOSTaskRegistry *)tasks;
/// 边缘手势与转场（实现在 +Edge）。热区几何不在这里，永远留在 overlay 原位。
- (void)handleEdge:(UIPanGestureRecognizer *)gesture;
- (void)armEdgeTransition;
- (void)updateInteractiveProgress;
- (void)finishTransitionHome:(BOOL)home cancelled:(BOOL)cancelled;
- (void)prepareTaskStage;
- (void)restoreTaskStage;
- (void)resetTransition;
- (void)cancelTransition;
- (void)returnHome;
- (void)scheduleDwellAtPoint:(CGPoint)point;
- (void)cancelDwell;
@end
