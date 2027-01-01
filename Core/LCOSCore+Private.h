#pragma once

#import "LCOSCore.h"
#import "LCOSLauncherView.h"
#import "LCOSNavigationBar.h"
#import "LCOSBackgroundView.h"
#import "LCOSTaskRegistry.h"
#import "LCOSShellController.h"
#import "LCOSPassThroughWindow.h"
#import "LCOSEdgeZone.h"
#import "LCOSDesktopMount.h"

@interface LCOSNavigationTouchZone : UIView
@end

extern NSString *const kLCOSLauncherVisibleKey;

/// 唯一判据：条在不在、返回去哪、后台开不开，全由它决定。
typedef NS_ENUM(NSInteger, LCOSNavigationMode) {
    LCOSNavigationModeStandardApp = 0, // 标准模式应用：无条、无返回、无后台
    LCOSNavigationModeMultitaskApp,    // 多任务应用：有条、有返回、有后台
    LCOSNavigationModeDesktop,         // 桌面：有条、无返回、有后台
    LCOSNavigationModeLiveContainer,   // LiveContainer 界面：有条、无返回、有后台
    LCOSNavigationModeBackground,      // 后台页面：无条、触摸面禁用
};

/// 跨进程门禁心跳：后台呈现时开始、退场时结束。客进程据此关掉自己的窗口。
FOUNDATION_EXPORT void LCOSBackgroundGateHeartbeatBegin(void);
FOUNDATION_EXPORT void LCOSBackgroundGateHeartbeatEnd(void);


/// 启动熔断的"这次真的起来了"信号：桌面挂载成功时立刻清零失败次数、删掉步号。
/// 见 LCOSCore.m 里的 LCOSBootFuseCheck。
FOUNDATION_EXPORT void LCOSBootStepFinish(void);

@interface LCOSCore ()
/// 单一导航条：桌面、LiveContainer 界面、应用内共用同一个实例。
- (LCOSNavigationBar *)edgeBar;
/// 单一触摸面：overlay 根视图最上层的一块视图（LCOSEdgeZone）。
- (LCOSEdgeZone *)edgeSurface;
/// 条与触摸面的统一容器：未来跟随应用卡片缩放时，对这一层做 transform。
- (UIView *)edgeContainerView;
- (void)setEdgeChromeTransform:(CGAffineTransform)transform;
- (BOOL)edgeSurfaceEnabled;
- (BOOL)edgeBarVisible;
- (CGRect)edgeStripRectInWindow:(UIWindow *)window;
- (void)refreshEdgeSurface;
/// 条此刻是否真的在屏幕上：模式可见、边缘窗口已显示并绑好场景、条在窗内。
- (BOOL)edgeBarOnScreen;
/// 探针用：边缘窗口与条的一行当前值（模型与 presentation）。
- (NSString *)edgeProbeStateString;
/// 探针用：边缘窗口本身的窗口状态（hidden/scene/level/key），用于窗口跳变判据。
- (NSString *)edgeWindowStateString;
- (void)flashEdgeBar;
- (void)fadeEdgeBar;
/// 打开应用 / 从卡片回应用：条淡入，停 hold 秒后淡出。窗口没上屏不起动画。
- (void)fadeInEdgeBarThenHold:(NSTimeInterval)hold;
/// 后台进场期间为 YES：条要跟到卡片位再淡出，边缘刷新别提前把它按成 0。
@property (nonatomic, assign) BOOL edgeBarRetractPending;
@property (nonatomic, strong) UILongPressGestureRecognizer *overlayLongPressGesture;
@property (nonatomic, strong) UILongPressGestureRecognizer *launcherLongPressGesture;
@property (nonatomic, strong) UIPanGestureRecognizer *nativeDockGesture;
@property (nonatomic, strong) UIPanGestureRecognizer *launcherDismissGesture;
@property (nonatomic, weak) UITabBar *nativeDock;
@property (nonatomic, assign) BOOL dockTransitionActive;
@property (nonatomic, assign) BOOL dockPreparingLauncher;
@property (nonatomic, assign) BOOL dockEndedWhilePreparing;
@property (nonatomic, assign) BOOL dockShouldOpenAfterPreparing;
@property (nonatomic, assign) BOOL launcherTransitionActive;
@property (nonatomic, assign) BOOL launcherDismissActive;
/// 桌面因启动交接而"挂起"：仍挂载着，回桌面时直接显示，绝不重建。
@property (nonatomic, assign) BOOL launcherSuspended;
/// 桌面是否挂在宿主窗口、多任务容器之下（结构式层级）。YES 时桌面永远不去显隐整个窗口。
@property (nonatomic, assign) BOOL desktopInHostWindow;
/// 桌面图标点击时记下的图标矩形（窗口坐标）与对应的 bundle：只给紧接着的 presentTask 用。
@property (nonatomic, assign) CGRect pendingLaunchIconFrame;
@property (nonatomic, copy) NSString *pendingLaunchIconBundleIdentifier;
@property (nonatomic, assign) NSTimeInterval pendingLaunchIconStamp;
@property (nonatomic, assign) CGPoint dockGestureStart;
@property (nonatomic, strong) LCOSNavigationBar *navigationBar;
@property (nonatomic, strong) LCOSBackgroundView *backgroundView;
@property (nonatomic, strong) LCOSNavigationTouchZone *rightEdgeZone;
@property (nonatomic, assign) BOOL isBackgroundVisible;
/// 屏幕上此刻是否真的有任务视图可见：只读视图事实，不读状态标记。
/// 桌面在任务台上时靠它决定 hitTest 让路，避免某个写错的状态把桌面又变成前台。
- (BOOL)anyTaskViewOnScreen;
@property (nonatomic, assign) BOOL isGuestNavigation;

- (BOOL)mountDesktopInHostWindow;
- (void)unmountDesktopFromHostWindow;
- (void)reassertDesktopLayerOrder;
/// 后台点空白/退场回桌面（v1.0.211）：不因 isLauncherVisible 已为 YES 而早退，
/// 完整恢复桌面可见状态、圆角/裁剪、层级、交互区域与启动覆盖层预热。
- (void)restoreDesktopFromSwitcher;
/// 初始化阶段主动扫描宿主主窗口（swizzle 之前就已 makeKeyAndVisible，收不到）。
+ (nullable UIWindow *)resolveHostMainWindowEarly;
- (void)finishHidingLauncher;
- (void)finishHidingLauncherPreservingState:(BOOL)preserveState;
/// 系统层级契约：桌面 → 后台 → 导航与手势区（overlay 内），用户每次挂载后校正。
- (void)layoutSystemLayers;
- (void)cancelDockPreparation;
- (void)updateInteractionState;
- (void)saveLauncherState;
- (void)layoutRadiusChanged;
- (void)registerGesturesOnOverlayWindow;
- (void)installNativeDockGestureIfNeeded;
- (BOOL)isBackgroundVisible;
- (void)setBackgroundTouchCaptureActive:(BOOL)active;
- (UIView *)navigationTouchZone;
- (void)handleThreeFingerLongPress:(UILongPressGestureRecognizer *)gesture;
- (void)showLauncherForDockInteraction;
- (void)setLauncherRoundedCorners:(BOOL)rounded;
- (void)prepareLauncherForInteractivePresentation;
- (void)completeDockPresentation:(BOOL)shouldOpen;
- (void)finishInteractivePresentation;
- (void)handleLauncherDismissGesture:(UIPanGestureRecognizer *)gesture;
- (BOOL)canSwitchShellFromLCOS:(BOOL)fromLCOS;
@end
