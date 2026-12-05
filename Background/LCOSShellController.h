#pragma once
#import <UIKit/UIKit.h>

@interface LCOSShellController : NSObject
@property (nonatomic, assign, readonly) BOOL fromLCOS;
@property (nonatomic, assign, readonly) BOOL hasActiveTask;
@property (nonatomic, assign, readonly) BOOL isBackgroundVisible;
@property (nonatomic, weak, readonly) UIView *navigationZone;
@property (nonatomic, weak, readonly) UIView *backgroundView;
- (instancetype)initWithOverlay:(UIWindow *)overlay fromLCOS:(BOOL)fromLCOS;
- (void)presentTask:(UIView *)task;
- (void)updateNavigation;
/// 边缘热区此刻能不能接触摸：core 在 hitTest 里实时询问，不再依赖 hidden 缓存。
- (BOOL)acceptsEdgeTouch;
/// 系统层级契约的一部分：把本 shell 的导航条与边缘手势区抬到 overlay 最上。
- (void)bringSystemChromeToFront;
- (void)setLauncherView:(UIView *)launcherView;
- (void)showBackground;
- (void)hideBackground;
- (void)enableStandardGuestNavigation;
@end
