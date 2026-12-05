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
        [self detachEdgeMirror];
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
    CGFloat barWidth = 23.0;
    CGFloat barHeight = 150.0;
    self.navigationBar = [[LCOSNavigationBar alloc] initWithFrame:CGRectMake(width - 2 - barWidth, (root.bounds.size.height - barHeight) / 2, barWidth, barHeight)];
    self.navigationBar.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.navigationBar.userInteractionEnabled = NO;
    self.navigationBar.alpha = 0;
    [root addSubview:self.navigationBar];
    self.edgeZone = [[LCOSEdgeZone alloc] initWithFrame:[self edgeZoneFrameInBounds:root.bounds]];
    self.edgeZone.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.edgeZone.backgroundColor = UIColor.clearColor;
    __weak typeof(self) weakSelf = self;
    self.edgeZone.onPan = ^(UIPanGestureRecognizer *gesture) { [weakSelf handleEdge:gesture]; };
    self.edgeZone.onTap = ^{ [weakSelf flashNavigationBar]; };
    self.edgeZone.onTouchDown = ^(CGPoint point) { [weakSelf edgeTouchDown:point]; };
    self.edgeZone.onTouchUp = ^{ [weakSelf edgeTouchUp]; };
    [root addSubview:self.edgeZone];
    _navigationZone = self.edgeZone;
    [self updateNavigation];
}

// 热区几何只在这里定义一次：32pt 宽、条高 + 上下各 44pt，右边缘对齐。
// 视觉条的位置和宽度都不在这里动。
- (CGRect)edgeZoneFrameInBounds:(CGRect)bounds {
    CGFloat zoneWidth = MAX(32.0, bounds.size.width * 0.07);
    CGFloat barHeight = 150.0;
    return CGRectMake(bounds.size.width - zoneWidth, (bounds.size.height - barHeight) / 2 - 44, zoneWidth, barHeight + 88);
}

// 应用在前台时，把同一个热区再挂到应用所在的窗口上。overlay 在这条路径上有可能
// 根本收不到触摸（日志：应用稳定后 20 多秒零事件），镜像热区让"谁在前台谁接"
// 不依赖 overlay 是否被系统路由。镜像比主热区宽 24pt，用来兜住"贴着边缘起手
// 但落点偏内"的滑动；视觉条和主热区几何都不变。
- (void)attachEdgeMirrorToForegroundWindow {
    if (!self.fromLCOS) return;
    UIView *task = self.activeTask;
    UIWindow *window = task.window;
    // 应用和热区本来就在同一个窗口时不需要镜像，避免同一窗口出现两份热区。
    if (!window || window == self.overlay) { [self detachEdgeMirror]; return; }
    BOOL changed = NO;
    if (!self.mirrorZone) {
        LCOSEdgeZone *zone = [[LCOSEdgeZone alloc] initWithFrame:CGRectZero];
        zone.backgroundColor = UIColor.clearColor;
        __weak typeof(self) weakSelf = self;
        zone.onPan = ^(UIPanGestureRecognizer *gesture) { [weakSelf handleEdge:gesture]; };
        zone.onTap = ^{ [weakSelf flashNavigationBar]; };
        zone.onTouchDown = ^(CGPoint point) { [weakSelf edgeTouchDown:point via:@"host"]; };
        zone.onTouchUp = ^{ [weakSelf edgeTouchUp]; };
        self.mirrorZone = zone;
        changed = YES;
    }
    if (self.mirrorZone.superview != window) {
        [self.mirrorZone removeFromSuperview];
        [window addSubview:self.mirrorZone];
        changed = YES;
    }
    CGRect frame = [self edgeZoneFrameInBounds:window.bounds];
    frame.origin.x -= 24.0;
    frame.size.width += 24.0;
    self.mirrorZone.frame = frame;
    self.mirrorZone.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
    self.mirrorZone.hidden = NO;
    self.mirrorZone.userInteractionEnabled = YES;
    [window bringSubviewToFront:self.mirrorZone];
    if (changed) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: edge mirror attached window=%@ frame=%@", self.name, NSStringFromClass(window.class), NSStringFromCGRect(frame)]];
    }
}

- (void)detachEdgeMirror {
    if (!self.mirrorZone) return;
    [self.mirrorZone removeFromSuperview];
    self.mirrorZone = nil;
}

- (BOOL)isDesktopFrontmost {
    return self.fromLCOS && LCOSCore.sharedInstance.isLauncherVisible;
}

// 归属只看"此刻谁在前台"，不看历史任务。两套 shell 各算各的，谁都不借谁。
- (BOOL)ownsForeground {
    if (self.standardGuest) return YES;
    LCOSTaskRegistry *registry = self.tasks;
    if (self.fromLCOS) {
        return [registry activeTaskFromLCOS:YES] != nil || LCOSCore.sharedInstance.isLauncherVisible;
    }
    if ([registry activeTaskFromLCOS:NO] != nil) return YES;
    // LiveContainer 自己的列表：没有 LCOS 前台时，边缘归原生界面。
    return !LCOSCore.sharedInstance.isLauncherVisible && [registry activeTaskFromLCOS:YES] == nil;
}

// 触摸时实时求值。这个判断以前是"updateNavigation 算一次、之后永久生效"，
// 一次落在错误时机的 NO 就能让条和热区一起死到下一次事件为止。
- (BOOL)acceptsEdgeTouch {
    if (self.isBackgroundVisible) return NO;
    if (!self.fromLCOS && !LCOSNativeInteractionEnabled()) return NO;
    return [self ownsForeground];
}

- (void)updateNavigation {
    BOOL nativeNavigationEnabled = LCOSNativeInteractionEnabled();
    if (!self.fromLCOS && !nativeNavigationEnabled) {
        // This switch owns only the native navigation strip and switcher.
        // Dock's independent upward gesture remains available.
        if (self.isBackgroundVisible) [self hideBackground];
    }
    BOOL allowed = [self acceptsEdgeTouch];
    self.edgeZone.hidden = !allowed;
    // Hidden zones must not compete for the other shell's edge gestures.
    self.edgeZone.userInteractionEnabled = allowed;
    if (self.mirrorZone) {
        self.mirrorZone.hidden = !allowed;
        self.mirrorZone.userInteractionEnabled = allowed;
    }
    // 条的淡出只改 navigationBar.alpha；热区绝不跟着淡、也不跟着挪，永远留在原位。
    // 这里只在"本壳不接边缘"时清条，且触摸时 flashNavigationBar 会无条件点亮。
    if (!allowed) {
        [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeNavigationBar) object:nil];
        [self.navigationBar.layer removeAllAnimations];
        self.navigationBar.alpha = 0;
        self.navigationBar.transform = CGAffineTransformIdentity;
    }
    [self.root bringSubviewToFront:self.edgeZone];
    [self.root bringSubviewToFront:self.navigationBar];
    // presentTask 时窗口可能还不可用；每次导航状态更新都补挂一次（幂等）。
    if (allowed) [self attachEdgeMirrorToForegroundWindow];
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
    [self flashNavigationBar];
    // 同一个热区也挂到应用所在窗口：边缘入口不依赖 overlay 是否被系统路由。
    [self attachEdgeMirrorToForegroundWindow];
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

- (void)returnHome {
    [self cancelDwell];
    [self detachEdgeMirror];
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
    self.edgeGestureActive = NO;
    self.edgeRejected = NO;
    self.transitionArmedAt = 0;
    self.travel = 0;
    [self cancelDwell];
    self.navigationBar.transform = CGAffineTransformIdentity;
    // 回到"闲"的状态：应用前台留暗条，桌面/后台回到 0。
    self.navigationBar.alpha = [self navigationBarIdleAlpha];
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
    // iOS 只在真正进入多任务（后台）时给一次轻震动；返回桌面、取消、点按都不给。
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic prepare];
    if (@available(iOS 13.0, *)) {
        [haptic impactOccurredWithIntensity:0.4];
    } else {
        [haptic impactOccurred];
    }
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
    [self detachEdgeMirror];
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