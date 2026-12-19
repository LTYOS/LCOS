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
+ (void)prewarmLaunchImagesForLauncher:(LCOSLauncherView *)launcher;
+ (void)prewarmLaunchImages:(NSArray<LCOSAppModel *> *)apps index:(NSUInteger)index generation:(NSUInteger)generation;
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

#pragma mark - 打开应用的占位卡

// 点击那一刻起播的卡由 **CA 关键帧**驱动（不是显示链接）：
//   1. 主线程在宿主开窗上被占住 170–260ms，显示链接那段一帧都不走；
//   2. 卡的几何是固定的：客进程窗口比例 440×956、圆角恒为 62，整段只做**等比缩放**
//      ——圆心 = 图标中心，从图标大小（≈0.156）缩到最小卡片（0.25）再放大到全屏。
//      所以既不用插值宽高，也不用插值圆角，落地那一帧正好和客进程窗口重合。
//   3. 整段一条曲线 0.34 秒（easeInOutCubic）：图标大小 → 最小卡片 → 全屏，
//      alpha 挂在行程上（起点 0，到最小卡片正好 1）。CA 的 beginTime 推到提交后
//      FirstFrameDelay（0.05 秒），第一个可见帧才是"从图标大小起跑"。和回桌面
//      （LCOSShellController+Edge.m -finishTransitionHome:）就是同一条轴、方向相反。
// 关键帧与卡底淡入都在 LCOSLaunchCurtain 里；这里只负责起播与交接。
// 时长、最小卡片、淡入段都在 UI/LCOSLaunchTimeline.h：出场卡、卡底淡入、热启动画面、
// 回桌面落地只认那一个真源。这里只留采样密度。
static const NSInteger kLCOSCurtainSteps = 30;   // 11ms 一个采样，比 120Hz 还密

@interface LCOSLaunchCurtainDriver : NSObject
@property (nonatomic, strong, nullable) LCOSLaunchCurtain *curtain;
@property (nonatomic, assign) CGPoint fromCenter;
@property (nonatomic, assign) CGFloat fromScale;
@property (nonatomic, assign) CGPoint toCenter;
/// 起播时刻。0 = 卡建好了但还没起播（正常路径上起播和建卡在同一个 runloop，
/// 只有建卡之后、起播之前就被壳接管过的那一帧会是 0）。交接时按它算进度。
@property (nonatomic, assign) CFTimeInterval startedAt;
+ (instancetype)sharedDriver;
/// 建好卡、摆到图标位，但不动它：这一刻屏幕上应该还是桌面自己的图标。
- (void)prepareWithCurtain:(LCOSLaunchCurtain *)curtain
                fromCenter:(CGPoint)fromCenter
                 fromScale:(CGFloat)fromScale
                  toCenter:(CGPoint)toCenter;
/// 真正起播（点击那一刻）。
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
                                  duration:LCOSLaunchTimelineTotalDuration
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
    // 冷启动：卡必须挂在独立的开场覆盖层里，绝不落回宿主主窗口 root。
    // 热启动仍是透明卡，继续走原来的宿主挂载路径。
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
        // 桌面在宿主窗口，冷启动卡在独立覆盖层窗口：经屏幕坐标换算。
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
    // 卡底先归零：这一刻屏幕上还是桌面自己的图标，卡上屏时是透明的，不会先闪一块黑。
    [curtain prepareForTapReveal];
    // 起播（-kickoffLaunchVisuals）就在同一个 runloop 的下一句，
    // 这一帧永远不会被提交。
    curtain.alpha = 0.0;
    LCOSLaunchStepMark(2);
    [curtain layoutIfNeeded];
    if (opaqueBase) {
        [cover attachCurtain:curtain];
    } else {
        [curtain mountInContainer:container];
    }
    [[LCOSLaunchCurtainDriver sharedDriver] prepareWithCurtain:curtain
                                                  fromCenter:fromCenter
                                                   fromScale:fromScale
                                                    toCenter:toCenter];
    LCOSLaunchStepClear();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain prepared base=%@ from=%@ scale=%.3f cover=%d",
        baseImage ? @"launch" : (opaqueBase ? @"black" : @"live"),
        NSStringFromCGPoint(fromCenter), fromScale, cover ? 1 : 0]];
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

// 点击那一刻就起播：卡出现在图标位、CA 关键帧开跑、卡底淡入、桌面页同时收缩失焦。
// v1.0.176–178 是"点击那一刻建卡（alpha=0）→ 70ms 后按压反馈走完再起播"。真机上
// 热启动整条链（点击 → 启动请求 → 宿主回调 → presentTask）在同一个 runloop 里跑完，
// 那 70ms 块跑到时桌面早让给应用了，于是判"已让位"把卡撤掉——热启动一帧卡都没有。
// 现在起播不再等任何人（卡里没有图标，第一帧就是透明的卡底，见
// LCOSLaunchCurtain -prepareForTapReveal），也就不会再有"起播块被跳过"这条路。
+ (BOOL)kickoffLaunchVisuals {
    CFTimeInterval kickoff = CACurrentMediaTime();
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    if (!curtain) {
        // 安全模式下根本没建卡；其余情况是这一次点击压根没建卡（无 override 窗口等）。
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: kickoff without a curtain (no card for this launch)"];
        return NO;
    }
    LCOSLaunchStepMark(3);
    curtain.alpha = 1.0;
    [driver start];
    LCOSLaunchStepClear();
    LCOSLaunchStepMark(4);
    [curtain fadeBaseInAlongScaleCurve];
    [self beginDesktopHandoffVisuals];
    LCOSLaunchStepClear();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain up base=%@ start=%.3f/%.2f min=%.2f total=%.2fs fill=%.0fms t=%.3f",
        curtain.opaqueBase ? @"opaque" : @"live",
        driver.fromScale, LCOSLaunchTimelineStartAlpha,
        LCOSLaunchTimelineMinCardScale, LCOSLaunchTimelineTotalDuration,
        LCOSLaunchTimelineFirstFrameDelay * 1000.0, CACurrentMediaTime()]];
    // 把这一帧真正提交给渲染服务器。
    // 点击之后同一个 runloop 里紧接着就是 `[appModel launch]`，它会同步建窗口并占住
    // 主线程 143–167ms；不在这里 flush，卡片的第一个可见帧就会是 93–97%
    // （v1.0.180 真机日志：curtain adopted progress=0.935–0.968），屏幕四周留着一圈
    // 桌面，用户看到的就是"画面边缘闪一下"。flush 之后渲染服务器拿着 CA 关键帧
    // 自己往前走，被占住的只是主线程。
    [CATransaction flush];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: card committed at +%.0fms t=%.3f",
        (CACurrentMediaTime() - kickoff) * 1000.0, CACurrentMediaTime()]];
    return YES;
}

// 桌面页收缩（1.0 → 0.93）+ 整页失焦：打开应用这一侧**只由这里发出**，并且和"卡起播"
// 同一帧、同一条 0.34 秒曲线。回桌面（LCOSShellController+Edge.m
// -finishTransitionHome:）是反向的 0.28 秒一条曲线：实心缩到最小卡片、再缩到图标
// 同时淡到 0，落在 184 的 0.94 倍图标上，真图标从 0.94 长回 1.0。
// 以前这里是缩放 0.29 秒、模糊 0.10 秒：模糊先到位，
// 真机上看到的就是"背景直接模糊、没有边缩放边模糊"。
// 只有第一次调用生效：接管（热启动常见）和起播谁先到都行，后面那个不再重发。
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

// 把卡交给壳。这里只交**时间**：起播到现在交了多少（时间轴时间），绝对锚由壳直接读
// 卡自己的 -animationBeginTime——两边于是有同一个 0 点。
// 这里**不写几何、也不撤关键帧**：卡还在 CA 上按同一条轴走着，交接时就撤帧等于把它
// 冻在交接值上等壳的第一帧。冷启动的第一帧被宿主建窗占住，差 60–70ms 是常态；
// 壳再按自己的第一帧反推基准，模型就整体落后这段差，撤帧那一帧屏幕上就是
// "卡片已经放大到全屏又缩回去"。撤帧 + 写同一格模型必须由壳在第一帧原子完成
//（-[LCOSLaunchCurtain handOverFromAnimationWithScale:center:]）。
// 历史：v1.0.174–178 用 presented 判据 + 摆回图标位重播（第二套时间轴，变形图标闪现）；
// v1.0.184 从壳的第一帧重播 0.34 秒（热启动比冷启动慢一整段）；
// v1.0.185–188 交出"起播到现在"，壳却拿第一帧当基准反推（冷启动落地回退 66ms）。
+ (nullable LCOSLaunchCurtain *)takeLaunchCurtainWithElapsed:(nullable CFTimeInterval *)outElapsed {
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    if (!curtain) {
        if (outElapsed) *outElapsed = 0;
        return nil;
    }
    BOOL started = driver.startedAt > 0;
    CFTimeInterval sinceStart = started ? MAX(0.0, CACurrentMediaTime() - driver.startedAt) : 0;
    // 时间轴时间 = 起播到现在 − FirstFrameDelay：卡的关键帧也要等这 0.05 秒才动，
    // 中间那一段它一直顶着第 0 帧（图标大小、alpha 0）。
    CFTimeInterval elapsed = MAX(0.0, sinceStart - LCOSLaunchTimelineFirstFrameDelay);
    // 卡从此刻起归壳：驱动器只留着起播时间，不再有第二个人碰它。
    curtain.alpha = 1.0;
    [driver stop];
    if (outElapsed) *outElapsed = elapsed;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain adopted started=%d elapsed=%.0fms sinceStart=%.0fms anchor=%.3f t=%.3f",
        started ? 1 : 0, elapsed * 1000.0, sinceStart * 1000.0, curtain.animationBeginTime,
        CACurrentMediaTime()]];
    return curtain;
}

+ (void)cancelLaunchCurtain {
    LCOSLaunchCurtainDriver *driver = [LCOSLaunchCurtainDriver sharedDriver];
    LCOSLaunchCurtain *curtain = driver.curtain;
    [driver stop];
    if (curtain) {
        [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
        [curtain removeFromSuperview];
    }
    // 这一次启动的桌面页收缩到此作废：下一次点击重新发一次。
    LCOSDesktopHandoffStarted = NO;
}

+ (void)prewarmLaunchCoverWithLauncher:(LCOSLauncherView *)launcher {
    if (!launcher || !launcher.isViewLoaded) return;
    __weak LCOSLauncherView *weakLauncher = launcher;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.30 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSLauncherView *strongLauncher = weakLauncher;
        if (!strongLauncher || !strongLauncher.isViewLoaded || !strongLauncher.view.window) return;
        [LCOSLaunchCoverWindow prewarmForLauncher:strongLauncher];
        [self prewarmLaunchImagesForLauncher:strongLauncher];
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
