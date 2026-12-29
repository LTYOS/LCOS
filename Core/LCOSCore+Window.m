#import "LCOSCore+Private.h"
#import "LCOSLogManager.h"
#import "LCOSLaunchCurtain.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <CoreFoundation/CoreFoundation.h>
#import <fcntl.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>
#import <sys/stat.h>
#import <unistd.h>
#import "LCOSDataStore.h"
#import "LCOSBackgroundView.h"
#import "LCOSPassThroughWindow.h"

// 跨进程触摸桥：这几个函数与键在文件里先被用到，统一声明一次。
static const void *kLCOSGuestShieldKey = &kLCOSGuestShieldKey;
static UIView *LCOSGuestShieldForWindow(UIWindow *window);
static void LCOSRemoveGuestShields(void);
static void LCOSResetGuestBridge(void);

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
    
    // 后台页：整页触摸都归 switcher，纯几何判断，不依赖子树里命中了谁。
    // 1.0.146 起不再要求 switcher 必须挂在本窗口：桌面搬进宿主窗口后这个前提
    // 会静默失效，那时的表现就是"后台卡片还能操作应用"。只要后台可见就交给它。
    if ([LCOSCore sharedInstance].isBackgroundVisible) {
        UIView *switcher = self.backgroundView;
        if (switcher && !switcher.hidden && switcher.alpha > 0.01) {
            // 每个事件记一条：hitTest 阶段新手指还没以 Began 进 allTouches，
            // 以前按 phase 过滤，整份日志一条都没有，等于没有证据。
            static NSUInteger LCOSGateTouchLogs = 0;
            if (LCOSGateTouchLogs < 400) {
                LCOSGateTouchLogs += 1;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"BG gate touch x=%.0f y=%.0f win=%@ level=%.0f touches=%lu -> switcher",
                    point.x, point.y, NSStringFromClass(self.class), self.windowLevel,
                    (unsigned long)event.allTouches.count]];
            }
            return switcher;
        }
    }
    // 右边缘触摸的完整记录：这一下到底有没有进到 overlay、落在什么位置、当时窗口多宽。
    // 上一版只有 x≥宽-34 的"未命中"记录，于是"手没到窗口"和"手到了但落在热区左边"
    // 两种情况在日志里长得一模一样。这行把它们分开。
    if (event && event.type == UIEventTypeTouches && point.x >= self.bounds.size.width - 160.0) {
        static NSUInteger LCOSRightEdgeTouchLogs = 0;
        if (LCOSRightEdgeTouchLogs < 60) {
            LCOSRightEdgeTouchLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"HIT win=overlay x=%.0f y=%.0f w=%.0f h=%.0f launcher=%d task=%d",
                point.x, point.y, self.bounds.size.width, self.bounds.size.height,
                [LCOSCore sharedInstance].isLauncherVisible ? 1 : 0,
                [LCOSCore sharedInstance].anyTaskViewOnScreen ? 1 : 0]];
        }
    }
    // 边缘触摸由独立的 LCOSEdgeWindow 接住（层级在系统弹窗之下），overlay 这里
    // 只负责穿透；不再抢条矩形内的触摸，也不依赖 overlay 是否被系统命中。
    // 1. While the desktop is visible, hit-test its own view hierarchy only.
    // Calling super here would also include sibling NativeShell edge zones,
    // allowing the inactive shell to steal navigation and background gestures.
    if (![LCOSCore sharedInstance].desktopInHostWindow && self.launcherContainer && [self.launcherContainer isViewLoaded]) {
        UIView *launcherView = self.launcherContainer.view;
        if (launcherView && !launcherView.hidden && launcherView.alpha > 0.01) {
            CGPoint localPoint = [launcherView convertPoint:point fromView:self];
            if (CGRectContainsPoint(launcherView.bounds, localPoint)) {
                // 桌面还在 overlay 时，边缘触摸面和桌面是同一棵子树的兄弟；
                // 从根视图命中，最上层的触摸面才能先拿到右边缘的触摸。
                UIView *rootView = self.rootViewController.view;
                CGPoint rootPoint = rootView ? [self convertPoint:point toView:rootView] : point;
                UIView *target = rootView ? [rootView hitTest:rootPoint withEvent:event] : nil;
                if (target) return target;
                target = [launcherView hitTest:localPoint withEvent:event];
                return target ?: launcherView;
            }
        }
    }
    
    // 3. 三指及以上只归后台页：那里 overlay 才真正拥有整块画面。
    // 应用内、LiveContainer 界面一律穿透——三指手势是应用自己的，LCOS 不去开设置。
    // 结构式层级下桌面常驻可见（只是被任务盖住），"可见"不等于"在前台"，所以这里
    // 只认 core 的实时状态，不读视图的 hidden/alpha。
    if ([LCOSCore sharedInstance].isBackgroundVisible && event && event.type == UIEventTypeTouches) {
        NSSet *touches = [event allTouches];
        if (touches.count >= 3) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS PassThroughWindow: hitTest -> self (3+ fingers, count=%ld)", (long)touches.count]];
            return self; // Window receives touch for its gesture recognizers
        }
    }

    // 4. All other touches pass through to LiveContainer
    // 诊断：应用态下 overlay 把触摸交还下层窗口时记一行。配上 DESKTOP probe，
    // 就能分清"应用点了没反应"是桌面吃掉，还是应用自己没接住。
    if (event && event.type == UIEventTypeTouches && ![LCOSCore sharedInstance].isLauncherVisible &&
        point.x < self.bounds.size.width - 48.0) {
        static NSUInteger LCOSPassThroughLogs = 0;
        if (LCOSPassThroughLogs < 40) {
            LCOSPassThroughLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"PASS x=%.0f y=%.0f background=%d", point.x, point.y,
                [LCOSCore sharedInstance].isBackgroundVisible ? 1 : 0]];
        }
    }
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
    [self refreshEdgeSurface];
    // 启动卡挂在宿主 root 最上层，布局收尾时再校准一次（窗口重建时由它重挂）。
    [LCOSLaunchCurtain reassertLayerOrder];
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

// 桌面页在应用前台 / 后台页时的固定缩放（v1.0.174：0.96 → 0.93）。
// 打开应用、进后台、回桌面、拖动全程只认这一个常量。
CGFloat const LCOSDesktopPageScale = 0.93;

// 桌面页缩放：图标、页面指示器、dock 是同一个页面，绕屏幕中心等比缩放；
// 壁纸在页面容器外，不跟着缩。拖动中不带动画（每帧直接写），收尾走 ease-out。
- (void)setDesktopPageScale:(CGFloat)scale animated:(BOOL)animated duration:(NSTimeInterval)duration {
    [self setDesktopPageScale:scale animated:animated duration:duration delay:0];
}

- (void)setDesktopPageScale:(CGFloat)scale animated:(BOOL)animated duration:(NSTimeInterval)duration delay:(NSTimeInterval)delay {
    LCOSLauncherView *launcher = self.launcherView;
    if (!launcher || !launcher.isViewLoaded) return;
    CGFloat clamped = MAX(0.5, MIN(1.0, scale));
    CFTimeInterval clampedDelay = MAX(0.0, delay);
    static CGFloat LCOSLastLoggedPageScale = -1;
    // animated 的一次过渡照记；拖动里同一档位（手势每帧都回调、值只在小数点后抖）
    // 变化不到 0.02 就不再记——v1.0.169 的日志里一次拖动刷了 12 条 page scale。
    if (animated || fabs(clamped - LCOSLastLoggedPageScale) > 0.02) {
        LCOSLastLoggedPageScale = clamped;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Desktop: page scale=%.3f animated=%d delay=%.0fms t=%.3f", clamped,
            animated ? 1 : 0, clampedDelay * 1000.0, CACurrentMediaTime()]];
    }
    if (animated && duration > 0.001) {
        [UIView animateWithDuration:duration delay:clampedDelay
             options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                          animations:^{ [launcher updatePageScale:clamped]; }
                          completion:nil];
    } else {
        [launcher updatePageScale:clamped];
    }
}

// 整页失焦：调用方只管给进度（0 清晰 / 1 全模糊），模糊层与时长由桌面自己管。
- (void)setDesktopBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration {
    [self setDesktopBackdropBlurProgress:progress animated:animated duration:duration delay:0];
}

- (void)setDesktopBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration delay:(NSTimeInterval)delay {
    LCOSLauncherView *launcher = self.launcherView;
    if (!launcher || !launcher.isViewLoaded) return;
    [launcher setBackdropBlurProgress:progress animated:animated duration:duration delay:delay];
}

// 后台背景 = 桌面页本身的模糊。应用在前台时桌面是 hidden 的，进后台必须把它显示回来，
// 否则背景层模糊到的是一层空窗口，看上去就是一块深色材质。
- (void)showDesktopBehindBackground {
    UIView *desktop = self.launcherView.view;
    if (!desktop) return;
    BOOL wasHidden = desktop.hidden;
    desktop.hidden = NO;
    desktop.alpha = 1.0;
    [self reassertDesktopLayerOrder];
    if (wasHidden) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Desktop: shown behind background"];
    }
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
    // 单一触摸面改为挂在内容窗口上的窗口级手势，overlay 不再交出任何触摸区。
    return nil;
}

@end

#pragma mark - 窗口级门禁

// 同进程门禁：后台页在台上时置位，任何非 LCOS 窗口的 hitTest / sendEvent 直接丢弃。
BOOL LCOSBackgroundGateActive = NO;

// 跨进程门禁：宿主进后台时每 0.5 秒发一次 Darwin 心跳，客进程收到后把自己的窗口也关上。
// 客应用跑在独立进程里，宿主再怎么关窗口、盖幕都够不到那一层，门必须设在客进程窗口上。
static BOOL LCOSRemoteGateActive = NO;
static CFAbsoluteTime LCOSRemoteGateStamp = 0;

static NSString *const LCOSGateOnNotification = @"com.ltyos.lcos.background.gate.on";
static NSString *const LCOSGateOffNotification = @"com.ltyos.lcos.background.gate.off";

static BOOL LCOSGateActive(void) {
    return LCOSBackgroundGateActive || LCOSRemoteGateActive;
}

static BOOL LCOSWindowOwnsScreen(UIWindow *window) {
    if ([NSStringFromClass(window.class) hasPrefix:@"LCOS"]) return YES;
    return window.windowLevel >= UIWindowLevelAlert - 0.5;
}

static NSTimer *LCOSGateHeartbeatTimer = nil;
static CFAbsoluteTime LCOSGateHeartbeatEndStamp = 0;

static void LCOSPostGateNotification(NSString *name) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFNotificationName)name, NULL, NULL, true);
}

static void LCOSGateNotificationCallback(CFNotificationCenterRef center, void *observer,
                                         CFNotificationName name, const void *object,
                                         CFDictionaryRef userInfo) {
    NSString *notification = (__bridge NSString *)name;
    if ([notification isEqualToString:LCOSGateOnNotification]) {
        // 宿主自己发的会绕回来：心跳计时器还在跑、或刚刚结束（1 秒内）都不是
        // "远端要求"，否则会把刚打开的应用多锁两秒。
        if (LCOSGateHeartbeatTimer) return;
        if (LCOSGateHeartbeatEndStamp > 0 &&
            CFAbsoluteTimeGetCurrent() - LCOSGateHeartbeatEndStamp < 1.0) return;
        LCOSRemoteGateStamp = CFAbsoluteTimeGetCurrent();
        if (!LCOSRemoteGateActive) {
            LCOSRemoteGateActive = YES;
            [[LCOSLogManager sharedManager] forceLog:@"Gate relay: remote gate on"];
        }
    } else if ([notification isEqualToString:LCOSGateOffNotification]) {
        LCOSRemoteGateStamp = 0;
        if (LCOSRemoteGateActive) {
            LCOSRemoteGateActive = NO;
            [[LCOSLogManager sharedManager] forceLog:@"Gate relay: remote gate off"];
        }
        LCOSRemoveGuestShields();
    }
}

void LCOSBackgroundGateHeartbeatBegin(void) {
    LCOSRemoteGateActive = NO;
    LCOSRemoteGateStamp = 0;
    // v1.0.212：每轮后台开始先清桥文件和读偏移，防上一轮残行在下一轮被当成幽灵拖动事件。
    LCOSResetGuestBridge();
    LCOSPostGateNotification(LCOSGateOnNotification);
    if (LCOSGateHeartbeatTimer) return;
    LCOSGateHeartbeatTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *timer) {
        LCOSPostGateNotification(LCOSGateOnNotification);
    }];
    [[LCOSLogManager sharedManager] forceLog:@"Gate relay: host heartbeat begin"];
}

void LCOSBackgroundGateHeartbeatEnd(void) {
    [LCOSGateHeartbeatTimer invalidate];
    LCOSGateHeartbeatTimer = nil;
    LCOSGateHeartbeatEndStamp = CFAbsoluteTimeGetCurrent();
    LCOSRemoteGateActive = NO;
    LCOSRemoteGateStamp = 0;
    LCOSPostGateNotification(LCOSGateOffNotification);
    LCOSResetGuestBridge();
    [[LCOSLogManager sharedManager] forceLog:@"Gate relay: host heartbeat end"];
}

static UIView *(*LCOSWindowHitTestOriginal)(id, SEL, CGPoint, UIEvent *) = NULL;
static void (*LCOSWindowSendEventOriginal)(id, SEL, UIEvent *) = NULL;

static UIView *LCOSWindowHitTestGate(id self, SEL _cmd, CGPoint point, UIEvent *event) {
    if (LCOSGateActive() && [self isKindOfClass:UIWindow.class]) {
        UIWindow *window = (UIWindow *)self;
        if (!LCOSWindowOwnsScreen(window)) {
            // 不再直接返回 nil：卡片区域的手指一旦被丢弃，后台页就永远接不到它，
            // 表现是"按住卡片怎么拖、怎么点都没反应"。这里交给一块 LCOS 自己的
            // 透明接收层，应用仍然拿不到任何事件，宿主拿到的是同一套手势输入。
            UIView *shield = LCOSGuestShieldForWindow(window);
            static NSUInteger LCOSWindowGateLogs = 0;
            if (LCOSWindowGateLogs < 80) {
                LCOSWindowGateLogs += 1;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"Gate: hit bridged win=%@ level=%.0f point=%.0f,%.0f",
                    NSStringFromClass(window.class), window.windowLevel, point.x, point.y]];
            }
            return shield;
        }
    }
    return LCOSWindowHitTestOriginal(self, _cmd, point, event);
}

static void LCOSWindowSendEventGate(id self, SEL _cmd, UIEvent *event) {
    // hitTest 只挡"新的命中"。已经投递中的手指、以及宿主/客进程合成的触摸走的是
    // sendEvent，不在这里丢，窗口关了也照样能操作应用——这是最后一道进程内关口。
    if (LCOSGateActive() && [self isKindOfClass:UIWindow.class] && event &&
        event.type == UIEventTypeTouches) {
        UIWindow *window = (UIWindow *)self;
        if (!LCOSWindowOwnsScreen(window)) {
            UIView *shield = objc_getAssociatedObject(window, kLCOSGuestShieldKey);
            BOOL shieldOwns = NO;
            if (shield) {
                shieldOwns = YES;
                for (UITouch *touch in event.allTouches) {
                    UIView *view = touch.view;
                    BOOL inside = NO;
                    while (view) {
                        if (view == shield) { inside = YES; break; }
                        view = view.superview;
                    }
                    if (!inside) { shieldOwns = NO; break; }
                }
            }
            if (shieldOwns) {
                LCOSWindowSendEventOriginal(self, _cmd, event);
                return;
            }
            static NSUInteger LCOSWindowSendLogs = 0;
            if (LCOSWindowSendLogs < 200) {
                LCOSWindowSendLogs += 1;
                UITouch *touch = event.allTouches.anyObject;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"Gate: touch dropped win=%@ phase=%ld touches=%lu",
                    NSStringFromClass(window.class), (long)touch.phase,
                    (unsigned long)event.allTouches.count]];
            }
            return;
        }
    }
    LCOSWindowSendEventOriginal(self, _cmd, event);
}

#pragma mark - 客进程触摸桥

// 卡片上的手指落在客应用自己的窗口里（1.0.153 日志：空白处进
// LCOSPassThroughWindow，卡片区进客进程的 UIWindow），宿主任何视图都接不到。
// 客进程用一块透明接收层接住它——应用仍然收不到任何事件——把阶段和归一化坐标
// 写进共享文件，再发一条固定名 Darwin 通知；宿主读到后驱动后台页的同一套手势。

static NSString *const LCOSGuestTouchBridgeNotification = @"com.ltyos.lcos.guest.touch.bridge";

static NSString *LCOSGuestTouchBridgePath(void) {
    NSString *root = LCOSSharedStateRootDirectory();
    if (!root.length) return nil;
    return [root stringByAppendingPathComponent:@"touchbridge.dat"];
}

static uint32_t LCOSGuestBridgeHashString(NSString *text) {
    if (!text.length) return 0;
    uint32_t hash = 2166136261u;
    const char *bytes = text.UTF8String;
    for (size_t index = 0; bytes && bytes[index]; index++) {
        hash ^= (uint32_t)(unsigned char)bytes[index];
        hash *= 16777619u;
    }
    return hash;
}

// 行格式：阶段 哈希 u v 时间。时间取客进程自己的触摸采样时刻（与宿主同一套 uptime 时钟），
// 宿主用它算速度；以前没有这一列，宿主只能拿收包时间，批量回传时全是假速度。
static void LCOSGuestBridgeAppend(NSString *phase, CGPoint unit, CFTimeInterval time) {
    NSString *path = LCOSGuestTouchBridgePath();
    if (!path.length) return;
    uint32_t hash = LCOSGuestBridgeHashString(NSBundle.mainBundle.bundleIdentifier ?: @"");
    if (hash == 0) return;
    NSString *line = [NSString stringWithFormat:@"%@ %u %.4f %.4f %.4f\n", phase, hash, unit.x, unit.y, time];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) return;
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) return;
    ssize_t written = write(fd, data.bytes, data.length);
    (void)written;
    close(fd);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFNotificationName)LCOSGuestTouchBridgeNotification,
                                         NULL, NULL, true);
}

// 只接住、不处理内容：命中自己，应用内容永远拿不到这根手指。
@interface LCOSGuestTouchShield : UIView
@end

@implementation LCOSGuestTouchShield

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self forwardPhase:@"b" touch:touches.anyObject];
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self forwardPhase:@"m" touch:touches.anyObject];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self forwardPhase:@"e" touch:touches.anyObject];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self forwardPhase:@"c" touch:touches.anyObject];
}

- (void)forwardPhase:(NSString *)phase touch:(UITouch *)touch {
    UIWindow *window = self.window;
    if (!window || !touch) return;
    CGSize size = window.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    CGPoint point = [touch locationInView:window];
    LCOSGuestBridgeAppend(phase, CGPointMake(point.x / size.width, point.y / size.height), touch.timestamp);
}

@end

static UIView *LCOSGuestShieldForWindow(UIWindow *window) {
    if (!window) return nil;
    LCOSGuestTouchShield *shield = objc_getAssociatedObject(window, kLCOSGuestShieldKey);
    if (!shield) {
        shield = [[LCOSGuestTouchShield alloc] initWithFrame:window.bounds];
        shield.backgroundColor = UIColor.clearColor;
        shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(window, kLCOSGuestShieldKey, shield, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (shield.superview != window) [window addSubview:shield];
    shield.frame = window.bounds;
    shield.hidden = NO;
    shield.alpha = 1;
    shield.userInteractionEnabled = YES;
    if (window.subviews.lastObject != shield) [window bringSubviewToFront:shield];
    return shield;
}

static void LCOSRemoveGuestShields(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            UIView *shield = objc_getAssociatedObject(window, kLCOSGuestShieldKey);
            if (shield) [shield removeFromSuperview];
        }
    }
}

// 宿主：读到客进程写下的触摸阶段，交给后台页的同一套手势。
static unsigned long long LCOSBridgeReadOffset = 0;

static void LCOSHostApplyRelayedTouch(NSInteger phase, uint32_t hash, CGFloat u, CGFloat v, CFTimeInterval time) {
    // 后台页实例由 core 挂在 overlay 窗口上（LCOSCore.m 统一写入），从这里取最稳。
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    if (![overlay isKindOfClass:LCOSPassThroughWindow.class]) return;
    UIView *background = ((LCOSPassThroughWindow *)overlay).backgroundView;
    if (![background isKindOfClass:LCOSBackgroundView.class] || !background.window) return;
    [(LCOSBackgroundView *)background relayTouchPhase:phase hash:hash u:u v:v time:time];
}

// v1.0.212：只消费完整行（以最后一个 \n 为界），半行原样留给下一轮。
// 旧实现用 fgets 读到半行也照样解析并把读偏移推过半行，残余被当新行 sscanf，
// 可能解析出任意 phase（含 c 取消）和任意 u/v → 卡片上下左右突然跳。
static void LCOSHostDrainGuestBridge(void) {
    NSString *path = LCOSGuestTouchBridgePath();
    if (!path.length) return;
    const char *filePath = path.fileSystemRepresentation;
    struct stat info;
    if (!filePath || stat(filePath, &info) != 0) return;
    unsigned long long size = (unsigned long long)info.st_size;
    if (size < LCOSBridgeReadOffset) LCOSBridgeReadOffset = 0;
    if (size == LCOSBridgeReadOffset) return;
    if (size - LCOSBridgeReadOffset > 512 * 1024) {
        // 积压过大：整段丢弃，避免从旧事件回放出幽灵拖动。
        LCOSBridgeReadOffset = size;
        return;
    }
    FILE *file = fopen(filePath, "r");
    if (!file) return;
    if (fseeko(file, (off_t)LCOSBridgeReadOffset, SEEK_SET) != 0) { fclose(file); return; }
    size_t want = (size_t)(size - LCOSBridgeReadOffset);
    char *buffer = malloc(want + 1);
    if (!buffer) { fclose(file); return; }
    size_t got = fread(buffer, 1, want, file);
    fclose(file);
    if (got == 0) { free(buffer); return; }
    buffer[got] = '\0';
    NSInteger lastNewline = -1;
    for (size_t index = got; index > 0; index--) {
        if (buffer[index - 1] == '\n') { lastNewline = (NSInteger)index; break; }
    }
    if (lastNewline <= 0) { free(buffer); return; }   // 只有半行：不推进偏移
    char *cursor = buffer;
    char *end = buffer + lastNewline;
    static NSUInteger LCOSBridgeBadLineLogs = 0;
    while (cursor < end) {
        char *newline = memchr(cursor, '\n', (size_t)(end - cursor));
        if (!newline) break;
        size_t lineLength = (size_t)(newline - cursor);
        if (lineLength > 0 && lineLength < 256) {
            char line[256];
            memcpy(line, cursor, lineLength);
            line[lineLength] = '\0';
            char phase[4] = {0};
            unsigned int hash = 0;
            double u = 0.0, v = 0.0, stamp = 0.0;
            int fields = sscanf(line, "%3s %u %lf %lf %lf", phase, &hash, &u, &v, &stamp);
            BOOL phaseOK = (phase[0] == 'b' || phase[0] == 'm' || phase[0] == 'e' || phase[0] == 'c');
            BOOL valuesOK = isfinite(u) && isfinite(v) &&
                u >= -0.0001 && u <= 1.0001 && v >= -0.0001 && v <= 1.0001;
            if (fields >= 4 && phaseOK && hash != 0 && valuesOK) {
                NSInteger state = 3;
                if (phase[0] == 'b') state = 0;
                else if (phase[0] == 'm') state = 1;
                else if (phase[0] == 'e') state = 2;
                LCOSHostApplyRelayedTouch(state, (uint32_t)hash, (CGFloat)u, (CGFloat)v,
                                          fields >= 5 && stamp > 0 ? (CFTimeInterval)stamp : 0.0);
            } else if (LCOSBridgeBadLineLogs < 12) {
                LCOSBridgeBadLineLogs += 1;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"BG relay bad line fields=%d phase=%@ len=%lu",
                    fields, phaseOK ? [NSString stringWithUTF8String:phase] : @"?",
                    (unsigned long)lineLength]];
            }
        }
        cursor = newline + 1;
    }
    LCOSBridgeReadOffset += (unsigned long long)lastNewline;
    free(buffer);
}

static void LCOSGuestBridgeCallback(CFNotificationCenterRef center, void *observer,
                                    CFNotificationName name, const void *object,
                                    CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOSHostDrainGuestBridge();
    });
}

static void LCOSResetGuestBridge(void) {
    LCOSBridgeReadOffset = 0;
    NSString *path = LCOSGuestTouchBridgePath();
    if (!path.length) return;
    truncate(path.fileSystemRepresentation, 0);
}

@interface LCOSWindowGateLoader : NSObject
@end

@implementation LCOSWindowGateLoader

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        LCOSGateNotificationCallback,
                                        (__bridge CFStringRef)LCOSGateOnNotification, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        LCOSGateNotificationCallback,
                                        (__bridge CFStringRef)LCOSGateOffNotification, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        // 客进程回传：卡片上的手指在那边被接住，写进共享文件后用这条通知唤醒宿主。
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL,
                                        LCOSGuestBridgeCallback,
                                        (__bridge CFStringRef)LCOSGuestTouchBridgeNotification, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        // 宿主心跳断了（崩溃、被杀）也不能把客应用锁死：2 秒收不到就自己解除。
        dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                                  (uint64_t)(0.5 * NSEC_PER_SEC), (uint64_t)(0.1 * NSEC_PER_SEC));
        dispatch_source_set_event_handler(timer, ^{
            if (LCOSRemoteGateActive && LCOSRemoteGateStamp > 0 &&
                CFAbsoluteTimeGetCurrent() - LCOSRemoteGateStamp > 2.0) {
                LCOSRemoteGateActive = NO;
                LCOSRemoteGateStamp = 0;
                LCOSRemoveGuestShields();
                [[LCOSLogManager sharedManager] forceLog:@"Gate relay: remote gate expired"];
            }
        });
        dispatch_resume(timer);

        SEL hitTestSelector = @selector(hitTest:withEvent:);
        Method hitTestMethod = class_getInstanceMethod(UIWindow.class, hitTestSelector);
        if (hitTestMethod) {
            const char *types = method_getTypeEncoding(hitTestMethod);
            IMP current = method_getImplementation(hitTestMethod);
            if (class_addMethod(UIWindow.class, hitTestSelector, (IMP)LCOSWindowHitTestGate, types)) {
                LCOSWindowHitTestOriginal = (void *)current;
            } else {
                Method own = class_getInstanceMethod(UIWindow.class, hitTestSelector);
                LCOSWindowHitTestOriginal = (void *)method_getImplementation(own);
                method_setImplementation(own, (IMP)LCOSWindowHitTestGate);
            }
        }
        SEL sendEventSelector = @selector(sendEvent:);
        Method sendEventMethod = class_getInstanceMethod(UIWindow.class, sendEventSelector);
        if (sendEventMethod) {
            const char *types = method_getTypeEncoding(sendEventMethod);
            IMP current = method_getImplementation(sendEventMethod);
            if (class_addMethod(UIWindow.class, sendEventSelector, (IMP)LCOSWindowSendEventGate, types)) {
                LCOSWindowSendEventOriginal = (void *)current;
            } else {
                Method own = class_getInstanceMethod(UIWindow.class, sendEventSelector);
                LCOSWindowSendEventOriginal = (void *)method_getImplementation(own);
                method_setImplementation(own, (IMP)LCOSWindowSendEventGate);
            }
        }
    });
}

@end
