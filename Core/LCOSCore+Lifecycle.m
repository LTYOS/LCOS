#import "LCOSCore+Private.h"
#import "LCOSLogManager.h"
#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSLayout.h"
#import "LCOSDataStore.h"
#import "LCOSVirtualWindowCoordinator.h"
#import <objc/message.h>

// Launcher container view controller for proper child VC management
@interface LCOSLauncherContainerVC : UIViewController
@end

// 桌面在任务台上时仍然挂载（结构式层级），是宿主窗口里唯一全屏、属于 LCOS
// 的视图。它一旦参与命中，应用的所有指点都会被它吃掉。
//
// 门禁只看事实、不看状态：_isLauncherVisible 可能被某条路径写回 YES（1.0.134
// 的真机日志里就出现过），而"有没有任务真的显示在屏上"是视图自己说了算。
// 只要有任何任务视图可见，桌面就让路，命中返回 nil。
@interface LCOSLauncherContainerView : UIView
@end

@implementation LCOSLauncherContainerView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if ([LCOSCore sharedInstance].anyTaskViewOnScreen) {
        static NSUInteger LCOSDesktopHitLogs = 0;
        if (LCOSDesktopHitLogs < 40) {
            LCOSDesktopHitLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"DESKTOP probe x=%.0f y=%.0f passed=1", point.x, point.y]];
        }
        return nil;
    }
    return [super hitTest:point withEvent:event];
}
@end

@implementation LCOSLauncherContainerVC
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return UIInterfaceOrientationMaskAll; }
- (void)loadView { self.view = [[LCOSLauncherContainerView alloc] initWithFrame:CGRectZero]; }
@end


@implementation LCOSCore (Lifecycle)

// 屏幕事实：有没有任何一个任务视图真的显示在屏上。只读视图属性，不读任何
// 状态标记，所以它不会像 isLauncherVisible 那样被写错后一直错下去。
- (BOOL)anyTaskViewOnScreen {
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    NSMutableArray<UIView *> *tasks = [NSMutableArray array];
    [tasks addObjectsFromArray:[registry runningTasksFromLCOS:YES] ?: @[]];
    [tasks addObjectsFromArray:[registry runningTasksFromLCOS:NO] ?: @[]];
    for (UIView *task in tasks) {
        if (!task.window) continue;
        if (task.hidden || task.alpha < 0.001) continue;
        return YES;
    }
    return NO;
}

- (void)showLauncherImmediately {
    BOOL animations = UIView.areAnimationsEnabled;
    [UIView setAnimationsEnabled:NO];
    @try { [self showLauncher]; }
    @finally {
        if (self.launcherContainer) {
            self.launcherContainer.view.alpha = 1.0;
            self.launcherContainer.view.transform = CGAffineTransformIdentity;
        }
        [UIView setAnimationsEnabled:animations];
    }
}

// 后台退场回桌面（v1.0.211）：桌面入口进后台时 isLauncherVisible 本来就是 YES，
// showLauncher 的早退会跳过完整恢复。这里无条件把桌面恢复齐全，再刷新交互与层级。
- (void)restoreDesktopFromSwitcher {
    if (!self.launcherContainer || !self.launcherView) return;
    BOOL animations = UIView.areAnimationsEnabled;
    [UIView setAnimationsEnabled:NO];
    @try {
        self.overlayWindow.hidden = NO;
        self.launcherContainer.view.hidden = NO;
        self.launcherContainer.view.alpha = 1.0;
        self.launcherContainer.view.transform = CGAffineTransformIdentity;
        if (self.launcherView.isViewLoaded) {
            self.launcherView.view.hidden = NO;
            self.launcherView.view.alpha = 1.0;
        }
        [self setLauncherRoundedCorners:NO];
        self.isLauncherVisible = YES;
        self.launcherSuspended = NO;
        self.launcherTransitionActive = NO;
        self.launcherDismissActive = NO;
        self.overlayLongPressGesture.enabled = NO;
        [self saveLauncherState];
        [self updateInteractionState];
    } @finally {
        [UIView setAnimationsEnabled:animations];
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: presentation resumed reason=switcher"];
    [LCOSLaunchCoordinator prewarmLaunchCoverWithLauncher:self.launcherView];
}

- (BOOL)mountDesktopInHostWindow {
    if (self.isGuestNavigation) return NO;
    if (self.desktopInHostWindow) return YES;
    // 主动扫描一次宿主窗口；捕获到之后桌面才能第一次就挂对地方。
    UIWindow *host = [LCOSCore resolveHostMainWindowEarly];
    if (!host) host = [LCOSCore capturedHostMainWindow];
    UIView *desktop = self.launcherContainer.view;
    if (!host || !desktop) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Desktop: host window unavailable, staying in overlay"];
        self.desktopInHostWindow = NO;
        return NO;
    }
    BOOL mounted = [[LCOSDesktopMount shared] mountView:desktop hostWindow:host];
    self.desktopInHostWindow = mounted;
    if (mounted) {
        // 桌面真的上屏了 = 这次启动没崩：立刻清零熔断计数（不用等 3 秒兜底）。
        LCOSBootStepFinish();
    }
    if (!mounted) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Desktop: mount failed, staying in overlay"];
    } else {
        // 桌面换窗口后条和触摸面必须立刻跟上，否则回桌面那一下没有条、也摸不到。
        [self refreshEdgeSurface];
    }
    return mounted;
}

- (void)unmountDesktopFromHostWindow {
    if (!self.desktopInHostWindow) return;
    [[LCOSDesktopMount shared] unmount];
    self.desktopInHostWindow = NO;
}

- (void)reassertDesktopLayerOrder {
    if (!self.launcherContainer) return;
    if (!self.desktopInHostWindow) {
        // 启动早期宿主窗口可能还没捕获到：那时先退回 overlay，等窗口就绪的
        // 第一次布局再把桌面迁进宿主窗口（同一个视图，不重建）。
        if (!self.isLauncherVisible) return;
        if (![self mountDesktopInHostWindow]) return;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Desktop: migrated into host window"];
        // 桌面在 overlay 里被"挂起"过时要把它重新露出来，迁移完成后不能再保持隐藏。
        if (self.isLauncherVisible) self.launcherContainer.view.hidden = NO;
    }
    [[LCOSDesktopMount shared] reassert];
    // 宿主每次重排桌面都会把层级改一遍，尾巴上再校准一次边缘层。
    [self refreshEdgeSurface];
    // 启动卡与桌面/任务同挂宿主 root：每次重排后必须重新抬到最上层。
    [LCOSLaunchCurtain reassertLayerOrder];
}

- (void)showLauncher {
    // The desktop was suspended by a launch handoff, not destroyed. Resuming it
    // is not a shell switch, so it must never be gated, and it never rebuilds.
    if (self.launcherSuspended && self.launcherContainer && self.launcherView) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: presentation resumed"];
        self.overlayWindow.hidden = NO;
        if (self.desktopInHostWindow) {
            // 桌面一直挂载且可见，任务层在它上面；回桌面只要把层级校准回来。
            [self reassertDesktopLayerOrder];
        } else {
            self.launcherContainer.view.hidden = NO;
        }
        self.launcherContainer.view.alpha = 1.0;
        self.launcherContainer.view.transform = CGAffineTransformIdentity;
        if (self.launcherView.isViewLoaded) {
            self.launcherView.view.hidden = NO;
            self.launcherView.view.alpha = 1.0;
        }
        [self setLauncherRoundedCorners:NO];
        self.isLauncherVisible = YES;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: visible=1 reason=resume"];
        self.launcherSuspended = NO;
        self.launcherTransitionActive = NO;
        self.rightEdgeZone.hidden = YES;
        self.navigationBar.hidden = YES;
        [self saveLauncherState];
        [self updateInteractionState];
        // 桌面空闲：预热冷启动覆盖层空窗口与启动图缓存，点击时才同步拍快照。
        [LCOSLaunchCoordinator prewarmLaunchCoverWithLauncher:self.launcherView];
        return;
    }
    if (!self.isGuestNavigation && !self.isLauncherVisible && ![self canSwitchShellFromLCOS:NO]) return;
    if (self.isLauncherVisible || self.isBackgroundVisible ||
        (self.launcherTransitionActive && !self.dockTransitionActive)) return;
    if (!self.isLauncherVisible) self.launcherTransitionActive = YES;
    
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: creation started"];
    
    // Ensure overlay window is visible
    self.overlayWindow.hidden = NO;
    
    // Own the content controller before attaching the container. Never pass a
    // nil or foreign object into UIKit's childViewControllers array.
    if (!self.launcherView) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content controller allocation"];
        self.launcherView = [[LCOSLauncherView alloc] init];
    }
    Class launcherClass = LCOSLauncherView.class;
    BOOL expectedType = [self.launcherView isKindOfClass:launcherClass];
    BOOL controllerType = [self.launcherView isKindOfClass:UIViewController.class];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: identity actual=%@ expected=%@ matches=%d controller=%d",
        self.launcherView ? NSStringFromClass([self.launcherView class]) : @"nil",
        NSStringFromClass(launcherClass), expectedType, controllerType]];
    if (!expectedType || !controllerType) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: invalid content controller, creation aborted"];
        self.launcherView = nil;
        self.launcherTransitionActive = NO;
        [self updateInteractionState];
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content controller validated"];
    
    // Create container VC if needed
    if (!self.launcherContainer) {
        self.launcherContainer = [[LCOSLauncherContainerVC alloc] init];
        self.launcherContainer.view.backgroundColor = [UIColor clearColor];
        self.launcherContainer.view.frame = self.overlayWindow.rootViewController.view.bounds;
        self.launcherContainer.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        
        // Add three-finger long press gesture to launcher container for settings
        UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] 
            initWithTarget:self action:@selector(handleThreeFingerLongPress:)];
        longPress.numberOfTouchesRequired = 3;
        longPress.minimumPressDuration = 1.0;
        longPress.cancelsTouchesInView = NO;
        longPress.delegate = self;
        [self.launcherContainer.view addGestureRecognizer:longPress];
        self.launcherLongPressGesture = longPress;
        
        [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: Three-finger long press registered on launcher container"];
    }
    
    [self setLauncherRoundedCorners:self.dockTransitionActive];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: controllers created"];
    UIViewController *rootController = self.overlayWindow.rootViewController;
    if (![rootController isKindOfClass:UIViewController.class] ||
        ![self.launcherContainer isKindOfClass:UIViewController.class] ||
        self.launcherContainer.parentViewController && self.launcherContainer.parentViewController != rootController) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: invalid root or container parent, creation aborted"];
        [self cancelDockPreparation];
        return;
    }
    if (self.launcherContainer.parentViewController != rootController) {
        [rootController addChildViewController:self.launcherContainer];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: container child attached"];
    }
    if (self.launcherContainer.view.superview != rootController.view) {
        [rootController.view addSubview:self.launcherContainer.view];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: container view attached"];
    }
    [rootController.view bringSubviewToFront:self.launcherContainer.view];
    [self.launcherContainer didMoveToParentViewController:rootController];
    
    if (self.launcherView.parentViewController && self.launcherView.parentViewController != self.launcherContainer) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content already belongs to another parent"];
        [self cancelDockPreparation];
        return;
    }
    if (self.launcherView.parentViewController != self.launcherContainer) {
        [self.launcherContainer addChildViewController:self.launcherView];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content child attached"];
    }
    UIView *contentView = self.launcherView.view;
    if (!contentView || self.launcherContainer.view.window == nil) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content view or window unavailable"];
        [self cancelDockPreparation];
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content view loaded"];
    contentView.frame = self.launcherContainer.view.bounds;
    contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if (contentView.superview != self.launcherContainer.view) {
        [self.launcherContainer.view addSubview:contentView];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: content view attached"];
    }
    [self.launcherView didMoveToParentViewController:self.launcherContainer];
    [self.lcosShell setLauncherView:self.launcherContainer.view];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: controllers mounted"];
    
    // 桌面挂进宿主窗口、多任务容器之下（结构式层级）。挂载失败时才退回 overlay。
    [self mountDesktopInHostWindow];

    // overlay 仍要记住桌面控制器：hitTest 用它判断"桌面是否在前台"，决定三指触摸
    // 交给桌面自己的手势还是 overlay 的设置手势。布局顺序由挂载层单独维护。
    if ([self.overlayWindow isKindOfClass:[LCOSPassThroughWindow class]]) {
        ((LCOSPassThroughWindow *)self.overlayWindow).launcherContainer = self.launcherContainer;
    }
    
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: launcherContainer.view frame=%@, rootVC.view.frame=%@", NSStringFromCGRect(self.launcherContainer.view.frame), NSStringFromCGRect(self.overlayWindow.rootViewController.view.frame)]];
    
    // Allow simultaneous gesture recognition between overlay window and launcher container
    if (self.overlayLongPressGesture && self.launcherLongPressGesture) {
        // Both can recognize simultaneously - launcher has priority when visible
        [self.overlayLongPressGesture requireGestureRecognizerToFail:self.launcherLongPressGesture];
        [self.launcherLongPressGesture requireGestureRecognizerToFail:self.overlayLongPressGesture];
        [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: requireGestureRecognizerToFail set between overlay and launcher gestures"];
    }
    
    // IMPORTANT: Disable overlay window gesture when launcher is visible
    // Launcher has its own gesture recognizer
    self.overlayLongPressGesture.enabled = NO;
    [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: overlayLongPressGesture disabled (launcher visible)"];
    
    // Match the settings sheet: the desktop slides up from the bottom.
    self.launcherContainer.view.alpha = 1.0;
    [self setLauncherRoundedCorners:YES];
    if (self.dockTransitionActive) {
        self.launcherContainer.view.transform = CGAffineTransformIdentity;
    } else {
        self.launcherContainer.view.transform = CGAffineTransformMakeTranslation(0, self.launcherContainer.view.bounds.size.height);
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.launcherContainer.view.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            self.launcherTransitionActive = NO;
            [self setLauncherRoundedCorners:NO];
        }];
    }
    
    self.isLauncherVisible = !self.dockTransitionActive;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: visible=%d reason=mount dock=%d", self.isLauncherVisible ? 1 : 0, self.dockTransitionActive ? 1 : 0]];
    
    if (!self.launcherDismissGesture) {
        self.launcherDismissGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleLauncherDismissGesture:)];
        self.launcherDismissGesture.minimumNumberOfTouches = 3;
        self.launcherDismissGesture.maximumNumberOfTouches = 3;
        self.launcherDismissGesture.delegate = self;
        [self.launcherContainer.view addGestureRecognizer:self.launcherDismissGesture];
    }

    self.rightEdgeZone.hidden = YES;
    self.navigationBar.hidden = YES;
    // An interactive Dock presentation is not visible until it completes.
    // Saving early makes the next upward gesture reject itself.
    if (self.isLauncherVisible) [self saveLauncherState];
    [self updateInteractionState];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: presentation mounted"];
    // 桌面空闲：预热冷启动覆盖层空窗口与启动图缓存，避免点击后才同步渲染启动图。
    [LCOSLaunchCoordinator prewarmLaunchCoverWithLauncher:self.launcherView];
}

// Internal handoff, not a user-initiated shell switch: a verified task has just
// been registered and the desktop must leave. The shell-switch gate stays in the
// gesture entry points (Dock upward pan and three-finger dismissal), never here.
- (BOOL)hideLauncher {
    if (!self.isLauncherVisible || self.launcherTransitionActive) return NO;
    self.launcherTransitionActive = YES;
    [LCOSLaunchCoordinator resetLaunchIconFollowWithReason:@"hide-launcher"];
    [self.launcherView resetHomeIconAnimations];
    [self setLauncherRoundedCorners:YES];
    
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOSCore: hideLauncher t=%.3f", CACurrentMediaTime()]];
    
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.launcherContainer.view.transform = CGAffineTransformMakeTranslation(0, self.launcherContainer.view.bounds.size.height);
    } completion:^(BOOL finished) {
        [self finishHidingLauncher];
    }];
    return YES;
}

- (void)finishHidingLauncher {
    [self finishHidingLauncherPreservingState:NO];
}

// The desktop leaves because a verified task took the foreground. It must not
// animate across the app being revealed, and it must not rewrite which shell the
// user was in: the next launch restores whatever layer the user last chose.
- (BOOL)hideLauncherForLaunchHandoff {
    if (!self.isLauncherVisible) return NO;
    self.launcherDismissActive = NO;
    // 启动交接只清回桌面跟飞，保留正在进行的启动图标跟飞（v1.0.205）。
    [self.launcherView resetHomeIconAnimationsPreservingLaunchFollow];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOSCore: hideLauncher (launch handoff) t=%.3f", CACurrentMediaTime()]];
    [self finishHidingLauncherPreservingState:YES];
    return YES;
}

- (void)finishHidingLauncherPreservingState:(BOOL)preserveState {
        self.launcherDismissActive = NO;
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCOSLauncherGestureActive" object:@NO];
        [self setLauncherRoundedCorners:NO];
        self.launcherContainer.view.transform = CGAffineTransformIdentity;

        // A launch handoff only suspends the desktop. Rebuilding it on return is
        // what flashed LiveContainer's native interface for a few frames, so the
        // container and its view stay mounted and hidden until the user leaves
        // LCOS for good (three-finger exit), which is the only path that tears
        // it down.
        if (preserveState && self.launcherContainer && self.launcherView) {
            if (self.desktopInHostWindow) {
                // 结构式层级：桌面留在宿主窗口、任务层之下。任务是盖住它，不是把它藏起来，
                // 所以打开应用与回到桌面都不需要去显隐整个窗口。
                self.launcherContainer.view.alpha = 1.0;
                if (self.launcherView.isViewLoaded) self.launcherView.view.alpha = 1.0;
                [self reassertDesktopLayerOrder];
                // 桌面留在任务下面只是叠放顺序；挂起期间它的 hitTest 直接让路，
                // 应用的手势 100% 归应用（见 LCOSLauncherContainerView）。
                [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: desktop kept below task (structural, hitTest off)"];
            } else {
                self.launcherContainer.view.hidden = YES;
                if (self.launcherView.isViewLoaded) self.launcherView.view.hidden = YES;
            }
            self.isLauncherVisible = NO;
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: visible=0 reason=launch-handoff"];
            self.launcherSuspended = YES;
            self.overlayLongPressGesture.enabled = NO;
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: overlayLongPressGesture disabled (app owns touches)"];
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: launcher suspended (mounted, hidden)"];
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: launcher state kept for next launch"];
            self.launcherTransitionActive = NO;
            [self layoutSystemLayers];
            [self updateInteractionState];
            return;
        }

        [self unmountDesktopFromHostWindow];
        [self.launcherView willMoveToParentViewController:nil];
        if (self.launcherView.isViewLoaded) [self.launcherView.view removeFromSuperview];
        [self.launcherView removeFromParentViewController];
        
        [self.launcherContainer willMoveToParentViewController:nil];
        [self.launcherContainer.view removeFromSuperview];
        [self.launcherContainer removeFromParentViewController];
        
        // Clear launcherContainer on pass-through window for touch handling
        if ([self.overlayWindow isKindOfClass:[LCOSPassThroughWindow class]]) {
            ((LCOSPassThroughWindow *)self.overlayWindow).launcherContainer = nil;
        }
        
        self.isLauncherVisible = NO;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: visible=0 reason=teardown"];
        self.launcherSuspended = NO;

        // 这里才是真正的"退出 LCOS、把画面交回 LiveContainer 原生界面"：桌面被拆掉，
        // 宿主重新拥有窗口几何与 chrome。几何锁定从 v1.0.170 起只在两个出口放开
        // （任务退出 / 这一次），回桌面不再放开——否则宿主每次回桌面都把客进程改成
        // 894 / 顶部 0，下次打开又要重排一次。
        [[LCOSVirtualWindowCoordinator shared] leaveLCOSForeground];
        
        // 桌面销毁后画面交给 LiveContainer 自己：三指手势也归它，overlay 不再抢。
        self.overlayLongPressGesture.enabled = NO;
        [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: overlayLongPressGesture disabled (native owns touches)"];
        
        // Only a user-initiated exit changes where the next launch lands.
        if (preserveState) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: launcher state kept for next launch"];
        } else {
            [self saveLauncherState];
        }
        self.launcherTransitionActive = NO;
        [self layoutSystemLayers];
        [self updateInteractionState];
}

- (void)returnToLiveContainer {
    if (!self.isGuestNavigation) return;
    Class sharedUtils = NSClassFromString(@"LCSharedUtils");
    SEL selector = @selector(launchToGuestAppWithClassicMode:);
    if (![sharedUtils respondsToSelector:selector] || !LCOSRecordHostReturnRequest()) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Guest: cannot persist host return request"];
        return;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:@"selected"];
    [defaults removeObjectForKey:@"selectedContainer"];
    [defaults removeObjectForKey:@"launchAppUrlScheme"];
    [defaults setBool:NO forKey:@"LCOpenSideStore"];
    [defaults synchronize];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Guest: return request saved; returning to LiveContainer host"];
    BOOL accepted = ((BOOL (*)(id, SEL, NSUInteger))objc_msgSend)(sharedUtils, selector, 0);
    if (!accepted) LCOSClearHostReturnRequest();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Guest: host return accepted=%d", accepted]];
}

- (void)showLauncherForDockInteraction {
    // dockTransitionActive is the sole reentry guard for Dock presentation.
    [self showLauncher];
}

- (void)toggleLauncher {
    if (self.launcherTransitionActive) return;
    [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: toggleLauncher"];
    if (self.isLauncherVisible) {
        [self hideLauncher];
    } else {
        [self showLauncher];
    }
}

@end
