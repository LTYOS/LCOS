#pragma once

#import <UIKit/UIKit.h>

/// 桌面在宿主窗口里的挂载层。
///
/// 层级契约（自下而上）：
/// LiveContainer 原生界面 < LCOS 桌面 < 宿主多任务窗口(VirtualWindowsHostView)
/// < overlay 的导航条与边缘手势区。
///
/// 桌面挂在宿主窗口、多任务容器之下，任务窗口天然盖在它上面。因此"打开应用"
/// 不需要隐藏桌面，"回到桌面"也不需要先显示桌面：任何一帧都至少有一层画面，
/// 不会露出 LiveContainer 的界面，也不会露出宿主的空窗口。
@interface LCOSDesktopMount : NSObject

+ (instancetype)shared;

/// 把桌面视图挂进宿主窗口根视图，位置在多任务容器之下。成功返回 YES。
- (BOOL)mountView:(UIView *)view hostWindow:(UIWindow *)window;

/// 宿主每次布局后校正顺序与尺寸。顺序已经正确时只做一次比较。
- (void)reassert;

/// 从宿主窗口摘除桌面。用户三指退出、回到 LiveContainer 时调用。
- (void)unmount;

@property (nonatomic, readonly, getter=isMounted) BOOL mounted;
@property (nonatomic, readonly) UIView *mountView;

@end
