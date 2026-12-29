#pragma once

#import <UIKit/UIKit.h>

/// Takes over the presentation of every LiveContainer multitask window, no
/// matter whether it was opened from the LCOS desktop or from LiveContainer's
/// own app list: fullscreen geometry, no window bar, no resize handle and no
/// floating Dock strip. The takeover is structural (constraints), so it holds
/// across the host's own layout passes instead of racing them.
@interface LCOSVirtualWindowCoordinator : NSObject
+ (instancetype)shared;
- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS;
/// 任务正在播"从图标放大"的出场动画：期间不要写 frame / 圆角，
/// 否则 transform 会被掰回全屏，用户只看到最后一帧闪一下。
@property (nonatomic, assign) BOOL appearanceZoomActive;
/// 全屏 scene settings 的唯一期望圆角：全屏终态 0；卡片/切换/边缘跟手/启动卡片为
/// LCOSDisplayCornerRadius()。所有 scene settings 写入入口都从这里取值。
@property (nonatomic, assign) CGFloat expectedSceneCornerRadius;
/// 全屏归零回执后延后 0.05s 复核客 scene settings：仍不是期望值就补写一次，
/// 再延后 0.05s 复读并记日志；等待期间期望圆角变了就放弃本次复核。
- (void)confirmFullscreenSceneCornerRadiusForTaskView:(UIView *)view reason:(NSString *)reason;
/// 隐藏/恢复宿主 Dock。只用于 guest 安全区，窗口栏已由结构式全屏接管。
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
/// 派发前把宿主 Dock 收起来，并等到 isVisible 真正变成不可见。
- (void)prepareHostForFullscreenCreationWithCompletion:(void (^)(BOOL hidden))completion;
/// 宿主 Dock 此刻是否可见（isVisible / isDockHidden）。以前读的是 isCollapsed——
/// 那是 Dock 的折叠形状，不是可见性。
- (BOOL)isHostDockVisible;
/// 只读探针用：Dock 管理器 flag 与 Dock 视图状态一行。
- (NSString *)dockProbeStateString;
/// 客应用初始化回调（DecoratedAppSceneViewController 的
/// appSceneVC:didInitializeWithError:）后：记录 keyWindow 手势数、在 0/1/2 个
/// runloop 复检 Dock 视图抑制，并给 Dock 视图安装 superview 变化复检 hook。
- (void)handleGuestInitializationCallback;
/// 诊断用：结构式全屏是否已落到该任务视图上、guest 内容是否有尺寸。
/// 启动交接不再等待它——桌面在宿主窗口里位于任务之下，撤桌面已不存在。
- (BOOL)isFullscreenSettledForView:(UIView *)view;
/// 进后台前把这张任务的全屏几何重铺一次（幂等）：宿主只要在某个时刻把
/// isMaximized / scaleRatio 还原过一次，客内容就会按窗口化几何画在卡片里，
/// 表现为"卡片时而不满、画面变短"，重新进后台才被重铺一遍。
- (BOOL)reassertFullscreenForTaskView:(UIView *)view;
/// 出场放大前把客进程 scene 的"布局尺寸 + 安全区"一次写死（frame = 全屏，
/// peripheryInsets / safeAreaInsetsPortrait = 窗口安全区）。应用按这份 settings
/// 排版：宿主在窗口条显隐时会把它们从"912 高 / 顶部 0"改成"956 高 / 顶部 62"，
/// 那一次重排如果落在 0.26 秒动画里，看到的就是内容上下边被重新调整。
/// 同时把该任务标记成"几何锁定"：前台期间宿主再写 settings / 约束，都会在同一个
/// runloop 内按这里定下的全屏 frame + 安全区校正回来。
- (void)settleSceneSettingsForTaskView:(UIView *)view;
/// 解锁单个任务（任务退出时用）。
- (void)unlockGeometryForTaskView:(UIView *)view;
/// 解锁全部。退到后台、回桌面都**不再**调用它：任务只是被藏起来，客进程留在
/// 全屏几何；只有退回 LiveContainer 原生界面（桌面被拆掉）才整批放开。
- (void)unlockAllGeometry;
/// 客进程 pid（宿主确认过才返回，否则 0）。圆角通道用它兜底定位目标应用。
- (NSInteger)guestPIDForTaskView:(UIView *)view;
/// 把任务视图的几何无动画地落成全屏：先归零 transform 再写 bounds/center。
/// frame 只能在 transform 是 identity 时写，否则 UIKit 会按缩放反算 bounds。
- (void)normalizeFullscreenGeometryForTaskView:(UIView *)view;
- (void)taskDidExit:(UIView *)view;
- (void)leaveLCOSForeground;
/// 后台卡片在台上：卡片就是活任务视图，回弹看门狗要让路。
- (void)setSwitcherActive:(BOOL)active;
/// 我们自己在做任务视图的收尾动画（回桌面缩进图标）时 +1 / -1，让看门狗让路。
- (void)beginHostTransformHold;
- (void)endHostTransformHold;
/// 我们自己的跟手转场（边缘拖动把应用缩小）正在改任务 transform：刷新一个 0.35 秒的
/// 短路窗口，让原生回弹看门狗在这段时间里让路。用时间窗而不是计数：手势被打断、
/// reset 漏调时它会自己过期，不会把看门狗永久关掉。
- (void)noteInteractiveTransition;
/// 桌面启动时宿主窗口在首帧之前是空的：先整层藏起来，任务登记后再由 shell 淡入。
/// 这两条必须成对使用，避免某个应用永远不可见。
- (BOOL)isAppearanceDeferredForView:(UIView *)view;
- (void)clearDeferredAppearanceForView:(UIView *)view;
@end
