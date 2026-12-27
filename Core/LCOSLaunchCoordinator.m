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
#import "LCOSLaunchCoverWindow.h"
#import "LCOSGrid.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSLauncherView.h"
#import "LCOSLayout.h"
#import "LCOSHighResIcon.h"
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
+ (void)prewarmLaunchCoverWindowForLauncher:(LCOSLauncherView *)launcher attempts:(NSInteger)attempts;
+ (void)prewarmLaunchImagesForLauncher:(LCOSLauncherView *)launcher;
+ (void)prewarmLaunchImages:(NSArray<LCOSAppModel *> *)apps index:(NSUInteger)index generation:(NSUInteger)generation;
+ (void)cancelKickoffSceneRetry;
@end

// 冷卡起播前 cover 所在场景必须已前台激活（v1.0.198）。未激活时挂起，
// 由 UISceneDidActivateNotification 重试；取消/重开启动时清掉观察者。
static BOOL LCOSKickoffSceneRetryPending = NO;
static __weak LCOSLaunchCurtain *LCOSKickoffPendingCurtain = nil;
static id LCOSKickoffSceneObserver = nil;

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
    // v1.0.204：应用启动后在后台生成回桌面跟飞用的高清图标（不阻塞起播）。
    // 只在从 LCOS 桌面打开时生成：回桌面才需要真实桌面图标跟飞。
    if (fromLCOS) [LCOSHighResIcon prepareForAppModel:app];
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
            // prepareHostForFullscreenCreation 已经收起并强制隐藏了宿主 Dock；
            // 激活没走到协调器，必须在这里恢复，否则 Dock 会被留在隐藏态。
            [self restoreHostChromeAfterFailedLaunch];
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
        BOOL stampExisted = stampPath.length && [[NSFileManager defaultManager] fileExistsAtPath:stampPath];
        NSError *stampError = nil;
        BOOL stampCleared = stampPath.length
            && [[NSFileManager defaultManager] removeItemAtPath:stampPath error:&stampError];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: appearance stamp reset=%d exists=%d err=%ld",
            stampCleared ? 1 : 0, stampExisted ? 1 : 0, (long)stampError.code]];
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
static BOOL LCOSPrewarmImagesRunning = NO;
static __weak LCOSGrid *LCOSPrewarmedGrid = nil;
static NSUInteger LCOSPrewarmImagesGeneration = 0;

/// 这一次启动的"桌面页收缩 + 整页失焦"有没有发过。起播与接管谁先到谁发，另一个不再发。
static BOOL LCOSDesktopHandoffStarted = NO;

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

#pragma mark - 打开应用的时间轴（冷卡 / 热 task 共用一组 CA 动画）

// v1.0.198：从"有卡 + 显示链接逐帧接管"改成"一条时间轴对象 + 一组 CAAnimationGroup"。
//   - 冷启动卡和热启动 task 用**同一组**关键帧：transform.scale + position + opacity，
//     同一组 keyTimes、同一个 beginTime、同一个 duration，fillMode=both；
//   - 模型直接写终点（全屏 identity / toCenter / alpha 1）；动画组自己从起点走到终点，
//     没有逐帧写模型、没有交接、没有第二条时间轴；
//   - 落地只由动画组的 -animationDidStop:finished: 触发（reason=animation-complete）。
// v1.0.199：撤组即干净收尾。
//   - 动画组和三个关键帧都是 removedOnCompletion=YES：自然结束或被撤掉后图层只剩模型终点，
//     不再有 finished=NO 的残留动画被"续接"（v1.0.198 首次真机失败的根因）；
//   - 回调只认安装时发的 LCOSLaunchAnimationToken（身份 + generation + cold），旧组/旧 token
//     的 start/stop 一律丢弃并记日志；主动撤销前先失效 token；
//   - 只有 finished=YES 才算落地；finished=NO 只记日志丢弃，未落地由壳层 4s 兜底露出。
// v1.0.203：热启动 pending（目标 scene 未激活）时，task 上先只挂动画组首帧 hold
// （独立 key、远未来 beginTime、无 token/delegate，不参与落地回调）；scene 激活后
// 时间轴按恢复时刻重锚，再用正式组原子替换 hold。
// v1.0.204：pending 恢复重锚时 beginTime 直接用 now（hold 已占住首帧，不再多留
// FirstFrameDelay 的 50ms）；冷启动与正常热启动的 50ms 起点缓冲不变。
// 时长、最小卡片、淡入段都在 UI/LCOSLaunchTimeline.h：冷卡、热 task、桌面页缩放、回桌面
// 落地只认那一个真源。这里只留采样密度。
static const NSInteger kLCOSCurtainSteps = 30;   // 11ms 一个采样，比 120Hz 还密
static NSString *const LCOSLaunchTaskAnimationKey = @"lcos.launch.task.group";
// 热启动 pending：目标 scene 未激活时先把 task 固定在动画组首帧；它与正式动画组分两个 key，
// 恢复/取消/新点击时按各自职责撤掉，绝不把 hold 当正式动画回调落地。
static NSString *const LCOSLaunchTaskHoldKey = @"lcos.launch.task.hold";

/// 一组 CA 关键帧（三个 keyPath 共用同一组 keyTimes / duration / beginTime）。
/// opacity 走行程淡入曲线（冷卡与热 task 同一套）；removedOnCompletion=YES 让撤组后只剩模型终点。
static CAAnimationGroup *LCOSLaunchAnimationGroup(CGPoint fromCenter, CGFloat fromScale,
                                                  CGPoint toCenter, CFTimeInterval duration,
                                                  NSInteger steps, CFTimeInterval beginTime,
                                                  id delegate) {
    if (steps < 2 || duration <= 0) return nil;
    NSUInteger count = (NSUInteger)steps + 1;
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *scales = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *alphas = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSValue *> *positions = [NSMutableArray arrayWithCapacity:count];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        CFTimeInterval elapsed = t * duration;
        CGFloat eased = LCOSLaunchTimelineEased(t);
        CGFloat scale = fromScale + (1.0 - fromScale) * eased;
        CGFloat alpha = LCOSLaunchTimelineCardAlphaForElapsed(elapsed, fromScale);
        [times addObject:@(t)];
        [scales addObject:@(scale)];
        [alphas addObject:@(alpha)];
        [positions addObject:[NSValue valueWithCGPoint:
            CGPointMake(fromCenter.x + (toCenter.x - fromCenter.x) * eased,
                        fromCenter.y + (toCenter.y - fromCenter.y) * eased)]];
    }
    CAKeyframeAnimation *(^keyframe)(NSString *, NSArray *) = ^CAKeyframeAnimation *(NSString *key, NSArray *values) {
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:key];
        animation.values = values;
        animation.keyTimes = times;
        animation.duration = duration;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        animation.fillMode = kCAFillModeBoth;
        animation.removedOnCompletion = YES;
        return animation;
    };
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[
        keyframe(@"transform.scale", scales),
        keyframe(@"position", positions),
        keyframe(@"opacity", alphas),
    ];
    group.duration = duration;
    group.beginTime = beginTime;
    group.fillMode = kCAFillModeBoth;
    group.removedOnCompletion = YES;
    group.delegate = delegate;
    return group;
}

@interface LCOSLaunchTimelineState : NSObject
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, assign) BOOL active;
@property (nonatomic, assign) BOOL cold;
@property (nonatomic, assign) BOOL landed;
@property (nonatomic, strong, nullable) LCOSLaunchCurtain *curtain;
@property (nonatomic, weak, nullable) UIView *task;
@property (nonatomic, weak, nullable) id<LCOSLaunchLandingObserver> observer;
@property (nonatomic, strong, nullable) id currentToken;
@property (nonatomic, assign) NSUInteger animationTokenGeneration;
@property (nonatomic, assign) CFTimeInterval tapTime;
@property (nonatomic, assign) CFTimeInterval beginTime;
@property (nonatomic, assign) CFTimeInterval duration;
@property (nonatomic, assign) CGPoint fromCenter;
@property (nonatomic, assign) CGPoint toCenter;
@property (nonatomic, assign) CGFloat fromScale;
+ (instancetype)sharedState;
- (void)beginTap;
- (void)reset;
- (void)startColdAnimation;
- (void)startHotAnimation;
- (id)installToken;
- (void)invalidateTokenWithReason:(NSString *)reason;
- (void)token:(id)token didStartAnimation:(CAAnimation *)anim;
- (void)token:(id)token didStopAnimation:(CAAnimation *)anim finished:(BOOL)finished;
@end

/// 一次动画组安装的收据（CAAnimationGroup 的 delegate 只认它）。
/// 回调先核对 token 身份、generation 和 timeline.active；任何主动撤销都会先失效 token，
/// 旧组迟到的 animationDidStart:/animationDidStop:finished: 只会被记录并丢弃，
/// 不会触发"续接"，也不会误报落地。
@interface LCOSLaunchAnimationToken : NSObject <CAAnimationDelegate>
@property (nonatomic, weak, nullable) LCOSLaunchTimelineState *timeline;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, assign) BOOL cold;
@end

@implementation LCOSLaunchTimelineState

+ (instancetype)sharedState {
    static LCOSLaunchTimelineState *state = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        state = [[LCOSLaunchTimelineState alloc] init];
        state.duration = LCOSLaunchTimelineTotalDuration;
    });
    return state;
}

- (void)reset {
    [self invalidateTokenWithReason:@"reset"];
    self.generation += 1;
    self.active = NO;
    self.cold = NO;
    self.landed = NO;
    self.curtain = nil;
    self.task = nil;
    self.tapTime = 0;
    self.beginTime = 0;
    self.duration = LCOSLaunchTimelineTotalDuration;
    self.fromCenter = CGPointZero;
    self.toCenter = CGPointZero;
    self.fromScale = 0;
}

- (void)beginTap {
    // 旧一轮若是热启动 pending，task.layer 上还挂着首帧 hold；reset 会丢掉 task 引用，
    // 这里先按旧 task 撤掉，避免新点击/兜底重起后旧 task 永远停在 hold 首帧。
    UIView *oldTask = (self.active && !self.cold) ? self.task : nil;
    if (oldTask && [oldTask.layer animationForKey:LCOSLaunchTaskHoldKey]) {
        [oldTask.layer removeAnimationForKey:LCOSLaunchTaskHoldKey];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: hot launch hold discarded t=%.3f", CACurrentMediaTime()]];
    }
    [self reset];
    self.active = YES;
    self.tapTime = CACurrentMediaTime();
    self.beginTime = self.tapTime + LCOSLaunchTimelineFirstFrameDelay;
    self.duration = LCOSLaunchTimelineTotalDuration;
}

- (nullable UIView *)targetView {
    return self.cold ? (UIView *)self.curtain : (UIView *)self.task;
}

- (LCOSLaunchAnimationToken *)installToken {
    if (self.currentToken) {
        LCOSLaunchAnimationToken *old = (LCOSLaunchAnimationToken *)self.currentToken;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: animation token invalidated reason=replaced gen=%lu cold=%d t=%.3f",
            (unsigned long)old.generation, old.cold ? 1 : 0, CACurrentMediaTime()]];
        old.timeline = nil;
        self.currentToken = nil;
    }
    self.animationTokenGeneration += 1;
    LCOSLaunchAnimationToken *token = [[LCOSLaunchAnimationToken alloc] init];
    token.timeline = self;
    token.generation = self.animationTokenGeneration;
    token.cold = self.cold;
    self.currentToken = token;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: animation token installed gen=%lu cold=%d t=%.3f",
        (unsigned long)token.generation, token.cold ? 1 : 0, CACurrentMediaTime()]];
    return token;
}

- (void)invalidateTokenWithReason:(NSString *)reason {
    LCOSLaunchAnimationToken *token = (LCOSLaunchAnimationToken *)self.currentToken;
    if (!token) return;
    self.currentToken = nil;
    token.timeline = nil;
    self.animationTokenGeneration += 1;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: animation token invalidated reason=%@ gen=%lu cold=%d t=%.3f",
        reason.length ? reason : @"unspecified",
        (unsigned long)token.generation, token.cold ? 1 : 0, CACurrentMediaTime()]];
}

- (void)startColdAnimation {
    LCOSLaunchCurtain *curtain = self.curtain;
    if (!curtain) return;
    LCOSLaunchAnimationToken *token = (LCOSLaunchAnimationToken *)[self installToken];
    (void)[curtain startLaunchAnimationFromCenter:self.fromCenter
                                        fromScale:self.fromScale
                                         toCenter:self.toCenter
                                         duration:self.duration
                                            steps:kLCOSCurtainSteps
                                        beginTime:self.beginTime
                                         delegate:token];
}

- (void)startHotAnimation {
    UIView *task = self.task;
    if (!task) return;
    LCOSLaunchAnimationToken *token = (LCOSLaunchAnimationToken *)[self installToken];
    CAAnimationGroup *group = LCOSLaunchAnimationGroup(self.fromCenter, self.fromScale, self.toCenter,
                                                       self.duration, kLCOSCurtainSteps, self.beginTime,
                                                       token);
    if (!group) {
        [self invalidateTokenWithReason:@"group-build-failed"];
        [task.layer removeAnimationForKey:LCOSLaunchTaskHoldKey];
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // 先把 pending 首帧 hold 撤掉，再写模型、挂正式组：同一事务内完成，不露空帧。
    [task.layer removeAnimationForKey:LCOSLaunchTaskHoldKey];
    // 模型恒全屏：动画组自带 beginTime/fillMode；removedOnCompletion=YES，任何时刻撤组
    // 或动画自然结束后，图层只剩全屏终点。
    task.layer.transform = CATransform3DIdentity;
    task.layer.position = self.toCenter;
    task.layer.opacity = 1.0f;
    [task.layer addAnimation:group forKey:LCOSLaunchTaskAnimationKey];
    [CATransaction commit];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: task animation armed from=%@ scale=%.3f to=%@ begin=%.3f total=%.2fs gen=%lu t=%.3f",
        NSStringFromCGPoint(self.fromCenter), self.fromScale, NSStringFromCGPoint(self.toCenter),
        self.beginTime, self.duration, (unsigned long)token.generation, CACurrentMediaTime()]];
}

- (void)token:(LCOSLaunchAnimationToken *)token didStartAnimation:(CAAnimation *)anim {
    NSString *discard = nil;
    if (!self.active) discard = @"inactive";
    else if (token != self.currentToken) discard = @"identity";
    else if (token.generation != self.animationTokenGeneration) discard = @"generation";
    NSString *key = self.cold ? @"lcos.curtain.launch" : LCOSLaunchTaskAnimationKey;
    CFTimeInterval now = CACurrentMediaTime();
    if (discard) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: animation token discarded event=start reason=%@ gen=%lu cold=%d key=%@ t=%.3f",
            discard, (unsigned long)token.generation, token.cold ? 1 : 0, key, now]];
        return;
    }
    UIView *target = [self targetView];
    CALayer *presented = target.layer.presentationLayer ?: target.layer;
    CFTimeInterval delay = self.tapTime > 0 ? (now - self.tapTime) * 1000.0 : -1.0;
    CFTimeInterval fill = self.tapTime > 0 ? (self.beginTime - self.tapTime) * 1000.0 : -1.0;
    // 起播回调晚于 beginTime 多少：>0 说明动画开头这一段已被跳过（fill 顶第 0 帧）。
    CFTimeInterval late = MAX(0.0, now - self.beginTime) * 1000.0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: %@ animation started at +%.0fms fill=%.0fms late=%.0fms cold=%d gen=%lu presented scale=%.3f alpha=%.2f key=%@ begin=%.3f duration=%.2fs t=%.3f",
        self.cold ? @"card" : @"task", delay, fill, late, self.cold ? 1 : 0,
        (unsigned long)token.generation,
        presented ? presented.transform.m11 : -1.0,
        presented ? presented.opacity : -1.0f, key, self.beginTime, self.duration, now]];
}

- (void)token:(LCOSLaunchAnimationToken *)token didStopAnimation:(CAAnimation *)anim finished:(BOOL)finished {
    NSString *key = self.cold ? @"lcos.curtain.launch" : LCOSLaunchTaskAnimationKey;
    CFTimeInterval now = CACurrentMediaTime();
    NSString *discard = nil;
    if (!self.active) discard = @"inactive";
    else if (token != self.currentToken) discard = @"identity";
    else if (token.generation != self.animationTokenGeneration) discard = @"generation";
    if (discard) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: animation token discarded event=stop finished=%d reason=%@ gen=%lu cold=%d key=%@ t=%.3f",
            finished ? 1 : 0, discard, (unsigned long)token.generation, token.cold ? 1 : 0, key, now]];
        return;
    }
    // 接受即消费：先清 token，后续这个 token 的任何迟到回调都只会被丢弃。
    self.currentToken = nil;
    token.timeline = nil;
    self.animationTokenGeneration += 1;
    if (!finished) {
        // 被系统/外部打断但没有走到终点：不续接、不落地，等壳层 4s 兜底露出。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: animation finished=0 discarded cold=%d gen=%lu key=%@ t=%.3f (fallback waits)",
            token.cold ? 1 : 0, (unsigned long)token.generation, key, now]];
        return;
    }
    UIView *target = [self targetView];
    CALayer *presented = target.layer.presentationLayer ?: target.layer;
    CGFloat scale = presented ? presented.transform.m11 : 1.0;
    CGPoint center = presented ? presented.position : self.toCenter;
    CGFloat alpha = presented ? presented.opacity : 1.0;
    self.landed = YES;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: landed reason=animation-complete finished=1 cold=%d scale=%.3f center=%@ alpha=%.2f bounds=%@ gen=%lu t=%.3f",
        self.cold ? 1 : 0, scale, NSStringFromCGPoint(center), alpha,
        target ? NSStringFromCGRect(target.bounds) : @"nil",
        (unsigned long)token.generation, now]];
    id<LCOSLaunchLandingObserver> observer = self.observer;
    if (!observer) return;
    void (^notify)(void) = ^{
        [observer launchAnimationDidLand:YES finalScale:scale finalCenter:center finalAlpha:alpha];
    };
    if (NSThread.isMainThread) notify();
    else dispatch_async(dispatch_get_main_queue(), notify);
}

@end

@implementation LCOSLaunchAnimationToken

- (void)animationDidStart:(CAAnimation *)anim {
    LCOSLaunchTimelineState *timeline = self.timeline;
    if (!timeline) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: animation token discarded event=start reason=invalidated gen=%lu cold=%d t=%.3f",
            (unsigned long)self.generation, self.cold ? 1 : 0, CACurrentMediaTime()]];
        return;
    }
    [timeline token:self didStartAnimation:anim];
}

- (void)animationDidStop:(CAAnimation *)anim finished:(BOOL)finished {
    LCOSLaunchTimelineState *timeline = self.timeline;
    if (!timeline) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: animation token discarded event=stop finished=%d reason=invalidated gen=%lu cold=%d t=%.3f",
            finished ? 1 : 0, (unsigned long)self.generation, self.cold ? 1 : 0, CACurrentMediaTime()]];
        return;
    }
    [timeline token:self didStopAnimation:anim finished:finished];
}

@end

@implementation LCOSLaunchCoordinator (Timeline)

+ (void)noteLaunchTapForModel:(LCOSAppModel *)model
                    iconFrame:(CGRect)iconFrame
                   opaqueBase:(BOOL)opaqueBase {
    if (LCOSLaunchVisualsDisabled) return;
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    // 上一次冷启动若留下卡（启动失败/超时前又点了一次），先撤干净；没有卡时不碰 cover。
    if (timeline.curtain) [self cancelLaunchCurtain];
    [timeline beginTap];
    timeline.cold = NO;
    // 这一次点击的桌面页收缩从零开始计：上一次的收尾不能吃掉这一次。
    LCOSDesktopHandoffStarted = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: timeline armed cold=0 icon=%@ opaque=%d begin=%.3f t=%.3f",
        NSStringFromCGRect(iconFrame), opaqueBase ? 1 : 0, timeline.beginTime, timeline.tapTime]];
}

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
    UIView *container = nil;
    LCOSLaunchCoverWindow *cover = nil;
    if (opaqueBase) {
        LCOSLauncherView *launcher = [LCOSCore sharedInstance].launcherView;
        cover = [LCOSLaunchCoverWindow coverForLaunchWithLauncher:launcher];
        if (!cover) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: cover unavailable, cold curtain skipped"];
            return;
        }
        container = cover.rootViewController.view;
    } else {
        container = [LCOSLaunchCurtain preferredContainerForOverlay:overlay];
    }
    if (!container) {
        if (cover) [LCOSLaunchCoverWindow destroyCover];
        return;
    }
    CGRect hostRect = container.bounds;
    if (hostRect.size.width < 1 || hostRect.size.height < 1) {
        if (cover) [LCOSLaunchCoverWindow destroyCover];
        return;
    }
    // 起点只取图标本体那个正方形（不是含名称的整格 68.5×91.5，中心低 11.5pt）。
    CGFloat iconSide = MIN(iconFrame.size.width, iconFrame.size.height);
    if (iconSide < 20.0 || iconSide > hostRect.size.width * 0.6) {
        if (cover) [LCOSLaunchCoverWindow destroyCover];
        return;
    }
    // iconFrame 来自桌面点击时 launcher.view.window 的坐标：桌面可能挂在宿主
    // 主窗口，也可能退回 overlay。一律从 launcher 所在窗口换算到卡容器坐标，
    // 避免跨窗口时起点偏移。
    CGPoint iconCenter = CGPointMake(CGRectGetMidX(iconFrame), CGRectGetMidY(iconFrame));
    UIView *launcherSource = [LCOSCore sharedInstance].launcherView.view;
    UIWindow *sourceWindow = launcherSource.window ?: overlay;
    CGPoint fromCenter = iconCenter;
    UIWindow *targetWindow = container.window;
    if (sourceWindow && targetWindow && sourceWindow != targetWindow) {
        // 桌面在宿主窗口，冷启动卡在独立覆盖层窗口：经窗口坐标换算。
        CGPoint onScreen = [sourceWindow convertPoint:iconCenter toWindow:nil];
        CGPoint inTarget = [targetWindow convertPoint:onScreen fromWindow:nil];
        fromCenter = [container convertPoint:inTarget fromView:targetWindow];
    } else if (sourceWindow && targetWindow) {
        fromCenter = [container convertPoint:iconCenter fromView:sourceWindow];
    }
    // 起点 = 桌面图标本体（v1.0.185）：图标宽 ÷ 屏宽 ≈ 0.156，卡从这一档开始长大。
    CGFloat fromScale = MAX(0.02, iconSide / hostRect.size.width);
    CGPoint toCenter = CGPointMake(CGRectGetMidX(hostRect), CGRectGetMidY(hostRect));
    // 冷启动优先用桌面空闲时预热好的启动图；没预热到就直接黑卡。
    // 点击后不再同步渲染启动图，也不在启动后 runloop 里补图（那条路会给主线程加 10–40ms）。
    UIImage *baseImage = opaqueBase ? [model cachedLaunchImage] : nil;
    LCOSLaunchStepMark(1);
    LCOSLaunchCurtain *curtain = [LCOSLaunchCurtain curtainWithBaseImage:baseImage
                                                            opaqueBase:opaqueBase];
    curtain.frame = hostRect;
    LCOSLaunchStepMark(2);
    [curtain layoutIfNeeded];
    // v1.0.201：先以 identity transform 挂进容器，再摆起点。带 transform 时写
    // frame 会让 UIKit 用反变换重算 bounds（容器 bounds ÷ scale，440×956 被撑成
    // 2820×6128），卡从第一帧就是缩放前的全屏大小——起点、缩放行程和 62 圆角全丢。
    if (opaqueBase) [cover attachCurtain:curtain];
    else [curtain mountInContainer:container];
    [curtain prepareAtCenter:fromCenter scale:fromScale];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain staged bounds=%@ center=%@ scale=%.3f t=%.3f",
        NSStringFromCGRect(curtain.bounds), NSStringFromCGPoint(curtain.center),
        curtain.transform.a, CACurrentMediaTime()]];
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    [timeline beginTap];
    timeline.cold = YES;
    timeline.curtain = curtain;
    timeline.fromCenter = fromCenter;
    timeline.fromScale = fromScale;
    timeline.toCenter = toCenter;
    // 新的点击开始，旧启动的落地接收者作废；shell 在 presentTask 里重新登记。
    timeline.observer = nil;
    LCOSDesktopHandoffStarted = NO;
    LCOSLaunchStepClear();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain prepared base=%@ from=%@ scale=%.3f cover=%d begin=%.3f t=%.3f",
        baseImage ? @"launch" : @"black", NSStringFromCGPoint(fromCenter), fromScale,
        cover ? 1 : 0, timeline.beginTime, CACurrentMediaTime()]];
    // 1.6 秒还没被 shell 接管（宿主始终没建出窗口）：自己撤掉，把桌面还回去。
    __weak LCOSLaunchCurtain *timeoutCurtain = curtain;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSLaunchTimelineState *state = [LCOSLaunchTimelineState sharedState];
        if (!timeoutCurtain || state.curtain != timeoutCurtain || state.observer) return;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: timeout curtain without a host window"];
        [LCOSLaunchCoordinator cancelLaunchCurtain];
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.20];
    });
}

+ (void)cancelKickoffSceneRetry {
    LCOSKickoffSceneRetryPending = NO;
    LCOSKickoffPendingCurtain = nil;
    if (LCOSKickoffSceneObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:LCOSKickoffSceneObserver];
        LCOSKickoffSceneObserver = nil;
    }
}

+ (BOOL)kickoffLaunchVisuals {
    CFTimeInterval kickoff = CACurrentMediaTime();
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    LCOSLaunchCurtain *curtain = timeline.curtain;
    if (!timeline.active || !timeline.cold || !curtain) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: kickoff without a curtain (no card for this launch)"];
        return NO;
    }
    // 起播前确认目标 scene 已前台激活：后台/转场中不挂动画，等场景激活通知再补。
    UIWindow *coverWindow = [LCOSLaunchCoverWindow currentCover];
    UIWindowScene *targetScene = coverWindow.windowScene ?: curtain.window.windowScene;
    if (targetScene && targetScene.activationState != UISceneActivationStateForegroundActive) {
        if (!LCOSKickoffSceneRetryPending) {
            LCOSKickoffSceneRetryPending = YES;
            LCOSKickoffPendingCurtain = curtain;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launch: kickoff pending scene activation state=%ld t=%.3f",
                (long)targetScene.activationState, CACurrentMediaTime()]];
            __weak LCOSLaunchCurtain *weakCurtain = curtain;
            LCOSKickoffSceneObserver = [NSNotificationCenter.defaultCenter
                addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    UIWindowScene *activated = [note.object isKindOfClass:UIWindowScene.class] ? note.object : nil;
                    if (!activated || activated.activationState != UISceneActivationStateForegroundActive) return;
                    LCOSLaunchTimelineState *state = [LCOSLaunchTimelineState sharedState];
                    if (!state.active || !state.cold || state.curtain != weakCurtain) {
                        [LCOSLaunchCoordinator cancelKickoffSceneRetry];
                        return;
                    }
                    UIWindow *cover = [LCOSLaunchCoverWindow currentCover];
                    if (cover.windowScene && cover.windowScene.activationState != UISceneActivationStateForegroundActive) return;
                    [LCOSLaunchCoordinator cancelKickoffSceneRetry];
                    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: kickoff resumed after scene activated"];
                    [LCOSLaunchCoordinator kickoffLaunchVisuals];
                }];
        }
        return YES;
    }
    [self cancelKickoffSceneRetry];
    LCOSLaunchStepMark(3);
    timeline.landed = NO;
    [timeline startColdAnimation];
    LCOSLaunchStepClear();
    LCOSLaunchStepMark(4);
    [self beginDesktopHandoffVisuals];
    LCOSLaunchStepClear();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain up base=%@ from=%.3f min=%.2f total=%.2fs fill=%.0fms begin=%.3f t=%.3f",
        curtain.opaqueBase ? @"opaque" : @"live",
        timeline.fromScale, LCOSLaunchTimelineMinCardScale, LCOSLaunchTimelineTotalDuration,
        LCOSLaunchTimelineFirstFrameDelay * 1000.0, timeline.beginTime, CACurrentMediaTime()]];
    // 把这一帧真正提交给渲染服务器：紧接着的 `[appModel launch]` 会同步建窗口并
    // 占住主线程；不 flush，第一个可见帧就会从半路出现，屏幕四周留一圈桌面。
    [CATransaction flush];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: card committed at +%.0fms t=%.3f",
        (CACurrentMediaTime() - kickoff) * 1000.0, CACurrentMediaTime()]];
    return YES;
}

+ (nullable LCOSLaunchCurtain *)currentLaunchCurtain {
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    return timeline.active && timeline.cold ? timeline.curtain : nil;
}

// 桌面页收缩（1.0 → 0.93）+ 整页失焦：打开应用这一侧**只由这里发出**，并且和动画组
// 同一条 0.34 秒曲线。v1.0.198 起它和"有没有卡"解耦：冷启动由起播调用，热启动由点击
// 回调（或 shell presentTask）调用，一次点击只发一次。
+ (void)beginDesktopHandoffVisuals {
    if (LCOSDesktopHandoffStarted) return;
    LCOSDesktopHandoffStarted = YES;
    [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:YES duration:LCOSLaunchTimelineTotalDuration];
    [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:1.0 animated:YES duration:LCOSLaunchTimelineTotalDuration];
    [[LCOSLaunchCoverWindow currentCover] startHandoffVisualsIfNeeded];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: desktop handoff scale=%.2f blur=1 duration=%.2fs t=%.3f",
        LCOSDesktopPageScale, LCOSLaunchTimelineTotalDuration, CACurrentMediaTime()]];
}

+ (void)startHotLaunchAnimationForTask:(UIView *)task
                            fromCenter:(CGPoint)fromCenter
                             fromScale:(CGFloat)fromScale
                              toCenter:(CGPoint)toCenter {
    if (LCOSLaunchVisualsDisabled || !task) return;
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    CFTimeInterval now = CACurrentMediaTime();
    // 点击回调一定先到；万一没有 anchor（例如原生入口/兜底），就现场起一条。
    // 0.8 秒门槛只是非 pending 兜底；pending 恢复时 Shell 会先 rebase 时间轴，
    // tapTime 重置为 now、beginTime=now（hold 已占首帧，不再加 FirstFrameDelay），
    // 不会在装上动画组时就已经过期。
    if (!timeline.active || timeline.cold || timeline.beginTime <= 0 || now - timeline.tapTime > 0.8) {
        [timeline beginTap];
        timeline.cold = NO;
    }
    timeline.task = task;
    timeline.landed = NO;
    timeline.fromCenter = fromCenter;
    timeline.fromScale = fromScale;
    timeline.toCenter = toCenter;
    [timeline startHotAnimation];
}

+ (void)holdHotLaunchStartForTask:(UIView *)task
                       fromCenter:(CGPoint)fromCenter
                        fromScale:(CGFloat)fromScale
                         toCenter:(CGPoint)toCenter {
    if (LCOSLaunchVisualsDisabled || !task) return;
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    if (!timeline.active || timeline.cold || timeline.beginTime <= 0) {
        // scene 未激活时走到这里说明没有可用点击锚（正常点击路径一定会先 noteLaunchTap）。
        // 就地起一条热启动时间轴，等 scene 激活时再 rebase 正式起播；不能拿过期锚硬等。
        [timeline beginTap];
        timeline.cold = NO;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: hot launch hold timeline without anchor begin=%.3f t=%.3f",
            timeline.beginTime, CACurrentMediaTime()]];
    }
    timeline.task = task;
    timeline.landed = NO;
    timeline.fromCenter = fromCenter;
    timeline.fromScale = fromScale;
    timeline.toCenter = toCenter;
    // 远未来 beginTime + fillMode=Both：hold 只显示动画组第 0 帧，不会自己往前走；
    // 不放 delegate/token，不参与落地回调。等恢复时整条 timeline 重锚再装正式组。
    CFTimeInterval holdBegin = CACurrentMediaTime() + 1.0e7;
    CAAnimationGroup *hold = LCOSLaunchAnimationGroup(fromCenter, fromScale, toCenter,
                                                       timeline.duration, kLCOSCurtainSteps,
                                                       holdBegin, nil);
    if (!hold) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: hot launch hold build failed from=%@ scale=%.3f t=%.3f",
            NSStringFromCGPoint(fromCenter), fromScale, CACurrentMediaTime()]];
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [task.layer removeAnimationForKey:LCOSLaunchTaskHoldKey];
    [task.layer addAnimation:hold forKey:LCOSLaunchTaskHoldKey];
    [CATransaction commit];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: hot launch hold installed from=%@ scale=%.3f to=%@ begin=%.3f t=%.3f",
        NSStringFromCGPoint(fromCenter), fromScale, NSStringFromCGPoint(toCenter),
        holdBegin, CACurrentMediaTime()]];
}

+ (void)rebaseHotLaunchTimelineForPendingResume {
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    if (!timeline.active || timeline.cold) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval oldBegin = timeline.beginTime;
    CFTimeInterval pendingMs = oldBegin > 0 ? MAX(0.0, now - oldBegin) * 1000.0 : -1.0;
    // 只重锚热启动时间轴：保留 active、cold=NO、landingObserver 与 task/几何，
    // v1.0.204：pending 期间首帧 hold 已经占住屏幕，恢复后的正式动画组直接从 now 起播；
    // 不再额外留 FirstFrameDelay（hold 已经替掉了这段首帧缓冲），也不再沿用点击那一刻的旧锚。
    timeline.tapTime = now;
    timeline.beginTime = now;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: hot appearance timeline rebased pending=%.0fms oldBegin=%.3f newBegin=%.3f t=%.3f",
        pendingMs, oldBegin, timeline.beginTime, now]];
}

+ (void)setLandingObserver:(nullable id<LCOSLaunchLandingObserver>)observer {
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    timeline.observer = observer;
    // 主线程被 [appModel launch] 或建窗占住时，冷卡动画可能先于 presentTask 走完：
    // 落地已经发生但当时没有接收者，这里补一次通知，避免壳永远等不到落地。
    if (observer && timeline.active && timeline.landed) {
        [observer launchAnimationDidLand:YES
                              finalScale:1.0
                             finalCenter:timeline.toCenter
                              finalAlpha:1.0];
    }
}

+ (void)cancelLaunchCurtain {
    [self cancelKickoffSceneRetry];
    LCOSLaunchTimelineState *timeline = [LCOSLaunchTimelineState sharedState];
    // 先失效回调再撤动画：removeAllAnimations 触发的 finished=NO 只会被记录丢弃。
    [timeline invalidateTokenWithReason:@"cancel-launch-curtain"];
    LCOSLaunchCurtain *curtain = timeline.curtain;
    UIView *task = timeline.task;
    if (task) {
        [task.layer removeAnimationForKey:LCOSLaunchTaskHoldKey];
        [task.layer removeAnimationForKey:LCOSLaunchTaskAnimationKey];
    }
    if (curtain) {
        [curtain.layer removeAllAnimations];
        [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
        [curtain removeFromSuperview];
    }
    [timeline reset];
    timeline.observer = nil;
    // 这一次启动的桌面页收缩到此作废：下一次点击重新发一次。
    LCOSDesktopHandoffStarted = NO;
}

+ (void)invalidateLaunchAnimationWithReason:(NSString *)reason {
    [[LCOSLaunchTimelineState sharedState] invalidateTokenWithReason:reason];
}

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

#pragma mark 预热

+ (void)prewarmLaunchCoverWithLauncher:(LCOSLauncherView *)launcher {
    if (!launcher || !launcher.isViewLoaded) return;
    __weak LCOSLauncherView *weakLauncher = launcher;
    // v1.0.200：空窗口不再等 0.30s，下一 runloop 就建好并上屏，点击时窗口已在场。
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOSLauncherView *strongLauncher = weakLauncher;
        if (!strongLauncher || !strongLauncher.isViewLoaded) return;
        [self prewarmLaunchCoverWindowForLauncher:strongLauncher attempts:6];
    });
    // 0.30s 预热点只保留各应用启动图缓存预热。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSLauncherView *strongLauncher = weakLauncher;
        if (!strongLauncher || !strongLauncher.isViewLoaded || !strongLauncher.view.window) return;
        [self prewarmLaunchImagesForLauncher:strongLauncher];
    });
    // v1.0.204：桌面空闲 1.0s 后预热高清图标服务（只装一次 swizzle，不碰图标就像原样）。
    static BOOL highResIconWarmupScheduled = NO;
    if (!highResIconWarmupScheduled) {
        highResIconWarmupScheduled = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LCOSLauncherView *strongLauncher = weakLauncher;
            if (!strongLauncher || !strongLauncher.isViewLoaded) return;
            LCOSAppModel *firstApp = strongLauncher.grid.allApps.firstObject;
            [LCOSHighResIcon warmUpWithBundlePath:firstApp.bundlePath];
        });
    }
}

+ (void)prewarmLaunchCoverWindowForLauncher:(LCOSLauncherView *)launcher attempts:(NSInteger)attempts {
    if (!launcher || !launcher.isViewLoaded) return;
    if (launcher.view.window) {
        if ([LCOSLaunchCoverWindow prewarmForLauncher:launcher]) return;
    }
    if (attempts <= 0) return;
    __weak LCOSLauncherView *weakLauncher = launcher;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSLauncherView *next = weakLauncher;
        if (!next || !next.isViewLoaded) return;
        [self prewarmLaunchCoverWindowForLauncher:next attempts:attempts - 1];
    });
}

+ (void)prewarmLaunchImagesForLauncher:(LCOSLauncherView *)launcher {
    LCOSGrid *grid = launcher.grid;
    if (!grid) return;
    if (LCOSPrewarmImagesRunning && LCOSPrewarmedGrid == grid) return;
    LCOSPrewarmedGrid = grid;
    LCOSPrewarmImagesRunning = YES;
    NSUInteger generation = ++LCOSPrewarmImagesGeneration;
    [self prewarmLaunchImages:grid.allApps index:0 generation:generation];
}

+ (void)prewarmLaunchImages:(NSArray<LCOSAppModel *> *)apps index:(NSUInteger)index generation:(NSUInteger)generation {
    if (generation != LCOSPrewarmImagesGeneration) return;
    if (LCOSLaunchVisualsDisabled) {
        LCOSPrewarmImagesRunning = NO;
        return;
    }
    if ([self pendingVirtualLaunchActive]) {
        // 正在启动：不抢主线程渲染别的应用启动图，稍后再接着预跑。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self prewarmLaunchImages:apps index:index generation:generation];
        });
        return;
    }
    while (index < apps.count && [apps[index] cachedLaunchImage]) index += 1;
    if (index >= apps.count) {
        LCOSPrewarmImagesRunning = NO;
        return;
    }
    LCOSAppModel *app = apps[index];
    (void)[app launchImage];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.07 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self prewarmLaunchImages:apps index:index + 1 generation:generation];
    });
}

@end
