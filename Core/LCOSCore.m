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
#import "LCOSAppearanceBridge.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSUpdateManager.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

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
    if (CGRectIsEmpty(frame) || recorded.length == 0) return CGRectZero;
    // 先校验、后清零：以前先清零再判断，第一次打开应用（拿不到应用索引、
    // 传进来的是 nil）会把刚记下的矩形白白吃掉，只能退到 0.92 中心缩放。
    if (CFAbsoluteTimeGetCurrent() - stamp > 6.0) {
        self.pendingLaunchIconFrame = CGRectZero;
        self.pendingLaunchIconBundleIdentifier = nil;
        self.pendingLaunchIconStamp = 0;
        return CGRectZero;
    }
    // 只有确认是别的应用时才不吃掉，记录留给它的调用方（6 秒后自然作废）。
    if (bundleIdentifier.length > 0 && ![recorded isEqualToString:bundleIdentifier]) return CGRectZero;
    self.pendingLaunchIconFrame = CGRectZero;
    self.pendingLaunchIconBundleIdentifier = nil;
    self.pendingLaunchIconStamp = 0;
    return frame;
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
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS load: +load invoked t=%.3f", CACurrentMediaTime()]];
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
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: init t=%.3f", CACurrentMediaTime()]];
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

#pragma mark - 启动熔断（崩一次也不能把人锁在外面）

// v1.0.177 的教训：预热分析在后台把宿主带走，而当时的启动保护只覆盖起播块（点应用之后），
// 结果每次启动都重新崩一遍，用户只能手动把 dylib 回滚才能进 LiveContainer。
// 这里在最前面记一次启动：
//   boot.state 内容 = "<编译进 dylib 的版本> <连续失败次数>"
//   · 版本号变了（装了新版本）→ 次数从 0 重新算，给新版本一次机会；
//   · 次数到 2 → 本进程 LCOS 完全惰性：不建 overlay、不建桌面、不装钩子，
//     只剩宿主原生界面，用户一定能进来导出日志或更新；
//   · 惰性这一轮把次数写回 0，所以"再开一次"会重新尝试——不会永久锁死。
//   boot.step  内容 = 这次走到第几步（1 overlay / 2 桌面 / 3 等启动窗口结束），
//   正常启动 3 秒后删掉；下次启动读到残留就写 "previous boot died at step=N"。

static BOOL LCOSBootInert = NO;
// initialize 会因为"没有窗口场景"在 1 秒后重试：熔断登记每进程只做一次，
// 否则一次重试就把计数加到 2、当场误跳闸。
static BOOL LCOSBootRegistered = NO;

static NSString *LCOSBootBuildTag(void) {
    NSString *version = [[LCOSUpdateManager shared] currentVersion];
    return version.length ? version : @"unknown";
}

static NSString *LCOSBootStatePath(void) {
    return LCOSSharedStateFile(@"boot.state");
}

static NSString *LCOSBootStepPath(void) {
    return LCOSSharedStateFile(@"boot.step");
}

// 返回 YES = 这次启动不要初始化任何东西（熔断已跳闸）。
static BOOL LCOSBootFuseCheck(void) {
    NSString *statePath = LCOSBootStatePath();
    if (!statePath.length) return NO;
    NSString *text = [NSString stringWithContentsOfFile:statePath encoding:NSUTF8StringEncoding error:NULL];
    NSArray<NSString *> *parts = [[text ?: @"" stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsSeparatedByString:@" "];
    NSString *storedBuild = parts.count > 0 ? parts.firstObject : @"";
    NSInteger failures = parts.count > 1 ? parts[1].integerValue : 0;
    NSString *build = LCOSBootBuildTag();
    if (![storedBuild isEqualToString:build]) failures = 0;
    failures += 1;
    if (failures >= 2) {
        // 跳闸：把次数写回 0，下一次启动重新尝试（崩溃是间歇的也不会被永久锁死）。
        [[NSString stringWithFormat:@"%@ 0", build] writeToFile:statePath atomically:YES
                                                     encoding:NSUTF8StringEncoding error:NULL];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Boot: fuse tripped build=%@ (2 boots in a row never finished); "
            @"LCOS inert this launch so LiveContainer still opens", build]];
        return YES;
    }
    [[NSString stringWithFormat:@"%@ %ld", build, (long)failures] writeToFile:statePath atomically:YES
                                                                   encoding:NSUTF8StringEncoding error:NULL];
    return NO;
}

static void LCOSBootStepMark(NSInteger step) {
    NSString *path = LCOSBootStepPath();
    if (!path.length) return;
    NSString *line = [NSString stringWithFormat:@"%ld\n", (long)step];
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

// 上一次启动是不是死在初始化里：读一次就删。
static void LCOSBootAuditPreviousStep(void) {
    NSString *path = LCOSBootStepPath();
    if (!path.length) return;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return;
    NSInteger step = text.integerValue;
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    if (step <= 0) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Boot: previous boot died at step=%ld (1 overlay / 2 desktop / 3 wait for first frames)",
        (long)step]];
}

// 启动成功：清零失败次数、删掉步号。initialize 完成 3 秒后才算"真的起来了"，
// 因为崩溃都发生在最初那一两秒里。
void LCOSBootStepFinish(void) {
    NSString *statePath = LCOSBootStatePath();
    if (statePath.length) {
        [[NSString stringWithFormat:@"%@ 0", LCOSBootBuildTag()] writeToFile:statePath atomically:YES
                                                                   encoding:NSUTF8StringEncoding error:NULL];
    }
    NSString *stepPath = LCOSBootStepPath();
    if (stepPath.length) [[NSFileManager defaultManager] removeItemAtPath:stepPath error:NULL];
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
                static BOOL guestDormantLogged = NO;
                if (!guestDormantLogged) {
                    guestDormantLogged = YES;
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: virtual-window guest dormant; host owns navigation t=%.3f", CACurrentMediaTime()]];
                }
                // 宿主出场缩放要知道"这个应用的第一帧什么时候上屏"，只有客进程自己知道。
                LCOSGuestInstallFirstFrameReporter();
                // 出场圆角也只能由客进程裁：宿主遮罩裁不到跨进程画面。
                LCOSGuestInstallCornerRadiusObserver();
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
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: initialize START t=%.3f", CACurrentMediaTime()]];
    if (!self.isGuestNavigation) {
        if (LCOSBootInert) return;
        if (!LCOSBootRegistered) {
            LCOSBootRegistered = YES;
            // 先看上一轮是不是死在这个阶段，再决定这一轮要不要跳闸。
            LCOSBootAuditPreviousStep();
            if (LCOSBootFuseCheck()) {
                LCOSBootInert = YES;
                return;
            }
            LCOSBootStepMark(1);
            // 上一轮会话是不是死在起播块里（v1.0.176 真机：每次从桌面打开应用宿主就没了）。
            // 读一次就删；死在起播里的话只跳过下一次占位卡（v1.0.206），其余启动视觉照常。
            [LCOSLaunchCoordinator auditPreviousLaunch];
        }
        (void)[LCOSTaskRegistry shared];
    }
    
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
        if (!self.isGuestNavigation) LCOSBootStepMark(2);
        [self showLauncherImmediately];
        if (returnRequested && !self.isLauncherVisible) {
            LCOSRecordHostReturnRequest();
            [[LCOSLogManager sharedManager] forceLog:@"LCOSCore: host return restoration deferred"];
        }
    }
    
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSCore: initialize COMPLETE t=%.3f", CACurrentMediaTime()]];
    if (!self.isGuestNavigation) {
        LCOSBootStepMark(3);
        // 3 秒后才算"真的起来了"：崩溃都发生在最初那一两秒里（v1.0.177 是建网格时）。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ LCOSBootStepFinish(); });
    }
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
