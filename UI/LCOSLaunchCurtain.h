//
//  LCOSLaunchCurtain.h
//  LCOS
//
//  打开应用时的那张卡。v1.0.174 起的几何契约（冷启动 / 热启动 / 回桌面同一套）：
//
//  1. 卡片形状**从头到尾不变**：始终是客进程窗口的比例（440×956），图层圆角恒为
//     屏幕圆角 62（62 ÷ 440 ≈ 14.1%，和实时后台卡片缩到卡片位时同一个比例）。
//  2. 全程只做**等比缩放**：圆心 = 图标中心，从图标大小（scale ≈ 0.156 = 68.5pt）
//     缩到最小卡片（scale 0.25 = 110×239）再放大到全屏 440×956。不改比例、不改圆角——屏幕上看到的圆角就是 62 × scale，
//     随缩放连续变化，落地那一帧正好是 62，和客进程窗口重合，落地零调整。
//  3. 卡里**只有一层内容**（v1.0.183 起卡内不再放图标、不再有按压层）：
//       - 底：冷启动 → **纯黑卡**；应用有启动图时直接用启动图覆盖黑底（换的是图，
//             不是颜色）。热启动 → 没有底，底下就是应用的活画面。
//       - 透明度：冷热共用 LCOSLaunchTimelineCardAlphaForElapsed——挂在**行程**上：起点 0，
//             缩到最小卡片（scale 0.25）那一档正好 1，之后只剩缩放、alpha 恒 1。
//             整段和卡片同一条 CA 时间轴、同一个 beginTime，主线程被宿主建窗
//             占住时也不会提前变实。
//     桌面上那颗被按的图标（连同它的按压反馈）留在桌面自己身上，卡不接它。
//
//  为什么卡不跟着图标变形：图标变形是"卡里的一张图在拉伸"，卡本身永远是一个
//  等比缩放的圆角矩形。以前按"正方形 → 全屏矩形"插值宽高，同时插值圆角，
//  结果是卡在中途既不是图标也不是窗口，落地还要再对一次圆角——v1.0.173 真机
//  的"弧度变了 / 四角黑边 / 卡变小"都是这么来的。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCurtain : UIView

/// baseImage：应用自己的启动图，可为 nil。
/// opaqueBase：YES = 冷启动（纯黑卡 / 启动图，落地后可以淡出露出应用）；
///             NO  = 热启动（透明卡，底下就是应用活画面，不需要淡出换画面）。
+ (instancetype)curtainWithBaseImage:(nullable UIImage *)baseImage
                          opaqueBase:(BOOL)opaqueBase;

@property (nonatomic, readonly) BOOL opaqueBase;

/// 开关 lcos_curtain_host_window（默认开）：卡挂宿主主窗口 root 最上层，和任务/桌面同窗。
+ (BOOL)hostWindowMountEnabled;
/// 卡应挂的容器：宿主主窗口 root（开关关闭或宿主窗口未捕获时退回 overlay 的 root）。
+ (UIView *)preferredContainerForOverlay:(UIWindow *)overlay;
/// 把卡挂到指定容器并抬到最上层（记录当前卡，供重排时重新 raise/重挂）。
- (void)mountInContainer:(UIView *)container;
/// 每次桌面层重排 / 布局后调用：宿主窗口重建时把卡重挂到新 root 最上层，否则重新 raise。
+ (void)reassertLayerOrder;

/// 起播那条 CA 时间轴的 0 点（= 提交时刻 + FirstFrameDelay）。壳的显示链接拿它当
/// **绝对基准**：第一帧比交接晚多少，算出来都是同一条轴上的同一格。
/// 没起播（安全模式 / 直接接管）时为 0，调用方只能从自己的第一帧起算。
@property (nonatomic, readonly) CFTimeInterval animationBeginTime;

/// 点击起播的第一步：卡底模型层先归零（起播关键帧从 alpha 0 起跑）。
/// 必须在卡上屏之前调用（和建卡同一个 runloop），屏幕上不会看到任何中间态。
- (void)prepareForTapReveal;

/// 起播：卡底按行程淡入（CA 关键帧，和 transform 同一组 keyTimes、同一个 beginTime）。
/// 图标大小 0 → 最小卡片 1，之后到全屏恒定不透明。
- (void)fadeBaseInAlongScaleCurve;

/// v1.0.196 止血：把卡底固定为静态纯黑（隐藏并释放启动图、撤卡底淡入关键帧、
/// 模型 alpha 固定 1）。不改卡几何、圆角与揭盖时序。
- (void)freezeBaseToStaticBlack;

/// 起播：等比缩放 + 位移，CA 关键帧（宿主建窗时主线程被占住，显示链接一帧都不走）。
/// beginTime 会推到调用后 LCOSLaunchTimelineFirstFrameDelay，空档里顶着第 0 帧。
- (void)startScaleAnimationFromCenter:(CGPoint)fromCenter
                            fromScale:(CGFloat)fromScale
                             toCenter:(CGPoint)toCenter
                             duration:(CFTimeInterval)duration
                                steps:(NSInteger)steps;

/// 交接（壳的第一帧）：同一事务里撤掉 CA 关键帧、把模型层写成 presentationLayer
/// 的呈现几何（transform.m11 + position），然后立刻提交——撤帧与写值一起上屏，中间
/// 不插一帧。返回采用的呈现缩放，呈现几何由 handedOverCenter 给出。
/// 交接时**不要**先撤帧再等下一帧写值：中间那一帧就是"卡片放大到全屏又缩回去"。
- (CGFloat)handOverFromAnimationWithScale:(CGFloat)scale center:(CGPoint)center;
/// 交接写回模型的中心（优先取 presentationLayer.position，无呈现层时为入参 center）。
@property (nonatomic, readonly) CGPoint handedOverCenter;
/// 本次交接是否真的读到了 presentationLayer。
@property (nonatomic, readonly) BOOL handedOverFromPresentation;

/// 逐帧接管：写缩放与中心。卡里只有一层底，跟着整张卡一起缩放，不用单独写。
- (void)applyScale:(CGFloat)scale center:(CGPoint)center;

@end

NS_ASSUME_NONNULL_END
