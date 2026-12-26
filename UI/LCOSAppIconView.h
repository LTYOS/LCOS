#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// 回桌面图标本体的远边放大比例：卡片仍然不透明时 1.0 → 1.05，不能被看到。
FOUNDATION_EXPORT CGFloat const LCOSHomeIconPopScale;
/// 回桌面图标本体远边放大的时长（0.04 秒）。
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconPopDuration;
/// 回桌面落地后图标本体从落点长回 1.0 的时长（0.13 秒）。
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconBounceDuration;

/// iOS 26 风格的单个应用图标：圆角图标 + 下方名称标签
@interface LCOSAppIconView : UIView

@property (nonatomic, strong, readonly) LCOSAppModel *appModel;
@property (nonatomic, copy, nullable) void (^onTap)(LCOSAppModel *appModel);

- (instancetype)initWithAppModel:(LCOSAppModel *)appModel NS_DESIGNATED_INITIALIZER;

/// 图标本体（不含下方名称标签）在自己坐标里的正方形，68.5×68.5。
/// 打开应用的卡片就从这里长出来：用整个图标格 68.5×91.5 当起点，卡片会从名称底下冒出来。
/// 回桌面时图标本体可能正在播 transform 关键帧；这里用 tile 的 bounds+center 取未变换几何。
- (CGRect)iconBodyFrame;

/// 回桌面：只给图标本体（iconImageView + highlightView，不含名称）播一条 transform 关键帧。
/// landingScale 是图标自身的落点比例（如 0.94），不是任务/图标尺寸比。
/// allowPop=YES 且淡出开始不早于 0.04 秒时：先远边固定、不可见地 1.0→1.05，
/// 淡出起点从 1.05 缩回 landingScale 并回到本体中心；allowPop=NO 时全程 1.0→landingScale。
/// 远边只在图标露出来时才动，名称标签始终不缩放。
- (void)playHomeShrinkWithLandingScale:(CGFloat)landingScale
                   shrinkStartFraction:(CGFloat)shrinkStartFraction
                              duration:(CFTimeInterval)duration
                              allowPop:(BOOL)allowPop;

/// 回桌面落地后：从 fromScale 单向长回 1.0（LCOSHomeIconBounceDuration，ease-out）。
- (void)playHomeBounceFromScale:(CGFloat)fromScale;

/// 复位：撤掉回桌面的收缩/回弹关键帧，图标本体 transform 归 identity。
- (void)resetHomeAnimation;

@end

NS_ASSUME_NONNULL_END
