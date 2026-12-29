//
//  LCOSLaunchCurtain.h
//  LCOS
//
//  打开应用时的那张卡。v1.0.174 起的几何契约（冷启动 / 热启动 / 回桌面同一套）：
//
//  1. 卡片形状**从头到尾不变**：始终是客进程窗口的比例（440×956），图层圆角恒为
//     显示安全圆角 62（v1.0.210 设备默认圆角；62 ÷ 440 ≈ 14.1%，和实时后台卡片缩到卡片位时同一个比例）。
//  2. 全程只做**等比缩放**：圆心 = 图标中心，从图标大小（scale ≈ 0.156 = 68.5pt）
//     缩到最小卡片（scale 0.25 = 110×239）再放大到全屏 440×956。不改比例、不改圆角——屏幕上看到的圆角就是 60 × scale，
//     随缩放连续变化，落地那一帧正好是 60，和客进程窗口重合，落地零调整。
//  3. 卡里**只有一层内容**（v1.0.183 起卡内不再放图标、不再有按压层）：
//       - 底：**纯黑卡**；应用有启动图时直接用启动图覆盖黑底（换的是图，
//             不是颜色）。
//       - 透明度：LCOSLaunchTimelineCardAlphaForElapsed——挂在**行程**上：起点 0，
//             缩到最小卡片（scale 0.25）那一档正好 1，之后只剩缩放、alpha 恒 1。
//             整段和卡片同一条 CA 时间轴、同一个 beginTime，主线程被宿主建窗
//             占住时也不会提前变实。
//     桌面上那颗被按的图标（连同它的按压反馈）留在桌面自己身上，卡不接它。
//
//  v1.0.198 起卡上只挂**一组** CAAnimationGroup（transform.scale + position + opacity，
//  同一组 keyTimes / beginTime / duration），模型直接写成终点（全屏 identity / toCenter /
//  alpha 1）；没有逐帧接管、没有交接、没有第二条时间轴。落地只由动画组的
//  CAAnimationDelegate -animationDidStop:finished: 触发。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCurtain : UIView

/// baseImage：应用自己的启动图，可为 nil。
/// opaqueBase：YES = 冷启动（纯黑卡 / 启动图，落定后可以揭盖露出应用）。
+ (instancetype)curtainWithBaseImage:(nullable UIImage *)baseImage
                          opaqueBase:(BOOL)opaqueBase;

@property (nonatomic, readonly) BOOL opaqueBase;
/// 卡底是否带应用启动图（NO 时卡底是纯黑）。
@property (nonatomic, readonly) BOOL hasLaunchImage;

/// 开关 lcos_curtain_host_window（默认开）：卡挂宿主主窗口 root 最上层，和任务/桌面同窗。
+ (BOOL)hostWindowMountEnabled;
/// 卡应挂的容器：宿主主窗口 root（开关关闭或宿主未捕获时退回 overlay 的 root）。
+ (UIView *)preferredContainerForOverlay:(UIWindow *)overlay;
/// 把卡挂到指定容器并抬到最上层（记录当前卡，供重排时重新 raise/重挂）。
- (void)mountInContainer:(UIView *)container;
/// 每次桌面层重排 / 布局后调用：宿主窗口重建时把卡重挂到新 root 最上层，否则重新 raise。
+ (void)reassertLayerOrder;

/// 起播那条 CA 时间轴的 0 点（= 点击时刻 + FirstFrameDelay）。
@property (nonatomic, readonly) CFTimeInterval animationBeginTime;

/// 点击那一刻把模型摆到起点（图标中心 + 起点比例 + 透明）；屏幕上还是桌面。
- (void)prepareAtCenter:(CGPoint)center scale:(CGFloat)scale;

/// 起播唯一的一组 CA 动画：transform.scale + position + opacity 用同一组 keyTimes、
/// 同一个 beginTime、同一个 duration；fillMode=both、removedOnCompletion=YES（撤组即只剩终点）。
/// 模型在同一事务里写成终点（identity / toCenter / alpha 1）。delegate 收落地回调
/// （v1.0.199 起传协调器发的 LCOSLaunchAnimationToken，撤销前先失效）。
- (nullable CAAnimationGroup *)startLaunchAnimationFromCenter:(CGPoint)fromCenter
                                                   fromScale:(CGFloat)fromScale
                                                    toCenter:(CGPoint)toCenter
                                                    duration:(CFTimeInterval)duration
                                                       steps:(NSInteger)steps
                                                   beginTime:(CFTimeInterval)beginTime
                                                    delegate:(nullable id)delegate;

/// 落定后保持卡底静态不动：有启动图继续显示启动图，没有则保持纯黑（不隐藏、不清空启动图）。
/// 不改卡几何、圆角与揭盖时序。
- (void)holdBaseStatic;

@end

NS_ASSUME_NONNULL_END
