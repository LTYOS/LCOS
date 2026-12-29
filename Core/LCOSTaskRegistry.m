#import "LCOSTaskRegistry+Private.h"
#import "LCOSLogManager.h"
#import "LCOSLaunchBridge.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSDataStore.h"
#import "LCOSAppModel.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>


static void (*orig_addRunningApp)(id, SEL, NSString *, NSString *, UIView *);
static void (*orig_removeRunningApp)(id, SEL, NSString *);
static void (*orig_appDidExit)(id, SEL, id);
static void LCOSAddRunningApp(id self, SEL _cmd, NSString *name, NSString *uuid, UIView *view);
static void LCOSRemoveRunningApp(id self, SEL _cmd, NSString *uuid);
static void LCOSAppDidExit(id self, SEL _cmd, id scene);
static NSMutableDictionary<NSString *, LCOSAppModel *> *LCOSSwitcherAppIndex;
static BOOL LCOSSwitcherAppIndexLoaded = NO;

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
        (void)[LCOSVirtualWindowCoordinator shared];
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

- (BOOL)beginVirtualLaunchForBundleName:(NSString *)bundleName uuid:(NSString *)uuid {
    NSString *normalized = LCOSNormalizedBundleName(bundleName);
    if (!normalized.length) return NO;
    self.pendingVirtualBundleName = normalized;
    self.pendingVirtualUUID = uuid.length ? uuid : nil;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: host dispatch prepared bundle=%@ UUID=%@ t=%.3f",
        normalized, uuid.length ? uuid : @"pending-host-uuid", CACurrentMediaTime()]];
    return YES;
}

- (void)cancelVirtualLaunchForUUID:(NSString *)uuid {
    if (uuid.length && self.pendingVirtualUUID.length && ![self.pendingVirtualUUID isEqualToString:uuid]) return;
    self.pendingVirtualBundleName = nil;
    self.pendingVirtualUUID = nil;
}

- (BOOL)claimPendingVirtualLaunchForBundleName:(NSString *)callbackName
                                          uuid:(NSString *)uuid
                                    controller:(UIViewController *)controller
                                  resolvedUUID:(NSString **)resolvedUUID {
    if (!self.pendingVirtualBundleName.length) return NO;
    id scene = nil;
    if ([controller isKindOfClass:UIViewController.class] &&
        [controller respondsToSelector:NSSelectorFromString(@"appSceneVC")]) {
        @try {
            scene = ((id (*)(id, SEL))objc_msgSend)(controller, NSSelectorFromString(@"appSceneVC"));
        } @catch (NSException *exception) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launch: callback scene unavailable bundle=%@ error=%@ t=%.3f",
                self.pendingVirtualBundleName, exception.name ?: @"unknown", CACurrentMediaTime()]];
        }
    }
    SEL bundleSelector = NSSelectorFromString(@"bundleId");
    SEL uuidSelector = NSSelectorFromString(@"dataUUID");
    NSString *sceneBundle = nil;
    NSString *sceneUUID = nil;
    if ([scene respondsToSelector:bundleSelector]) {
        @try {
            id value = ((id (*)(id, SEL))objc_msgSend)(scene, bundleSelector);
            if ([value isKindOfClass:NSString.class]) sceneBundle = value;
        } @catch (NSException *exception) {}
    }
    if ([scene respondsToSelector:uuidSelector]) {
        @try {
            id value = ((id (*)(id, SEL))objc_msgSend)(scene, uuidSelector);
            if ([value isKindOfClass:NSString.class]) sceneUUID = value;
        } @catch (NSException *exception) {}
    }
    NSString *identityUUID = uuid.length ? uuid : (sceneUUID.length ? sceneUUID : nil);
    BOOL bundleMatches = LCOSBundleNamesEqual(sceneBundle, self.pendingVirtualBundleName) ||
        LCOSBundleNamesEqual(callbackName, self.pendingVirtualBundleName);
    BOOL uuidMatches = identityUUID.length > 0 && self.pendingVirtualUUID.length > 0 &&
        [identityUUID isEqualToString:self.pendingVirtualUUID];
    BOOL matched = bundleMatches || uuidMatches;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: callback claim sceneBundle=%@ callbackName=%@ pendingBundle=%@ cachedUUID=%@ callbackUUID=%@ sceneUUID=%@ resolvedUUID=%@ match=%d t=%.3f",
        sceneBundle ?: @"none", callbackName ?: @"none",
        self.pendingVirtualBundleName, self.pendingVirtualUUID ?: @"none", uuid ?: @"none",
        sceneUUID ?: @"none", identityUUID ?: @"none", matched, CACurrentMediaTime()]];
    if (!matched) return NO;
    NSString *matchedBundle = sceneBundle.length ? sceneBundle :
        (callbackName.length ? callbackName : self.pendingVirtualBundleName);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: verified host task identity bundle=%@ UUID=%@ bundleMatch=%d uuidMatch=%d t=%.3f",
        matchedBundle, identityUUID ?: @"pending", bundleMatches, uuidMatches, CACurrentMediaTime()]];
    if (resolvedUUID) *resolvedUUID = identityUUID;
    [self cancelVirtualLaunchForUUID:nil];
    return YES;
}

- (BOOL)completeVirtualLaunchForTask:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record || !record.fromLCOS || ![self isRunning:view] || !view.superview || !view.window) return NO;
    if (![self hasLifecycleRegistration:view] || ![self.readyPresenters containsObject:[self pendingKeyForTask:view]]) return NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: host task ready, desktop handoff UUID=%@ t=%.3f",
        record.uuid ?: @"pending", CACurrentMediaTime()]];
    LCOSClearLaunchRequest();
    [self cancelVirtualLaunchForUUID:nil];
    return YES;
}

static void LCOSAddRunningApp(id self, SEL _cmd, NSString *name, NSString *uuid, UIView *view) {
    if (orig_addRunningApp) orig_addRunningApp(self, _cmd, name, uuid, view);
    if (![view isKindOfClass:UIView.class]) return;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: host callback %@ name=%@ UUID=%@ windowScene=%@ t=%.3f",
        view.class, name ?: @"unknown", uuid ?: @"pending", view.window.windowScene ?: nil,
        CACurrentMediaTime()]];
    [LCOSLaunchCoordinator recordHostLaunchCallbackWithName:name uuid:uuid];
    Class core = NSClassFromString(@"LCOSCore");
    id shared = ((id (*)(id, SEL))objc_msgSend)(core, @selector(sharedInstance));
    if (![shared isKindOfClass:core]) return;
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    UIViewController *controller = [registry controllerForTask:view];
    BOOL sharedSource = LCOSConsumeLaunchSource(uuid).boolValue;
    BOOL fromLCOS = sharedSource;
    if (!fromLCOS) {
        LCOSTaskRecord *existing = [registry recordForTask:view];
        if (existing.fromLCOS && existing.uuid.length && [existing.uuid isEqualToString:uuid]) fromLCOS = YES;
    }
    NSString *resolvedUUID = nil;
    BOOL claimed = NO;
    if (!fromLCOS) {
        claimed = [registry claimPendingVirtualLaunchForBundleName:name uuid:uuid controller:controller resolvedUUID:&resolvedUUID];
        fromLCOS = claimed;
    }
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LCOSLaunchFromDesktop"];
    if (fromLCOS) LCOSClearStandardGuestSession();
    if (fromLCOS) {
        NSString *effectiveUUID = resolvedUUID.length ? resolvedUUID : uuid;
        if (effectiveUUID.length) [LCOSLaunchCoordinator noteResolvedVirtualLaunchUUID:effectiveUUID];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: launch source=%@ shared=%@ claimed=%d callbackUUID=%@ resolvedUUID=%@ t=%.3f",
        fromLCOS ? @"LCOSShell" : @"NativeShell", sharedSource ? @"lcos" : @"none", claimed,
        uuid ?: @"pending", resolvedUUID ?: @"none", CACurrentMediaTime()]];
    [registry registerTask:view fromLCOS:fromLCOS];
    if (fromLCOS) {
        LCOSTaskRecord *record = [registry recordForTask:view];
        LCOSAppModel *pending = [LCOSLaunchCoordinator pendingVirtualApp];
        if (record && !record.uuid.length) {
            NSString *fallbackUUID = resolvedUUID.length ? resolvedUUID : uuid;
            if (!fallbackUUID.length && pending) fallbackUUID = pending.containerFolderName;
            if (fallbackUUID.length) record.uuid = fallbackUUID;
        }
        if (pending) {
            if (record.uuid.length && ![pending.containerFolderName isEqualToString:record.uuid]) {
                [LCOSLaunchCoordinator noteResolvedVirtualLaunchUUID:record.uuid];
            }
            [registry attachAppModel:pending toTask:view];
        }
    }
    // The host finished decorating its window; the desktop is what the user
    // sees again, so take key status back from the host window.
    if (fromLCOS) {
        SEL restoreSelector = NSSelectorFromString(@"restoreOverlayKeyIfDesktopActive");
        if ([shared respondsToSelector:restoreSelector]) {
            ((void (*)(id, SEL))objc_msgSend)(shared, restoreSelector);
        }
    }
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
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: host initialization callback controller=%@ scene=%@ error=%@ t=%.3f",
        [self class], scene, error.localizedDescription ?: @"none", CACurrentMediaTime()]];
    if (orig_appDidInitialize) orig_appDidInitialize(self, _cmd, scene, error);
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCOSVirtualWindowCoordinator shared] handleGuestInitializationCallback];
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
                [self cancelVirtualLaunchForUUID:record.uuid];
                [LCOSLaunchCoordinator cancelPendingVirtualLaunch];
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
    // registerTask: 内部已经调过一次 presentTaskIfReady:，条件与这里完全相同。
    // 以前这里再显式调一次：已有任务的两道门（生命周期登记 + presenter ready）都已满足，
    // 同一轮里会 present 两遍——第一遍刚起播的出场动画被第二遍进门时强行收尾，
    // 再按新起点从头播一遍，真机上就是"有缩放但抖一下 / 不流畅"，activateTask 也跑两遍。
    [self registerTask:view fromLCOS:fromLCOS lifecycleReady:NO];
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
    if (![[LCOSVirtualWindowCoordinator shared] activateTask:view controller:record.controller fromLCOS:record.fromLCOS]) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: presentation deferred until real host layout is available"];
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Task: activating verified task UUID=%@ shell=%@",
        record.uuid ?: @"pending", record.fromLCOS ? @"LCOSShell" : @"NativeShell"]];
    ((void (*)(id, SEL, UIView *))objc_msgSend)(shell, @selector(presentTaskAlreadyActivated:), view);
    [LCOSLaunchCoordinator completeLaunchIfTaskReady:view];
}

- (NSValue *)pendingKeyForTask:(UIView *)view {
    return [NSValue valueWithNonretainedObject:view];
}

// 后台卡片左上角的图标和名称：dataUUID 就是 LCAppInfo 的 containerFolderName。
// 列表枚举会实例化每个 LCAppInfo 并取图标，放在主线程一次完成并缓存；后台卡片
// 先出场，0.35 秒后再补图标名称，避免打开后台的那一下卡住。
- (LCOSAppModel *)appModelForTask:(UIView *)view {
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record) return nil;
    // 1. 记录里存的那一个：打开应用时挂上的，回桌面/进后台都不再等索引。
    if (record.appModel) return record.appModel;
    // 2. 这次启动还没收尾：待启动模型就是它。
    LCOSAppModel *pending = [LCOSLaunchCoordinator pendingVirtualApp];
    if (pending && (!record.uuid.length || [pending.containerFolderName isEqualToString:record.uuid])) {
        record.appModel = pending;
        return pending;
    }
    if (!record.uuid.length) return nil;
    // 3. 最后才查后台索引（它要 168ms 才建好，不能是唯一来源）。
    NSDictionary *snapshot = nil;
    @synchronized (self.class) { snapshot = LCOSSwitcherAppIndex; }
    LCOSAppModel *indexed = snapshot[record.uuid];
    if (indexed) record.appModel = indexed;
    return indexed;
}

- (void)attachAppModel:(LCOSAppModel *)model toTask:(UIView *)view {
    if (!model || !view) return;
    LCOSTaskRecord *record = [self recordForTask:view];
    if (!record) return;
    record.appModel = model;
}

- (void)prepareAppIndex {
    @synchronized (self.class) {
        if (LCOSSwitcherAppIndexLoaded) return;
        LCOSSwitcherAppIndexLoaded = YES;
        CFAbsoluteTime started = CFAbsoluteTimeGetCurrent();
        NSMutableDictionary *built = [NSMutableDictionary dictionary];
        for (LCOSAppModel *model in [LCOSAppModel allInstalledApps]) {
            if (model.containerFolderName.length) built[model.containerFolderName] = model;
        }
        LCOSSwitcherAppIndex = built;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Switcher: app index built count=%lu cost=%.0fms t=%.3f",
            (unsigned long)built.count, (CFAbsoluteTimeGetCurrent() - started) * 1000.0,
            CACurrentMediaTime()]];
    }
}

@end
