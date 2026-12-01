#import "LCOSLaunchCoordinator.h"
#import "LCOSAppModel.h"
#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import <objc/message.h>

@implementation LCOSLaunchCoordinator

+ (void)launchApp:(LCOSAppModel *)app {
    if (![app prepareLaunch]) return;
    NSString *uuid = app.containerFolderName;
    BOOL fromLCOS = app.launchFromLCOSDesktop;
    BOOL multitask = [self shouldUseMultitask:app];
    BOOL shouldTrackVirtualLaunch = multitask && fromLCOS;
    if (uuid.length > 0 && [[LCOSTaskRegistry shared] hasRunningTaskWithUUID:uuid] && multitask) {
        if ([[LCOSTaskRegistry shared] activateTaskWithUUID:uuid fromLCOS:fromLCOS]) {
            [app finishLaunch];
            return;
        }
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: existing task foreground unavailable, retaining real task"];
        [app finishLaunch];
        return;
    }

    NSURLComponents *components = [NSURLComponents componentsWithURL:app.launchURL resolvingAgainstBaseURL:NO];
    components.scheme = [self hostURLScheme];
    NSURL *url = components.URL;
    if (!url || (shouldTrackVirtualLaunch && !LCOSRecordLaunchRequest(uuid, fromLCOS))) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: invalid URL or shared state write failed"];
        [app finishLaunch];
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: deep link first %@ UUID=%@ desktop=%d", app.displayName, uuid, fromLCOS]];

    // The host's application-layer deep link reaches LCAppModel.runApp and
    // therefore owns signing, JIT, classic compatibility and multitask choice.
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launch: deep link accepted=%d", success]];
        if (success) {
            if (app.launchFromLCOSDesktop && !multitask) {
                LCOSMarkStandardGuestSession();
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host selected standard mode; session persisted"];
            }
            if (shouldTrackVirtualLaunch) [self watchLaunchCompletion:app uuid:uuid url:url attempt:0];
            else [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host accepted first container creation"];
            return;
        }
        if (!multitask && app.launchFromLCOSDesktop) LCOSMarkStandardGuestSession();
        [self launchWithVerifiedFallback:app uuid:uuid url:url multitask:multitask];
    }];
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
    return [NSUserDefaults.standardUserDefaults boolForKey:@"LCLaunchInMultitaskMode"];
}

+ (void)launchWithVerifiedFallback:(LCOSAppModel *)app uuid:(NSString *)uuid url:(NSURL *)url multitask:(BOOL)multitask {
    if (multitask && uuid.length == 0) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: no pre-existing UUID; private multitask fallback skipped"];
        LCOSClearLaunchRequest();
        [app finishLaunch];
        return;
    }
    NSUserDefaults *defaults = [self hostDefaults];
    [defaults setBool:NO forKey:@"LCOpenSideStore"];
    [defaults removeObjectForKey:@"launchAppUrlScheme"];
    [defaults synchronize];
    if (multitask && uuid.length) {
        Class utils = NSClassFromString(@"LCUtils");
        SEL selector = @selector(launchMultitaskGuestApp:completionHandler:);
        if ([utils respondsToSelector:selector]) {
            LCOSRecordLaunchRequest(uuid, YES);
            [defaults setObject:[@"Applications" stringByAppendingPathComponent:app.bundlePath.lastPathComponent] forKey:@"selected"];
            [defaults setObject:uuid forKey:@"selectedContainer"];
            [defaults synchronize];
            void (*launch)(id, SEL, NSString *, void (^)(NSNumber *, NSError *)) = (void *)objc_msgSend;
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: verified multitask fallback"];
            launch(utils, selector, app.displayName, ^(NSNumber *pid, NSError *error) {
                if (error) {
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launch: multitask failed %@", error.localizedDescription]];
                    LCOSClearLaunchRequest();
                }
                [app finishLaunch];
            });
            return;
        }
    }
    Class sharedUtils = NSClassFromString(@"LCSharedUtils");
    SEL directSelector = @selector(launchToGuestAppWithURL:);
    if ([sharedUtils respondsToSelector:directSelector]) {
        // Persist the standard session before the host deliberately SIGKILLs
        // this process. Its duration is independent of the one-shot TTL.
        if (app.launchFromLCOSDesktop) LCOSMarkStandardGuestSession();
        LCOSRecordLaunchRequest(uuid, app.launchFromLCOSDesktop);
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: standard fallback; process restart expected"];
        BOOL accepted = ((BOOL (*)(id, SEL, NSURL *))objc_msgSend)(sharedUtils, directSelector, url);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launch: standard accepted=%d", accepted]];
        if (!accepted) {
            LCOSClearLaunchRequest();
            LCOSClearStandardGuestSession();
            [defaults removeObjectForKey:@"selected"];
            [defaults removeObjectForKey:@"selectedContainer"];
        }
        [app finishLaunch];
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: no verified host fallback available"];
    LCOSClearLaunchRequest();
    [app finishLaunch];
}

+ (BOOL)hostIsUsingMultitaskContainer:(NSString *)uuid {
    if (!uuid.length) return NO;
    Class manager = NSClassFromString(@"MultitaskManager") ?: NSClassFromString(@"LiveContainerSwiftUI.MultitaskManager");
    SEL selector = NSSelectorFromString(@"isUsingWithContainer:");
    if (![manager respondsToSelector:selector]) return NO;
    return ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(manager, selector, uuid);
}

+ (void)watchLaunchCompletion:(LCOSAppModel *)app uuid:(NSString *)uuid url:(NSURL *)url attempt:(NSUInteger)attempt {
    if ([self hostIsUsingMultitaskContainer:uuid]) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host confirmed multitask container; source retained for callback"];
        [app finishLaunch];
        return;
    }
    if ([[LCOSTaskRegistry shared] hasRunningTaskWithUUID:uuid]) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: real task registered; retaining LCOS source until callback"];
        [app finishLaunch];
        return;
    }
    if (attempt >= 30) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: no real host task confirmation after 15 seconds; host launch retained"];
        [app finishLaunch];
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self watchLaunchCompletion:app uuid:uuid url:url attempt:attempt + 1];
    });
}

+ (NSUserDefaults *)hostDefaults {
    SEL selector = NSSelectorFromString(@"lcUserDefaults");
    if (![NSUserDefaults respondsToSelector:selector]) return NSUserDefaults.standardUserDefaults;
    id defaults = ((id (*)(id, SEL))objc_msgSend)(NSUserDefaults.class, selector);
    return [defaults isKindOfClass:NSUserDefaults.class] ? defaults : NSUserDefaults.standardUserDefaults;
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
