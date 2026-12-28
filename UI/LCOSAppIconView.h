#pragma once

#import <UIKit/UIKit.h>

@class CAKeyframeAnimation;
@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// iOS 26 风格的单个应用图标：圆角图标 + 下方名称标签
@interface LCOSAppIconView : UIView

@property (nonatomic, strong, readonly) LCOSAppModel *appModel;
@property (nonatomic, copy, nullable) void (^onTap)(LCOSAppModel *appModel);

- (instancetype)initWithAppModel:(LCOSAppModel *)appModel NS_DESIGNATED_INITIALIZER;

/// 图标本体（不含下方名称标签）在自己坐标里的正方形，68.5×68.5。
/// 打开应用的卡片就从这里长出来：用整个图标格 68.5×91.5 当起点，卡片会从名称底下冒出来。
/// 回桌面/启动跟飞时图标本体可能正在播 transform 关键帧；这里用 tile 的 bounds+center 取未变换几何。
- (CGRect)iconBodyFrame;

/// 回桌面跟随卡片（v1.0.204）：把调用方按卡片与页面轨迹采样好的 CA 关键帧挂到
/// 图标本体的 tile.layer.transform 上（模型层恒 identity，名称标签始终不缩放）。
/// 播放期间图标提到本视图最前、名称标签压到图标本体层下，大图标阶段隐藏阴影；
/// landingTime 秒后恢复名称标签层级与阴影。始终使用 appModel.icon。
- (void)playHomeFollowWithAnimation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime;

/// 启动跟飞（v1.0.205）：桌面图标本体直接从原尺寸放大到卡片透明度到 1 的那一档，
/// 不缩小、不回弹、不飞回。独立于回桌面跟飞的 key 与代次，可被选择性保留。
- (void)playLaunchFollowWithAnimation:(CAKeyframeAnimation *)animation
                          landingTime:(CFTimeInterval)landingTime;

/// 复位回桌面跟飞：只撤回桌面 key/代次并恢复标签层级与阴影；启动跟飞仍活跃时保留它。
- (void)resetHomeAnimation;

/// 复位启动跟飞：只撤启动 key/代次；回桌面跟飞仍活跃时保留它。
- (void)resetLaunchAnimation;

/// 名称标签在目标视图坐标里的矩形（局部文字阴影采样用）。
- (CGRect)nameLabelFrameInView:(nullable UIView *)view;

/// 局部文字阴影（v1.0.207）：按标签区域壁纸平均线性亮度切换 nameLabel.layer 的黑色柔边阴影。
/// 只在首次判据或开关翻转时改写 layer 阴影属性；亮处加黑色柔边阴影，暗处/无壁纸不加。
- (void)updateLocalTextShadowForLuma:(CGFloat)luma screenRect:(CGRect)screenRect;

@end

NS_ASSUME_NONNULL_END
