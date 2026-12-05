#import "LCOSShellController+Private.h"
#import "LCOSLogManager.h"

@implementation LCOSShellController (Navigation)

// 视觉反馈不读任何转场状态：手指落在热区，条就必须亮。
// 以前这里被 transitionActive / edgeGestureActive 拦住，一次被打断的手势
// 就能让条永久不亮，而且日志里什么都不写——"消失后再也点不动"就是它。
- (void)flashNavigationBar {
    if (self.isBackgroundVisible) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: navigation flash bar(alpha=%.2f) transition=%d gesture=%d",
        self.name, self.navigationBar.alpha, self.transitionActive, self.edgeGestureActive]];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeNavigationBar) object:nil];
    [self.navigationBar.layer removeAllAnimations];
    self.navigationBar.alpha = 1.0;
    // 只有没有手势在飞时才做回弹，避免和跟手缩放抢同一个 transform。
    if (!self.transitionActive) {
        self.navigationBar.transform = CGAffineTransformIdentity;
        [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
            self.navigationBar.transform = CGAffineTransformMakeTranslation(-3, 0);
        } completion:^(BOOL finished) {
            [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.15 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
                self.navigationBar.transform = CGAffineTransformIdentity;
            } completion:nil];
        }];
    }
    [self performSelector:@selector(fadeNavigationBar) withObject:nil afterDelay:1.5];
}

// 条"闲下来"时的透明度下限。iOS 的主屏指示条也是变暗但不消失——应用在前台时
// 条永远留一个可见锚点，用户不会面对一条空白的右边缘不知道往哪摸。
- (CGFloat)navigationBarIdleAlpha {
    if (!self.fromLCOS) return 0.0;
    if (self.isDesktopFrontmost) return 0.0;
    if (self.isBackgroundVisible) return 0.0;
    if (!self.hasActiveTask) return 0.0;
    return 0.22;
}

- (void)fadeNavigationBar {
    // 只淡视觉；热区不淡、不挪，下一次触摸照样命中。
    if (self.transitionActive) return;
    if (self.isBackgroundVisible) return;
    CGFloat idle = [self navigationBarIdleAlpha];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: navigation fade to %.2f", self.name, idle]];
    [UIView animateWithDuration:0.3 animations:^{ self.navigationBar.alpha = idle; }];
}

@end
