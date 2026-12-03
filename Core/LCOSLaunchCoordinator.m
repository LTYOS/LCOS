#import "LCOSLaunchCoordinator.h"
#import "LCOSAppModel.h"
#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import <objc/message.h>

@implementation LCOSLaunchCoordinator

static LCOSAppModel *LCOSPendingVirtualApp = nil;
static NSString *LCOSPendingVirtualUUID = nil;
static NSUInteger LCOSPendingVirtualGeneration = 0;

+ (void)clearPendingVirtualApp:(LCOSAppModel *)app {
    if (app && LCOSPendingVirtualApp != app) return;
    LCOSPendingVirtualApp = nil;
    LCOSPendingVirtualUUID = nil;
    LCOSPendingVirtualGeneration++;
}

+ (void)showLaunchFailure:(NSString *)message {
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
        [app finishLaunch];
        [self showLaunchFailure:@"LiveContainer 尚未确认应用已启动，请稍后重试；若问题持续，请导出日志。"];
    });
}

+ (void)cancelPendingVirtualLaunch {
    LCOSAppModel *app = LCOSPendingVirtualApp;
    if (!app) return;
    [self clearPendingVirtualApp:app];
    [app finishLaunch];
    [self showLaunchFailure:@"LiveContainer 未能初始化该应用，请检查宿主状态或稍后重试。"];
}

+ (void)completeLaunchIfTaskReady:(UIView *)task {
    LCOSAppModel *app = LCOSPendingVirtualApp;
    if (!app || ![[LCOSTaskRegistry shared] completeVirtualLaunchForTask:task]) return;
    if (LCOSPendingVirtualUUID.length && ![app.containerFolderName isEqualToString:LCOSPendingVirtualUUID]) return;
    [self clearPendingVirtualApp:app];
    [app finishLaunch];
    [LCOSCore.sharedInstance hideLauncher];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: desktop dismissed after verified host presentation"];
}

+ (void)launchApp:(LCOSAppModel *)app {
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
        if ([[LCOSTaskRegistry shared] activateTaskWithUUID:uuid fromLCOS:fromLCOS]) {
            [app finishLaunch];
            [LCOSCore.sharedInstance hideLauncher];
            return;
        }
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: existing task foreground unavailable, retaining real task and desktop"];
        [app finishLaunch];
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
        [self armVirtualLaunchTimeout:app];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: deep link dispatch %@ UUID=%@ desktop=%d", app.displayName, uuid ?: @"host-will-create", fromLCOS]];
    [self logLaunchWindowStateWithReason:@"before dispatch"];
    if (virtualLaunch) [self restoreHostWindowKeyBeforeDispatch];
    [self logLaunchWindowStateWithReason:@"after dispatch preparation"];

    // The host owns signing, JIT, container creation and its final mode choice.
    // URL acceptance is not a launch result; the desktop remains visible until
    // the registry reports a real initialized, presented and running task.
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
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
        }
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host rejected deep link; no private launch fallback"];
        [app finishLaunch];
    }];
}

+ (UIWindow *)keyWindowForLaunch {
    SEL keySelector = NSSelectorFromString(@"keyWindow");
    if (@available(iOS 13.0, *)) {
        UIWindowScene *fallback = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:UIWindowScene.class]) continue;
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            if (!fallback) fallback = windowScene;
            if (windowScene.activationState != UISceneActivationStateForegroundActive) continue;
            if (![windowScene respondsToSelector:keySelector]) continue;
            id window = ((id (*)(id, SEL))objc_msgSend)(windowScene, keySelector);
            if ([window isKindOfClass:UIWindow.class]) return window;
        }
        if (fallback && [fallback respondsToSelector:keySelector]) {
            id window = ((id (*)(id, SEL))objc_msgSend)(fallback, keySelector);
            if ([window isKindOfClass:UIWindow.class]) return window;
        }
        return nil;
    }
    SEL appKeySelector = NSSelectorFromString(@"keyWindow");
    if (![UIApplication.sharedApplication respondsToSelector:appKeySelector]) return nil;
    id window = ((id (*)(id, SEL))objc_msgSend)(UIApplication.sharedApplication, appKeySelector);
    return [window isKindOfClass:UIWindow.class] ? window : nil;
}

+ (void)logLaunchWindowStateWithReason:(NSString *)reason {
    UIWindow *key = [self keyWindowForLaunch];
    UIWindow *overlay = LCOSCore.sharedInstance.overlayWindow;
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: window state %@ key=%@ root=%@ overlayKey=%d hostKey=%d host=%@",
        reason, NSStringFromClass(key.class), NSStringFromClass(key.rootViewController.class),
        overlay.isKeyWindow ? 1 : 0, host.isKeyWindow ? 1 : 0, NSStringFromClass(host.class)]];
}

// LiveContainer's multitask launcher decorates the key window's root controller
// (MultitaskSupport/DecoratedAppSceneViewController). While the LCOS desktop sits
// on a higher-level overlay window it may own key status, so hand key back to the
// host window first and keep the dispatch identical to a native-interface launch.
+ (void)restoreHostWindowKeyBeforeDispatch {
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    UIWindow *key = [self keyWindowForLaunch];
    if (!host || host.isHidden || key == host) return;
    [host makeKeyAndVisible];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host main window restored as key before dispatch"];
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
