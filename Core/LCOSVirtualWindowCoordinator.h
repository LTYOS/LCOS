#pragma once

#import <UIKit/UIKit.h>

/// Applies LiveContainer's real maximized layout to LCOS-owned virtual tasks.
/// NativeShell tasks retain the host's window bar and floating Dock.
@interface LCOSVirtualWindowCoordinator : NSObject
+ (instancetype)shared;
- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS;
/// 折叠/恢复宿主 Dock 与窗口栏。LCOS 全屏任务在窗口创建前就要折叠，否则宿主会先画出顶部栏再收掉。
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
- (void)taskDidExit:(UIView *)view;
- (void)leaveLCOSForeground;
@end
