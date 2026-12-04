#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class LCOSLauncherView;
@class UIViewController;
@class LCOSShellController;

NS_ASSUME_NONNULL_BEGIN

/// LCOS 核心控制器 - 管理 Overlay、桌面、右侧导航和后台层
@interface LCOSCore : NSObject <UIGestureRecognizerDelegate>

@property (nonatomic, strong, nullable) UIWindow *overlayWindow;
@property (nonatomic, strong, nullable) LCOSLauncherView *launcherView;
@property (nonatomic, strong, nullable) UIViewController *launcherContainer;
@property (nonatomic, assign) BOOL isLauncherVisible;
@property (nonatomic, strong, nullable) LCOSShellController *nativeShell;
@property (nonatomic, strong, nullable) LCOSShellController *lcosShell;

+ (instancetype)sharedInstance;
/// LiveContainer 自己的主窗口（首个真实宿主窗口），桌面前台派发启动前用于恢复 key。
+ (nullable UIWindow *)capturedHostMainWindow;
/// 桌面前台派发虚拟窗口启动期间置位，阻止启动恢复把桌面重新抬回前台抢走 key。
+ (void)beginLaunchDispatch;
+ (void)endLaunchDispatch;
+ (BOOL)isLaunchDispatchInProgress;
- (void)initialize;
- (void)showLauncher;
- (void)showLauncherImmediately;
/// 隐藏桌面。内部交接（任务登记后收尾）不走 shell 切换门禁；返回是否真的开始隐藏。
- (BOOL)hideLauncher;
/// 启动交接专用：立即隐藏桌面（无动画），保留挂载不清体，且不改写下次启动要落回的层。
- (BOOL)hideLauncherForLaunchHandoff;
/// 宿主登记完桌面派发的虚拟任务后，把 key 交还 overlay，保持桌面与任务视图的前台状态。
- (void)restoreOverlayKeyIfDesktopActive;
/// 任务激活后刷新交互状态：pass-through 窗口的触控区等缓存值必须立即跟上当前 shell。
- (void)refreshInteractionState;
/// 系统层级契约：LiveContainer → 桌面 → 后台 → 应用 → 导航与手势区。任何挂载后都走这里。
- (void)layoutSystemLayers;
- (void)toggleLauncher;
- (void)showBackground;
- (void)hideBackground;
- (void)showSettings;
- (void)returnToLiveContainer;

@end

NS_ASSUME_NONNULL_END
