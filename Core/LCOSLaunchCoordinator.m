#import "LCOSLaunchCoordinator.h"
#import "LCOSAppModel.h"
#import "LCOSLaunchBridge.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLogManager.h"
#import <objc/message.h>

@implementation LCOSLaunchCoordinator

+ (void)launchApp:(LCOSAppModel *)app {
    if (![app prepareLaunch]) return;
    NSString *uuid = app.containerFolderName;
    BOOL fromLCOS = app.launchFromLCOSDesktop;
    if (uuid.length > 0 && [[LCOSTaskRegistry shared] activateTaskWithUUID:uuid fromLCOS:fromLCOS]) {
        [app finishLaunch];
        return;
    }

    NSURLComponents *components = [NSURLComponents componentsWithURL:app.launchURL
                                              resolvingAgainstBaseURL:NO];
    if (!components) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: invalid URL"];
        [app finishLaunch];
        return;
    }
    NSString *scheme = [self hostURLScheme];
    if (scheme.length == 0) {
        [app finishLaunch];
        return;
    }
    components.scheme = scheme;
    NSURL *url = components.URL;
    if (!url) {
        [app finishLaunch];
        return;
    }
    LCOSRecordLaunchSource(uuid, fromLCOS);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: launching %@ UUID=%@ desktop=%d", app.displayName, uuid, fromLCOS]];

    // Virtual-window launches must use the real host multitask implementation.
    // Never substitute the classic launch API or move another Scene's view.
    if (fromLCOS && uuid.length > 0) {
        Class utils = NSClassFromString(@"LCUtils");
        SEL selector = @selector(launchMultitaskGuestApp:completionHandler:);
        if ([utils respondsToSelector:selector]) {
            NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
            [defaults setObject:[@"Applications" stringByAppendingPathComponent:app.bundlePath.lastPathComponent] forKey:@"selected"];
            [defaults setObject:uuid forKey:@"selectedContainer"];
            [defaults setBool:NO forKey:@"LCOpenSideStore"];
            [defaults removeObjectForKey:@"launchAppUrlScheme"];
            void (*launch)(id, SEL, NSString *, void (^)(NSNumber *, NSError *)) = (void *)objc_msgSend;
            launch(utils, selector, app.displayName, ^(NSNumber *pid, NSError *error) {
                if (error) {
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"LCOS Launch: multitask failed %@", error.localizedDescription]];
                    [LCOSConsumeLaunchSource(uuid)];
                }
                [app finishLaunch];
            });
            return;
        }
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host multitask API unavailable"];
        [LCOSConsumeLaunchSource(uuid)];
        [app finishLaunch];
        return;
    }

    Class sharedUtils = NSClassFromString(@"LCSharedUtils");
    SEL directSelector = @selector(launchToGuestAppWithURL:);
    if ([sharedUtils respondsToSelector:directSelector]) {
        NSUserDefaults *defaults = [self hostDefaults];
        [defaults setBool:NO forKey:@"LCOpenSideStore"];
        [defaults removeObjectForKey:@"launchAppUrlScheme"];
        BOOL accepted = ((BOOL (*)(id, SEL, NSURL *))objc_msgSend)(sharedUtils, directSelector, url);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: standard accepted=%d", accepted]];
        if (!accepted) {
            [LCOSConsumeLaunchSource(uuid)];
            [defaults removeObjectForKey:@"selected"];
            [defaults removeObjectForKey:@"selectedContainer"];
        }
        [app finishLaunch];
        return;
    }

    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL success) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: deep link accepted=%d", success]];
        if (!success) [LCOSConsumeLaunchSource(uuid)];
        [app finishLaunch];
    }];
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
