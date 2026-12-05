#import "LCOSCore+Private.h"
#import "LCOSLogManager.h"
#import <objc/message.h>

// Transparent regions pass touches to the native host. Only an active shell's
// background or actual navigation zone may consume touches.

@interface LCOSNavigationTouchZone () <UIGestureRecognizerDelegate>
@property (nonatomic, copy) void (^onPan)(UIPanGestureRecognizer *gesture);
@property (nonatomic, copy) void (^onTap)(void);
@end
@implementation LCOSNavigationTouchZone
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        // UIControl's touch tracking can prevent a scroll-style pan before it
        // begins. A plain view with explicit recognizers keeps the edge swipe
        // reliable in both native and guest interfaces.
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        pan.maximumNumberOfTouches = 1;
        pan.cancelsTouchesInView = NO;
        pan.delegate = self;
        [self addGestureRecognizer:pan];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        tap.cancelsTouchesInView = NO;
        tap.delegate = self;
        [tap requireGestureRecognizerToFail:pan];
        [self addGestureRecognizer:tap];
    }
    return self;
}
- (void)handlePan:(UIPanGestureRecognizer *)gesture { if (self.onPan) self.onPan(gesture); }
- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateEnded && self.onTap) self.onTap();
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    if (![recognizer isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    CGPoint velocity = [(UIPanGestureRecognizer *)recognizer velocityInView:self];
    return velocity.x < -10 && fabs(velocity.x) > fabs(velocity.y);
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}
@end

@implementation LCOSPassThroughWindow

// The cached navigationTouchZone property goes stale the moment the foreground
// task, the desktop or the switcher changes hands, and a stale (hidden) zone
// makes hitTest return nil, which passes every edge touch to the app. Resolve the
// zone live from the core instead; this runs once per touch, not per frame.
- (UIView *)resolvedNavigationZone {
    Class coreClass = NSClassFromString(@"LCOSCore");
    SEL sharedSelector = NSSelectorFromString(@"sharedInstance");
    SEL zoneSelector = NSSelectorFromString(@"navigationTouchZone");
    if (!coreClass || ![coreClass respondsToSelector:sharedSelector]) return self.navigationTouchZone;
    id core = ((id (*)(id, SEL))objc_msgSend)(coreClass, sharedSelector);
    if (![core respondsToSelector:zoneSelector]) return self.navigationTouchZone;
    id zone = ((id (*)(id, SEL))objc_msgSend)(core, zoneSelector);
    return [zone isKindOfClass:UIView.class] ? zone : self.navigationTouchZone;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    // Modal controllers presented in this window own their touches. Without
    // this early return the alert's confirmation button falls through to the
    // underlying LiveContainer window and can never be tapped.
    if (self.rootViewController.presentedViewController) {
        return [super hitTest:point withEvent:event];
    }
    if (!event || event.type == UIEventTypeTouches) {
        [NSNotificationCenter.defaultCenter postNotificationName:@"LCOSOverlayScreenTouchedNotification" object:nil];
    }
    
    if (self.backgroundView && !self.backgroundView.hidden && self.backgroundView.alpha > 0.01) {
        return [super hitTest:point withEvent:event];
    }
    // 右边缘触摸的完整记录：这一下到底有没有进到 overlay、落在什么位置、当时窗口多宽。
    // 上一版只有 x≥宽-34 的"未命中"记录，于是"手没到窗口"和"手到了但落在热区左边"
    // 两种情况在日志里长得一模一样。这行把它们分开。
    if (event && event.type == UIEventTypeTouches && point.x >= self.bounds.size.width - 160.0) {
        static NSUInteger LCOSRightEdgeTouchLogs = 0;
        if (LCOSRightEdgeTouchLogs < 60) {
            LCOSRightEdgeTouchLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"HIT win=overlay x=%.0f y=%.0f w=%.0f h=%.0f",
                point.x, point.y, self.bounds.size.width, self.bounds.size.height]];
        }
    }
    // Match the actual vertical navigation zone, not an invisible full-height strip.
    UIView *zone = [self resolvedNavigationZone];
    if (zone && !zone.hidden) {
        CGPoint localPoint = [zone convertPoint:point fromView:self];
        if ([zone pointInside:localPoint withEvent:event]) {
            // Shell edge zones are siblings of the launcher, not its children.
            // Route their narrow touch region explicitly before grid hit-testing.
            static __weak UIView *LCOSLastResolvedZone = nil;
            if (zone != LCOSLastResolvedZone) {
                LCOSLastResolvedZone = zone;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS Touch: zone resolved %@ frame=%@ hidden=%d enabled=%d",
                    NSStringFromClass(zone.class), NSStringFromCGRect(zone.frame),
                    zone.hidden, zone.userInteractionEnabled]];
            }
            return zone;
        }
    }
    // A right-edge touch that reached this point was not inside the resolved
    // navigation zone. Log the first few and name the reason, so a dead edge
    // can be told apart from an app that simply ignored the drag.
    if (event && event.type == UIEventTypeTouches && point.x >= self.bounds.size.width - 34.0) {
        static NSUInteger LCOSEdgeMissLogs = 0;
        if (LCOSEdgeMissLogs < 20) {
            LCOSEdgeMissLogs += 1;
            NSString *reason = !zone ? @"none" : (zone.hidden ? @"zone-hidden" : @"not-in-strip");
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Touch: zone rejected reason=%@ x=%.0f y=%.0f zone=%@ hidden=%d",
                reason, point.x, point.y, zone ? NSStringFromClass(zone.class) : @"none",
                zone ? (int)zone.hidden : -1]];
        }
    }
    // 1. While the desktop is visible, hit-test its own view hierarchy only.
    // Calling super here would also include sibling NativeShell edge zones,
    // allowing the inactive shell to steal navigation and background gestures.
    if (![LCOSCore sharedInstance].desktopInHostWindow && self.launcherContainer && [self.launcherContainer isViewLoaded]) {
        UIView *launcherView = self.launcherContainer.view;
        if (launcherView && !launcherView.hidden && launcherView.alpha > 0.01) {
            CGPoint localPoint = [launcherView convertPoint:point fromView:self];
            if (CGRectContainsPoint(launcherView.bounds, localPoint)) {
                UIView *target = [launcherView hitTest:localPoint withEvent:event];
                return target ?: launcherView;
            }
        }
    }
    
    // 3. For 3+ finger touches, return self so window's gesture recognizers work
    // BUT only when launcher is NOT visible (launcher has its own gesture)
    // We check this by seeing if launcherContainer is set and visible
    // 结构式层级下桌面常驻可见（只是被任务盖住），"可见"不再等于"在前台"，
    // 所以前台判定以 core 的状态为准，避免应用在前台时 3 指事件被误判。
    BOOL launcherVisible = [LCOSCore sharedInstance].isLauncherVisible;
    if (!launcherVisible && ![LCOSCore sharedInstance].desktopInHostWindow) {
        launcherVisible = (self.launcherContainer && [self.launcherContainer isViewLoaded] &&
                           self.launcherContainer.view && !self.launcherContainer.view.hidden &&
                           self.launcherContainer.view.alpha > 0.01);
    }
    
    if (!launcherVisible && event && event.type == UIEventTypeTouches) {
        NSSet *touches = [event allTouches];
        if (touches.count >= 3) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS PassThroughWindow: hitTest -> self (3+ fingers, count=%ld)", (long)touches.count]];
            return self; // Window receives touch for its gesture recognizers
        }
    }
    
    // 4. All other touches pass through to LiveContainer
    return nil;
}
@end

@implementation LCOSCore (Window)

// Layer contract, bottom to top: LiveContainer host window (native UI and the
// app virtual windows it hosts) -> LCOS desktop -> background switcher ->
// navigation bar and edge gesture zones. The desktop lives in the overlay window
// above the host, so "below the app" means it stays mounted but hidden whenever
// a task or the switcher is in front; it is only torn down when the user leaves
// LCOS for LiveContainer. Mounting code must never rely on insertion order;
// every mount ends here.
- (void)layoutSystemLayers {
    UIWindow *overlay = self.overlayWindow;
    UIView *root = overlay.rootViewController.view;
    if (!root) return;
    UIView *launcher = self.launcherContainer.view;
    if (self.desktopInHostWindow) {
        // 桌面在宿主窗口里，顺序由挂载层维护；overlay 只留后台、导航条和手势区。
        [self reassertDesktopLayerOrder];
    } else if (launcher.superview == root) {
        [root bringSubviewToFront:launcher];
    }
    if ([overlay isKindOfClass:LCOSPassThroughWindow.class]) {
        UIView *switcher = ((LCOSPassThroughWindow *)overlay).backgroundView;
        if (switcher.superview == root) [root bringSubviewToFront:switcher];
    }
    [self.lcosShell bringSystemChromeToFront];
    [self.nativeShell bringSystemChromeToFront];
    if (self.rightEdgeZone.superview == root) [root bringSubviewToFront:self.rightEdgeZone];
    if (self.navigationBar.superview == root) [root bringSubviewToFront:self.navigationBar];
}

- (void)refreshInteractionState {
    [self updateInteractionState];
}

// 布局参数（图标尺寸、圆角）变化后重排系统层并刷新穿透区域。
// 这个 selector 从 1.0.117 起就注册成 LCOSLayoutDidChangeNotification 的回调，
// 却一直没有实现——通知一发就是 unrecognized selector 崩溃。补实现，不删观察者。
- (void)layoutRadiusChanged {
    [self layoutSystemLayers];
    [self updateInteractionState];
}

- (void)showBackground {
    if (self.isLauncherVisible) [self.lcosShell showBackground];
    else [self.nativeShell showBackground];
    [self layoutSystemLayers];
}

- (void)hideBackground {
    [self.nativeShell hideBackground];
    [self.lcosShell hideBackground];
    [self layoutSystemLayers];
}

- (BOOL)isBackgroundVisible {
    return self.nativeShell.isBackgroundVisible || self.lcosShell.isBackgroundVisible;
}

- (UIView *)navigationTouchZone {
    if (self.isBackgroundVisible) return nil;
    if (self.isGuestNavigation) return self.lcosShell.navigationZone;
    // 谁拥有前台，边缘就归谁，而且只交出"现在就能接"的那一个。
    // 这里不再 fallback 到另一套 shell：交出去的 zone 必须由同一套 shell 的动作
    // 实现，否则手势能起手、条会亮，但 activeTask 属于别人，什么都不会发生。
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    LCOSShellController *owner = nil;
    if ([registry activeTaskFromLCOS:YES] != nil || self.isLauncherVisible) {
        owner = self.lcosShell;
    } else {
        owner = self.nativeShell;
    }
    if (![owner acceptsEdgeTouch]) return nil;
    UIView *zone = owner.navigationZone;
    // 拉取式同步：如果某次事件漏了，热区还是 hidden，就在触摸这一刻补算一次，
    // 绝不把"该接却不显示"的区交出去，也绝不让一次误判永久生效。
    if (zone.hidden) {
        [owner updateNavigation];
        if (zone.hidden) return nil;
    }
    return zone;
}

@end
