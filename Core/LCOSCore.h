#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class LCOSLauncherView;
@class UIViewController;
@class LCOSShellController;

NS_ASSUME_NONNULL_BEGIN

/// 桌面页在"应用前台 / 后台页"状态下的固定缩放。打开应用、进后台、回桌面全走这一个值，
/// 以前 0.90 / 0.96 散在四个文件里，改一次要追五处，还漏过一处。
FOUNDATION_EXPORT CGFloat const LCOSDesktopPageScale;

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
/// 桌面页（图标 + 页面指示器 + dock）整体绕屏幕中心等比缩放：桌面 1.0、
/// 应用/后台 LCOSDesktopPageScale（0.93）、拖动中最低也收到它。壁纸不参与缩放。
/// animated 时走 ease-out。
- (void)setDesktopPageScale:(CGFloat)scale animated:(BOOL)animated duration:(NSTimeInterval)duration;
/// v1.0.205：与卡片 beginTime 对齐的延迟版本；delay=0 等同旧入口。
- (void)setDesktopPageScale:(CGFloat)scale animated:(BOOL)animated duration:(NSTimeInterval)duration delay:(NSTimeInterval)delay;
/// 打开应用 / 进后台时整页失焦的程度（0 清晰、1 全模糊）。只模糊、不压暗。
- (void)setDesktopBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration;
/// v1.0.205：与卡片 beginTime 对齐的延迟版本；delay=0 等同旧入口。
- (void)setDesktopBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration delay:(NSTimeInterval)delay;
/// 后台呈现时把桌面显示出来（仍在任务窗口之下），让背景层模糊到的就是桌面页本身。
/// 只改视图可见性，不动 isLauncherVisible 与持久化状态。
- (void)showDesktopBehindBackground;
/// 桌面图标被点时记下图标矩形（窗口坐标），presentTask 用它做"从图标放大"。
- (void)recordLaunchIconFrame:(CGRect)frame forBundleIdentifier:(NSString *)bundleIdentifier;
/// 取走并清掉记录的图标矩形；bundle 不匹配或超过 6 秒返回 CGRectZero。
- (CGRect)consumeLaunchIconFrameForBundleIdentifier:(NSString *)bundleIdentifier;
/// 系统层级契约：LiveContainer → 桌面 → 后台 → 应用 → 导航与手势区。任何挂载后都走这里。
- (void)layoutSystemLayers;
- (void)toggleLauncher;
- (void)showBackground;
- (void)hideBackground;
- (void)showSettings;
- (void)returnToLiveContainer;

@end

NS_ASSUME_NONNULL_END
