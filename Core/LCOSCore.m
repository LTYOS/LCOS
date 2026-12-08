//
//  LCOSCore.m
//  LCOS.dylib
//

#import "LCOSCore+Private.h"
#import "LCOSGestureHandler.h"
#import "LCOSLogManager.h"
#import "LCOSAppModel.h"
#import "LCOSLayout.h"
#import "LCOSDataStore.h"
#import <objc/runtime.h>
#import <objc/message.h>

static LCOSCore *_sharedInstance = nil;

// The global tweak folder is injected into every guest app too. LCOS UI is
// host-only until the future background/gesture layer explicitly opts in.
static BOOL LCOSIsLiveContainerHost(void) {
    SEL mainBundleSelector = NSSelectorFromString(@"lcMainBundle");
    SEL guestInfoSelector = NSSelectorFromString(@"guestAppInfo");
    if (![NSUserDefaults respondsToSelector:mainBundleSelector] ||
        ![NSUserDefaults respondsToSelector:guestInfoSelector]) return NO;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    NSBundle *hostBundle = [NSUserDefaults performSelector:mainBundleSelector];
    NSDictionary *guestInfo = [NSUserDefaults performSelector:guestInfoSelector];
#pragma clang diagnostic pop
    if (![hostBundle isKindOfClass:NSBundle.class]) return NO;
    return [hostBundle.bundleIdentifier isEqualToString:NSBundle.mainBundle.bundleIdentifier] &&
           ![guestInfo isKindOfClass:NSDictionary.class];
}


// Hook UIWindow.makeKeyAndVisible: as soon as LiveContainer's native window
// becomes visible, synchronously restore the desktop so no native frame is shown.
static BOOL LCOSAutoRestoreEnabled(void);
static void (*orig_makeKeyAndVisible)(id self, SEL _cmd);
// The first real host window is also the only one LiveContainer itself owns;
// desktop launches must hand key status back to it before dispatching.
static __weak UIWindow *LCOSCapturedHostMainWindow = nil;
// A desktop launch is being handed to the host: the startup restore must not
// remount the desktop and steal key status back in the middle of it.
static NSTimeInterval LCOSLaunchDispatchStartedAt = 0;
static void lcos_makeKeyAndVisible(id self, SEL _cmd) {
    if (orig_makeKeyAndVisible) orig_makeKeyAndVisible(self, _cmd);
    if (![NSThread isMainThread]) return;
    UIWindow *window = (UIWindow *)self;
    // The weak reference doubles as the "already captured" marker: if the host
    // ever rebuilds its window, the old one goes away and the next real host
    // window takes its place. A separate one-shot flag would leave the capture
    // empty forever after such a rebuild.
    BOOL hostMainWindow = LCOSCapturedHostMainWindow == nil &&
        ![window isKindOfClass:[LCOSPassThroughWindow class]] &&
        window.windowLevel == UIWindowLevelNormal &&
        window.rootViewController &&
        window.windowScene.activationState != UISceneActivationStateUnattached;
    if (!hostMainWindow) return;
    LCOSCapturedHostMainWindow = window;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: host main window captured %@ root=%@ sceneState=%ld",
        NSStringFromClass(window.class), NSStringFromClass(window.rootViewController.class),
        (long)window.windowScene.activationState]];
    LCOSCore *core = [LCOSCore sharedInstance];
    if (!core.overlayWindow) [core initialize];
    if (LCOSAutoRestoreEnabled() && ![LCOSCore isLaunchDispatchInProgress] && !core.isBackgroundVisible &&
        [[NSUserDefaults standardUserDefaults] boolForKey:@"LCOSLauncherVisible"] && !core.isLauncherVisible) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (core.isLauncherVisible || core.isBackgroundVisible) return;
            @try {
                [core showLauncherImmediately];
            } @catch (NSException *exception) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher: startup restore exception %@", exception.reason]];
                [core cancelDockPreparation];
            }
        });
    }
}

@implementation LCOSCore

+ (UIWindow *)capturedHostMainWindow {
    return LCOSCapturedHostMainWindow;
}

// 从桌面图标放大：图标矩形只在"点图标 → 任务就绪"这一小段里有效，6 秒后作废。
- (void)recordLaunchIconFrame:(CGRect)frame forBundleIdentifier:(NSString *)bundleIdentifier {
    if (CGRectIsEmpty(frame) || bundleIdentifier.length == 0) return;
    self.pendingLaunchIconFrame = frame;
    self.pendingLaunchIconBundleIdentifier = bundleIdentifier;
    self.pendingLaunchIconStamp = CFAbsoluteTimeGetCurrent();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Desktop: launch icon frame=%@ bundle=%@", NSStringFromCGRect(frame), bundleIdentifier]];
}

- (CGRect)consumeLaunchIconFrameForBundleIdentifier:(NSString *)bundleIdentifier {
    CGRect frame = self.pendingLaunchIconFrame;
    NSString *recorded = self.pendingLaunchIconBundleIdentifier;
    NSTimeInterval stamp = self.pendingLaunchIconStamp;
    self.pendingLaunchIconFrame = CGRectZero;
    self.pendingLaunchIconBundleIdentifier = nil;
    self.pendingLaunchIconStamp = 0;
    if (CGRectIsEmpty(frame) || bundleIdentifier.length == 0 || recorded.length == 0) return CGRectZero;
    if (![recorded isEqualToString:bundleIdentifier]) return CGRectZero;
    if (CFAbsoluteTimeGetCurrent() - stamp > 6.0) return CGRectZero;
    return frame;
}

- (void)recordLaunchIconImage:(UIImage *)image forBundleIdentifier:(NSString *)bundleIdentifier {
    self.pendingLaunchIconImage = image;
    self.pendingLaunchIconImageBundleIdentifier = image ? bundleIdentifier : nil;
    self.pendingLaunchIconImageStamp = image ? CFAbsoluteTimeGetCurrent() : 0;
}

- (UIImage *)consumeLaunchIconImageForBundleIdentifier:(NSString *)bundleIdentifier {
    UIImage *image = self.pendingLaunchIconImage;
    NSString *recorded = self.pendingLaunchIconImageBundleIdentifier;
    NSTimeInterval stamp = self.pendingLaunchIconImageStamp;
    self.pendingLaunchIconImage = nil;
    self.pendingLaunchIconImageBundleIdentifier = nil;
    self.pendingLaunchIconImageStamp = 0;
    if (!image || bundleIdentifier.length == 0 || recorded.length == 0) return nil;
    if (![recorded isEqualToString:bundleIdentifier]) return nil;
    if (CFAbsoluteTimeGetCurrent() - stamp > 6.0) return nil;
    return image;
}

// 宿主窗口在 tweak 加载之前就已经 makeKeyAndVisible，swizzle 收不到它。桌面创建时
// 拿不到窗口，就只能先显示在 overlay 里，等第一次启动派发时再搬进宿主窗口——那一次
// 换父正是"第一次打开应用闪一下"的来源。这里在初始化阶段主动扫描，并短时重试。
static NSInteger LCOSEarlyHostWindowAttempts = 0;
static BOOL LCOSEarlyHostWindowRetryScheduled = NO;

+ (UIWindow *)scanHostMainWindow {
    NSMutableArray<UIWindow *> *candidates = [NSMutableArray array];
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (windowScene.activationState == UISceneActivationStateUnattached) continue;
        for (UIWindow *window in windowScene.windows) {
            if (![window isKindOfClass:UIWindow.class]) continue;
            if (window.windowLevel != UIWindowLevelNormal) continue;
            if ([window isKindOfClass:LCOSPassThroughWindow.class]) continue;
            if (!window.rootViewController) continue;
            // 宿主窗口就是当前的 key window；桌面接管之后 key 会变成 overlay，
            // 那时 overlay 已被上面的类型过滤排除。
            if (window.isKeyWindow) return window;
            [candidates addObject:window];
        }
    }
    // 退一步：LiveContainer 的主界面是 SwiftUI 的 UIHostingController。
    for (UIWindow *window in candidates) {
        if ([NSStringFromClass(window.rootViewController.class) containsString:@"HostingController"]) return window;
    }
    return candidates.firstObject;
}

+ (UIWindow *)resolveHostMainWindowEarly {
    if (LCOSCapturedHostMainWindow) return LCOSCapturedHostMainWindow;
    UIWindow *found = [self scanHostMainWindow];
    if (found) {
        LCOSCapturedHostMainWindow = found;
        LCOSEarlyHostWindowAttempts = 0;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: host main window captured early %@ root=%@",
            NSStringFromClass(found.class), NSStringFromClass(found.rootViewController.class)]];
        return found;
    }
    if (LCOSEarlyHostWindowRetryScheduled || LCOSEarlyHostWindowAttempts >= 10) return nil;
    LCOSEarlyHostWindowRetryScheduled = YES;
    LCOSEarlyHostWindowAttempts += 1;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(50 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        LCOSEarlyHostWindowRetryScheduled = NO;
        LCOSCore *core = [LCOSCore sharedInstance];
        if ([LCOSCore resolveHostMainWindowEarly] && core.launcherContainer && core.isLauncherVisible) {
            [core reassertDesktopLayerOrder];
        }
    });
    return nil;
}

+ (void)beginLaunchDispatch {
    LCOSLaunchDispatchStartedAt = [NSDate timeIntervalSinceReferenceDate];
}

+ (void)endLaunchDispatch {
    LCOSLaunchDispatchStartedAt = 0;
}

+ (BOOL)isLaunchDispatchInProgress {
    if (LCOSLaunchDispatchStartedAt <= 0) return NO;
    // Self-healing: a dispatch that never reports back must not leave the
    // startup restore disabled.
    return ([NSDate timeIntervalSinceReferenceDate] - LCOSLaunchDispatchStartedAt) < 30.0;
}

+ (void)load {
    // LCSharedUtils' host markers are not guaranteed to be initialized when
    // a tweak's +load runs. Defer the host/guest decision to UI initialization.
    [[LCOSLogManager sharedManager] forceLog:@"LCOS load: +load invoked"];
    static dispatch_once_t initializationToken;
    dispatch_once(&initializationToken, ^{
        // Swizzle makeKeyAndVisible to cover the native window before it renders.
        Method m = class_getInstanceMethod([UIWindow class], @selector(makeKeyAndVisible));
        if (m) {
            orig_makeKeyAndVisible = (void (*)(id, SEL))method_getImplementation(m);
            method_setImplementation(m, (IMP)lcos_makeKeyAndVisible);
        }
        // Initialize at the earliest scene connection, before SwiftUI renders.
        [NSNotificationCenter.defaultCenter addObserverForName:@"UISceneWillConnectNotification"
                                                        object:nil
                                                         queue:[NSOperationQueue mainQueue]
                                                    usingBlock:^(NSNotification *note) {
            [[LCOSCore sharedInstance] initialize];
        }];
        dispatch_async(dispatch_get_main_queue(), ^{
            [[LCOSCore sharedInstance] initialize];
        });
    });
}

+ (instancetype)sharedInstance {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        _sharedInstance = [[LCOSCore alloc] init];
    });
    return _sharedInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: init"];
    }
    return self;
}

- (BOOL)hasValidWindowScene {
    if (@available(iOS 13.0, *)) {
        UIScene *scene = [UIApplication sharedApplication].connectedScenes.anyObject;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        return windowScene != nil;
    }
    return YES; // iOS 12 always valid
}

// Persistence key for launcher state
NSString *const kLCOSLauncherVisibleKey = @"LCOSLauncherVisible";
static NSString *const kLCOSAutoRestoreKey = @"LCOSAutoRestoreDesktop";

// Auto-restore defaults to YES unless explicitly disabled.
static BOOL LCOSAutoRestoreEnabled(void) {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:kLCOSAutoRestoreKey] == nil) return YES;
    return [d boolForKey:kLCOSAutoRestoreKey];
}

- (void)saveLauncherState {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:self.isLauncherVisible forKey:kLCOSLauncherVisibleKey];
    [defaults synchronize];
    LCOSSaveDesktopVisible(self.isLauncherVisible);
    if (!self.isLauncherVisible) LCOSClearStandardGuestSession();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: Saved launcher state = %@", self.isLauncherVisible ? @"visible" : @"hidden"]];
}

- (BOOL)loadLauncherState {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    BOOL wasVisible = LCOSReadDesktopVisible() || [defaults boolForKey:kLCOSLauncherVisibleKey];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: Loaded launcher state = %@", wasVisible ? @"visible" : @"hidden"]];
    return wasVisible;
}

- (void)initialize {
    // Idempotent: scene notification + async + hook may all call initialize.
    if (self.overlayWindow) return;
    if (!LCOSIsLiveContainerHost()) {
        SEL guestInfoSelector = NSSelectorFromString(@"guestAppInfo");
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        id guestInfo = [NSUserDefaults respondsToSelector:guestInfoSelector] ?
            [NSUserDefaults performSelector:guestInfoSelector] : nil;
#pragma clang diagnostic pop
        if ([guestInfo isKindOfClass:NSDictionary.class]) {
            self.isGuestNavigation = YES;
            // A guest hosted inside a virtual window is only the app surface of the
            // host desktop: navigation, back and the switcher belong to the host
            // process, whose task registry actually holds the task. Building a
            // second, empty interaction layer here would swallow those gestures.
            if (!LCOSHasStandardGuestSession()) {
                [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: virtual-window guest dormant; host owns navigation"];
                return;
            }
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: guest app detected, enabling navigation only"];
        } else {
        // The host has no guestAppInfo. Wait for LiveContainerMain to publish
        // lcMainBundle rather than rejecting the host during early +load.
        [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: waiting for LiveContainer host initialization"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self initialize];
        });
        return;
        }
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: initialize START"];
    if (!self.isGuestNavigation) { (void)[LCOSTaskRegistry shared]; }
    
    // Check if window scene is ready
    if (![self hasValidWindowScene]) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: No window scene yet, retrying in 1s"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self initialize];
        });
        return;
    }
    
    // Create pass-through overlay window (like LCOrbitOverlayManager)
    if (@available(iOS 13.0, *)) {
        UIScene *scene = [UIApplication sharedApplication].connectedScenes.anyObject;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (windowScene) {
            self.overlayWindow = [[LCOSPassThroughWindow alloc] initWithWindowScene:windowScene];
            self.overlayWindow.frame = windowScene.coordinateSpace.bounds;
            self.overlayWindow.backgroundColor = [UIColor clearColor];
            self.overlayWindow.windowLevel = UIWindowLevelNormal + 100; // Above LiveContainer
            self.overlayWindow.hidden = YES;
            
            // Root view controller to host UI
            UIViewController *rootVC = [[UIViewController alloc] init];
            rootVC.view.backgroundColor = [UIColor clearColor];
            self.overlayWindow.rootViewController = rootVC;
            
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: overlayWindow created level=%ld", (long)self.overlayWindow.windowLevel]];
        }
    } else {
        // iOS 12 fallback
        self.overlayWindow = [[LCOSPassThroughWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
        self.overlayWindow.backgroundColor = [UIColor clearColor];
        self.overlayWindow.windowLevel = UIWindowLevelNormal + 100;
        self.overlayWindow.hidden = YES;
        
        UIViewController *rootVC = [[UIViewController alloc] init];
        rootVC.view.backgroundColor = [UIColor clearColor];
        self.overlayWindow.rootViewController = rootVC;
        
    }
    
    // 桌面必须能直接挂进宿主窗口。先主动捕获，拿不到就短时重试，避免它先以
    // overlay 形态出现、等第一次启动时才被搬进宿主窗口。
    [LCOSCore resolveHostMainWindowEarly];

    // Guest apps get only the navigation layer; never restore the host desktop here.
    [self registerGesturesOnOverlayWindow];
    if (!self.isGuestNavigation) [self installNativeDockGestureIfNeeded];
    self.nativeShell = [[LCOSShellController alloc] initWithOverlay:self.overlayWindow fromLCOS:NO];
    self.lcosShell = [[LCOSShellController alloc] initWithOverlay:self.overlayWindow fromLCOS:YES];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(layoutRadiusChanged) name:LCOSLayoutDidChangeNotification object:nil];
    if (self.isGuestNavigation && LCOSHasStandardGuestSession() && LCOSReadDesktopVisible()) {
        [self.lcosShell enableStandardGuestNavigation];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Guest: standard LCOS return navigation enabled"];
    }
    [self updateInteractionState];

    // Only a real host consumes a valid return request. The desktop is mounted
    // synchronously; if it is not visible, retain the request for diagnosis.
    BOOL returnRequested = !self.isGuestNavigation && LCOSConsumeHostReturnRequest();
    if (!self.isGuestNavigation) LCOSClearStandardGuestSession();
    BOOL wasVisible = returnRequested || (!self.isGuestNavigation && LCOSAutoRestoreEnabled() && [self loadLauncherState]);
    if (wasVisible) {
        [[LCOSLogManager sharedManager] forceLog:returnRequested ? @"LCOSCore: restoring requested LCOS host return" : @"LCOSCore: Restoring launcher state - showing launcher immediately"];
        [self showLauncherImmediately];
        if (returnRequested && !self.isLauncherVisible) {
            LCOSRecordHostReturnRequest();
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: host return restoration deferred"];
        }
    }
    
    [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: initialize COMPLETE"];
}

// After the host has decorated and registered a desktop-launched virtual task,
// the desktop (and the task view it presents) is what receives input; take key
// back from the host window so LCOS keeps its presentation state.
- (void)restoreOverlayKeyIfDesktopActive {
    // Deferred: the host is still finishing its decoration block right now, so
    // hand key back on the next main-queue turn instead of in the middle of it.
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *overlay = self.overlayWindow;
        if (!overlay || overlay.hidden || overlay.isKeyWindow) return;
        if (!self.isLauncherVisible) return;
        [overlay makeKeyAndVisible];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: overlay key restored after host task registration"];
    });
}

// Register gesture recognizers on overlay window (three-finger long press for settings)

// Handle three-finger long press on overlay window






- (void)updateInteractionState {
    self.nativeDockGesture.enabled = self.dockTransitionActive || (!self.isLauncherVisible && !self.isBackgroundVisible);
    self.launcherDismissGesture.enabled = self.isLauncherVisible && !self.dockTransitionActive && !self.isBackgroundVisible;
    // 三指手势归谁：只有后台页的 overlay 拥有整块画面。应用内、LiveContainer
    // 界面除右缘导航条外全部属于它们自己，LCOS 不再用三指长按去开设置。
    self.overlayLongPressGesture.enabled = self.isBackgroundVisible;
    self.rightEdgeZone.hidden = YES;
    self.navigationBar.hidden = YES;
    [self.nativeShell updateNavigation];
    [self.lcosShell updateNavigation];
    ((LCOSPassThroughWindow *)self.overlayWindow).backgroundView = self.nativeShell.isBackgroundVisible ? self.nativeShell.backgroundView : self.lcosShell.backgroundView;
    [self layoutSystemLayers];
    ((LCOSPassThroughWindow *)self.overlayWindow).navigationTouchZone = self.navigationTouchZone;
    self.overlayWindow.hidden = NO;
}



- (void)setLauncherView:(LCOSLauncherView *)launcherView {
    // This property owns the controller. Forward only its view to the shell;
    // forwarding the object itself without storing it leaves self.launcherView
    // nil even after UIKit has successfully initialized the controller.
    _launcherView = launcherView;
    [self.lcosShell setLauncherView:launcherView.view];
}




- (void)showSettings {
    Class settingsClass = NSClassFromString(@"LCOSSettingsView");
    if (!settingsClass || self.overlayWindow.rootViewController.presentedViewController) return;
    UIViewController *settings = [[settingsClass alloc] init];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:settings];
    [self.overlayWindow.rootViewController presentViewController:navigation animated:YES completion:nil];
}









// UIGestureRecognizerDelegate



@end
