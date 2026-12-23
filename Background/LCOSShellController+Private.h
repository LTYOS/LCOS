#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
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
/// 起手时被关掉交互的任务窗口。dwell 把后台拉起来的那根手指还在按着，
/// 起手就关窗，尾巴落不到应用上；后台呈现前先恢复，再由触摸幕统一接管。
@property (nonatomic, weak) UIWindow *edgeBlockedTaskWindow;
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
/// 这一段已经走过的时间（= 现在 - 点击时刻），和卡在 CA 里走的是同一面墙钟。
@property (nonatomic, assign) CFTimeInterval appearanceElapsed;
/// 真正画过的帧数（判据日志用：0 表示一帧都没播）。
@property (nonatomic, assign) NSUInteger appearanceTickCount;
/// 这一段的帧间隔判据：最差单帧间隔，以及超过 20ms（丢了至少一帧）的帧数。
/// 收尾时一起写日志——只有它能把"系统把显示链接按在 60Hz"和"主线程没跟上"分开。
@property (nonatomic, assign) CFTimeInterval appearanceWorstGap;
@property (nonatomic, assign) NSUInteger appearanceSlowFrames;
/// 上一帧的路径进度。只用来防回退（浮点抖动），不再做单帧封顶。
@property (nonatomic, assign) CGFloat appearanceLastEased;
/// 这一次是"等不到首帧"的兜底：从 0.92 居中快速淡入（0.18 秒），
/// 不再把一张白纸从图标位置放大。
@property (nonatomic, assign) BOOL appearanceFastFallback;
/// 连续几帧任务不在父视图上。宿主偶尔会短暂摘下任务，不能因此把动画当场收尾。
@property (nonatomic, assign) NSUInteger appearanceDetachedCount;
@property (nonatomic, assign) CGPoint appearanceFromCenter;
@property (nonatomic, assign) CGPoint appearanceToCenter;
@property (nonatomic, assign) CGFloat appearanceFromScale;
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
/// 点击那一刻到接管时刻的秒数（= 占位卡已经走过的时间）。显示链接用它把计时基准
/// 挪到点击那一刻：热启动不再从自己的第一帧重播 0.34 秒，冷启动接管时卡已到全屏
/// 就直接落在全屏。没有点击卡（兜底）时为 0。
@property (nonatomic, assign) CFTimeInterval appearanceTapElapsed;
/// 交接的绝对锚 = 卡那条 CA 时间轴的 0 点（交接时从卡上抄来的 animationBeginTime）。
/// 显示链接拿它当基准：第一帧比交接晚多少，算出来都是同一条轴上的一格。
/// 0 = 没有点击卡，只能从第一帧起算（居中兜底那条路）。
@property (nonatomic, assign) CFTimeInterval appearanceAnchor;
/// 交接那一刻（判据：首帧比交接晚了多少；以及第一帧写模型时 CA 呈现值差多少）。
@property (nonatomic, assign) CFTimeInterval appearanceHandoffAt;
/// 壳还没接过卡的 CA 关键帧：第一帧要在同一事务里撤帧 + 写模型。
@property (nonatomic, assign) BOOL appearanceHandoffPending;
/// 热启动"卡内画面透明度"判据只记一次。
@property (nonatomic, assign) BOOL appearanceLiveLogged;
/// 揭卡前几何不对时 re-assert 过一次没有（只修一次，修不动也照常揭卡）。
@property (nonatomic, assign) BOOL appearanceGeometryRetried;
/// 首帧已经到了、但呈现标记还没到 94%：先记下来，到 94% 后由 appearanceTick
/// 重放揭盖检查（真正揭盖仍要求 task presentationLayer 全屏）。
/// v1.0.197 起真正被 poll 写入；旧代码只清不置，属于死状态。
@property (nonatomic, assign) BOOL appearancePendingReveal;
/// 热启动卡内画面透明度的计时起点（第一次 appearanceTick 时刻）：不跟着点击前
/// 已流逝的时间跑，避免卡还没上屏 alpha 就已经到 1。
@property (nonatomic, assign) CFTimeInterval appearanceLiveAlphaStartTime;
/// 等首帧超过 2 秒但还没到时只告警一次，不撤卡。
@property (nonatomic, assign) BOOL appearanceFirstFrameWarned;
/// 开始等首帧的时刻（2s 告警 / 5s 无首帧兜底 / 8s 绝对清理的基准）。
@property (nonatomic, assign) CFTimeInterval appearanceAwaitStartedAt;
/// v1.0.197 呈现门禁状态：落地前逐帧读 cover 呈现标记的 presentationLayer.opacity，
/// 模型进度不能超过实际呈现进度；呈现追平并连续两帧确认后才落地。
@property (nonatomic, assign) CFTimeInterval appearancePresentationGateStart;
@property (nonatomic, assign) NSUInteger appearancePresentationFullTicks;
@property (nonatomic, assign) BOOL appearancePresentationGateHoldLogged;
@property (nonatomic, assign) CFTimeInterval appearancePresentationLagAtModelEnd;
@property (nonatomic, assign) BOOL appearancePresentationGateTimedOut;
/// 揭卡呈现门禁的重试截止时刻（0 = 没在重试）：不只看模型几何，还要看任务
/// presentationLayer 的视觉几何真的到了全屏（模型全屏但屏幕还在缩放时，早揭卡
/// 就会露出缩放中的画面）。16ms 后再问一次；presentation 标记仍在跑到 94% 之前
/// 不启动 0.40s 倒计时、不超时揭卡，等呈现追平或落地门禁 0.6s 兜底后再走旧逻辑。
/// 独立计时，不复用落地时已清零的 appearanceStartTime。
@property (nonatomic, assign) CFTimeInterval appearanceRevealPresentationUntil;
/// 门禁延后日志的限频时间戳（每 50ms 最多一条，避免 16ms 重试刷屏）。
@property (nonatomic, assign) CFTimeInterval appearanceRevealPresentationLogAt;
/// 16ms 门禁重试链是否已在排队（防止多个调用点各排一条）。
@property (nonatomic, assign) BOOL appearanceRevealRetryPending;
/// 只读探针（v1.0.191）：每帧采样（仅变化时打印），从起播一直跟到揭示完成；
/// 记录 host/overlay/edge/task 窗口状态、curtain 模型 vs presentation、dock 视图、
/// keyWindow 手势数，并在模型≥.99 而呈现明显更小 / 窗口状态跳变时打 old frame detected。
@property (nonatomic, strong) CADisplayLink *appearanceProbeLink;
@property (nonatomic, assign) CFTimeInterval appearanceProbeStartedAt;
@property (nonatomic, assign) CFTimeInterval appearanceProbeAnchor;
@property (nonatomic, copy) NSString *appearanceProbeLastState;
@property (nonatomic, copy) NSString *appearanceProbeLastWindowState;
@property (nonatomic, assign) BOOL appearanceProbeOldFrameLogged;
/// v1.0.196 屏面旧帧判据（导航条呈现层时间序列）：模型稳定 ≥0.8 时记录呈现层
/// opacity 峰值；呈现值从峰值回落后又跌回低值，说明屏幕重放了先前那一帧。
@property (nonatomic, assign) CGFloat appearanceProbeBarPeakPresented;
@property (nonatomic, assign) BOOL appearanceProbeBarReplayLogged;
@property (nonatomic, assign) NSUInteger appearanceProbeGeneration;
@property (nonatomic, weak) UIView *appearanceProbeTask;
- (void)startAppearanceFinishProbeForTask:(UIView *)task anchor:(CFTimeInterval)anchor;
- (void)sampleAppearanceFinishProbe;
- (void)stopAppearanceFinishProbe;
/// 呈现门禁辅助：cover 呈现标记进度（-1 = 没有合法锚点/兜底卡，走旧逻辑）。
- (CGFloat)appearanceCurtainPresentationProgress;
/// 导航条 presentationLayer 的当前 opacity（-1 = 还没有呈现层）。
- (CGFloat)appearanceBarPresentedAlpha;
/// 导航条按自己的淡入时间轴是否已经该呈现到 ≥0.80（还在合法淡入中就不阻挡落地）。
- (BOOL)appearanceBarPresentationCaughtAt:(CFTimeInterval)now;
- (void)scheduleNativeGeometryLockForTask:(UIView *)task;
/// 这一次 presentTask 的宿主激活已经在别处做过（注册表的 presentTaskIfReady）。
@property (nonatomic, assign) BOOL presentedAfterActivation;
- (void)presentTaskAlreadyActivated:(UIView *)task;
- (void)poseAppearanceForTask:(UIView *)task fromCenter:(CGPoint)center scale:(CGFloat)scale;
/// 出场缩放是否已经到 94%（或已等满 2.5 秒兜底）：首帧到了也要等这一档再揭卡。
- (BOOL)appearanceMorphSettledForTask:(UIView *)task;
/// 占位卡这条路：等宿主首帧戳、安全区与任务几何都落定再揭卡；客进程内容 settled
/// 第二戳只记日志（v1.0.194 起不再当门禁）；2s 无首帧只告警、5s 完全无首帧兜底、8s 绝对清理。
- (void)awaitAppearanceContentForTask:(UIView *)task;
/// 兜底：点击那张卡没接住（超时撤掉/被顶掉）时自己建一张，挂在开场覆盖层里；
/// 覆盖层不可用就不建卡，绝不落回宿主主窗口 root。
- (void)attachAppearanceCurtainForTask:(UIView *)task model:(LCOSAppModel *)model;
/// 接管点击那一刻起播的占位卡：几何抄任务眼前那一格，时间轴由 tick 按墙钟接着走。
- (void)adoptAppearanceCurtain:(LCOSLaunchCurtain *)curtain forTask:(UIView *)task;
/// 首帧戳到、缩放也过了 94%：任务露出来，占位卡/开场覆盖层 0.12 秒淡出后移除。
- (void)revealAppearanceContentForTask:(UIView *)task;
/// 立刻撤掉占位卡（每一段新出场、回桌面、进后台、动画异常收尾都要调）。
- (void)removeAppearanceCurtain;
- (void)pollAppearanceFirstFrameForTask:(UIView *)task deadline:(CFTimeInterval)deadline polls:(NSUInteger)polls;
/// 任务视图是不是已经落成整个父视图（440×956）：揭卡前判一次，防止把 894/62
/// 那一版几何当成"应用画面"露出来（卡片边缘露一条就是它）。
- (BOOL)appearanceTaskGeometryIsFullscreen:(UIView *)task;
/// 任务呈现层（presentationLayer）的视觉几何是不是也已经全屏：模型全屏但屏幕
/// 还在缩放时不能揭卡（揭盖淡出那一刻看到的必须是静止全屏画面）。
- (BOOL)appearanceTaskPresentationIsFullscreen:(UIView *)task;
/// 揭卡判据串：task / 客场景容器的模型与 presentation 缩放、位置、animationKeys。
- (NSString *)appearanceTaskPresentationProbeForTask:(UIView *)task;
/// 揭卡前清掉任务与客场景宿主容器层上的 CA 动画（不递归客应用内部）；
/// normalize 为 YES 时把任务几何归成全屏（只在没有出场显示链接时调用）。
- (void)clearHostAppearanceAnimationsForTask:(UIView *)task normalizeGeometry:(BOOL)normalize;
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
