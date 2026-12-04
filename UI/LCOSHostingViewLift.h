#pragma once

#import <UIKit/UIKit.h>

/// Lifts LiveContainer's multitask container (VirtualWindowsHostView) out of the
/// SwiftUI subview it normally lives in and lays it over the whole window, so a
/// guest is not squeezed by the tab/Dock strip. The original parent, index,
/// frame and autoresizing mask are remembered and restored when the guest exits.
@interface LCOSHostingViewLift : NSObject
/// 把 controller 所在的宿主容器抬到窗口根视图并铺满整窗。不是 VirtualWindowsHostView 时什么都不做。
+ (void)liftForWindow:(UIViewController *)controller;
/// 把窗口里的多任务容器抬到窗口根视图并铺满整窗，返回该容器；找不到时返回 nil。
/// 桌面挂载层依赖它先把"任务层"放到根视图里，桌面才能稳定地插在它下面。
+ (UIView *)liftedHostingViewInWindow:(UIWindow *)window;
/// 在给定根视图的子树里找多任务容器，不做任何移动。
+ (UIView *)hostingViewInRoot:(UIView *)root;
/// 按记住的位置还原宿主容器，并清理记忆。
+ (void)restoreForWindow:(UIViewController *)controller;
/// 用事先取到的容器还原。退出回调里窗口可能已经被移出父视图，
/// controller.view.superview 会变成 nil，此时必须靠这个入口。
+ (void)restoreHostingView:(UIView *)hosting;
@end
