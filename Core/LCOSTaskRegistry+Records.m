#import "LCOSTaskRegistry+Private.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSLaunchBridge.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import <objc/message.h>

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
    [[LCOSVirtualWindowCoordinator shared] taskDidExit:view];
    [self.pendingPresentations removeObjectForKey:[self pendingKeyForTask:view]];
    [self.readyPresenters removeObject:[self pendingKeyForTask:view]];
    if (self.activeNativeTask == view) self.activeNativeTask = nil;
    if (self.activeLCOSTask == view) self.activeLCOSTask = nil;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: task removed"];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LCOSTaskDidExitNotification" object:view];
}

- (NSArray<UIView *> *)runningTasksFromLCOS:(BOOL)fromLCOS {
    NSMutableArray<UIView *> *tasks = [NSMutableArray array];
    for (LCOSTaskRecord *record in [self.records copy]) {
        if (record.fromLCOS != fromLCOS) continue;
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
    return tasks;
}

- (UIView *)activeTaskFromLCOS:(BOOL)fromLCOS {
    UIView *view = fromLCOS ? self.activeLCOSTask : self.activeNativeTask;
    return [self isRunning:view] ? view : nil;
}

- (void)activateTask:(UIView *)view fromLCOS:(BOOL)fromLCOS {
    if (fromLCOS) {
        if (![[LCOSVirtualWindowCoordinator shared] activateTask:view controller:[self controllerForTask:view] fromLCOS:YES]) return;
    }
    [self recordTaskActivation:view fromLCOS:fromLCOS];
}

// 只登记"这个任务现在是活动任务"：活动指针、最近使用顺序、把其它任务藏起来。
// 不碰宿主的窗口（协调器那一段）。presentTask 走到这里时，宿主的激活通常已经由
// -presentTaskIfReady: 做过了——那时候再调一次协调器，一次打开就会跑两遍
// activateTask（46 条 fullscreen re-asserted / chrome re-asserted 就是这么来的）。
- (void)recordTaskActivation:(UIView *)view fromLCOS:(BOOL)fromLCOS {
    if (!view) return;
    if (fromLCOS) self.activeLCOSTask = view;
    else self.activeNativeTask = view;
    // 最近使用顺序：每次激活都把记录移到末尾，后台卡片因此能区分"当前应用"
    // 和"上一个应用"。注册顺序只代表启动顺序，不能当使用顺序用。
    [self touchRecencyForTask:view];
    for (UIView *other in [self runningTasksFromLCOS:fromLCOS]) {
        if (other != view) { other.hidden = YES; other.alpha = 0; }
    }
}

- (void)touchRecencyForTask:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record) return;
    [self.records removeObject:record];
    [self.records addObject:record];
}

- (NSArray<UIView *> *)tasksByRecencyFromLCOS:(BOOL)fromLCOS {
    return [self runningTasksFromLCOS:fromLCOS];
}

- (BOOL)hasRunningTaskWithUUID:(NSString *)uuid {
    for (LCOSTaskRecord *record in self.records) {
        if ([record.uuid isEqualToString:uuid] && record.view && [self isRunning:record.view]) return YES;
    }
    return NO;
}

- (BOOL)hasPendingVirtualLaunchForBundleName:(NSString *)bundleName {
    return LCOSBundleNamesEqual(self.pendingVirtualBundleName, bundleName);
}

- (NSString *)runningTaskUUIDForBundleName:(NSString *)bundleName {
    NSString *target = LCOSNormalizedBundleName(bundleName);
    if (!target.length) return nil;
    for (LCOSTaskRecord *record in self.records) {
        UIView *view = record.view;
        if (!view || ![self isRunning:view] || !record.uuid.length) continue;
        NSMutableArray<NSString *> *candidates = [NSMutableArray array];
        id controller = record.controller ?: [self controllerForTask:view];
        if ([controller isKindOfClass:UIViewController.class] &&
            [controller respondsToSelector:NSSelectorFromString(@"appSceneVC")]) {
            @try {
                id scene = ((id (*)(id, SEL))objc_msgSend)(controller, NSSelectorFromString(@"appSceneVC"));
                SEL bundleSelector = NSSelectorFromString(@"bundleId");
                if ([scene respondsToSelector:bundleSelector]) {
                    id value = ((id (*)(id, SEL))objc_msgSend)(scene, bundleSelector);
                    if ([value isKindOfClass:NSString.class] && [value length]) [candidates addObject:value];
                }
            } @catch (NSException *exception) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS Task: bundle lookup scene unavailable UUID=%@ error=%@ t=%.3f",
                    record.uuid ?: @"pending", exception.name ?: @"unknown", CACurrentMediaTime()]];
            }
        }
        if (record.appModel.bundlePath.lastPathComponent.length) {
            [candidates addObject:record.appModel.bundlePath.lastPathComponent];
        }
        for (NSString *candidate in candidates) {
            if (LCOSBundleNamesEqual(candidate, target)) return record.uuid;
        }
    }
    return nil;
}

- (BOOL)activateTaskWithUUID:(NSString *)uuid fromLCOS:(BOOL)fromLCOS {
    if (![uuid isKindOfClass:NSString.class] || !uuid.length) return NO;
    LCOSTaskRecord *record = nil;
    for (LCOSTaskRecord *candidate in self.records) {
        if ([candidate.uuid isEqualToString:uuid] && candidate.view) { record = candidate; break; }
    }
    if (!record || ![self isRunning:record.view] || !record.view.superview) return NO;
    // The host's Swift bringMultitaskViewToFront method is not Objective-C
    // exposed. Reuse the verified real view instead of guessing a selector,
    // creating another task, or changing the host's window ordering.
    // Ownership never changes for an already registered UUID. Going through
    // the real foreground path also applies LCOS chrome before activation.
    [self presentTaskWhenReady:record.view fromLCOS:fromLCOS];
    BOOL activated = [self activeTaskFromLCOS:fromLCOS] == record.view;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: real view foreground UUID=%@ activated=%d", uuid, activated]];
    return activated;
}

- (BOOL)closeTask:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    id controller = record.controller ?: [self controllerForTask:view];
    SEL close = NSSelectorFromString(@"closeWindow");
    if (![controller respondsToSelector:close]) return NO;
    // 宿主关闭窗口时会播 0.4 秒翻页（appSceneVCAppDidExit 的 CurlUp）。这一层
    // 现在就在桌面之上，先把画面收掉，让动画播在不可见视图上：用户看到的是
    // "卡片直接消失"，跟从桌面退出应用的表现一致。
    UIView *taskView = record.view ?: view;
    [taskView.layer removeAllAnimations];
    taskView.hidden = YES;
    taskView.alpha = 0;
    // A card swipe is an explicit quit. Keep the card and its placement until
    // the host's real exit callback removes the task record.
    ((void (*)(id, SEL))objc_msgSend)(controller, close);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: task hidden before host close UUID=%@", record.uuid ?: @"pending"]];
    __weak UIView *weakTask = taskView;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *task = weakTask;
        if (!task || ![self isTaskRunning:task]) return;
        // 宿主没有确认退出：把画面还给用户，卡片保留，不能留一张永久隐形的应用。
        task.hidden = NO;
        task.alpha = 1;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: close not confirmed, task restored"];
    });
    return YES;
}

- (BOOL)hasRunningTasksFromLCOS:(BOOL)fromLCOS {
    return [self runningTasksFromLCOS:fromLCOS].count > 0;
}

@end
