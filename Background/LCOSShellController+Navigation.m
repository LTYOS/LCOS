#import "LCOSShellController+Private.h"
#import "LCOSLogManager.h"

@implementation LCOSShellController (Navigation)

- (void)showTapFeedback {
    if (self.isBackgroundVisible) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: tap feedback ignored background=1 transition=%d",
            self.name, self.transitionActive]];
        return;
    }
    if (self.transitionActive) {
        // 手势还在手指下：这是同一次手势的正常过程，别打断它。
        NSTimeInterval age = CFAbsoluteTimeGetCurrent() - self.transitionArmedAt;
        if (self.edgeGestureActive || age < 1.0) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: tap feedback ignored background=0 transition=1",
                self.name]];
            return;
        }
        // 手势被系统打断、转场状态卡住了：触摸自己把它收掉，反馈一定要给出去。
        // 以前这里直接 return，条一淡出就再也点不动，日志里也什么都没有。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: tap feedback recovered stale transition", self.name]];
        [self resetTransition];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: navigation tap feedback", self.name]];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeNavigationBar) object:nil];
    [self.navigationBar.layer removeAllAnimations];
    self.navigationBar.transform = CGAffineTransformIdentity;
    self.navigationBar.alpha = 0.85;
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
        self.navigationBar.transform = CGAffineTransformMakeTranslation(-3, 0);
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.15 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
            self.navigationBar.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
    [self performSelector:@selector(fadeNavigationBar) withObject:nil afterDelay:1.5];
}

- (void)fadeNavigationBar {
    // 只淡视觉；热区不淡、不挪，下一次触摸照样命中。
    if (self.transitionActive) return;
    [UIView animateWithDuration:0.3 animations:^{ self.navigationBar.alpha = 0; }];
}

@end
