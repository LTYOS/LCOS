#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import "LCOSShellController.h"
#import "LCOSNavigationBar.h"
#import "LCOSEdgeZone.h"
#import "LCOSBackgroundView.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLaunchCoordinator.h"

@class LCOSLaunchCurtain;

@interface LCOSShellController () <LCOSLaunchLandingObserver>
@property (nonatomic, assign) BOOL fromLCOS;
@property (nonatomic, assign) BOOL hasActiveTask;
@property (nonatomic, assign) BOOL isBackgroundVisible;
/// 淡出结束后真正的收尾（内部使用）。
- (void)finishHideBackground;
/// 正在淡出收尾：重复调用 hideBackground 不再叠加一次动画。
@property (nonatomic, assign) BOOL hidingBackground;
@property (nonatomic, weak) UIWindow *overlay;
@property (nonatomic, weak) UIView *launcherView;
@property (nonatomic, weak) UIView *backgroundView;
@property (nonatomic, strong) LCOSNavigationBar *navigationBar;
@property (nonatomic, strong) UIView *taskStage;
@property (nonatomic, weak) UIView *activeTask;
@property (nonatomic, strong) LCOSBackgroundView *switcher;
/// 起手时被关掉交互的任务窗口。手势/后台拉起那根手指还在按着时，
/// 起手就关窗，尾巴落不到应用上；后台呈现前先恢复，再由触摸幕统一接管。
@property (nonatomic, weak) UIWindow *edgeBlockedTaskWindow;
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
/// 中途被 showBackground 带进后台的那一次，抬手不能当成"后台右滑"再关掉后台。
@property (nonatomic, assign) BOOL edgeStartedInBackground;
/// 这次手势已经出了结果（例如中途进入后台）。抬手时只做收尾，不再判第二次。
@property (nonatomic, assign) BOOL edgeGestureConsumed;
@property (nonatomic, assign) BOOL openingSwitcher;
/// 应用跟手缩放的进度：0 = 全屏，1 = 卡片位，1.5 = 卡片大小的 0.25 倍。
- (CGFloat)interactiveProgress;
@property (nonatomic, assign) CGFloat travel;
/// 手势接管热出场时的拖动基线（v1.0.199）：S0 = 接管瞬间采样到的 presentation 缩放，
/// p0 = 按两段曲线反解的进度。正常从全屏起手为 1.0 / 0；每次 resetTransition 复位。
@property (nonatomic, assign) CGFloat gestureBaseScale;
@property (nonatomic, assign) CGFloat gestureBaseProgress;
/// 冷启动占位卡未揭盖时起手边缘滑动（v1.0.199）：只记手势与 pending，不写任务/桌面/
/// 窗口几何、不碰 appearance 与回调 token；仍按住期间揭盖/兜底露出都按正常出场继续。
@property (nonatomic, assign) BOOL coldLaunchSwipePending;
@property (nonatomic, assign) BOOL standardGuest;
/// 这一次 presentTask 来自后台卡片：任务几何已经在后台页开场前恢复好，
/// 不能再走"冷启动 0.92 → 1.0"的出场动画，否则应用会被放大一下。
@property (nonatomic, assign) BOOL returningFromSwitcher;
@property (nonatomic, strong) NSMutableDictionary *taskState;
/// 出场动画（v1.0.198 起）：冷卡与热 task 共用一组 CAAnimationGroup，壳只做状态机与收尾。
/// v1.0.199 起回调带 token 身份、组/关键帧 removedOnCompletion=YES；出口按
/// animation-complete / 兜底露出 / abort 分类，手势接管按采样 presentation 续拖。
@property (nonatomic, assign) BOOL appearanceActive;
@property (nonatomic, weak) UIView *appearanceTask;
/// 这次出场有独立冷卡（冷启动）；热启动/无卡为 NO。
@property (nonatomic, assign) BOOL appearanceCold;
/// 动画组回调已落地（-launchAnimationDidLand:...，reason=animation-complete）。
@property (nonatomic, assign) BOOL appearanceLanded;
/// 冷启动首帧戳、安全区与任务几何已就绪（热启动恒 YES）；揭盖需 landed && contentReady。
@property (nonatomic, assign) BOOL appearanceContentReady;
@property (nonatomic, assign) CGPoint appearanceFromCenter;
@property (nonatomic, assign) CGPoint appearanceToCenter;
@property (nonatomic, assign) CGFloat appearanceFromScale;
/// 这次出场的目标客进程：圆角通知只发给它。优先 LCDataUUID（客进程 HOME 最后一段），
/// 没有时退回 pid（首帧上报前宿主已知）。bundle id 在 8 个客进程里是同一个值，不能用。
@property (nonatomic, copy) NSString *appearanceGuestIdentifier;
/// 出场动画的代次。每段动画 +1：4 秒兜底只许收掉自己那一代。
@property (nonatomic, assign) NSUInteger appearanceGeneration;
/// 冷启动占位卡（应用启动图）与它盖着的任务。
@property (nonatomic, strong) LCOSLaunchCurtain *appearanceCurtainView;
/// 首帧已经到、真画面开始交叉淡入：此时任务视图可以露，占位卡正在淡出。
@property (nonatomic, assign) BOOL appearanceCurtainRevealed;
/// 动画组 beginTime 锚（探针时间轴 / 日志用）。
@property (nonatomic, assign) CFTimeInterval appearanceAnchor;
/// 等首帧超过 2 秒但还没到时只告警一次，不撤卡。
@property (nonatomic, assign) BOOL appearanceFirstFrameWarned;
/// 开始等首帧的时刻（2s 告警 / 5s 无首帧兜底 / 8s 绝对清理的基准）。
@property (nonatomic, assign) CFTimeInterval appearanceAwaitStartedAt;
/// 点击时刻（由启动请求毫秒数反推）；首帧戳必须晚于它，避免误用上一次启动留下的戳。
@property (nonatomic, assign) CFTimeInterval appearanceTapTime;
/// 揭卡前几何不对时 re-assert 过一次没有（只修一次，修不动也照常揭卡）。
@property (nonatomic, assign) BOOL appearanceGeometryRetried;
/// 起播/揭盖前目标 scene 未前台激活：挂起等 UISceneDidActivateNotification 重试。
@property (nonatomic, assign) BOOL appearanceSceneRetryPending;
@property (nonatomic, strong) id appearanceSceneRetryObserver;
/// 只读探针（v1.0.198）：每帧采样，值变化时打印；display link 间隔 >40ms 即使值不变也打，
/// 每 250ms 一条心跳；每行带 cover/edge/task 的 windowScene/activationState/hidden；
/// 无动画标 (model)，有动画读 presentationLayer 并带 key/beginTime/duration。
@property (nonatomic, strong) CADisplayLink *appearanceProbeLink;
@property (nonatomic, assign) CFTimeInterval appearanceProbeStartedAt;
@property (nonatomic, assign) CFTimeInterval appearanceProbeAnchor;
@property (nonatomic, copy) NSString *appearanceProbeLastState;
@property (nonatomic, assign) CFTimeInterval appearanceProbeLastSampleAt;
@property (nonatomic, assign) CFTimeInterval appearanceProbeLastHeartbeat;
@property (nonatomic, assign) NSUInteger appearanceProbeGeneration;
@property (nonatomic, weak) UIView *appearanceProbeTask;
- (void)startAppearanceFinishProbeForTask:(UIView *)task anchor:(CFTimeInterval)anchor;
- (void)sampleAppearanceFinishProbe;
- (void)stopAppearanceFinishProbe;
- (void)scheduleNativeGeometryLockForTask:(UIView *)task;
/// 这一次 presentTask 的宿主激活已经在别处做过（注册表的 presentTaskIfReady）。
@property (nonatomic, assign) BOOL presentedAfterActivation;
- (void)presentTaskAlreadyActivated:(UIView *)task;
/// 占位卡这条路：等宿主首帧戳、安全区与任务几何都落定再揭卡；2s 无首帧只告警、
/// 5s 完全无首帧兜底、8s 绝对清理。settled 第二戳已删（信息日志，不作门禁）。
- (void)awaitAppearanceContentForTask:(UIView *)task;
/// 落地且首帧就绪：任务露出来，占位卡/开场覆盖层 0.12 秒淡出后移除。
- (void)revealAppearanceContentForTask:(UIView *)task;
/// 立刻撤掉占位卡（每一段新出场、回桌面、进后台、动画异常收尾都要调）。
- (void)removeAppearanceCurtain;
- (void)resetAppearanceState;
- (void)clearAppearanceSceneRetry;
- (void)startHotAppearanceIfSceneReadyForTask:(UIView *)task resumedFromPending:(BOOL)resumedFromPending;
- (void)pollAppearanceFirstFrameForTask:(UIView *)task deadline:(CFTimeInterval)deadline polls:(NSUInteger)polls;
/// 任务视图是不是已经落成整个父视图（440×956）。
- (BOOL)appearanceTaskGeometryIsFullscreen:(UIView *)task;
/// 揭卡前/收尾时清掉任务与客场景宿主容器层上的 CA 动画（不递归客应用内部）；
/// normalize 为 YES 时把任务几何归成全屏。只在动画结束后（落地/异常兜底）调用。
- (void)clearHostAppearanceAnimationsForTask:(UIView *)task normalizeGeometry:(BOOL)normalize;
/// 带判据的收尾：animation-complete 是正常落地（热露出全屏任务/冷 freeze 等首帧揭盖）；
/// fallback-4s / timeout-8s / background 是露出式兜底；其余出口走 abort。
- (void)finishAppearanceZoomWithReason:(NSString *)reason;
/// 中止出场且绝不露出任务：只失效回调/停探针/撤卡撤 cover/清出场逻辑，不写 task 的
/// 几何/alpha/可见性，不 commit/flush。回桌面、任务退出、新任务顶替、后台页撞上时用。
- (void)abortAppearanceWithoutExposingTaskWithReason:(NSString *)reason;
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
/// v1.0.204：把圆角写到任务对应的客进程窗口，并在 timeout>0 时等客进程回执
/// （有上限，超时/无线索时记录后返回 NO，调用方继续，不能卡住手势）。
- (BOOL)requestGuestCornerRadius:(CGFloat)radius forTask:(UIView *)task
                          reason:(NSString *)reason timeout:(CFTimeInterval)timeout;
/// v1.0.205：全屏落地后的圆角归零统一延迟 0.5 秒；新请求/显式出口会取消上一份 pending。
- (void)scheduleGuestCornerRadiusZeroForTask:(UIView *)task
                                     reason:(NSString *)reason delay:(CFTimeInterval)delay;
- (void)cancelScheduledGuestCornerZero;
@property (nonatomic, assign) NSUInteger cornerZeroGeneration;
@property (nonatomic, weak) UIView *cornerZeroTask;
/// 边缘手势与转场（实现在 +Edge）。热区几何不在这里，永远留在 overlay 原位。
- (void)handleEdge:(UIPanGestureRecognizer *)gesture;
- (void)armEdgeTransition;
/// 热出场途中起手边缘手势：采样 presentation 写回模型、失效回调 token、撤协调器时间轴，
/// 之后由 armEdgeTransition 统一调 prepareTaskStage（v1.0.199）。
- (void)handoffHotAppearanceForGesture;
- (void)updateInteractiveProgress;
- (void)finishTransitionHome:(BOOL)home cancelled:(BOOL)cancelled;
- (void)prepareTaskStage;
- (void)restoreTaskStage;
- (void)resetTransition;
- (void)cancelTransition;
- (void)returnHome;
@end
