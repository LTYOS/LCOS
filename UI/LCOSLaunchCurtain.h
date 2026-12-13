//
//  LCOSLaunchCurtain.h
//  LCOS
//
//  打开应用时的那张卡：内容就是桌面上的那个图标，**非等比拉伸**铺满整张卡。
//  以 v1.0.173 真机录像为准（iOS 26）：卡片从图标矩形长到全屏矩形，圆角
//  从图标的 20pt 长到屏幕的 62pt，图标 2–3 帧内淡掉、后面整段是黑底，
//  接近全屏才淡入应用内容。
//
//  为什么内容是 CALayer 的 contents 而不是 UIImageView：
//  卡片的宽高是各自插值的（正方形 → 全屏矩形），子视图在 CA 动画期间不会跟着重排，
//  只会在小卡里露出一块裁切。contents + kCAGravityResize 由渲染服务器直接拉伸，
//  卡片多大多小，图标就正好铺满多大。
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCurtain : UIView

/// icon 为 nil 时是一张纯黑卡（仍然能当占位）。
+ (instancetype)curtainWithIcon:(nullable UIImage *)icon;

/// 起播：从 fromRect（图标正方形、半径 fromRadius）关键帧走到 toRect（整屏、半径 toRadius）。
/// 卡片层与图标层加同一组关键帧，图标永远正好铺满卡片；图标同时淡出。
- (void)startGeometryAnimationFromRect:(CGRect)fromRect
                                toRect:(CGRect)toRect
                            fromRadius:(CGFloat)fromRadius
                              toRadius:(CGFloat)toRadius
                              duration:(CFTimeInterval)duration
                                 steps:(NSInteger)steps
                          iconFadeTime:(CFTimeInterval)iconFadeTime;

/// 停掉独立动画，按屏幕上那一帧的呈现值定格。返回定格时的矩形、半径、进度。
- (CGRect)stopGeometryAnimationFreezingRect:(CGRect)fromRect toRect:(CGRect)toRect
                                     radius:(CGFloat *)outRadius
                                   progress:(CGFloat *)outProgress;

/// 逐帧接管：直接写矩形与半径（图标层跟着一起）。
- (void)applyRect:(CGRect)rect radius:(CGFloat)radius;
/// 图标层的可见度：0 = 只剩黑底，1 = 图标铺满整张卡。
- (void)setIconAlpha:(CGFloat)alpha;

@end

NS_ASSUME_NONNULL_END
