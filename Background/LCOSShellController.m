#import "LCOSShellController.h"
#import "LCOSTaskRegistry.h"
#import "LCOSBackgroundView.h"
#import "LCOSNavigationBar.h"
#import "LCOSLogManager.h"
#import "LCOSPassThroughWindow.h"
#import "LCOSLaunchBridge.h"
#import "LCOSCore.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSEdgeZone.h"
#import "LCOSCore+Private.h"
#import <QuartzCore/QuartzCore.h>


#import "LCOSShellController+Private.h"

@implementation LCOSShellController

- (instancetype)initWithOverlay:(UIWindow *)overlay fromLCOS:(BOOL)fromLCOS {
    self = [super init];
    if (self) {
        _fromLCOS = fromLCOS;
        _overlay = overlay;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(hostTaskDidExit:) name:@"LCOSTaskDidExitNotification" object:nil];
        [self setupNavigation];
    }
    return self;
}

- (UIView *)root { return self.overlay.rootViewController.view; }
- (LCOSTaskRegistry *)tasks { return [LCOSTaskRegistry shared]; }
- (NSString *)name { return self.fromLCOS ? @"LCOSShell" : @"NativeShell"; }

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)hostTaskDidExit:(NSNotification *)notification {
    UIView *task = [notification.object isKindOfClass:UIView.class] ? notification.object : nil;
    if (!task) return;
    if (self.isBackgroundVisible) [self.switcher removeTaskFromCards:task];
    if (self.activeTask == task) {
        [self restoreTaskStage];
        self.activeTask = nil;
        self.hasActiveTask = NO;
        [self resetTransition];
    }
    // Closing the last app from the switcher lands on the LCOS desktop, never on
    // an empty switcher or the host's native interface.
    if (self.isBackgroundVisible && [self.tasks runningTasksFromLCOS:self.fromLCOS].count == 0) {
        [self hideBackground];
    }
}

- (void)setLauncherView:(UIView *)launcherView { _launcherView = launcherView; }

- (void)bringSystemChromeToFront {
    UIView *root = self.root;
    if (self.navigationBar.superview == root) [root bringSubviewToFront:self.navigationBar];
    if (self.edgeZone.superview == root) [root bringSubviewToFront:self.edgeZone];
}

- (void)enableStandardGuestNavigation {
    self.standardGuest = YES;
    [self updateNavigation];
}

- (void)setupNavigation {
    UIView *root = self.root;
    CGFloat width = root.bounds.size.width;
    CGFloat zoneWidth = MAX(32.0, width * 0.07);
    CGFloat barWidth = 23.0;
    CGFloat barHeight = 150.0;
    self.navigationBar = [[LCOSNavigationBar alloc] initWithFrame:CGRectMake(width - 2 - barWidth, (root.bounds.size.height - barHeight) / 2, barWidth, barHeight)];
    self.navigationBar.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.navigationBar.userInteractionEnabled = NO;
    self.navigationBar.alpha = 0;
    [root addSubview:self.navigationBar];
    self.edgeZone = [[LCOSEdgeZone alloc] initWithFrame:CGRectMake(width - zoneWidth, (root.bounds.size.height - barHeight) / 2 - 44, zoneWidth, barHeight + 88)];
    self.edgeZone.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.edgeZone.backgroundColor = UIColor.clearColor;
    __weak typeof(self) weakSelf = self;
    self.edgeZone.onPan = ^(UIPanGestureRecognizer *gesture) { [weakSelf handleEdge:gesture]; };
    self.edgeZone.onTap = ^{ [weakSelf showTapFeedback]; };
    self.edgeZone.onTouchDown = ^{ [weakSelf showTapFeedback]; };
    [root addSubview:self.edgeZone];
    _navigationZone = self.edgeZone;
    [self updateNavigation];
}

- (void)updateNavigation {
    BOOL nativeNavigationEnabled = LCOSNativeInteractionEnabled();
    if (!self.fromLCOS && !nativeNavigationEnabled) {
        // This switch owns only the native navigation strip and switcher.
        // Dock's independent upward gesture remains available.
        if (self.isBackgroundVisible) [self hideBackground];
    }
    BOOL nativeTaskFrontmost = [self.tasks activeTaskFromLCOS:NO] != nil;
    BOOL lcosTaskFrontmost = [self.tasks activeTaskFromLCOS:YES] != nil;
    BOOL allowed = self.standardGuest || (!self.isBackgroundVisible && (self.fromLCOS || nativeNavigationEnabled));
    if (!self.standardGuest && !self.fromLCOS && (self.launcherView || lcosTaskFrontmost)) allowed = NO;
    // 边缘只归真正拥有前台的那套 shell：原生任务在前台时 LCOS 桌面的 zone 即使
    // 还挂着也不能占住右边缘，否则原生界面里的右滑会被它吃掉。
    if (self.fromLCOS && nativeTaskFrontmost && !LCOSCore.sharedInstance.isLauncherVisible) allowed = NO;
    self.edgeZone.hidden = !allowed;
    // Hidden zones must not compete for the other shell's edge gestures.
    self.edgeZone.userInteractionEnabled = allowed;
    // The LCOS shell owns the right edge of its own desktop and of every task it
    // launched; the native shell owns the edge of a native-launched task. Both
    // extend to the full edge, otherwise a native app's bar only works in the
    // 238pt middle band and looks dead everywhere else.
    BOOL ownsForeground = (self.fromLCOS &&
        (LCOSCore.sharedInstance.isLauncherVisible || lcosTaskFrontmost)) ||
        (!self.fromLCOS && nativeTaskFrontmost);
    self.edgeZone.extendsToFullEdge = allowed && ownsForeground;
    if (!allowed) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeNavigationBar) object:nil];
        [self.navigationBar.layer removeAllAnimations];
        self.navigationBar.alpha = 0;
        self.navigationBar.transform = CGAffineTransformIdentity;
    }
    [self.root bringSubviewToFront:self.edgeZone];
    [self.root bringSubviewToFront:self.navigationBar];
}

- (void)presentTask:(UIView *)task {
    if (![self.tasks isTaskRunning:task] || !task.superview) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: task not ready for activation", self.name]];
        return;
    }
    // 冷启动的应用在首帧之前是一张空窗口，而桌面就在它下面。从"不在台上"变成
    // 前台时用一次缩放淡入盖住那几帧：用户看到的是应用长出来，不是整屏黑一下。
    // 这也是将来"从桌面图标放大"动画的落点。
    BOOL wasOffStage = task.hidden || task.alpha < 0.1;
    self.activeTask = task;
    self.hasActiveTask = YES;
    [self.tasks activateTask:task fromLCOS:self.fromLCOS];
    [LCOSCore.sharedInstance reassertDesktopLayerOrder];
    // activateTask 自己也可能触发结构式全屏并做首帧隐藏，所以在它之后再读。
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL deferred = [coordinator isAppearanceDeferredForView:task];
    // 原生列表启动的窗口由宿主自己的 animateViewAppearance 负责出场，不要抢。
    BOOL appearing = deferred || (self.fromLCOS && wasOffStage);
    [task.layer removeAllAnimations];
    task.hidden = NO;
    task.userInteractionEnabled = YES;
    if (appearing) {
        if (deferred) [coordinator clearDeferredAppearanceForView:task];
        task.alpha = 0;
        task.transform = CGAffineTransformMakeScale(0.92, 0.92);
        task.layer.cornerRadius = 26;
        task.layer.masksToBounds = YES;
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
            task.alpha = 1;
            task.transform = CGAffineTransformIdentity;
            task.layer.cornerRadius = 0;
        } completion:^(BOOL finished) {
            if (!finished) return;
            task.layer.masksToBounds = NO;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: task appearance animated", self.name]];
        }];
    } else {
        task.alpha = 1;
    }
    [self updateNavigation];
    // The pass-through window caches the edge zone; refresh it now that this
    // shell owns the foreground task, and show the bar once so the way back is
    // discoverable without hunting for the edge. Native-launched tasks get the
    // same bar: without it their right edge silently belongs to the app.
    [LCOSCore.sharedInstance refreshInteractionState];
    [self showTapFeedback];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: task active", self.name]];
}

- (void)prepareTaskStage {
    if (self.standardGuest) return;
    if (self.taskState) return;
    if (!self.activeTask) self.activeTask = [self.tasks activeTaskFromLCOS:self.fromLCOS];
    UIView *task = self.activeTask;
    if (!task || ![self.tasks isTaskRunning:task] || !task.superview) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: no verified active task for transition", self.name]];
        return;
    }
    [task.layer removeAllAnimations];
    self.taskStage = task.superview;
    self.taskState = [@{@"center": [NSValue valueWithCGPoint:task.center], @"frame": [NSValue valueWithCGRect:task.frame],
        @"transform": [NSValue valueWithCGAffineTransform:task.transform],
        @"alpha": @(task.alpha), @"hidden": @(task.hidden), @"radius": @(task.layer.cornerRadius),
        @"interaction": @(task.userInteractionEnabled)} mutableCopy];
    task.userInteractionEnabled = NO;
}

- (void)restoreTaskStage {
    UIView *task = self.activeTask;
    if (task && self.taskState) {
        task.frame = [self.taskState[@"frame"] CGRectValue];
        task.transform = [self.taskState[@"transform"] CGAffineTransformValue];
        task.center = [self.taskState[@"center"] CGPointValue];
        task.alpha = [self.taskState[@"alpha"] doubleValue];
        task.hidden = [self.taskState[@"hidden"] boolValue];
        task.userInteractionEnabled = [self.taskState[@"interaction"] boolValue];
        task.layer.cornerRadius = [self.taskState[@"radius"] doubleValue];
    }
    self.taskState = nil;
    self.taskStage = nil;
}

- (void)handleEdge:(UIPanGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self.overlay];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        if (self.isBackgroundVisible || self.overlay.rootViewController.presentedViewController) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (background or modal)", self.name]];
            [self resetTransition];
            gesture.enabled = NO;
            gesture.enabled = YES;
            return;
        }
        if (self.transitionActive) {
            // A previous gesture left the transition set without ever ending;
            // without this recovery every later touch is swallowed silently.
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin recovered stale transition", self.name]];
            [self resetTransition];
        }
        self.launchingBackground = NO;
        self.dwellReached = NO;
        self.startX = point.x;
        self.travel = 0;
        self.lastTaskIsBackground = NO;
        self.openingSwitcher = NO;

        // The desktop is never the task to dismiss. With something in the
        // background its edge opens the switcher; with nothing running it does
        // not respond at all, the way iOS treats a home screen with no cards.
        if (self.isDesktopFrontmost) {
            if (![self.tasks hasRunningTasksFromLCOS:self.fromLCOS]) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge ignored, no background task", self.name]];
                return;
            }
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
            gesture.enabled = NO;
            gesture.enabled = YES;
            return;
        }
        self.navigationBar.transform = CGAffineTransformIdentity;
        self.navigationBar.alpha = 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: navigation began", self.name]];
    } else if (self.transitionActive && gesture.state == UIGestureRecognizerStateChanged) {
        CGPoint translation = [gesture translationInView:self.overlay];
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
    } else if (self.transitionActive && (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled || gesture.state == UIGestureRecognizerStateFailed)) {
        [self cancelDwell];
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

- (BOOL)isDesktopFrontmost {
    return self.fromLCOS && LCOSCore.sharedInstance.isLauncherVisible;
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

- (void)returnHome {
    [self cancelDwell];
    if (self.hasActiveTask && !self.taskState) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: home skipped, no verified task stage", self.name]];
        [self resetTransition];
        return;
    }
    UIView *returningTask = self.activeTask;
    [self restoreTaskStage];
    // The desktop covers the host window, so it must come back before the task
    // is hidden; the other order exposes LiveContainer's native interface for
    // exactly the frames the desktop needs to become visible again. Both flips
    // belong to one transaction, with no interaction refresh in between, so the
    // compositor never shows a frame with neither the desktop nor the task.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        if (self.fromLCOS) [LCOSCore.sharedInstance reassertDesktopLayerOrder];
        if (self.fromLCOS) [self restoreLCOShomeRefreshingInteraction:NO];
        for (UIView *task in [self.tasks runningTasksFromLCOS:self.fromLCOS]) {
            task.hidden = YES;
            task.alpha = 0;
            task.userInteractionEnabled = NO;
        }
        [self restoreNativeWindowInteraction];
    }];
    [CATransaction commit];
    if (self.fromLCOS) [LCOSCore.sharedInstance refreshInteractionState];
    self.activeTask = returningTask;
    self.hasActiveTask = returningTask != nil;
    if (self.fromLCOS) [[LCOSVirtualWindowCoordinator shared] leaveLCOSForeground];
    [self resetTransition];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: returned home, tasks hidden", self.name]];
}

// "Home" in LCOS means the LCOS desktop. A launch handoff only suspends it, so
// returning from a task resumes the mounted desktop instantly; if that ever
// fails to mount, the return would land on LiveContainer's native interface.
- (void)restoreLCOShome {
    [self restoreLCOShomeRefreshingInteraction:YES];
}

- (void)restoreLCOShomeRefreshingInteraction:(BOOL)refresh {
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: restoring LCOS home", self.name]];
    [LCOSCore.sharedInstance showLauncherImmediately];
    if (refresh) [LCOSCore.sharedInstance refreshInteractionState];
    if (!LCOSCore.sharedInstance.isLauncherVisible) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: LCOS home mount failed; desktop retained", self.name]];
    }
}

- (void)cancelTransition {
    [self cancelDwell];
    [self restoreTaskStage];
    self.activeTask.userInteractionEnabled = YES;
    [self resetTransition];
}

- (void)resetTransition {
    self.transitionActive = NO;
    self.launchingBackground = NO;
    self.openingSwitcher = NO;
    self.dwellReached = NO;
    self.travel = 0;
    [self cancelDwell];
    self.navigationBar.transform = CGAffineTransformIdentity;
    self.navigationBar.alpha = 0;
    [self updateNavigation];
}

- (void)scheduleDwellAtPoint:(CGPoint)point {
    if (self.dwellTimer || self.launchingBackground || self.dwellReached || self.isBackgroundVisible) return;
    self.dwellPoint = point;
    self.dwellTimer = [NSTimer scheduledTimerWithTimeInterval:0.55 repeats:NO block:^(NSTimer *timer) {
        if (!self.transitionActive || self.isBackgroundVisible) return;
        self.dwellReached = YES;
        [self showBackground];
    }];
}

- (void)cancelDwell {
    [self.dwellTimer invalidate];
    self.dwellTimer = nil;
}

- (void)showBackground {
    if (self.standardGuest || (!self.fromLCOS && !LCOSNativeInteractionEnabled())) {
        [self resetTransition];
        return;
    }
    if (self.isBackgroundVisible) return;
    self.launchingBackground = YES;
    // Standard mode and native-window tasks have no LCOS virtual switcher.
    // Never replace their real host lifecycle with an empty or borrowed view.
    NSArray<UIView *> *availableTasks = [self.tasks runningTasksFromLCOS:self.fromLCOS];
    UIView *currentTask = self.activeTask ?: [self.tasks activeTaskFromLCOS:self.fromLCOS];
    // Entering from the desktop: nothing is on stage, so the scene check below
    // does not apply and the desktop itself is the backdrop.
    BOOL desktopEntry = self.isDesktopFrontmost;
    if (!currentTask && availableTasks.count == 0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: switcher unavailable without virtual tasks", self.name]];
        [self resetTransition];
        return;
    }
    if (!desktopEntry && currentTask.window.windowScene && currentTask.window.windowScene != self.overlay.windowScene) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: native Scene left to host", self.name]];
        [self resetTransition];
        return;
    }
    self.isBackgroundVisible = YES;
    UIView *presentedTask = self.activeTask;
    // Save the current transition baseline before removing taskState. Returning
    // from a card later restores this geometry, not a previous hidden frame.
    [self restoreTaskStage];
    self.switcher = [[LCOSBackgroundView alloc] initWithFrame:self.root.bounds];
    self.switcher.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.switcher.backgroundColor = self.fromLCOS ? UIColor.clearColor : [UIColor colorWithWhite:0.10 alpha:0.35];
    // The desktop is never re-parented. It stays inside its container and the
    // layer contract puts it below the switcher and the chrome.
    self.switcher.onHome = ^{ [self hideBackground]; };
    self.switcher.onActivateTask = ^BOOL(UIView *task) {
        return [[LCOSTaskRegistry shared] isTaskRunning:task];
    };
    self.switcher.onCloseTask = ^BOOL(UIView *task) {
        BOOL closed = [[LCOSTaskRegistry shared] closeTask:task];
        if (!closed) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法退出应用" message:@"宿主暂未确认退出，请稍后重试。" preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self.overlay.rootViewController presentViewController:alert animated:YES completion:nil];
        }
        return closed;
    };
    __weak typeof(self) weakSelf = self;
    self.switcher.onTaskPresented = ^(UIView *task) {
        [weakSelf restoreTaskStage];
        weakSelf.isBackgroundVisible = NO;
        weakSelf.switcher = nil;
        weakSelf.backgroundView = nil;
        ((LCOSPassThroughWindow *)weakSelf.overlay).backgroundView = nil;
        for (UIVisualEffectView *blur in weakSelf.hostBlurViews) [blur removeFromSuperview];
        [weakSelf.hostBlurViews removeAllObjects];
        weakSelf.hasActiveTask = YES;
        [weakSelf presentTask:task];
        [weakSelf resetTransition];
    };
    NSMutableArray<UIView *> *tasks = [[self.tasks runningTasksFromLCOS:self.fromLCOS] mutableCopy];
    if (presentedTask && [self.tasks isTaskRunning:presentedTask] && ![tasks containsObject:presentedTask]) [tasks addObject:presentedTask];
    [self.switcher setLiveTaskViews:tasks];
    // Keep the desktop below the switcher. Never use a guest window as its
    // backdrop, and do not add a blur merely to imitate an active task.
    UIView *host = self.fromLCOS ? self.launcherView : presentedTask.superview;
    [self.switcher setBackdropActive:!self.fromLCOS && !host];
    self.hostBlurViews = [NSMutableArray array];
    NSMutableArray<UIView *> *hosts = [NSMutableArray array];
    for (UIView *task in self.switcher.taskViews) {
        UIView *taskHost = task.superview;
        if (!taskHost || [hosts containsObject:taskHost]) continue;
        [hosts addObject:taskHost];
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
        blur.frame = taskHost.bounds;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        blur.userInteractionEnabled = NO;
        [taskHost insertSubview:blur belowSubview:task];
        [self.hostBlurViews addObject:blur];
    }
    // Bring every card above the single backdrop in each host, not just the
    // last presented application.
    for (UIView *task in self.switcher.taskViews) [task.superview bringSubviewToFront:task];
    [self.root addSubview:self.switcher];
    [self.switcher setNeedsLayout];
    [self.switcher layoutIfNeeded];
    [self.switcher setTransitionProgress:1];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: switcher placements=%lu cards=%lu", self.name, (unsigned long)self.switcher.placementCount, (unsigned long)self.switcher.cardCount]];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: switcher tasks=%lu content=%@ frame=%@ host=%@", self.name, (unsigned long)self.switcher.taskViews.count, NSStringFromCGSize(self.switcher.scrollView.contentSize), NSStringFromCGRect(self.switcher.scrollView.frame), host ?: self.root]];
    _backgroundView = self.switcher;
    ((LCOSPassThroughWindow *)self.overlay).backgroundView = self.switcher;
    self.activeTask = nil;
    self.hasActiveTask = NO;
    [self resetTransition];
    [LCOSCore.sharedInstance layoutSystemLayers];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: background presented", self.name]];
}

- (void)restoreNativeWindowInteraction {
    // Keep the real host window in place. Choosing an arbitrary visible window
    // and making it key can reorder LiveContainer's task and desktop layers.
    for (UIWindow *window in self.overlay.windowScene.windows) {
        if (window == self.overlay || window.hidden || window.alpha < 0.01) continue;
        window.userInteractionEnabled = YES;
    }
}

- (void)hideBackground {
    if (!self.isBackgroundVisible) return;
    LCOSBackgroundView *switcher = self.switcher;
    self.isBackgroundVisible = NO;
    [switcher restoreTaskGeometry];
    [switcher removeFromSuperview];
    self.switcher = nil;
    for (UIVisualEffectView *blur in self.hostBlurViews) [blur removeFromSuperview];
    [self.hostBlurViews removeAllObjects];
    _backgroundView = nil;
    ((LCOSPassThroughWindow *)self.overlay).backgroundView = nil;
    [self restoreNativeWindowInteraction];
    // Same order as returnHome: the desktop is already mounted, resume it first
    // so hiding the tasks never exposes the host's native interface. One
    // transaction, no interaction refresh between the two flips.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        if (self.fromLCOS) [self restoreLCOShomeRefreshingInteraction:NO];
        for (UIView *task in [self.tasks runningTasksFromLCOS:self.fromLCOS]) {
            task.hidden = YES;
            task.alpha = 0;
            task.userInteractionEnabled = NO;
        }
    }];
    [CATransaction commit];
    if (self.fromLCOS) [LCOSCore.sharedInstance refreshInteractionState];
    self.activeTask = nil;
    self.hasActiveTask = NO;
    [self resetTransition];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: background closed, interaction restored", self.name]];
}

@end