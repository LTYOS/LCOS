#pragma once

#import <UIKit/UIKit.h>

/// Applies LiveContainer's real maximized layout to LCOS-owned virtual tasks.
/// NativeShell tasks retain the host's window bar and floating Dock.
@interface LCOSVirtualWindowCoordinator : NSObject
+ (instancetype)shared;
- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS;
- (void)taskDidExit:(UIView *)view;
- (void)leaveLCOSForeground;
@end
