//
//  LCOSLaunchCoverWindow.h
//  LCOS
//
//  冷启动（opaqueBase=YES）专用的独立开场覆盖层。它不是桌面，也不是任务宿主：
//  点击应用的一刻，把桌面壁纸 / 当前页图标+Dock / 同样参数的整页模糊拍成快照，
//  按 1.0 → 0.93 重播桌面收缩；现有 LCOSLaunchCurtain 整张挂在这一层最上面。
//  真实桌面仍在宿主窗口里照常缩放、模糊，揭开时底下的桌面与返回状态完全一致。
//
//  层级（从后到前）：
//    1. 壁纸满屏快照（不缩放）
//    2. 页面快照（图标 + 页面指示器 + Dock，绕中心 1.0 → 0.93）
//    3. 整页模糊（与桌面同一个 UICustomBlurEffect，半径 26，alpha 0 → 1）
//    4. LCOSLaunchCurtain（冷启动黑卡/启动图，从图标放大到全屏）
//
//  只用于冷启动。热启动不再建透明卡，直接给 task.layer 挂同一组 CA 动画，
//  不创建、不触碰这一层。
//  v1.0.198：窗口只绑定一次 windowScene；可见窗口绝不重设 scene。
//  v1.0.200：桌面空闲时把空窗口提前上屏（rootView 隐藏、窗口 clear、不可交互），
//  点击时只拍快照/挂卡，不再临时建窗；launcher/cover 场景不同时销毁重建。
//

#import <UIKit/UIKit.h>

@class LCOSLauncherView;
@class LCOSLaunchCurtain;

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCoverWindow : UIWindow

/// 桌面空闲时预热：按桌面所在场景建好独立窗口并立即上屏（rootView 隐藏，空窗不可见），
/// 此时不拍快照；已在屏的空闲窗口同场景直接复用，正在启动（prepared）不碰。
+ (nullable instancetype)prewarmForLauncher:(nullable LCOSLauncherView *)launcher;

/// 当前共享的覆盖层（空闲预热态或启动态）。没有返回 nil。
+ (nullable instancetype)currentCover;

/// 当前覆盖层是否正装着这张卡（用于 reassert / 清理时识别）。
+ (nullable instancetype)coverContainingCurtain:(nullable LCOSLaunchCurtain *)curtain;

/// 冷启动点击：取共享覆盖层（必要时现建），同步拍壁纸与页面快照并显示。
/// launcher 未加载或场景不可用时返回 nil（调用方跳过冷卡，不把冷卡塞回宿主 root）；
/// 单个快照失败时覆盖层仍显示，缺的那层退回桌面同色底。
+ (nullable instancetype)coverForLaunchWithLauncher:(nullable LCOSLauncherView *)launcher;

/// 拍快照，并把页面缩放 / 模糊进度对齐桌面这一刻的值，准备显示。要求 launcher 的 view 已加载。
- (BOOL)prepareWithLauncher:(LCOSLauncherView *)launcher;

/// 把冷启动卡挂进覆盖层最上层。
- (void)attachCurtain:(LCOSLaunchCurtain *)curtain;

/// 点击那一刻启动覆盖层自己的桌面收缩/模糊时间轴（幂等；与真实桌面同一条曲线）。
- (void)startHandoffVisualsIfNeeded;
/// v1.0.205：与卡片 beginTime 对齐的延迟版本；delay=0 等同旧入口。
- (void)startHandoffVisualsIfNeededWithDelay:(CFTimeInterval)delay;
/// v1.0.205 启动图标跟飞：跟飞期间暂时隐藏快照壁纸/页面/模糊层，露出宿主窗口里的真实桌面；
/// 卡片不透明或取消时恢复。只影响 cover 自己的快照层，不动窗口层级。
- (void)setHandoffBackdropHidden:(BOOL)hidden;

/// 窗口所在场景是否已前台激活（起播/揭盖门禁用，不满足时挂起等场景通知重试）。
@property (nonatomic, readonly) BOOL sceneForegroundActive;

/// v1.0.196 止血，v1.0.200 收窄，v1.0.202 保留启动图：cover 落地后只保持卡底静态
/// （`holdCurtain`：有启动图继续显示启动图，没有则保持纯黑）。卡后的壁纸/页面快照与模糊层
/// 保留原样，不改窗口层级、不撤 cover、不改时长与揭盖时序。
- (void)holdCurtain;

/// 销毁并摘掉共享覆盖层（隐藏、断场景、清空子视图）。
- (void)destroyCover;
+ (void)destroyCover;
/// 仅当当前覆盖层正装着这张卡时销毁，避免误伤下一次启动的新覆盖层。
+ (void)destroyCoverIfContainingCurtain:(nullable LCOSLaunchCurtain *)curtain;

@end

NS_ASSUME_NONNULL_END
