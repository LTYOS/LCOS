#pragma once

#import <UIKit/UIKit.h>

/// LCOS 右边缘手势区。视觉上只是导航条旁边的一条窄带，触摸面积可以覆盖整条右边。
@interface LCOSEdgeZone : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, copy) void (^onPan)(UIPanGestureRecognizer *gesture);
@property (nonatomic, copy) void (^onTap)(void);
/// 手指一落到窄带上就回调：条淡出后没有任何视觉提示，必须"摸到就亮"，
/// 而不是等一次完整 tap（划动一下就再也等不到）。
@property (nonatomic, copy) void (^onTouchDown)(void);
/// When YES the zone answers the whole right edge, not only the band next to the
/// navigation bar, so the gesture stays reachable after the bar has faded.
@property (nonatomic, assign) BOOL extendsToFullEdge;
@end
