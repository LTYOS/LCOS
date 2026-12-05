#import "LCOSCore+Private.h"
#import "LCOSShellController+Private.h"
#import "LCOSNavigationBar.h"
#import "LCOSEdgeZone.h"
#import "LCOSLogManager.h"
#import "LCOSTaskRegistry.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

#pragma mark - Core 侧：一个模式、一条条、一块面

// 触摸面是一块真实视图（1.0.118 用过的 LCOSEdgeZone），挂在"内容所在的那个
// 窗口"根视图的最上层。1.0.124 改成窗口级手势之后，应用在前台时 overlay 不再
// 是触摸目标，挂在它身上的识别器收不到任何手指——条再也不会亮。视图跟着内容
// 走就没有这个前提：应用能点，说明应用所在窗口在触摸链里，视图就在同一窗口的
// 最上面。仍然只有一块面，标准模式与后台页没有它。

// 文件内先用后定义的方法，提前声明，避免编译告警。
@interface LCOSCore (EdgeInternal)
- (void)edgeSurfaceTouchedAtPoint:(CGPoint)point;
- (void)edgeSurfacePanned:(UIPanGestureRecognizer *)gesture;
@end


@implementation LCOSCore (Edge)

// 模式是唯一判据：条在不在、返回去哪、后台开不开，全都由它决定。
- (LCOSNavigationMode)navigationMode {
    if (self.isBackgroundVisible) return LCOSNavigationModeBackground;
    if (self.isLauncherVisible) return LCOSNavigationModeDesktop;
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    if ([registry activeTaskFromLCOS:YES] != nil) {
        return self.lcosShell.standardGuest ? LCOSNavigationModeStandardApp : LCOSNavigationModeMultitaskApp;
    }
    if ([registry activeTaskFromLCOS:NO] != nil) {
        return self.nativeShell.standardGuest ? LCOSNavigationModeStandardApp : LCOSNavigationModeMultitaskApp;
    }
    return LCOSNavigationModeLiveContainer;
}

- (BOOL)edgeBarAvailable {
    LCOSNavigationMode mode = [self navigationMode];
    return mode == LCOSNavigationModeDesktop ||
           mode == LCOSNavigationModeLiveContainer ||
           mode == LCOSNavigationModeMultitaskApp;
}

// 触摸面跟着内容走：任务视图所在的窗口 → 桌面所在的窗口 → 捕获到的宿主窗口。
// 结构式布局下这三者都是宿主窗口；只有桌面还留在 overlay 时才会是 overlay。
- (UIWindow *)edgeHostWindow {
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    UIView *task = [registry activeTaskFromLCOS:YES] ?: [registry activeTaskFromLCOS:NO];
    if (task.window) return task.window;
    UIView *launcher = self.launcherContainer.view;
    if (launcher.window) return launcher.window;
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    if (host) return host;
    return self.overlayWindow;
}

- (BOOL)edgeSurfaceEnabled {
    return [self edgeBarAvailable];
}

- (CGRect)edgeStripRectInWindow:(UIWindow *)window {
    CGFloat width = window.bounds.size.width;
    CGFloat height = window.bounds.size.height;
    CGFloat zoneWidth = MAX(32.0, width * 0.07);
    CGFloat barHeight = 150.0;
    return CGRectMake(width - zoneWidth, (height - barHeight) / 2 - 44, zoneWidth, barHeight + 88);
}

- (CGRect)edgeBarRectInWindow:(UIWindow *)window {
    CGFloat width = window.bounds.size.width;
    CGFloat height = window.bounds.size.height;
    return CGRectMake(width - 2 - 23.0, (height - 150.0) / 2, 23.0, 150.0);
}

// 谁拥有前台，这次手势就归谁。标准和后台没有目标。
- (LCOSShellController *)edgeTargetShell {
    switch ([self navigationMode]) {
        case LCOSNavigationModeDesktop: return self.lcosShell;
        case LCOSNavigationModeMultitaskApp: {
            LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
            return [registry activeTaskFromLCOS:YES] != nil ? self.lcosShell : self.nativeShell;
        }
        case LCOSNavigationModeLiveContainer: return self.nativeShell;
        default: return nil;
    }
}

- (LCOSNavigationBar *)edgeBar {
    LCOSNavigationBar *bar = objc_getAssociatedObject(self, @selector(edgeBar));
    if (bar) return bar;
    bar = [[LCOSNavigationBar alloc] initWithFrame:CGRectZero];
    bar.userInteractionEnabled = NO;
    bar.alpha = 0;
    objc_setAssociatedObject(self, @selector(edgeBar), bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return bar;
}

- (LCOSEdgeZone *)edgeSurface {
    LCOSEdgeZone *zone = objc_getAssociatedObject(self, @selector(edgeSurface));
    if (zone) return zone;
    zone = [[LCOSEdgeZone alloc] initWithFrame:CGRectZero];
    zone.backgroundColor = UIColor.clearColor;
    zone.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                            UIViewAutoresizingFlexibleTopMargin |
                            UIViewAutoresizingFlexibleBottomMargin;
    __weak typeof(self) weakSelf = self;
    zone.onTouchDown = ^(CGPoint point) { [weakSelf edgeSurfaceTouchedAtPoint:point]; };
    zone.onTap = ^{ [weakSelf flashEdgeBar]; };
    zone.onPan = ^(UIPanGestureRecognizer *gesture) { [weakSelf edgeSurfacePanned:gesture]; };
    objc_setAssociatedObject(self, @selector(edgeSurface), zone, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return zone;
}

- (void)refreshEdgeSurface {
    LCOSEdgeZone *zone = [self edgeSurface];
    LCOSNavigationBar *bar = [self edgeBar];
    UIWindow *window = [self edgeHostWindow];
    BOOL available = [self edgeBarAvailable];
    if (!window || !available) {
        [zone removeFromSuperview];
        [bar removeFromSuperview];
        bar.alpha = 0;
        return;
    }
    UIView *root = window.rootViewController.view ?: window;
    BOOL moved = (zone.superview != root);
    CGRect strip = [self edgeStripRectInWindow:window];
    if (moved) {
        [zone removeFromSuperview];
        [root addSubview:zone];
    }
    zone.frame = strip;
    // 宿主的布局会把任务容器重新提到最前，所以每次刷新都再把我面放到最上层。
    [root bringSubviewToFront:zone];
    if (bar.superview != window) {
        [bar removeFromSuperview];
        [window addSubview:bar];
    }
    bar.frame = [self edgeBarRectInWindow:window];
    [window bringSubviewToFront:bar];
    if (moved) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: surface ready mode=%ld window=%@ host=%@ strip=%@",
            (long)[self navigationMode], NSStringFromClass(window.class),
            NSStringFromClass(root.class), NSStringFromCGRect(strip)]];
    }
}

- (void)edgeSurfaceTouchedAtPoint:(CGPoint)point {
    if (![self edgeBarAvailable]) return;
    LCOSEdgeZone *zone = [self edgeSurface];
    UIWindow *window = zone.window;
    CGPoint inWindow = window ? [zone convertPoint:point toView:window] : point;
    LCOSShellController *shell = [self edgeTargetShell];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"EDGE surface touch window=%@ x=%.0f y=%.0f",
        window ? NSStringFromClass(window.class) : @"none", inWindow.x, inWindow.y]];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"EDGE touch down mode=%ld p=(%.0f,%.0f) bar=%.2f tr=%d",
        (long)[self navigationMode], inWindow.x, inWindow.y, self.edgeBar.alpha, shell.transitionActive]];
    [self flashEdgeBar];
}

- (void)edgeSurfacePanned:(UIPanGestureRecognizer *)gesture {
    UIWindow *window = gesture.view.window;
    if (gesture.state == UIGestureRecognizerStateBegan) {
        CGPoint translation = [gesture translationInView:window];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"EDGE pan began t=(%.0f,%.0f)", translation.x, translation.y]];
    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled ||
               gesture.state == UIGestureRecognizerStateFailed) {
        CGPoint translation = [gesture translationInView:window];
        CGPoint velocity = [gesture velocityInView:window];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"EDGE pan ended state=%ld t=(%.0f,%.0f) v=(%.0f,%.0f)",
            (long)gesture.state, translation.x, translation.y, velocity.x, velocity.y]];
    }
    LCOSShellController *shell = [self edgeTargetShell];
    if (!shell) return;
    if (gesture.state == UIGestureRecognizerStateBegan) {
        // 真正开始拖动：停掉点亮时的回弹，条从此交给跟手进度控制。
        LCOSNavigationBar *bar = self.edgeBar;
        [bar.layer removeAllAnimations];
        bar.transform = CGAffineTransformIdentity;
        bar.alpha = 1.0;
    }
    [shell handleEdge:gesture];
}

// 点一下的反馈沿用 1.0.118 的动画：先亮到 0.85，往左顶 3pt，再弹簧回位，
// 1.5 秒后淡出。不是硬切 alpha。
- (void)flashEdgeBar {
    if (![self edgeBarAvailable]) return;
    LCOSNavigationBar *bar = self.edgeBar;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeEdgeBar) object:nil];
    [bar.layer removeAllAnimations];
    bar.transform = CGAffineTransformIdentity;
    bar.alpha = 0.85;
    [UIView animateWithDuration:0.12 delay:0
        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{
            bar.transform = CGAffineTransformMakeTranslation(-3, 0);
        } completion:^(BOOL finished) {
            // 动画被打断（例如手指已经开始拖动）就不再回弹，条交给跟手进度。
            if (!finished) return;
            [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.15
                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                animations:^{
                    bar.transform = CGAffineTransformIdentity;
                } completion:nil];
        }];
    [self performSelector:@selector(fadeEdgeBar) withObject:nil afterDelay:1.5];
}

- (void)fadeEdgeBar {
    if (![self edgeBarAvailable]) { self.edgeBar.alpha = 0; return; }
    [UIView animateWithDuration:0.3 animations:^{ self.edgeBar.alpha = 0; }];
}

@end
