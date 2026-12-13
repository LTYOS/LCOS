#import "LCOSLaunchCoordinator.h"
#import "LCOSAppModel.h"
#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLaunchCurtain.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

@interface LCOSLaunchCoordinator ()
+ (UIWindowScene *)foregroundWindowScene;
+ (UIWindow *)keyWindowForLaunch;
+ (UIWindow *)hostMainWindowForScene:(UIWindowScene *)windowScene;
+ (UIView *)dockWindowHostingView;
+ (BOOL)isHostWindowKey:(UIWindow *)host;
+ (void)logLaunchWindowStateWithReason:(NSString *)reason;
+ (BOOL)restoreHostWindowKeyBeforeDispatch;
+ (void)dispatchLaunchURL:(NSURL *)url app:(LCOSAppModel *)app fromLCOS:(BOOL)fromLCOS
                multitask:(BOOL)multitask virtualLaunch:(BOOL)virtualLaunch;
@end

@implementation LCOSLaunchCoordinator

static LCOSAppModel *LCOSPendingVirtualApp = nil;
static NSString *LCOSPendingVirtualUUID = nil;
static NSUInteger LCOSPendingVirtualGeneration = 0;
// 1 = the host previously wanted windowed launches, 0 = already maximized,
// -1 = no preset is active. Restored as soon as the host has built its window.
static NSInteger LCOSPreviousMaximizePreference = -1;
/// 手指点下应用的那一刻。冷启动的体感延迟只能靠它量出来（点 → dispatch → 宿主回调 → 起播）。
static CFTimeInterval LCOSLaunchRequestTime = 0;

+ (BOOL)pendingVirtualLaunchActive {
    return LCOSPendingVirtualApp != nil;
}

+ (double)millisecondsSinceLaunchRequest {
    if (LCOSLaunchRequestTime <= 0) return -1;
    return (CACurrentMediaTime() - LCOSLaunchRequestTime) * 1000.0;
}

+ (LCOSAppModel *)pendingVirtualApp {
    return LCOSPendingVirtualApp;
}

+ (NSUserDefaults *)hostAppDefaults {
    SEL defaultsSelector = NSSelectorFromString(@"lcUserDefaults");
    if (![NSUserDefaults respondsToSelector:defaultsSelector]) return [NSUserDefaults standardUserDefaults];
    id defaults = ((id (*)(id, SEL))objc_msgSend)(NSUserDefaults.class, defaultsSelector);
    return [defaults isKindOfClass:NSUserDefaults.class] ? (NSUserDefaults *)defaults : [NSUserDefaults standardUserDefaults];
}

// LiveContainer's DecoratedAppSceneViewController reads LCLaunchMultitaskMaximized
// while it is being created. Asking for fullscreen afterwards always leaves one
// visible windowed frame, so the preference is set before the dispatch instead.
+ (void)preserveHostMaximizePreference {
    if (LCOSPreviousMaximizePreference >= 0) return;
    NSUserDefaults *defaults = [self hostAppDefaults];
    LCOSPreviousMaximizePreference = [defaults boolForKey:@"LCLaunchMultitaskMaximized"] ? 1 : 0;
    [defaults setBool:YES forKey:@"LCLaunchMultitaskMaximized"];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: host window preset fullscreen previous=%ld", (long)LCOSPreviousMaximizePreference]];
}

+ (void)restoreHostMaximizePreference {
    if (LCOSPreviousMaximizePreference < 0) return;
    [[self hostAppDefaults] setBool:LCOSPreviousMaximizePreference == 1 forKey:@"LCLaunchMultitaskMaximized"];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host window preference restored"];
    LCOSPreviousMaximizePreference = -1;
}

// The host draws a 44pt window bar on every new multitask window and hides it
// itself when its Dock is collapsed and the window is maximized. The collapse
// now happens before the dispatch, in prepareHostForFullscreenCreation..., so
// this step only records that chrome is suppressed for this launch.
+ (void)suppressHostChromeForLaunch {
    [[LCOSVirtualWindowCoordinator shared] setHostChromeSuppressed:YES controller:nil];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host chrome suppressed for fullscreen creation"];
}

+ (void)restoreHostChromeAfterFailedLaunch {
    if ([[LCOSTaskRegistry shared] hasRunningTasksFromLCOS:YES]) return;
    [[LCOSVirtualWindowCoordinator shared] setHostChromeSuppressed:NO controller:nil];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host Dock restored after failed launch"];
}

+ (void)clearPendingVirtualApp:(LCOSAppModel *)app {
    if (app && LCOSPendingVirtualApp != app) return;
    LCOSPendingVirtualApp = nil;
    LCOSPendingVirtualUUID = nil;
    LCOSPendingVirtualGeneration++;
}

+ (void)showLaunchFailure:(NSString *)message {
    // 点击那一刻就把桌面页压到了 90%；启动失败要还原，否则用户看到的是"缩放没恢复"。
    [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
    UIViewController *presenter = LCOSCore.sharedInstance.overlayWindow.rootViewController;
    if (!presenter || presenter.presentedViewController) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法打开应用" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

+ (void)armVirtualLaunchTimeout:(LCOSAppModel *)app {
    NSUInteger generation = LCOSPendingVirtualGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (generation != LCOSPendingVirtualGeneration || LCOSPendingVirtualApp != app) return;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: no verified virtual task after 15 seconds; desktop retained"];
        LCOSClearLaunchRequest();
        [[LCOSTaskRegistry shared] cancelVirtualLaunchForUUID:LCOSPendingVirtualUUID];
        [self clearPendingVirtualApp:app];
        [self restoreHostMaximizePreference];
        [self restoreHostChromeAfterFailedLaunch];
        [app finishLaunch];
        [self showLaunchFailure:@"LiveContainer 尚未确认应用已启动，请稍后重试；若问题持续，请导出日志。"];
    });
}

+ (void)cancelPendingVirtualLaunch {
    LCOSAppModel *app = LCOSPendingVirtualApp;
    if (!app) return;
    [self clearPendingVirtualApp:app];
    [self restoreHostMaximizePreference];
    [self restoreHostChromeAfterFailedLaunch];
    [app finishLaunch];
    [self showLaunchFailure:@"LiveContainer 未能初始化该应用，请检查宿主状态或稍后重试。"];
}

+ (void)completeLaunchIfTaskReady:(UIView *)task {
    LCOSAppModel *app = LCOSPendingVirtualApp;
    if (!app || ![[LCOSTaskRegistry shared] completeVirtualLaunchForTask:task]) return;
    if (LCOSPendingVirtualUUID.length && ![app.containerFolderName isEqualToString:LCOSPendingVirtualUUID]) return;
    [self clearPendingVirtualApp:app];
    [app finishLaunch];
    // 结构式层级：桌面挂载在宿主窗口、任务层之下，任务窗口自己盖住它。
    // 这里不再等"首帧落地"——那个信号只由宿主布局回调提供，实测永远晚于撤桌面，
    // 等它只会按超时盲撤，然后露出宿主空窗（闪一下的成因）。
    [self restoreHostMaximizePreference];
    dispatch_async(dispatch_get_main_queue(), ^{
        BOOL dismissed = [LCOSCore.sharedInstance hideLauncherForLaunchHandoff];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: desktop handoff complete (structural, dismissed=%d)", dismissed]];
    });
}

+ (void)launchApp:(LCOSAppModel *)app {
    LCOSLaunchRequestTime = CACurrentMediaTime();
    if (![app prepareLaunch]) return;
    NSString *uuid = app.containerFolderName;
    BOOL fromLCOS = app.launchFromLCOSDesktop;
    BOOL multitask = [self shouldUseMultitask:app];
    BOOL virtualLaunch = multitask && fromLCOS;
    NSInteger windowMode = -1;
    SEL sharedDefaultsSelector = NSSelectorFromString(@"lcSharedDefaults");
    if ([NSUserDefaults respondsToSelector:sharedDefaultsSelector]) {
        id sharedDefaults = ((id (*)(id, SEL))objc_msgSend)(NSUserDefaults.class, sharedDefaultsSelector);
        if ([sharedDefaults isKindOfClass:NSUserDefaults.class]) windowMode = [sharedDefaults integerForKey:@"LCMultitaskMode"];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: request mode multitask=%d windowMode=%ld UUID=%@; host remains launch owner",
        multitask, (long)windowMode, uuid.length ? uuid : @"host-will-create"]];
    if (uuid.length > 0 && [[LCOSTaskRegistry shared] hasRunningTaskWithUUID:uuid] && virtualLaunch) {
        // An already running task still needs the host's chrome state settled
        // before the desktop uncovers it, otherwise its old window bar shows for
        // the 0.3s the host spends collapsing the Dock.
        [[LCOSVirtualWindowCoordinator shared] prepareHostForFullscreenCreationWithCompletion:^(BOOL collapsed) {
            if (!collapsed) {
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host Dock not collapsed for existing task; window bar may appear"];
            }
            if ([[LCOSTaskRegistry shared] activateTaskWithUUID:uuid fromLCOS:fromLCOS]) {
                [app finishLaunch];
                dispatch_async(dispatch_get_main_queue(), ^{
                    BOOL dismissed = [LCOSCore.sharedInstance hideLauncherForLaunchHandoff];
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"LCOS Launch: existing task handoff (structural, dismissed=%d)", dismissed]];
                });
                return;
            }
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: existing task foreground unavailable, retaining real task and desktop"];
            [app finishLaunch];
        }];
        return;
    }

    NSURLComponents *components = [NSURLComponents componentsWithURL:app.launchURL resolvingAgainstBaseURL:NO];
    components.scheme = [self hostURLScheme];
    NSURL *url = components.URL;
    BOOL stateReady = !virtualLaunch || (LCOSRecordLaunchRequest(uuid, YES) &&
        [[LCOSTaskRegistry shared] beginVirtualLaunchForBundleName:app.bundlePath.lastPathComponent uuid:uuid]);
    if (!url || !stateReady) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: invalid URL or launch-state write failed"];
        [app finishLaunch];
        return;
    }
    if (virtualLaunch) {
        LCOSPendingVirtualApp = app;
        LCOSPendingVirtualUUID = uuid;
        LCOSPendingVirtualGeneration++;
        // 这次出场只认"这次启动写下的首帧戳"。上一个应用可能 3 秒内刚写过一条，
        // 不清掉的话宿主会把它的戳当成本次的——直接起播一张白纸，就是白卡/整屏闪白。
        NSString *stampPath = LCOSAppearanceFirstFramePath();
        BOOL stampCleared = stampPath.length
            && [[NSFileManager defaultManager] removeItemAtPath:stampPath error:NULL];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: appearance stamp reset=%d", stampCleared ? 1 : 0]];
        [self preserveHostMaximizePreference];
        [self armVirtualLaunchTimeout:app];
        // The host's own rule is hideWindowBar = isCollapsed && isMaximized,
        // evaluated in the new window's first layout. Collapse and wait for the
        // published state before dispatching, then let the host hide its bar.
        [[LCOSVirtualWindowCoordinator shared] prepareHostForFullscreenCreationWithCompletion:^(BOOL collapsed) {
            if (!collapsed) {
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host Dock not collapsed at dispatch; window bar may appear"];
            }
            [self suppressHostChromeForLaunch];
            [self dispatchLaunchURL:url app:app fromLCOS:fromLCOS multitask:multitask virtualLaunch:YES];
        }];
        return;
    }
    [self dispatchLaunchURL:url app:app fromLCOS:fromLCOS multitask:multitask virtualLaunch:NO];
}

+ (void)dispatchLaunchURL:(NSURL *)url app:(LCOSAppModel *)app fromLCOS:(BOOL)fromLCOS
                multitask:(BOOL)multitask virtualLaunch:(BOOL)virtualLaunch {
    NSString *uuid = app.containerFolderName;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: deep link dispatch %@ UUID=%@ desktop=%d tap=%.0fms", app.displayName,
        uuid ?: @"host-will-create", fromLCOS, [self millisecondsSinceLaunchRequest]]];
    [self logLaunchWindowStateWithReason:@"before dispatch"];
    if (virtualLaunch) {
        [LCOSCore beginLaunchDispatch];
        if (![self restoreHostWindowKeyBeforeDispatch]) {
            // LiveContainer decorates the key window's root controller; dispatching
            // while the desktop still owns key status aborts the host process.
            [LCOSCore endLaunchDispatch];
            LCOSClearLaunchRequest();
            [[LCOSTaskRegistry shared] cancelVirtualLaunchForUUID:uuid];
            [self clearPendingVirtualApp:app];
            [self restoreHostMaximizePreference];
            [self restoreHostChromeAfterFailedLaunch];
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host key restore failed, dispatch aborted"];
            [app finishLaunch];
            return;
        }
    }
    [self logLaunchWindowStateWithReason:@"after dispatch preparation"];

    // The host owns signing, JIT, container creation and its final mode choice.
    // URL acceptance is not a launch result; the desktop remains visible until
    // the registry reports a real initialized, presented and running task.
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
        [LCOSCore endLaunchDispatch];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launch: deep link accepted=%d", success]];
        if (success) {
            if (fromLCOS && !multitask) {
                LCOSMarkStandardGuestSession();
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host selected standard mode; session persisted"];
            }
            if (!virtualLaunch) [app finishLaunch];
            return;
        }
        if (virtualLaunch) {
            LCOSClearLaunchRequest();
            [[LCOSTaskRegistry shared] cancelVirtualLaunchForUUID:uuid];
            [self clearPendingVirtualApp:app];
            [self restoreHostMaximizePreference];
            [self restoreHostChromeAfterFailedLaunch];
        }
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host rejected deep link; no private launch fallback"];
        [app finishLaunch];
    }];
}

+ (UIWindowScene *)foregroundWindowScene {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *fallback = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (!fallback) fallback = windowScene;
            if (windowScene.activationState == UISceneActivationStateForegroundActive) return windowScene;
        }
        return fallback;
    }
    return nil;
}

+ (UIWindow *)keyWindowForLaunch {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *windowScene = [self foregroundWindowScene];
        SEL keySelector = NSSelectorFromString(@"keyWindow");
        if (!windowScene || ![windowScene respondsToSelector:keySelector]) return nil;
        id window = ((id (*)(id, SEL))objc_msgSend)(windowScene, keySelector);
        return [window isKindOfClass:UIWindow.class] ? window : nil;
    }
    SEL appKeySelector = NSSelectorFromString(@"keyWindow");
    if (![UIApplication.sharedApplication respondsToSelector:appKeySelector]) return nil;
    id window = ((id (*)(id, SEL))objc_msgSend)(UIApplication.sharedApplication, appKeySelector);
    return [window isKindOfClass:UIWindow.class] ? window : nil;
}

// LiveContainer decorates the key window's root controller, and it reads that
// window from the connected scene itself. The scan below is the authoritative
// host window: the captured weak reference can stay empty when the host never
// went through the swizzled makeKeyAndVisible after the tweak loaded, so a
// launch must not depend on it alone.
+ (UIWindow *)hostMainWindowForScene:(UIWindowScene *)windowScene {
    if (!windowScene) return nil;
    SEL windowsSelector = NSSelectorFromString(@"windows");
    if (![windowScene respondsToSelector:windowsSelector]) return nil;
    id windows = ((id (*)(id, SEL))objc_msgSend)(windowScene, windowsSelector);
    if (![windows isKindOfClass:NSArray.class]) return nil;
    for (UIWindow *window in (NSArray *)windows) {
        if (![window isKindOfClass:UIWindow.class]) continue;
        if (window.windowLevel != UIWindowLevelNormal) continue;
        if ([NSStringFromClass(window.class) isEqualToString:@"LCOSPassThroughWindow"]) continue;
        if (!window.rootViewController) continue;
        return window;
    }
    return nil;
}

// Only logging: tells whether MultitaskDockManager's hosting view sits in a
// window, which is the view hierarchy the host decorates during a launch.
+ (UIView *)dockWindowHostingView {
    Class dockClass = NSClassFromString(@"MultitaskDockManager");
    if (!dockClass) return nil;
    SEL sharedSelector = NSSelectorFromString(@"shared");
    if (![dockClass respondsToSelector:sharedSelector]) return nil;
    id dock = ((id (*)(id, SEL))objc_msgSend)(dockClass, sharedSelector);
    SEL hostingSelector = NSSelectorFromString(@"windowHostingView");
    if (!dock || ![dock respondsToSelector:hostingSelector]) return nil;
    id view = ((id (*)(id, SEL))objc_msgSend)(dock, hostingSelector);
    return [view isKindOfClass:UIView.class] ? view : nil;
}

+ (BOOL)isHostWindowKey:(UIWindow *)host {
    UIWindow *key = [self keyWindowForLaunch];
    return host && key == host && host.rootViewController != nil;
}

+ (void)logLaunchWindowStateWithReason:(NSString *)reason {
    UIWindow *key = [self keyWindowForLaunch];
    UIWindow *overlay = LCOSCore.sharedInstance.overlayWindow;
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    UIWindow *scan = [self hostMainWindowForScene:[self foregroundWindowScene]];
    UIView *hosting = [self dockWindowHostingView];
    NSString *hostingState = !hosting ? @"null" :
        (hosting.window ? NSStringFromClass(hosting.window.class) : @"no-window");
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: window state %@ key=%@ root=%@ overlayKey=%d hostKey=%d host=%@ hostScan=%@ dockHosting=%@",
        reason, NSStringFromClass(key.class), NSStringFromClass(key.rootViewController.class),
        overlay.isKeyWindow ? 1 : 0, host.isKeyWindow ? 1 : 0,
        host ? NSStringFromClass(host.class) : @"null",
        scan ? NSStringFromClass(scan.class) : @"null",
        hostingState]];
}

// LiveContainer's multitask launcher decorates the key window's root controller
// (MultitaskSupport/DecoratedAppSceneViewController). While the LCOS desktop sits
// on a higher-level overlay window it owns key status, so the host would decorate
// the desktop's own root and abort. Hand key back to the host window first and
// verify the handover before dispatching; a failed handover aborts the launch
// instead of terminating the host process.
+ (BOOL)restoreHostWindowKeyBeforeDispatch {
    UIWindow *host = [self hostMainWindowForScene:[self foregroundWindowScene]];
    if (!host) host = [LCOSCore capturedHostMainWindow];
    if (!host || host.isHidden) return NO;
    if ([self keyWindowForLaunch] != host) [host makeKeyAndVisible];
    BOOL ready = [self isHostWindowKey:host];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: host key %@ host=%@ keyNow=%@", ready ? @"ready" : @"failed",
        NSStringFromClass(host.class), NSStringFromClass([self keyWindowForLaunch].class)]];
    return ready;
}

+ (BOOL)shouldUseMultitask:(LCOSAppModel *)app {
    if (@available(iOS 16.0, *)) {} else return NO;
    Class infoClass = NSClassFromString(@"LCAppInfo");
    SEL initSelector = @selector(initWithBundlePath:);
    if (![infoClass instancesRespondToSelector:initSelector]) return NO;
    id info = ((id (*)(id, SEL))objc_msgSend)(infoClass, @selector(alloc));
    info = ((id (*)(id, SEL, NSString *))objc_msgSend)(info, initSelector, app.bundlePath);
    SEL classic = NSSelectorFromString(@"defaultClassicMode");
    if ([info respondsToSelector:classic] && ((NSUInteger (*)(id, SEL))objc_msgSend)(info, classic) != 0) return NO;
    SEL specified = NSSelectorFromString(@"multitaskSpecified");
    NSInteger mode = [info respondsToSelector:specified] ? ((NSInteger (*)(id, SEL))objc_msgSend)(info, specified) : 0;
    if (mode == 1) return NO;
    if (mode == 2) return YES;
    // Same host store and key as LCAppModel.shouldLaunchInMultitaskMode.
    return [NSUserDefaults.standardUserDefaults boolForKey:@"LCLaunchInMultitaskMode"];
}

+ (NSString *)hostURLScheme {
    SEL selector = NSSelectorFromString(@"lcAppUrlScheme");
    if ([NSUserDefaults respondsToSelector:selector]) {
        NSString *scheme = ((NSString *(*)(id, SEL))objc_msgSend)(NSUserDefaults.class, selector);
        if ([scheme isKindOfClass:NSString.class] && scheme.length > 0) return scheme;
    }
    for (NSDictionary *type in NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"]) {
        NSString *scheme = [type[@"CFBundleURLSchemes"] firstObject];
        if ([scheme isKindOfClass:NSString.class] && scheme.length > 0) return scheme;
    }
    return @"livecontainer";
}

@end

#pragma mark - 冷启动占位卡

// 点击那一刻起播的占位卡由 **CA 动画**驱动，不用显示链接。
// 原因（v1.0.172 冷启动日志）：点击之后的 140–160ms 里主线程在宿主开窗上
// （deep link dispatch → openWindow → presenter ready），显示链接一帧都不会走，
// 卡片定在图标位置不动、然后突然加速（tap=178ms 时进度本该 0.968，实际只有 0.212）。
// CA 动画在渲染服务器上执行，主线程被占住照样走；shell 接管时读 presentationLayer
// 反算真实进度，几何一帧不差地接上。
static const CFTimeInterval kLCOSCurtainDuration = 0.26;
static const NSInteger kLCOSCurtainSteps = 26;   // 10ms 一个采样，比 120Hz 还密

@interface LCOSLaunchCurtainDriver : NSObject
@property (nonatomic, strong, nullable) LCOSLaunchCurtain *curtain;
@property (nonatomic, assign) CGFloat fromScale;
@property (nonatomic, assign) CGPoint fromCenter;
@property (nonatomic, assign) CGPoint toCenter;
+ (instancetype)sharedDriver;
- (void)startWithCurtain:(LCOSLaunchCurtain *)curtain fromCenter:(CGPoint)fromCenter scale:(CGFloat)scale toCenter:(CGPoint)toCenter;
/// 卡此刻在屏幕上的真实缓出进度（读 presentationLayer，不是自己记的账）。
- (CGFloat)currentProgress;
- (void)stop;
@end

@implementation LCOSLaunchCurtainDriver

+ (instancetype)sharedDriver {
    static LCOSLaunchCurtainDriver *driver = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        driver = [[LCOSLaunchCurtainDriver alloc] init];
    });
    return driver;
}

- (void)startWithCurtain:(LCOSLaunchCurtain *)curtain fromCenter:(CGPoint)fromCenter scale:(CGFloat)scale toCenter:(CGPoint)toCenter {
    [self stop];
    self.curtain = curtain;
    self.fromCenter = fromCenter;
    self.fromScale = MAX(0.02, scale);
    self.toCenter = toCenter;
    [self installCurtainAnimations];
}

// 与 -appearanceTick: 同一条曲线：0.26 秒、ease-out 三次方、26 个采样点做关键帧。
// 模型层直接落到终态：动画跑完不撤（fillMode forwards），谁把它摘掉时卡片不会弹回复位。
- (void)installCurtainAnimations {
    CALayer *layer = self.curtain.layer;
    if (!layer) return;
    NSMutableArray *scales = [NSMutableArray arrayWithCapacity:kLCOSCurtainSteps + 1];
    NSMutableArray *positions = [NSMutableArray arrayWithCapacity:kLCOSCurtainSteps + 1];
    NSMutableArray *times = [NSMutableArray arrayWithCapacity:kLCOSCurtainSteps + 1];
    for (NSInteger i = 0; i <= kLCOSCurtainSteps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)kLCOSCurtainSteps;
        CGFloat e = 1.0 - pow(1.0 - t, 3.0);
        [times addObject:@(t)];
        [scales addObject:@(self.fromScale + (1.0 - self.fromScale) * e)];
        [positions addObject:[NSValue valueWithCGPoint:
            CGPointMake(self.fromCenter.x + (self.toCenter.x - self.fromCenter.x) * e,
                        self.fromCenter.y + (self.toCenter.y - self.fromCenter.y) * e)]];
    }
    CAKeyframeAnimation *scaleAnim = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    scaleAnim.values = scales;
    scaleAnim.keyTimes = times;
    scaleAnim.duration = kLCOSCurtainDuration;
    scaleAnim.fillMode = kCAFillModeForwards;
    scaleAnim.removedOnCompletion = NO;
    CAKeyframeAnimation *positionAnim = [CAKeyframeAnimation animationWithKeyPath:@"position"];
    positionAnim.values = positions;
    positionAnim.keyTimes = times;
    positionAnim.duration = kLCOSCurtainDuration;
    positionAnim.fillMode = kCAFillModeForwards;
    positionAnim.removedOnCompletion = NO;
    // 必须在同一个事务里提交并立刻 flush：宿主开窗那段同步代码就在下一行开始，
    // 晚一帧提交，动画的起点就晚一帧（卡片会先定住一下再走）。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.transform = CATransform3DIdentity;
    layer.position = self.toCenter;
    [layer addAnimation:scaleAnim forKey:@"lcos.curtain.scale"];
    [layer addAnimation:positionAnim forKey:@"lcos.curtain.position"];
    [CATransaction commit];
}

- (CGFloat)currentProgress {
    LCOSLaunchCurtain *curtain = self.curtain;
    if (!curtain) return 0;
    CALayer *presentation = curtain.layer.presentationLayer ?: curtain.layer;
    CGFloat scale = presentation.transform.m11;
    CGFloat span = 1.0 - self.fromScale;
    if (span < 0.001) return 1.0;
    CGFloat progress = (scale - self.fromScale) / span;
    return MAX(0.0, MIN(0.999, progress));
}

- (void)stop {
    LCOSLaunchCurtain *curtain = self.curtain;
    [curtain.layer removeAnimationForKey:@"lcos.curtain.scale"];
    [curtain.layer removeAnimationForKey:@"lcos.curtain.position"];
    self.curtain = nil;
}

@end

@implementation LCOSLaunchCoordinator (Curtain)

+ (void)startLaunchCurtainForModel:(LCOSAppModel *)model iconFrame:(CGRect)iconFrame {
    [self cancelLaunchCurtain];
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    if (!model || !overlay || CGRectIsEmpty(iconFrame)) return;
    CGSize hostSize = overlay.bounds.size;
    if (hostSize.width < 1 || hostSize.height < 1) return;
    CGFloat scale = iconFrame.size.width / hostSize.width;
    if (scale < 0.05 || scale > 0.6) return;
    // 只用在已经预热好的启动图上：现场渲染要 10–40ms，正好压在开场第一帧上。
    UIImage *launch = [model cachedLaunchImage];
    LCOSLaunchCurtain *curtain = [LCOSLaunchCurtain curtainWithIcon:model.icon launchImage:launch];
    curtain.frame = overlay.bounds;
    curtain.layer.cornerRadius = LCOSDisplayCornerRadius();
    curtain.layer.masksToBounds = YES;
    CGPoint center = CGPointMake(CGRectGetMidX(iconFrame), CGRectGetMidY(iconFrame));
    curtain.transform = CGAffineTransformMakeScale(scale, scale);
    curtain.center = center;
    [overlay addSubview:curtain];
    [[LCOSLaunchCurtainDriver sharedDriver] startWithCurtain:curtain
                                                 fromCenter:center
                                                      scale:scale
                                                   toCenter:CGPointMake(hostSize.width / 2.0, hostSize.height / 2.0)];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain up icon=%@ launch=%@ scale=%.3f",
        model.icon ? @"1" : @"0", launch ? @"1" : @"0", scale]];
    // 1.6 秒还没被 shell 接管（宿主始终没建出窗口）：自己撤掉，把桌面还回去。
    __weak LCOSLaunchCurtain *weakCurtain = curtain;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!weakCurtain || [LCOSLaunchCurtainDriver sharedDriver].curtain != weakCurtain) return;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: curtain timed out without a host window"];
        [LCOSLaunchCoordinator cancelLaunchCurtain];
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
    });
}

+ (LCOSLaunchCurtain *)takeLaunchCurtainWithProgress:(CGFloat *)outProgress {
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    if (!curtain) {
        if (outProgress) *outProgress = 0;
        return nil;
    }
    // 读屏幕上那一帧的真实进度（CA 动画的 presentationLayer）：主线程被开窗占住的
    // 那 150ms 里 CA 已经走了一大半，这里必须按"视觉实际在哪"交接，不能按自己记的账。
    CGFloat progress = [driver currentProgress];
    // 定格：把当前视觉状态写回模型层，再撤掉 CA 动画，随后由 shell 逐帧接管。
    CALayer *presentation = curtain.layer.presentationLayer;
    CGAffineTransform visual = presentation
        ? CATransform3DGetAffineTransform(presentation.transform)
        : curtain.transform;
    CGPoint visualCenter = presentation ? presentation.position : curtain.center;
    [driver stop];
    curtain.transform = visual;
    curtain.center = visualCenter;
    if (outProgress) *outProgress = MAX(0, MIN(0.999, progress));
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain adopted progress=%.3f", progress]];
    return curtain;
}

+ (void)cancelLaunchCurtain {
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    [driver stop];
    driver.curtain = nil;
    [curtain removeFromSuperview];
}

@end
