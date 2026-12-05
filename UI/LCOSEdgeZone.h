#pragma once

#import <UIKit/UIKit.h>

/// LCOS 右边缘手势区：视觉上是一条窄胶囊，热区就是它自己的 32pt 宽、238pt 高。
/// 不做整条边、不随导航条淡出而缩小或移动——用户的要求是"条淡出，热区留在原处"。
@interface LCOSEdgeZone : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy) void (^onPan)(UIPanGestureRecognizer *gesture);
@property (nonatomic, copy) void (^onTap)(void);
/// 手指一落到窄带上就回调：条淡出后没有任何视觉提示，必须"摸到就亮"。
@property (nonatomic, copy) void (^onTouchDown)(CGPoint point);
/// 手指离开（抬起或被打断）：用来解开"手势在飞"的标记，避免它永久挂住。
@property (nonatomic, copy) void (^onTouchUp)(void);
@end
