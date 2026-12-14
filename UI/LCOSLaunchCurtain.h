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
//  3. 卡里的内容分两层（都铺满整张卡）：
//       - 底：冷启动有启动图 → 启动图（aspectFill）；没有 → 图标主色（图标最外圈
//             不透明像素的平均色）；热启动 → 透明，底下就是应用的活画面。
//       - 顶：图标。先"分析"图标再铺满：按白描边把图裁到描边以内（没有描边就是
//             原图），再用三段铺满——中间 60% 按原比例、上下各 20% 只做纵向拉伸。
//             裁完的四角不再是会放大的透明角，卡底又垫着图标主色，所以卡的四个角
//             一定有颜色，白描边也不会被拉进卡里。分析在后台预热（v1.0.177），
//             起播只读缓存；没算好就用原图。
//             点击那一刻它就从图标位铺满卡片，两帧内淡出。回桌面反过来：内容淡出、
//             图标淡入铺满，最后切成方形图标交棒给桌面图标。
//
//  为什么卡不跟着图标变形：图标变形是"卡里的一张图在拉伸"，卡本身永远是一个
//  等比缩放的圆角矩形。以前按"正方形 → 全屏矩形"插值宽高，同时插值圆角，
//  结果是卡在中途既不是图标也不是窗口，落地还要再对一次圆角——v1.0.173 真机
//  的"弧度变了 / 四角黑边 / 卡变小"都是这么来的。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 后台预热"图标怎么铺满卡片"的分析（裁白描边 + 取主色）。
/// 桌面建网格时对每个图标调一次；同一个图标只会真的算一遍。
/// 起播路径只读它填好的缓存——点击那一刻不跑任何逐像素代码。
FOUNDATION_EXPORT void LCOSCurtainPrewarmIcon(UIImage *icon);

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

/// 判据日志用：core=… fill=#RRGGBB src=… content=…；没有图标时是 core=0 fill=none。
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

/// 回桌面收尾：卡里的图标从"三段铺满"切成"卡内居中的正方形图标"（边长 = 卡宽），
/// 到位时正好和桌面图标同样大小、同一位置，交棒不会跳。
- (void)animateIconToSquareWithDuration:(CFTimeInterval)duration;

/// 图标可见度：0 = 只剩底，1 = 铺满整张卡。回桌面淡入用。
- (void)setIconAlpha:(CGFloat)alpha;
/// 回桌面：图标在 delay 之后用 duration 淡入（内容同时淡出），铺满整张卡。
/// 延迟是"全屏 → 卡2 → 卡1 → 图标淡入"这个顺序里的那段：图标要等卡走完小半程
/// 才开始出现，否则整段缩小的前 1/4 就被图标盖住了。
- (void)revealIconIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay;

@end

NS_ASSUME_NONNULL_END
