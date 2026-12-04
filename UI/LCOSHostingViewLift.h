#pragma once

#import <UIKit/UIKit.h>

/// Lifts LiveContainer's multitask container (VirtualWindowsHostView) out of the
/// SwiftUI subview it normally lives in and lays it over the whole window, so a
/// guest is not squeezed by the tab/Dock strip. The original parent, index,
/// frame and autoresizing mask are remembered and restored when the guest exits.
@interface LCOSHostingViewLift : NSObject
/// 把 controller 所在的宿主容器抬到窗口根视图并铺满整窗。不是 VirtualWindowsHostView 时什么都不做。
+ (void)liftForWindow:(UIViewController *)controller;
/// 按记住的位置还原宿主容器，并清理记忆。
+ (void)restoreForWindow:(UIViewController *)controller;
@end
