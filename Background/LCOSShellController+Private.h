#pragma once

#import <UIKit/UIKit.h>
#import "LCOSShellController.h"
#import "LCOSNavigationBar.h"
#import "LCOSEdgeZone.h"
#import "LCOSBackgroundView.h"
#import "LCOSTaskRegistry.h"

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
@property (nonatomic, weak) UIView *appearanceBackdropHost;
@property (nonatomic, assign) CFTimeInterval appearanceStartTime;
/// 上一帧的时刻。主线程被冷启动的工作占满时，用它算出卡顿时长。
@property (nonatomic, assign) CFTimeInterval appearanceLastTick;
/// 动画自己的累计时间（毫秒级累加，单帧封顶），卡顿时慢放而不是跳过一整段。
@property (nonatomic, assign) CFTimeInterval appearanceElapsed;
/// 真正画过的帧数（判据日志用：0 表示一帧都没播）。
@property (nonatomic, assign) NSUInteger appearanceTickCount;
/// 这一次是"等不到首帧"的兜底：从 0.92 居中快速淡入（0.18 秒），
/// 不再把一张白纸从图标位置放大。
@property (nonatomic, assign) BOOL appearanceFastFallback;
/// 连续几帧任务不在父视图上。宿主偶尔会短暂摘下任务，不能因此把动画当场收尾。
@property (nonatomic, assign) NSUInteger appearanceDetachedCount;
@property (nonatomic, assign) CGPoint appearanceFromCenter;
@property (nonatomic, assign) CGPoint appearanceToCenter;
@property (nonatomic, assign) CGFloat appearanceFromScale;
/// 起始圆角，单位是图层坐标（= 图标视觉半径 / 起始 scale）。
@property (nonatomic, assign) CGFloat appearanceFromRadius;
/// 已经推给客进程 scene 的圆角（scene 坐标，与图层坐标同值）。
/// 宿主 view 的 cornerRadius / masksToBounds 裁不到跨进程画面；画面圆角只认 scene 设置。
@property (nonatomic, assign) CGFloat appearanceSceneRadius;
/// 本次出场向客进程推了几次 scene 圆角（判据日志）。
@property (nonatomic, assign) NSUInteger appearanceSceneRadiusPushes;
/// 这次收尾是谁触发的：complete / detached / watchdog / fallback-4s / superseded / task-gone。
@property (nonatomic, copy) NSString *appearanceFinishReason;
- (void)poseAppearanceForTask:(UIView *)task fromCenter:(CGPoint)center scale:(CGFloat)scale radius:(CGFloat)radius;
- (void)awaitAppearanceFirstFrameForTask:(UIView *)task;
- (void)pollAppearanceFirstFrameForTask:(UIView *)task deadline:(CFTimeInterval)deadline polls:(NSUInteger)polls;
- (void)beginAppearancePresentationForTask:(UIView *)task contentReady:(BOOL)contentReady;
- (void)startAppearanceLinkForTask:(UIView *)task contentReady:(BOOL)contentReady;
- (void)appearanceTick:(CADisplayLink *)link;
/// 起播后挂 1.2 秒看门狗：显示链接被系统停掉时强制收尾，不留半透明半尺寸。
- (void)armAppearanceWatchdogForTask:(UIView *)task;
- (void)stopAppearanceZoom;
- (void)finishAppearanceZoom;
/// 带判据的收尾：reason 写进日志，用来定位"动画只播了几帧就结束"这类异常。
- (void)finishAppearanceZoomWithReason:(NSString *)reason;
/// 把当前圆角推给客进程的 scene（宿主唯一能作用到应用画面圆角的地方）。
- (void)pushAppearanceSceneRadius:(CGFloat)radius forTask:(UIView *)task;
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
