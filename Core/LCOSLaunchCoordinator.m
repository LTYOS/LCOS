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
#import "LCOSLayout.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

@interface LCOSLaunchCoordinator ()
+ (UIWindowScene *)foregroundWindowScene;
+ (UIWindow *)keyWindowForLaunch;
+ (UIWindow *)hostMainWindowForScene:(UIWindowScene *)windowScene;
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
    // 点击那一刻就把桌面页压到 0.93、整页失焦；启动失败要还原，否则用户看到的
    // 是一张缩着且模糊的桌面。点击那一刻建好的占位卡也一起撤掉（它是 alpha=0 的，
    // 留着只会等 1.6 秒超时）。
    [self cancelLaunchCurtain];
    [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
    [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.20];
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
        [[LCOSVirtualWindowCoordinator shared] prepareHostForFullscreenCreationWithCompletion:^(BOOL hidden) {
            if (!hidden) {
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host Dock still visible for existing task; window bar may appear"];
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
        [[LCOSVirtualWindowCoordinator shared] prepareHostForFullscreenCreationWithCompletion:^(BOOL hidden) {
            if (!hidden) {
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host Dock still visible at dispatch; window bar may appear"];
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

+ (BOOL)isHostWindowKey:(UIWindow *)host {
    UIWindow *key = [self keyWindowForLaunch];
    return host && key == host && host.rootViewController != nil;
}

+ (void)logLaunchWindowStateWithReason:(NSString *)reason {
    UIWindow *key = [self keyWindowForLaunch];
    UIWindow *overlay = LCOSCore.sharedInstance.overlayWindow;
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    UIWindow *scan = [self hostMainWindowForScene:[self foregroundWindowScene]];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: window state %@ key=%@ root=%@ overlayKey=%d hostKey=%d host=%@ hostScan=%@",
        reason, NSStringFromClass(key.class), NSStringFromClass(key.rootViewController.class),
        overlay.isKeyWindow ? 1 : 0, host.isKeyWindow ? 1 : 0,
        host ? NSStringFromClass(host.class) : @"null",
        scan ? NSStringFromClass(scan.class) : @"null"]];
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

#pragma mark - 起播阶段标记（判据 / 安全模式）

// v1.0.176 在真机上每次从桌面打开应用都会把宿主进程带走：日志停在起播块第一句
// （"launch kickoff"），后面既没有 "curtain up" 也没有 "page scale"——说明进程死在
// 起播块里面。崩溃本身不会留下任何一行日志，所以这里先把"走到第几步"落盘：
//   1 = 建卡（curtainWithBaseImage:）之前   2 = 卡已建好、要上屏并交给驱动器之前
//   3 = 起播（alpha + CA 关键帧）之前       4 = 桌面页缩放/模糊之前
// 标记只覆盖这几段同步代码，每段走完立刻删掉（正常路径上永远不会留下标记）；
// 下次启动读到没删掉的值，就知道上一次死在哪一步。
static NSString *LCOSLaunchStepPath(void) {
    return LCOSSharedStateFile(@"launch.step");
}

/// 安全模式：上一次死在起播块里，本进程不再建占位卡、也不动桌面页缩放与模糊。
/// 宁可没有动画，也不能让"打开应用"这件事跟着动画一起死。
static BOOL LCOSLaunchVisualsDisabled = NO;

static void LCOSLaunchStepMark(NSInteger step) {
    NSString *path = LCOSLaunchStepPath();
    if (!path.length) return;
    NSString *line = [NSString stringWithFormat:@"%ld %.6f\n", (long)step, CACurrentMediaTime()];
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static void LCOSLaunchStepClear(void) {
    NSString *path = LCOSLaunchStepPath();
    if (!path.length) return;
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
}

#pragma mark - 打开应用的占位卡

// 点击那一刻起播的卡由 **CA 关键帧**驱动（不是显示链接）：
//   1. 主线程在宿主开窗上被占住 170–260ms，显示链接那段一帧都不走；
//   2. 卡的几何是固定的：客进程窗口比例 440×956、圆角恒为 62，整段只做**等比缩放**
//      ——从图标中心、宽 = 图标宽（scale ≈ 0.156）滚到全屏。所以既不用插值宽高，
//      也不用插值圆角，落地那一帧正好和客进程窗口重合。
// 关键帧与图标进出都在 LCOSLaunchCurtain 里；这里只负责起播与交接。
static const CFTimeInterval kLCOSCurtainDuration = 0.29;
static const NSInteger kLCOSCurtainSteps = 30;   // 10ms 一个采样，比 120Hz 还密
// 图标两帧淡完：第一帧开始走、第二帧正好一半（参考录像里 33ms 还亮、67ms 全黑）。
static const CFTimeInterval kLCOSCurtainIconFade = 1.0 / 30.0;

@interface LCOSLaunchCurtainDriver : NSObject
@property (nonatomic, strong, nullable) LCOSLaunchCurtain *curtain;
@property (nonatomic, assign) CGPoint fromCenter;
@property (nonatomic, assign) CGFloat fromScale;
@property (nonatomic, assign) CGPoint toCenter;
/// 起播时刻。0 = 卡建好了但还没起播（按压反馈那 70ms 里就是这个状态）：
/// 判"卡到底上过屏没有"和"读回来的进度可不可信"都靠它。
@property (nonatomic, assign) CFTimeInterval startedAt;
+ (instancetype)sharedDriver;
/// 建好卡、摆到图标位，但不动它：这一刻屏幕上应该还是桌面自己的图标。
- (void)prepareWithCurtain:(LCOSLaunchCurtain *)curtain
                fromCenter:(CGPoint)fromCenter
                 fromScale:(CGFloat)fromScale
                  toCenter:(CGPoint)toCenter;
/// 真正起播（按压反馈走完之后）。
- (void)start;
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

- (void)prepareWithCurtain:(LCOSLaunchCurtain *)curtain
                fromCenter:(CGPoint)fromCenter
                 fromScale:(CGFloat)fromScale
                  toCenter:(CGPoint)toCenter {
    [self stop];
    self.curtain = curtain;
    self.fromCenter = fromCenter;
    self.fromScale = fromScale;
    self.toCenter = toCenter;
}

- (void)start {
    LCOSLaunchCurtain *curtain = self.curtain;
    if (!curtain) return;
    // 同一张卡只允许起播一次：连点两下时两个 70ms 块都会进来，第二次不能把关键帧重起。
    if (self.startedAt > 0) return;
    self.startedAt = CACurrentMediaTime();
    [curtain startScaleAnimationFromCenter:self.fromCenter
                                 fromScale:self.fromScale
                                  toCenter:self.toCenter
                                  duration:kLCOSCurtainDuration
                                     steps:kLCOSCurtainSteps];
}

- (void)stop {
    self.curtain = nil;
    self.startedAt = 0;
}

@end

@implementation LCOSLaunchCoordinator (Curtain)

#pragma mark 上一轮会话的崩溃审计

+ (void)auditPreviousLaunch {
    NSString *path = LCOSLaunchStepPath();
    if (!path.length) return;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return;
    NSArray<NSString *> *parts = [text componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSInteger step = parts.count > 0 ? parts.firstObject.integerValue : 0;
    [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
    if (step <= 0) return;
    LCOSLaunchVisualsDisabled = YES;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: previous session died in launch visuals at step=%ld; "
        @"placeholder curtain disabled for this session (app still opens)", (long)step]];
}

#pragma mark 建卡 / 起播

+ (void)prepareLaunchCurtainForModel:(LCOSAppModel *)model
                          iconFrame:(CGRect)iconFrame
                         opaqueBase:(BOOL)opaqueBase {
    if (LCOSLaunchVisualsDisabled) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: curtain skipped (safe mode)"];
        return;
    }
    [self cancelLaunchCurtain];
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    if (!model || !overlay || CGRectIsEmpty(iconFrame)) return;
    CGRect hostRect = overlay.bounds;
    if (hostRect.size.width < 1 || hostRect.size.height < 1) return;
    // 起点只取图标本体那个正方形（不是含名称的整格 68.5×91.5，中心低 11.5pt）。
    CGFloat iconSide = MIN(iconFrame.size.width, iconFrame.size.height);
    if (iconSide < 20.0 || iconSide > hostRect.size.width * 0.6) return;
    CGPoint fromCenter = CGPointMake(CGRectGetMidX(iconFrame), CGRectGetMidY(iconFrame));
    // 卡宽 = 图标宽；比例固定，所以起点就是一张 68.5×149 的卡。
    CGFloat fromScale = iconSide / hostRect.size.width;
    CGPoint toCenter = CGPointMake(CGRectGetMidX(hostRect), CGRectGetMidY(hostRect));
    // 冷启动优先用应用自己的启动图（缓存过才有）；没渲染过就先黑卡，等下一次 runloop
    // 渲染出来再补进去——起播已经提交，渲染那 10–40ms 被 CA 的动画盖住。
    UIImage *baseImage = opaqueBase ? [model cachedLaunchImage] : nil;
    LCOSLaunchStepMark(1);
    LCOSLaunchCurtain *curtain = [LCOSLaunchCurtain curtainWithBaseImage:baseImage
                                                                    icon:model.icon
                                                              opaqueBase:opaqueBase];
    curtain.frame = hostRect;
    // 按压反馈那 70ms 里它必须看不见：这一刻屏幕上还是桌面自己的图标。
    curtain.alpha = 0.0;
    LCOSLaunchStepMark(2);
    [curtain layoutIfNeeded];
    [overlay addSubview:curtain];
    [[LCOSLaunchCurtainDriver sharedDriver] prepareWithCurtain:curtain
                                                  fromCenter:fromCenter
                                                   fromScale:fromScale
                                                    toCenter:toCenter];
    LCOSLaunchStepClear();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain prepared base=%@ from=%@ scale=%.3f icon=%d %@",
        opaqueBase ? (baseImage ? @"launch" : @"black") : @"live",
        NSStringFromCGPoint(fromCenter), fromScale, model.icon ? 1 : 0,
        curtain.iconDiagnostics]];
    if (opaqueBase && !baseImage) {
        // 启动图还没渲染过：补一次。渲染成功就把图标换下来（setBaseImage 自己会淡出
        // 图标，所以"有启动图的冷启动"从头到尾看不到一帧黑卡）；没有启动图就直接淡掉图标。
        __weak LCOSLaunchCurtain *weakCurtain = curtain;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImage *rendered = [model launchImage];
            LCOSLaunchCurtain *live = weakCurtain;
            if (!live) return;
            if (rendered) {
                [live setBaseImage:rendered];
            } else {
                [live fadeIconOutIn:kLCOSCurtainIconFade];
            }
        });
    }
    // 1.6 秒还没被 shell 接管（宿主始终没建出窗口）：自己撤掉，把桌面还回去。
    __weak LCOSLaunchCurtain *timeoutCurtain = curtain;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!timeoutCurtain || [LCOSLaunchCurtainDriver sharedDriver].curtain != timeoutCurtain) return;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: timeout curtain without a host window"];
        [LCOSLaunchCoordinator cancelLaunchCurtain];
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.20];
    });
}

// 按压反馈走完：卡出现在图标位、立刻开始放大；桌面页同时收缩、整页失焦。
// 只有"看得见的部分"在这里——启动请求早在点击那一刻就发出去了（见 -launchApp:），
// 所以这一段失败最多是没有动画，不会让应用打不开。
+ (BOOL)kickoffLaunchVisualsForModel:(LCOSAppModel *)model {
    if (LCOSLaunchVisualsDisabled) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: kickoff skipped (safe mode)"];
        [self cancelLaunchCurtain];
        return NO;
    }
    LCOSLaunchCurtain *curtain = [LCOSLaunchCurtainDriver sharedDriver].curtain;
    if (!curtain) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: kickoff without a curtain (no card for this launch)"];
        return NO;
    }
    LCOSLaunchStepMark(3);
    curtain.alpha = 1.0;
    // 冷启动有启动图：图标直接淡到启动图上。冷启动还没有启动图：先别淡——等异步
    // 渲染回来，有图就淡到图上，没有才淡成黑卡。热启动不在这里淡：点击 → 启动请求
    // → 宿主回调 → presentTask 在同一个 runloop 里跑完，在这里淡等于卡还没上屏
    // 图标就淡没了；热启动由壳在第一帧淡，图标才会在屏幕上真的亮两帧。
    if (curtain.hasBaseImage) [curtain fadeIconOutIn:kLCOSCurtainIconFade];
    [[LCOSLaunchCurtainDriver sharedDriver] start];
    LCOSLaunchStepClear();
    LCOSLaunchStepMark(4);
    [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:YES duration:0.29];
    [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:1.0 animated:YES duration:0.10];
    LCOSLaunchStepClear();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain up base=%@ icon=%d %@",
        curtain.opaqueBase ? @"opaque" : @"live", model.icon ? 1 : 0,
        curtain.iconDiagnostics]];
    return YES;
}

// 把卡交给壳：按屏幕上那一帧定格，再返回它已经走到的进度。
// 壳的显示链接拿到同一个进度，从这一刻起逐帧接管，一帧都不会错位。
+ (nullable LCOSLaunchCurtain *)takeLaunchCurtainWithProgress:(nullable CGFloat *)outProgress {
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    if (!curtain) {
        if (outProgress) *outProgress = 0;
        return nil;
    }
    CFTimeInterval elapsed = driver.startedAt > 0 ? CACurrentMediaTime() - driver.startedAt : 0;
    // 卡建好但还没起播（按压反馈那 70ms 里就被接管了）：它不是"没上过屏"，而是
    // 一张摆在图标位、alpha=0 的卡，直接交给壳从 0 开始播。
    curtain.alpha = 1.0;
    CGFloat fromScale = driver.fromScale;
    // 卡有没有真的上过屏：热启动整条链（点击 → 启动请求 → 宿主回调 → presentTask）
    // 在同一个 runloop 里跑完，卡一帧都没提交过。这时 presentationLayer 是 nil，
    // -stopScaleAnimationFreezingCenter: 会退回模型层读到终态（transform=1.0、
    // center=终点）——进度直接变成 0.999，壳一帧收尾，屏幕上就没有缩放。
    BOOL presented = (driver.startedAt > 0) && (curtain.layer.presentationLayer != nil) && elapsed >= 0.05;
    if (presented) {
        CGPoint center = driver.toCenter;
        CGFloat scale = 1.0;
        [curtain stopScaleAnimationFreezingCenter:&center scale:&scale];
        CGFloat span = 1.0 - fromScale;
        CGFloat progress = span > 0.001 ? (scale - fromScale) / span : 1.0;
        progress = MAX(0.0, MIN(0.999, progress));
        // 矛盾值：0.29 秒的 easing 不可能在 0.2 秒内走到 99.9%，而且模型层就是终态。
        // 读回这种值的唯一解释是"呈现层还是在报模型值"，和没上过屏是同一件事。
        if (progress < 0.99 || elapsed >= 0.20) {
            [driver stop];
            if (outProgress) *outProgress = progress;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launch: curtain adopted presented=1 progress=%.3f scale=%.3f center=%@ elapsed=%.0fms",
                progress, scale, NSStringFromCGPoint(center), elapsed * 1000.0]];
            return curtain;
        }
    }
    // 没上过屏（或读回的是模型终态）：把卡摆回图标位、返回进度 0，
    // 让壳从第一帧开始把 0.29 秒完整播一遍。
    [curtain resetScaleAnimationToCenter:driver.fromCenter scale:fromScale];
    [driver stop];
    if (outProgress) *outProgress = 0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain adopted presented=%d progress=0.000 elapsed=%.0fms (replay from icon)",
        presented ? 1 : 0, elapsed * 1000.0]];
    return curtain;
}

+ (void)cancelLaunchCurtain {
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    [driver stop];
    [curtain removeFromSuperview];
}

@end
