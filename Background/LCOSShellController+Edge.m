//
//  LCOSShellController+Edge.m
//  LCOS.dylib
//  右边缘的起手、门槛、返回桌面 / 进后台，以及跟手进度。
//
//  铁律：热区几何不动（32 x (150+88)），导航条淡出不影响热区；这里只负责
//  "这次触摸算不算一次手势"。手指轻点不会进入转场，移动超过 8pt 才起手。
//

#import "LCOSShellController+Private.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSCore+Private.h"
#import "LCOSTaskRegistry.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

@implementation LCOSShellController (Edge)

// 一次边缘触摸的完整现场：以后"点了没反应"只有三种可能，这一行就能分辨——
// 没收到（没有这行）／收到了但走到别处（看 bg/task/state）／收到了但条没画（看 bar）。
- (void)edgeTouchDown:(CGPoint)point {
    [self edgeTouchDown:point via:@"overlay"];
}

- (void)edgeTouchDown:(CGPoint)point via:(NSString *)via {
    UIView *zone = [via isEqualToString:@"host"] ? self.mirrorZone : self.edgeZone;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"EDGE touch down shell=%@ via=%@ p=(%.0f,%.0f) bar=%.2f zone(h=%d e=%d f=%@) tr=%d ges=%d bg=%d task=%d state=%d",
        self.name, via, point.x, point.y, self.navigationBar.alpha,
        zone.hidden, zone.userInteractionEnabled, NSStringFromCGRect(zone.frame),
        self.transitionActive, self.edgeGestureActive, self.isBackgroundVisible,
        self.hasActiveTask, self.taskState != nil]];
    // 上一次手势被系统打断时可能留下 edgeGestureActive；手指重新落下，先把它解开。
    if (!self.transitionActive) self.edgeGestureActive = NO;
    [self flashNavigationBar];
}

- (void)edgeTouchUp {
    // 手指抬起一定发生，比 pan 的状态机可靠，闩锁在这里必须自己解开。
    if (!self.transitionActive) self.edgeGestureActive = NO;
}

// 真正开始一次转场：点按路径不会走到这里。
- (void)armEdgeTransition {
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: edge arm enter travel=%.0f tr=%d task=%d state=%d",
        self.name, self.travel, self.transitionActive, self.hasActiveTask, self.taskState != nil]];
    if (self.transitionActive) return;
    self.transitionArmedAt = CFAbsoluteTimeGetCurrent();
    if (self.isDesktopFrontmost) {
        self.transitionActive = YES;
        self.openingSwitcher = YES;
        self.navigationBar.transform = CGAffineTransformIdentity;
        self.navigationBar.alpha = 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin (desktop to switcher)", self.name]];
        return;
    }
    self.transitionActive = YES;
    [self prepareTaskStage];
    if (self.hasActiveTask && !self.taskState) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (no verified task stage)", self.name]];
        [self resetTransition];
        return;
    }
    self.navigationBar.transform = CGAffineTransformIdentity;
    self.navigationBar.alpha = 1;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: navigation began", self.name]];
}

- (void)handleEdge:(UIPanGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self.overlay];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.edgeGestureActive = YES;
        self.edgeRejected = NO;
        self.travel = 0;
        self.lastTaskIsBackground = NO;
        if (self.isBackgroundVisible || self.overlay.rootViewController.presentedViewController) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (background or modal)", self.name]];
            [self resetTransition];
            // 不再用 gesture.enabled = NO/YES 重置识别器：那会吞掉 Ended，
            // edgeGestureActive 就永远停在 YES，后面的触摸全被当成"手势还在飞"。
            self.edgeGestureActive = NO;
            return;
        }
        if (self.transitionActive) {
            // 上一次手势被系统打断时可能留下转场状态；新触摸必须能自己恢复，
            // 否则条淡出之后每一次触摸都被静默丢弃。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin recovered stale transition", self.name]];
            [self resetTransition];
            // resetTransition 会清掉"手势在飞"的标记，当前这一根手指要重新记上。
            self.edgeGestureActive = YES;
        }
        self.launchingBackground = NO;
        self.dwellReached = NO;
        self.openingSwitcher = NO;
        self.startX = point.x;
        // 桌面且没有后台任务：iOS 的空主屏不会因为右划就打开多任务。
        if (self.isDesktopFrontmost && ![self.tasks hasRunningTasksFromLCOS:self.fromLCOS]) {
            self.edgeRejected = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge ignored, no background task", self.name]];
            return;
        }
        // 只亮条，不进转场：是否起手由 Changed 的距离决定。
        self.navigationBar.transform = CGAffineTransformIdentity;
        self.navigationBar.alpha = 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge armed", self.name]];
        return;
    }

    if (gesture.state == UIGestureRecognizerStateChanged) {
        if (self.edgeRejected) return;
        CGPoint translation = [gesture translationInView:self.overlay];
        if (!self.transitionActive) {
            // 8pt、且方向偏左才算一次手势。轻点、抖动、竖向滚动都留在应用手里。
            BOOL leftward = translation.x <= -8.0 &&
                fabs(translation.y) <= fabs(translation.x) * 0.5;
            if (!leftward) return;
            [self armEdgeTransition];
            if (!self.transitionActive) return;
        }
        if (translation.x >= -6 || fabs(translation.y) > fabs(translation.x) * 2.0) {
            self.travel = 0;
            [self cancelDwell];
            self.dwellReached = NO;
            return;
        }
        self.travel = MAX(0, -translation.x);
        if (self.openingSwitcher || self.launchingBackground) return;
        if (self.travel >= 8) {
            if (self.dwellTimer && hypot(point.x - self.dwellPoint.x, point.y - self.dwellPoint.y) > 6) {
                [self cancelDwell];
                self.lastTaskIsBackground = NO;
            }
            [self scheduleDwellAtPoint:point];
        } else { [self cancelDwell]; self.dwellReached = NO; }
        [self updateInteractiveProgress];
        return;
    }

    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) {
        self.edgeGestureActive = NO;
        [self cancelDwell];
        if (!self.transitionActive) {
            // 只是一次点按：亮条并留出 1.5 秒可见窗口，不返回、不进后台。
            self.navigationBar.transform = CGAffineTransformIdentity;
            self.navigationBar.alpha = 1;
            [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeNavigationBar) object:nil];
            [self performSelector:@selector(fadeNavigationBar) withObject:nil afterDelay:1.5];
            return;
        }
        if (self.openingSwitcher) {
            self.openingSwitcher = NO;
            CGFloat edgeVelocity = [gesture velocityInView:self.overlay].x;
            BOOL swipe = gesture.state == UIGestureRecognizerStateEnded &&
                (self.travel >= 8 || (self.travel >= 4 && edgeVelocity < -120));
            if (swipe) {
                [self showBackground];
            } else {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"%@: desktop edge cancelled travel=%.1f velocity=%.0f state=%ld",
                    self.name, self.travel, edgeVelocity, (long)gesture.state]];
                [self resetTransition];
            }
            return;
        }
        BOOL dwell = self.dwellReached;
        self.dwellReached = NO;
        CGFloat velocity = [gesture velocityInView:self.overlay].x;
        BOOL home = gesture.state == UIGestureRecognizerStateEnded && !self.launchingBackground && !dwell &&
            ((self.travel > 24 && velocity < -120) || self.travel > 64);
        if (self.isBackgroundVisible) { [self resetTransition]; return; }
        if (self.standardGuest && home) {
            [LCOSCore.sharedInstance returnToLiveContainer];
            [self resetTransition];
            return;
        }
        if (!self.taskState) home = NO;
        [self finishTransitionHome:home cancelled:gesture.state != UIGestureRecognizerStateEnded];
    }
}

- (void)updateInteractiveProgress {
    if (!self.taskState || !self.activeTask) return;
    self.lastTaskIsBackground = self.dwellTimer != nil || self.dwellReached;
    // A dwell is a card transition, not a home transition. Do not run the
    // home scale/alpha path and then apply another card scale on top.
    if (self.lastTaskIsBackground) {
        self.navigationBar.transform = CGAffineTransformIdentity;
        return;
    }
    CGFloat progress = MIN(1, MAX(0, self.travel / MAX(80, self.overlay.bounds.size.width * 0.42)));
    self.activeTask.transform = CGAffineTransformMakeScale(1 - 0.22 * progress, 1 - 0.22 * progress);
    self.activeTask.alpha = 1 - 0.65 * progress;
    self.activeTask.layer.cornerRadius = 60 * progress;
    self.activeTask.layer.masksToBounds = YES;
    self.navigationBar.transform = CGAffineTransformMakeScale(1 - 0.22 * progress, 1 - 0.22 * progress);
}

- (void)finishTransitionHome:(BOOL)home cancelled:(BOOL)cancelled {
    if (home) {
        if (!LCOSCore.sharedInstance.desktopInHostWindow) {
            // 退回模式：桌面藏在 overlay 里，任何淡出都会先露出 LiveContainer。
            [self returnHome];
            return;
        }
        // 结构式层级：桌面就在任务层下面，任务缩小、淡出时露出的是桌面。
        // 这也是以后做"缩回桌面"动画的正确位置，不会露出宿主界面。
        [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
            self.activeTask.transform = CGAffineTransformMakeScale(0.94, 0.94);
            self.activeTask.alpha = 0;
            self.navigationBar.alpha = 0;
        } completion:^(BOOL finished) { [self returnHome]; }];
        return;
    }
    CGAffineTransform original = self.taskState ? [self.taskState[@"transform"] CGAffineTransformValue] : CGAffineTransformIdentity;
    CGFloat originalAlpha = self.taskState ? [self.taskState[@"alpha"] doubleValue] : 1;
    CGFloat originalRadius = self.taskState ? [self.taskState[@"radius"] doubleValue] : 0;
    [UIView animateWithDuration:0.20 animations:^{
        self.activeTask.transform = original;
        self.activeTask.alpha = originalAlpha;
        self.activeTask.layer.cornerRadius = originalRadius;
        self.navigationBar.transform = CGAffineTransformIdentity;
    } completion:^(BOOL finished) {
        [self cancelTransition];
        // cancelTransition 会把条清零。手势没走成也要留下"条在这里"的提示：
        // 再给 2 秒可见窗口，而不是点了一下什么都没有。
        self.navigationBar.transform = CGAffineTransformIdentity;
        self.navigationBar.alpha = 1;
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeNavigationBar) object:nil];
        [self performSelector:@selector(fadeNavigationBar) withObject:nil afterDelay:2.0];
    }];
}

@end
