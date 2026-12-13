#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// iOS 26 风格的单个应用图标：圆角图标 + 下方名称标签
@interface LCOSAppIconView : UIView

@property (nonatomic, strong, readonly) LCOSAppModel *appModel;
@property (nonatomic, copy, nullable) void (^onTap)(LCOSAppModel *appModel);

- (instancetype)initWithAppModel:(LCOSAppModel *)appModel NS_DESIGNATED_INITIALIZER;

/// 图标本体（不含下方名称标签）在自己坐标里的正方形，68.5×68.5。
/// 打开应用的卡片就从这里长出来：用整个图标格 68.5×91.5 当起点，卡片会从名称底下冒出来。
- (CGRect)iconBodyFrame;

@end

NS_ASSUME_NONNULL_END
