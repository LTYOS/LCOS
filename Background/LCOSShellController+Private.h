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
@property (nonatomic, weak) UIWindow *overlay;
@property (nonatomic, weak) UIView *launcherView;
@property (nonatomic, weak) UIView *navigationZone;
@property (nonatomic, weak) UIView *backgroundView;
@property (nonatomic, strong) LCOSNavigationBar *navigationBar;
@property (nonatomic, strong) LCOSEdgeZone *edgeZone;
/// 挂在应用所在窗口上的镜像热区：overlay 收不到边缘触摸时由它接住，回调完全相同。
@property (nonatomic, strong) LCOSEdgeZone *mirrorZone;
@property (nonatomic, strong) UIView *taskStage;
@property (nonatomic, weak) UIView *activeTask;
@property (nonatomic, strong) LCOSBackgroundView *switcher;
@property (nonatomic, strong) NSMutableArray<UIVisualEffectView *> *hostBlurViews;
@property (nonatomic, strong) NSTimer *dwellTimer;
@property (nonatomic, assign) BOOL transitionActive;
/// 本次触摸是否还在手指下（Began..Ended）。转场自愈要用它区分"正在滑"和"卡住"。
@property (nonatomic, assign) BOOL edgeGestureActive;
/// 桌面无后台任务时按下边缘：整次手势都不响应。
@property (nonatomic, assign) BOOL edgeRejected;
/// 转场起手时间。超过 1 秒仍没有手势在飞，说明状态卡住了。
@property (nonatomic, assign) NSTimeInterval transitionArmedAt;
@property (nonatomic, assign) BOOL launchingBackground;
@property (nonatomic, assign) BOOL openingSwitcher;
@property (nonatomic, assign) BOOL dwellReached;
@property (nonatomic, assign) BOOL lastTaskIsBackground;
@property (nonatomic, assign) CGFloat startX;
@property (nonatomic, assign) CGFloat travel;
@property (nonatomic, assign) BOOL standardGuest;
@property (nonatomic, assign) CGPoint dwellPoint;
@property (nonatomic, strong) NSMutableDictionary *taskState;
/// "Home" 在 LCOS 里就是桌面：任务隐藏后必须重新挂回，否则落点是宿主原生界面。
- (void)restoreLCOShome;
/// 同上，但不立即重算穿透区域：调用方要在同一个 CATransaction 里完成翻面。
- (void)restoreLCOShomeRefreshingInteraction:(BOOL)refresh;
/// 桌面在 LCOS 前台且没有应用在舞台上：此时边缘手势进后台，不是"返回桌面"。
- (BOOL)isDesktopFrontmost;
/// 本 shell 此刻是否拥有前台（桌面、它的应用，或原生界面）。实时求值，不缓存。
- (BOOL)ownsForeground;
/// 边缘热区此刻能不能接触摸。触摸时实时求值，取代"事件推动 + 永久生效"的旧判定。
- (BOOL)acceptsEdgeTouch;
/// 导航条可见性：摸到就亮、1.5 秒后淡出。纯视觉，不读转场状态。实现在 +Navigation 里。
- (void)flashNavigationBar;
- (void)fadeNavigationBar;
/// 条在"应用前台且没有操作"时的透明度下限：不降到 0，始终留一个可见锚点。
- (CGFloat)navigationBarIdleAlpha;
/// 热区在给定 bounds 里的矩形：overlay 与宿主窗口镜像热区共用同一份几何定义。
- (CGRect)edgeZoneFrameInBounds:(CGRect)bounds;
/// 应用在前台时把热区再挂到应用所在窗口，兼容"宿主窗口先接走触摸"的情况。
- (void)attachEdgeMirrorToForegroundWindow;
- (void)detachEdgeMirror;
/// 边缘热区的触摸生命周期（实现在 +Edge）。只负责 trace 与状态自愈。
- (void)edgeTouchDown:(CGPoint)point;
- (void)edgeTouchDown:(CGPoint)point via:(NSString *)via;
- (void)edgeTouchUp;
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
