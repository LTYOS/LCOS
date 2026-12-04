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
/// 结构式全屏是否已经落到该任务视图上，并且窗口完成过一次布局。
/// 启动交接必须等它为真才能撤桌面，否则先露出的是宿主空帧。
- (BOOL)isFullscreenSettledForView:(UIView *)view;
/// 轮询等待 isFullscreenSettledForView:，最多 timeout 秒。
- (void)awaitFullscreenSettledForView:(UIView *)view
                              timeout:(NSTimeInterval)timeout
                           completion:(void (^)(BOOL settled))completion;
- (void)taskDidExit:(UIView *)view;
- (void)leaveLCOSForeground;
@end
