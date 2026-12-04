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
/// 折叠/恢复宿主 Dock。只用于 guest 安全区，窗口栏已由结构式全屏接管。
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
/// 派发前折叠宿主 Dock，并等到 isCollapsed 真正翻转。
- (void)prepareHostForFullscreenCreationWithCompletion:(void (^)(BOOL collapsed))completion;
- (BOOL)isHostDockCollapsed;
/// 诊断用：结构式全屏是否已落到该任务视图上、guest 内容是否有尺寸。
/// 启动交接不再等待它——桌面在宿主窗口里位于任务之下，撤桌面已不存在。
- (BOOL)isFullscreenSettledForView:(UIView *)view;
- (void)taskDidExit:(UIView *)view;
- (void)leaveLCOSForeground;
@end
