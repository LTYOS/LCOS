#import "LCOSTaskRegistry+Private.h"
#import "LCOSLogManager.h"
#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"
#import <objc/runtime.h>
#import <objc/message.h>


static void (*orig_addRunningApp)(id, SEL, NSString *, NSString *, UIView *);
static void (*orig_removeRunningApp)(id, SEL, NSString *);
static void (*orig_appDidExit)(id, SEL, id);
static void LCOSAddRunningApp(id self, SEL _cmd, NSString *name, NSString *uuid, UIView *view);
static void LCOSRemoveRunningApp(id self, SEL _cmd, NSString *uuid);
static void LCOSAppDidExit(id self, SEL _cmd, id scene);
static void (*orig_appDidInitialize)(id, SEL, id, NSError *);
static void (*orig_presenterReady)(id, SEL);
static void LCOSAppDidInitialize(id self, SEL _cmd, id scene, NSError *error);
static void LCOSPresenterReady(id self, SEL _cmd);

@implementation LCOSTaskRegistry

+ (instancetype)shared {
    static LCOSTaskRegistry *registry;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ registry = [[self alloc] init]; });
    return registry;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _records = [NSMutableArray array];
        _pendingPresentations = [NSMutableDictionary dictionary];
        _readyPresenters = [NSMutableSet set];
        [self installHooksIfPossible];
    }
    return self;
}

static Class LCOSSwiftClass(NSString *name) {
    return NSClassFromString(name) ?: NSClassFromString([@"LiveContainerSwiftUI." stringByAppendingString:name]);
}

- (void)installHooksIfPossible {
    if (self.hooksInstalled || !NSThread.isMainThread) return;
    Class dock = LCOSSwiftClass(@"MultitaskDockManager");
    if (!dock) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installHooksIfPossible];
        });
        return;
    }
    @try {
        Class decorated = LCOSSwiftClass(@"DecoratedAppSceneViewController");
        Class scene = LCOSSwiftClass(@"AppSceneViewController");
        if (!decorated || !scene) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: lifecycle classes unavailable; hooks not installed"];
            return;
        }
        Method add = class_getInstanceMethod(dock, @selector(addRunningApp:appUUID:view:));
        Method remove = class_getInstanceMethod(dock, @selector(removeRunningApp:));
        Method exit = class_getInstanceMethod(decorated, @selector(appSceneVCAppDidExit:));
        Method initialized = class_getInstanceMethod(decorated, @selector(appSceneVC:didInitializeWithError:));
        Method presenter = class_getInstanceMethod(scene, @selector(setUpAppPresenter));
        BOOL compatible = add && remove && exit && initialized && presenter &&
            ![LCOSTaskRegistry instancesRespondToSelector:@selector(lcosTaskRegistryLifecycleMarker)];
        if (!compatible) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: lifecycle interfaces unavailable; hooks not installed"];
            return;
        }
        struct { Method method; IMP replacement; IMP *original; NSInteger arguments; } hooks[] = {
            { add, (IMP)LCOSAddRunningApp, (IMP *)&orig_addRunningApp, 5 },
            { remove, (IMP)LCOSRemoveRunningApp, (IMP *)&orig_removeRunningApp, 3 },
            { exit, (IMP)LCOSAppDidExit, (IMP *)&orig_appDidExit, 3 },
            { initialized, (IMP)LCOSAppDidInitialize, (IMP *)&orig_appDidInitialize, 4 },
            { presenter, (IMP)LCOSPresenterReady, (IMP *)&orig_presenterReady, 2 },
        };
        for (NSUInteger index = 0; index < sizeof(hooks) / sizeof(hooks[0]); index++) {
            NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(hooks[index].method)];
            if (signature.numberOfArguments != hooks[index].arguments || signature.methodReturnType[0] != 'v') {
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: lifecycle signature mismatch; hooks not installed"];
                return;
            }
        }
        for (NSUInteger index = 0; index < sizeof(hooks) / sizeof(hooks[0]); index++) {
            *hooks[index].original = method_getImplementation(hooks[index].method);
            method_setImplementation(hooks[index].method, hooks[index].replacement);
        }
        self.hooksInstalled = YES;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: verified lifecycle hooks installed"];
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: hook setup skipped: %@", exception.name]];
    }
}

static void LCOSAddRunningApp(id self, SEL _cmd, NSString *name, NSString *uuid, UIView *view) {
    if (orig_addRunningApp) orig_addRunningApp(self, _cmd, name, uuid, view);
    if (![view isKindOfClass:UIView.class]) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: host callback %@", view.class]];
    Class core = NSClassFromString(@"LCOSCore");
    id shared = ((id (*)(id, SEL))objc_msgSend)(core, @selector(sharedInstance));
    if (![shared isKindOfClass:core]) return;
    BOOL sharedSource = LCOSConsumeLaunchSource(uuid).boolValue;
    if (!sharedSource && LCOSPeekLaunchRequest(uuid)) LCOSRecordLaunchRequest(uuid, YES);
    BOOL fromLCOS = sharedSource || LCOSPeekLaunchRequest(uuid);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LCOSLaunchFromDesktop"];
    if (fromLCOS) LCOSClearStandardGuestSession();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: launch source=%@ shared=%@", fromLCOS ? @"LCOSShell" : @"NativeShell", sharedSource ? @"lcos" : @"none"]];
    [[LCOSTaskRegistry shared] registerTask:view fromLCOS:fromLCOS];
}

static void LCOSRemoveRunningApp(id self, SEL _cmd, NSString *uuid) {
    if (orig_removeRunningApp) orig_removeRunningApp(self, _cmd, uuid);
    [[LCOSTaskRegistry shared] unregisterTaskWithUUID:uuid];
}

static void LCOSAppDidExit(id self, SEL _cmd, id scene) {
    [[LCOSTaskRegistry shared] unregisterTaskWithController:self];
    if (orig_appDidExit) orig_appDidExit(self, _cmd, scene);
}

static void LCOSAppDidInitialize(id self, SEL _cmd, id scene, NSError *error) {
    if (orig_appDidInitialize) orig_appDidInitialize(self, _cmd, scene, error);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCOSTaskRegistry shared] taskDidFinishInitialization:self error:error];
    });
}

static void LCOSPresenterReady(id self, SEL _cmd) {
    if (orig_presenterReady) orig_presenterReady(self, _cmd);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCOSTaskRegistry shared] taskPresenterDidBecomeReady:self];
    });
}

- (id)controllerForTask:(UIView *)view {
    if (![view isKindOfClass:UIView.class]) return nil;
    LCOSTaskRecord *record = [self recordForTask:view];
    if (record.controller) return record.controller;
    Class decorated = NSClassFromString(@"DecoratedAppSceneViewController");
    SEL delegate = NSSelectorFromString(@"_viewDelegate");
    if ([view respondsToSelector:delegate]) {
        id controller = ((id (*)(id, SEL))objc_msgSend)(view, delegate);
        if (controller && (!decorated || [controller isKindOfClass:decorated])) return controller;
    }
    for (UIResponder *responder = view.nextResponder; responder; responder = responder.nextResponder) {
        if ([responder isKindOfClass:UIViewController.class] &&
            [responder respondsToSelector:NSSelectorFromString(@"appSceneVC")] &&
            (!decorated || [responder isKindOfClass:decorated])) return responder;
    }
    return nil;
}

- (id)sceneForRecord:(LCOSTaskRecord *)record {
    UIViewController *controller = record.controller;
    SEL sceneSelector = NSSelectorFromString(@"appSceneVC");
    if (![controller respondsToSelector:sceneSelector]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)(controller, sceneSelector);
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: scene temporarily unavailable %@", record.uuid ?: @"pending"]];
        return nil;
    }
}

- (BOOL)isRunning:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record) return NO;
    id scene = [self sceneForRecord:record];
    SEL running = NSSelectorFromString(@"isAppRunning");
    if (![scene respondsToSelector:running]) return NO;
    @try {
        return ((BOOL (*)(id, SEL))objc_msgSend)(scene, running);
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Task: running check unavailable %@", record.uuid ?: @"pending"]];
        return NO;
    }
}

- (BOOL)isTaskRunning:(UIView *)view {
    return [self isRunning:view];
}

- (BOOL)registerTask:(UIView *)view fromLCOS:(BOOL)fromLCOS {
    if (![view isKindOfClass:UIView.class]) return NO;
    id controller = [self controllerForTask:view];
    if (!controller) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Task: rejected %@, no DecoratedAppSceneViewController", view.class]];
        return NO;
    }
    LCOSTaskRecord *existing = nil;
    for (LCOSTaskRecord *record in self.records) {
        if (record.view == view) { existing = record; break; }
    }
    if (!existing) {
        existing = [[LCOSTaskRecord alloc] init];
        existing.view = view;
        existing.fromLCOS = fromLCOS;
        [self.records addObject:existing];
    }
    existing.controller = controller;
    SEL uuidSelector = NSSelectorFromString(@"dataUUID");
    if ([controller respondsToSelector:uuidSelector]) {
        @try {
            id uuid = ((id (*)(id, SEL))objc_msgSend)(controller, uuidSelector);
            if ([uuid isKindOfClass:NSString.class]) existing.uuid = uuid;
        } @catch (NSException *exception) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Task: UUID temporarily unavailable"];
        }
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: verified %@ controller=%@ UUID=%@ in %@", view.class, [controller class],
        existing.uuid ?: @"pending", fromLCOS ? @"LCOSShell" : @"NativeShell"]];
    [self registerTask:view fromLCOS:fromLCOS lifecycleReady:NO];
    return YES;
}

- (void)registerTask:(UIView *)view fromLCOS:(BOOL)fromLCOS lifecycleReady:(BOOL)lifecycleReady {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record) return;
    record.fromLCOS = fromLCOS;
    NSValue *key = [self pendingKeyForTask:view];
    if (lifecycleReady) self.pendingPresentations[key] = @YES;
    [self presentTaskIfReady:view];
}

- (BOOL)hasLifecycleRegistration:(UIView *)view {
    return self.pendingPresentations[[self pendingKeyForTask:view]].boolValue;
}

- (void)taskDidFinishInitialization:(UIViewController *)controller error:(NSError *)error {
    for (LCOSTaskRecord *record in [self.records copy]) {
        if (record.controller != controller) continue;
        if (error) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Task: host initialization failed UUID=%@ error=%@",
                record.uuid ?: @"pending", error.localizedDescription ?: @"unknown"]];
            [self.pendingPresentations removeObjectForKey:[self pendingKeyForTask:record.view]];
            if (record.fromLCOS && record.uuid.length) {
                LCOSClearLaunchRequest();
                [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: real host task initialization failed; source request cleared"];
            }
            continue;
        }
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Task: host initialization ready UUID=%@ running=%d",
            record.uuid ?: @"pending", [self isRunning:record.view]]];
        [self registerTask:record.view fromLCOS:record.fromLCOS lifecycleReady:YES];
        return;
    }
}

- (void)taskPresenterDidBecomeReady:(id)scene {
    for (LCOSTaskRecord *record in [self.records copy]) {
        if ([self sceneForRecord:record] != scene) continue;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Task: presenter ready UUID=%@", record.uuid ?: @"pending"]];
        [self.readyPresenters addObject:[self pendingKeyForTask:record.view]];
        [self presentTaskIfReady:record.view];
        return;
    }
}

- (void)presentTaskWhenReady:(UIView *)view fromLCOS:(BOOL)fromLCOS {
    [self registerTask:view fromLCOS:fromLCOS lifecycleReady:NO];
    LCOSTaskRecord *record = [self recordForTask:view];
    if (record && [self isRunning:view] && view.superview) [self presentTaskIfReady:view];
}

- (void)presentTaskIfReady:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record || ![self hasLifecycleRegistration:view] || ![self.readyPresenters containsObject:[self pendingKeyForTask:view]]) return;
    Class core = NSClassFromString(@"LCOSCore");
    id shared = ((id (*)(id, SEL))objc_msgSend)(core, @selector(sharedInstance));
    if (!core || ![shared isKindOfClass:core]) return;
    NSString *shellName = record.fromLCOS ? @"lcosShell" : @"nativeShell";
    id shell = ((id (*)(id, SEL))objc_msgSend)(shared, NSSelectorFromString(shellName));
    if (![shell respondsToSelector:@selector(presentTask:)]) return;
    if (![self isRunning:view] || !view.superview) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: activating verified task UUID=%@ shell=%@",
        record.uuid ?: @"pending", record.fromLCOS ? @"LCOSShell" : @"NativeShell"]];
    ((void (*)(id, SEL, UIView *))objc_msgSend)(shell, @selector(presentTask:), view);
}

- (NSValue *)pendingKeyForTask:(UIView *)view {
    return [NSValue valueWithNonretainedObject:view];
}










@end
