#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// 回桌面图标本体的远边放大比例：卡片仍然不透明时 1.0 → 1.05，不能被看到。
FOUNDATION_EXPORT CGFloat const LCOSHomeIconPopScale;
/// 回桌面图标本体远边放大的时长（0.04 秒）。
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconPopDuration;
/// 回桌面图标本体从 1.05 缩到落点比例（0.94）并回中心的时长（0.10 秒）。
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconShrinkDuration;
/// 回桌面落地后图标本体从落点比例长回 1.0 的时长（0.13 秒）。
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconBounceDuration;
/// 图标可见收缩在卡片淡出进度中的起点比例：淡出到一半（alpha≈0.5）时才开始缩，确保缩小时图标已被看到。
FOUNDATION_EXPORT CGFloat const LCOSHomeIconShrinkStartOfFade;
/// 卡片淡出起点 fadeStartFraction（0=淡出开始，1=淡出结束）到图标开始收缩的绝对时刻：
/// holdEnd = cardDuration * (fadeStartFraction + LCOSHomeIconShrinkStartOfFade * (1 - fadeStartFraction))。
FOUNDATION_EXPORT CFTimeInterval LCOSHomeIconSettleHoldEnd(CGFloat fadeStartFraction, CFTimeInterval cardDuration);
/// 图标收尾总时长 = holdEnd + LCOSHomeIconShrinkDuration + LCOSHomeIconBounceDuration。
FOUNDATION_EXPORT CFTimeInterval LCOSHomeIconSettleTotalDuration(CGFloat fadeStartFraction, CFTimeInterval cardDuration);

/// iOS 26 风格的单个应用图标：圆角图标 + 下方名称标签
@interface LCOSAppIconView : UIView

@property (nonatomic, strong, readonly) LCOSAppModel *appModel;
@property (nonatomic, copy, nullable) void (^onTap)(LCOSAppModel *appModel);

- (instancetype)initWithAppModel:(LCOSAppModel *)appModel NS_DESIGNATED_INITIALIZER;

/// 图标本体（不含下方名称标签）在自己坐标里的正方形，68.5×68.5。
/// 打开应用的卡片就从这里长出来：用整个图标格 68.5×91.5 当起点，卡片会从名称底下冒出来。
/// 回桌面时图标本体可能正在播 transform 关键帧；这里用 tile 的 bounds+center 取未变换几何。
- (CGRect)iconBodyFrame;

/// 回桌面：只给图标本体（iconImageView + highlightView，不含名称）播一条 settle 关键帧。
/// landingScale 是图标自身的落点比例（如 0.94），不是任务/图标尺寸比。
/// allowPop=YES 且淡出开始不早于 0.04 秒时：先远边固定、不可见地 1.0→1.05 并保持；
/// 到卡片淡出中段（holdEnd）再以 0.10s 缩回 landingScale 并回到本体中心，最后以 0.13s 回弹到 1.0。
/// allowPop=NO 时保持 1.0 到 holdEnd，再缩回 landingScale 并回弹。
/// 总时长由 LCOSHomeIconSettleTotalDuration 给出；模型层恒 identity，名称标签始终不缩放。
- (void)playHomeSettleWithLandingScale:(CGFloat)landingScale
                    fadeStartFraction:(CGFloat)fadeStartFraction
                        cardDuration:(CFTimeInterval)cardDuration
                             allowPop:(BOOL)allowPop;

/// 复位：撤掉回桌面的 settle 关键帧，图标本体 transform 归 identity。
- (void)resetHomeAnimation;

@end

NS_ASSUME_NONNULL_END
