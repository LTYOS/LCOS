#pragma once

#import <UIKit/UIKit.h>

/// Applies LiveContainer's real maximized layout to LCOS-owned virtual tasks.
/// NativeShell tasks retain the host's window bar and floating Dock.
@interface LCOSVirtualWindowCoordinator : NSObject
+ (instancetype)shared;
- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS;
/// 折叠/恢复宿主 Dock 与窗口栏。LCOS 全屏任务在窗口创建前就要折叠，否则宿主会先画出顶部栏再收掉。
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
/// 派发前折叠宿主 Dock，并等到 isCollapsed 真正翻转。
/// 宿主会在新窗口的第一次布局里用 isCollapsed && isMaximized 决定是否隐藏窗口栏，
/// 所以状态必须早于窗口创建成立，否则第一帧就会画出那条 44pt 窗口栏。
- (void)prepareHostForFullscreenCreationWithCompletion:(void (^)(BOOL collapsed))completion;
- (BOOL)isHostDockCollapsed;
- (void)taskDidExit:(UIView *)view;
- (void)leaveLCOSForeground;
@end
