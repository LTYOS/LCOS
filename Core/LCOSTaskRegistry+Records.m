#import "LCOSTaskRegistry+Private.h"
#import "LCOSLogManager.h"
#import <objc/message.h>

static Class LCOSDockManagerClass(void) {
    return NSClassFromString(@"MultitaskDockManager") ?: NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager");
}

@interface UIViewController (LCOSTaskLifecycle)
- (BOOL)isAppTerminationRequested;
- (id)appSceneVC;
@end

@implementation LCOSTaskRegistry (Records)

- (LCOSTaskRecord *)recordForTask:(UIView *)view {
    for (LCOSTaskRecord *record in self.records) {
        if (record.view == view) return record;
    }
    return nil;
}

- (void)unregisterTaskWithUUID:(NSString *)uuid {
    if (![uuid isKindOfClass:NSString.class]) return;
    for (LCOSTaskRecord *record in [self.records copy]) {
        if ([record.uuid isEqualToString:uuid]) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: explicit host removal %@", uuid]];
            [self unregisterTask:record.view];
        }
    }
}

- (void)unregisterTaskWithController:(UIViewController *)controller {
    if (!controller) return;
    for (LCOSTaskRecord *record in [self.records copy]) {
        if (record.controller == controller) {
            BOOL running = NO;
            if ([controller respondsToSelector:@selector(appSceneVC)]) {
                id scene = ((id (*)(id, SEL))objc_msgSend)(controller, @selector(appSceneVC));
                SEL runningSelector = NSSelectorFromString(@"isAppRunning");
                if ([scene respondsToSelector:runningSelector]) running = ((BOOL (*)(id, SEL))objc_msgSend)(scene, runningSelector);
            }
            if ([controller respondsToSelector:@selector(isAppTerminationRequested)] && !controller.isAppTerminationRequested && running) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: unexpected termination screen retained UUID=%@", record.uuid ?: @"pending"]];
                continue;
            }
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: verified exit callback UUID=%@", record.uuid ?: @"pending"]];
            [self unregisterTask:record.view];
        }
    }
}

- (void)unregisterTask:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (record) [self.records removeObject:record];
    [self.pendingPresentations removeObjectForKey:[self pendingKeyForTask:view]];
    if (self.activeNativeTask == view) self.activeNativeTask = nil;
    if (self.activeLCOSTask == view) self.activeLCOSTask = nil;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: task removed"];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCOSTaskDidExitNotification" object:view];
}

- (NSArray<UIView *> *)runningTasksFromLCOS:(BOOL)fromLCOS {
    NSMutableArray<UIView *> *tasks = [NSMutableArray array];
    NSUInteger retained = 0;
    for (LCOSTaskRecord *record in [self.records copy]) {
        if (record.fromLCOS != fromLCOS) continue;
        retained++;
        UIView *view = record.view;
        if (!view) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: view unavailable, record retained UUID=%@", record.uuid ?: @"pending"]];
            continue;
        }
        if (!record.controller) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: controller unavailable, record retained"];
            continue;
        }
        if ([self isRunning:view]) [tasks addObject:view];
        else [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: not running yet, record retained UUID=%@", record.uuid ?: @"pending"]];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: query %@ retained=%lu running=%lu", fromLCOS ? @"LCOSShell" : @"NativeShell", (unsigned long)retained, (unsigned long)tasks.count]];
    return tasks;
}

- (UIView *)activeTaskFromLCOS:(BOOL)fromLCOS {
    UIView *view = fromLCOS ? self.activeLCOSTask : self.activeNativeTask;
    return [self isRunning:view] ? view : nil;
}

- (void)activateTask:(UIView *)view fromLCOS:(BOOL)fromLCOS {
    if (fromLCOS) self.activeLCOSTask = view;
    else self.activeNativeTask = view;
    for (UIView *other in [self runningTasksFromLCOS:fromLCOS]) {
        if (other != view) { other.hidden = YES; other.alpha = 0; }
    }
}

- (BOOL)hasRunningTaskWithUUID:(NSString *)uuid {
    for (LCOSTaskRecord *record in self.records) {
        if ([record.uuid isEqualToString:uuid] && record.view && [self isRunning:record.view]) return YES;
    }
    return NO;
}

- (BOOL)activateTaskWithUUID:(NSString *)uuid fromLCOS:(BOOL)fromLCOS {
    if (![uuid isKindOfClass:NSString.class]) return NO;
    LCOSTaskRecord *record = nil;
    for (LCOSTaskRecord *candidate in self.records) {
        if ([candidate.uuid isEqualToString:uuid] && candidate.view) { record = candidate; break; }
    }
    if (!record) return NO;
    Class dock = LCOSDockManagerClass();
    SEL sharedSelector = NSSelectorFromString(@"shared");
    SEL frontSelector = NSSelectorFromString(@"bringMultitaskViewToFrontWithUuid:");
    if (![dock respondsToSelector:sharedSelector] || ![dock instancesRespondToSelector:frontSelector]) return NO;
    id manager = ((id (*)(id, SEL))objc_msgSend)(dock, sharedSelector);
    BOOL accepted = manager && ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(manager, frontSelector, uuid);
    if (!accepted) return NO;
    record.fromLCOS = fromLCOS;
    [self presentTaskWhenReady:record.view fromLCOS:fromLCOS attempt:0];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: host foreground requested UUID=%@", uuid]];
    return YES;
}

- (BOOL)closeTask:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    id controller = record.controller ?: [self controllerForTask:view];
    SEL close = NSSelectorFromString(@"closeWindow");
    if (![controller respondsToSelector:close]) return NO;
    // A card swipe is an explicit quit. Keep the card and its placement until
    // the host's real exit callback removes the task record.
    ((void (*)(id, SEL))objc_msgSend)(controller, close);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: host close requested UUID=%@", record.uuid ?: @"pending"]];
    return YES;
}

- (BOOL)hasRunningTasksFromLCOS:(BOOL)fromLCOS {
    return [self runningTasksFromLCOS:fromLCOS].count > 0;
}

@end
