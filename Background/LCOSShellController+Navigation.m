#import "LCOSShellController+Private.h"
#import "LCOSLogManager.h"

@implementation LCOSShellController (Navigation)

- (void)showTapFeedback {
    if (self.isBackgroundVisible || self.transitionActive) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: tap feedback ignored background=%d transition=%d",
            self.name, self.isBackgroundVisible, self.transitionActive]];
        return;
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
    if (self.transitionActive) return;
    [UIView animateWithDuration:0.3 animations:^{ self.navigationBar.alpha = 0; }];
}

@end
