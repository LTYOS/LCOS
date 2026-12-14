//
//  LCOSLaunchCurtain.h
//  LCOS
//
//  打开应用时的那张卡。v1.0.174 起的几何契约（冷启动 / 热启动 / 回桌面同一套）：
//
//  1. 卡片形状**从头到尾不变**：始终是客进程窗口的比例（440×956），图层圆角恒为
//     屏幕圆角 62（62 ÷ 440 ≈ 14.1%，和实时后台卡片缩到卡片位时同一个比例）。
//  2. 全程只做**等比缩放**：从图标中心、宽 = 图标宽（scale ≈ 68.5/440 ≈ 0.156）
//     滚到全屏 440×956。不改比例、不改圆角——屏幕上看到的圆角就是 62 × scale，
//     随缩放连续变化，落地那一帧正好是 62，和客进程窗口重合，落地零调整。
//  3. 卡里的内容分两层：
//       - 底：冷启动有启动图 → 启动图（aspectFill）；没有启动图 → **图标主色**
//             （16×16 降采样一次取平均色，主线程、单张）；热启动 → 透明，
//             底下就是应用的活画面。
//       - 顶：**正方形图标，全程不拉伸**：宽度 = 卡宽、上下居中、圆角按桌面图标的
//             比例遮罩（68.5 宽 / 圆角 20）。起播第一帧它就是桌面图标本人，
//             落地那一帧还是同一个形状，回桌面缩回图标位时正好叠在桌面图标上。
//             v1.0.178 起不再"拉伸铺满"：白描边被拉成方框、四角冒出黑楔子都是
//             拉伸造成的，不拉伸就不需要裁边、也不需要给四角垫色。
//             图标全程留着，客应用首帧到了跟整张卡一起淡掉（有启动图的冷启动
//             在启动图补进来那一刻淡掉）。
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
/// opaqueBase：YES = 冷启动（黑底或启动图，落地后可以淡出露出应用）；
///             NO  = 热启动（透明卡，底下就是应用活画面，不需要淡出换画面）。
+ (instancetype)curtainWithBaseImage:(nullable UIImage *)baseImage
                                icon:(nullable UIImage *)icon
                          opaqueBase:(BOOL)opaqueBase;

@property (nonatomic, readonly) BOOL opaqueBase;
/// 卡里有没有垫底的启动图：有就在起播那一刻把图标淡到图上（没有就等异步渲染）。
@property (nonatomic, readonly) BOOL hasBaseImage;

/// 判据日志用：fill=#RRGGBB src=WxH；取不到主色时是 fill=none。
@property (nonatomic, readonly) NSString *iconDiagnostics;

/// 启动图晚到（点击那一刻还没渲染完）：补进底层，并立刻开始图标淡出。
- (void)setBaseImage:(nullable UIImage *)image;

/// 起播：等比缩放 + 位移，CA 关键帧（宿主建窗时主线程被占住，显示链接一帧都不走）。
- (void)startScaleAnimationFromCenter:(CGPoint)fromCenter
                            fromScale:(CGFloat)fromScale
                             toCenter:(CGPoint)toCenter
                             duration:(CFTimeInterval)duration
                                steps:(NSInteger)steps;

/// 图标淡出（线性）。时长由调用方给，正常是两帧。
- (void)fadeIconOutIn:(CFTimeInterval)duration;

/// 停掉独立动画，按屏幕上那一帧的呈现值定格。返回定格的缩放与中心。
- (void)stopScaleAnimationFreezingCenter:(CGPoint *)outCenter scale:(CGFloat *)outScale;

/// 把起播动画整个撤掉、摆回起点：卡一帧都没上过屏时用（呈现层不存在，读到的
/// 只会是模型层的终态）。
- (void)resetScaleAnimationToCenter:(CGPoint)center scale:(CGFloat)scale;

/// 逐帧接管：写缩放与中心。图标层跟着整张卡一起缩放，不用单独写。
- (void)applyScale:(CGFloat)scale center:(CGPoint)center;

/// 图标可见度：0 = 只剩底，1 = 完全可见。回桌面淡入用。
- (void)setIconAlpha:(CGFloat)alpha;
/// 回桌面：图标在 delay 之后用 duration 淡入（卡缩到图标位那一帧它正好叠在桌面图标上）。
- (void)revealIconIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay;

@end

NS_ASSUME_NONNULL_END
