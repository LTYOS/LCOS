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
//  3. 卡里的内容分三层：
//       - 底：冷启动 → **纯黑卡**；应用有启动图时，启动图晚到就把黑底换成启动图
//             （换的是图，不是颜色）。热启动 → 没有底，底下就是应用的活画面。
//             v1.0.179 起底是**淡入**的（0.12 秒）：起播第一帧只有图标，就是桌面
//             图标本人；卡长大的过程中底色才慢慢填满。这是回桌面"图标淡入"的反向。
//       - 中：**正方形图标，全程不拉伸**：宽度 = 卡宽、上下居中、圆角按桌面图标的
//             比例遮罩（68.5 宽 / 圆角 20）。起播第一帧它就是桌面图标本人。
//       - 顶：图标里的**按压反馈层**（30% 黑）。点击那一刻它把桌面上正在变暗的
//             图标接过来；v1.0.180 起图标 0.02 秒就开始淡出，这层跟着一起走，
//             反馈本体留在桌面上那颗图标上（点下去就暗，抬手前都看得见）。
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
                                icon:(nullable UIImage *)icon
                          opaqueBase:(BOOL)opaqueBase;

@property (nonatomic, readonly) BOOL opaqueBase;

/// 点击起播的第一步：把卡底藏起来、把图标的按压变暗接过来。
/// 必须在卡上屏之前调用（和建卡同一个 runloop），屏幕上不会看到任何中间态。
- (void)prepareForTapReveal;

/// 起播：卡底淡入。duration 由协调器按"卡片长到后台焦点卡大小"给出（≈0.066 秒），
/// 之后到全屏只剩纯缩放。
- (void)fadeBaseIn:(CFTimeInterval)duration;

/// 按压反馈的尾巴：delay 之后用 duration 回亮到 0。0 秒 = 立刻回亮。
- (void)recoverIconPressAfter:(CFTimeInterval)delay duration:(CFTimeInterval)duration;

/// 启动图晚到（点击那一刻还没渲染完）：补进底层，不掉 alpha（跟着卡底的淡入走）。
- (void)setBaseImage:(nullable UIImage *)image;

/// 起播：等比缩放 + 位移，CA 关键帧（宿主建窗时主线程被占住，显示链接一帧都不走）。
- (void)startScaleAnimationFromCenter:(CGPoint)fromCenter
                            fromScale:(CGFloat)fromScale
                             toCenter:(CGPoint)toCenter
                             duration:(CFTimeInterval)duration
                                steps:(NSInteger)steps;

/// 图标淡出（线性）。delay 之后开始——回桌面是"落地前 0.13 秒开始、0.09 秒淡入"，
/// 起播就是它的反向："起播 0.02 秒后开始、0.04 秒淡出"（必须在卡底不透明之前消失）。
- (void)fadeIconOutIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay;

/// 撤掉 CA 关键帧，只留模型层当前值。逐帧接管前必须调，否则动画会盖住显示链接。
- (void)stopScaleAnimation;

/// 逐帧接管：写缩放与中心。图标层跟着整张卡一起缩放，不用单独写。
- (void)applyScale:(CGFloat)scale center:(CGPoint)center;

/// 图标可见度：0 = 只剩底，1 = 完全可见。回桌面淡入用。
- (void)setIconAlpha:(CGFloat)alpha;
/// 回桌面：图标在 delay 之后用 duration 淡入（卡缩到图标位那一帧它正好叠在桌面图标上）。
- (void)revealIconIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay;

@end

NS_ASSUME_NONNULL_END
