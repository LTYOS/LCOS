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
/// 回桌面时图标本体可能正在播 transform 关键帧；这里用 tile 的 bounds+center 取未变换几何。
- (CGRect)iconBodyFrame;

/// 回桌面跟随卡片（v1.0.204）：把调用方按卡片与页面轨迹采样好的 CA 关键帧挂到
/// 图标本体的 tile.layer.transform 上（模型层恒 identity，名称标签始终不缩放）。
/// 播放期间图标提到本视图最前、名称标签压到图标本体层下，大图标阶段隐藏阴影；
/// landingTime 秒后恢复名称标签层级与阴影。图标换用 LCOSHighResIcon 已缓存的
/// 高清图，没有则用 appModel.icon。模型层在关键帧结束后自然回到 identity。
- (void)playHomeFollowWithAnimation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime;

/// 复位：撤掉跟随关键帧、图标本体 transform 归 identity，并恢复名称标签层级、
/// 阴影与原图标图（作废尚未执行的 landing 恢复）。
- (void)resetHomeAnimation;

@end

NS_ASSUME_NONNULL_END
