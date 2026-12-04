#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSHostingViewLift.h"
#import "LCOSLogManager.h"
#import <objc/runtime.h>
#import <objc/message.h>

@interface LCOSVirtualWindowCoordinator ()
@property (nonatomic, assign) BOOL hooksInstalled;
@property (nonatomic, assign) BOOL windowHooksInstalled;
@property (nonatomic, assign) NSUInteger windowHookAttempts;
@property (nonatomic, assign) BOOL applyingFullscreen;
@property (nonatomic, strong) NSHashTable<UIViewController *> *configuredWindows;
@property (nonatomic, strong) NSHashTable<UIViewController *> *layoutSettledWindows;
@property (nonatomic, strong) NSHashTable<UIViewController *> *loggedWindows;
@property (nonatomic, strong) NSHashTable<UIView *> *configuredTasks;
@property (nonatomic, assign) BOOL savedHostCollapseValid;
@property (nonatomic, assign) BOOL savedHostCollapse;
@property (nonatomic, assign) BOOL chromeSuppressed;
@property (nonatomic, assign) BOOL hostCollapsePrepared;
@property (nonatomic, assign) BOOL LCOSForeground;
@property (nonatomic, assign) NSUInteger transitionGeneration;
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
- (void)waitForHostDockCollapseAttempt:(NSUInteger)attempt completion:(void (^)(BOOL collapsed))completion;
- (void)installWindowHooksIfPossible;
+ (UIView *)hostViewForKey:(NSString *)key onController:(UIViewController *)controller;
- (BOOL)applyStructuralFullscreenToWindow:(id)window allowLayout:(BOOL)allowLayout;
- (BOOL)reallyApplyStructuralFullscreen:(UIViewController *)controller allowLayout:(BOOL)allowLayout;
- (void)assertSystemChromeForWindowIfNeeded:(id)window;
- (void)installFullscreenConstraintsForWindow:(UIViewController *)controller;
- (void)awaitFullscreenSettledForView:(UIView *)view
                             remaining:(NSTimeInterval)remaining
                              attempts:(NSUInteger)attempts
                            completion:(void (^)(BOOL settled))completion;
@end

static void (*orig_showDock)(id, SEL);
static void (*orig_hideDock)(id, SEL);
static void (*orig_setupDecoratedView)(id, SEL);
static void (*orig_updateVerticalConstraints)(id, SEL);
static void (*orig_windowDidLayoutSubviews)(id, SEL);
static void (*orig_setUpAppPresenter)(id, SEL);
static void (*orig_appSceneVCAppDidExit)(id, SEL, id);
static void LCOSHideDock(id self, SEL _cmd);
static void LCOSShowDock(id self, SEL _cmd);
static void LCOSSetupDecoratedView(id self, SEL _cmd);
static void LCOSUpdateVerticalConstraints(id self, SEL _cmd);
static void LCOSWindowDidLayoutSubviews(id self, SEL _cmd);
static void LCOSSetUpAppPresenter(id self, SEL _cmd);
static void LCOSAppSceneVCAppDidExit(id self, SEL _cmd, id scene);

static const void *LCOSFullscreenConstraintsKey = &LCOSFullscreenConstraintsKey;

static BOOL LCOSReplaceInstanceMethod(Class cls, SEL selector, IMP replacement, void **original) {
    if (!cls) return NO;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    if (original && !*original) *original = (void *)method_getImplementation(method);
    method_setImplementation(method, replacement);
    return YES;
}

@implementation LCOSVirtualWindowCoordinator

+ (instancetype)shared {
    static LCOSVirtualWindowCoordinator *coordinator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ coordinator = [[self alloc] init]; });
    return coordinator;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _configuredWindows = [NSHashTable weakObjectsHashTable];
        _layoutSettledWindows = [NSHashTable weakObjectsHashTable];
        _loggedWindows = [NSHashTable weakObjectsHashTable];
        _configuredTasks = [NSHashTable weakObjectsHashTable];
        [self installDockHooksIfPossible];
        [self installWindowHooksIfPossible];
    }
    return self;
}

- (Class)dockClass {
    return NSClassFromString(@"MultitaskDockManager") ?: NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager");
}

- (Class)windowClass {
    return NSClassFromString(@"DecoratedAppSceneViewController");
}

- (Class)sceneClass {
    return NSClassFromString(@"AppSceneViewController");
}

- (id)dockManager {
    Class dock = [self dockClass];
    SEL shared = NSSelectorFromString(@"shared");
    return [dock respondsToSelector:shared] ? ((id (*)(id, SEL))objc_msgSend)(dock, shared) : nil;
}

- (void)installDockHooksIfPossible {
    if (self.hooksInstalled) return;
    Class dock = [self dockClass];
    if (!dock) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installDockHooksIfPossible];
        });
        return;
    }
    SEL show = NSSelectorFromString(@"showDock");
    SEL hide = NSSelectorFromString(@"hideDock");
    Method showMethod = class_getInstanceMethod(dock, show);
    Method hideMethod = class_getInstanceMethod(dock, hide);
    if (!showMethod || !hideMethod) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host Dock hooks unavailable; task layout remains host-owned"];
        return;
    }
    Method methods[] = { showMethod, hideMethod };
    for (NSUInteger index = 0; index < 2; index++) {
        NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(methods[index])];
        if (signature.numberOfArguments != 2 || signature.methodReturnType[0] != 'v') return;
    }
    orig_showDock = (void (*)(id, SEL))method_getImplementation(showMethod);
    orig_hideDock = (void (*)(id, SEL))method_getImplementation(hideMethod);
    method_setImplementation(showMethod, (IMP)LCOSShowDock);
    method_setImplementation(hideMethod, (IMP)LCOSHideDock);
    self.hooksInstalled = YES;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: verified host Dock visibility hooks installed"];
}

// The proven fullscreen multitasking implementation takes the window over at the
// presentation boundary instead of after it: setUpAppPresenter runs before the
// guest view is shown, and setupDecoratedView is the last stop before the host's
// own first layout. Hooking both means the first frame a user can see already
// has no window bar, no resize handle and no Dock strip - from the desktop and
// from LiveContainer's own app list alike.
- (void)installWindowHooksIfPossible {
    if (self.windowHooksInstalled) return;
    Class windowClass = [self windowClass];
    Class sceneClass = [self sceneClass];
    if (!windowClass || !sceneClass) {
        if (self.windowHookAttempts >= 40) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host multitask window class unavailable; fullscreen takeover disabled"];
            return;
        }
        self.windowHookAttempts += 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installWindowHooksIfPossible];
        });
        return;
    }
    // These two carry the takeover: setupDecoratedView is the host's last stop
    // before its first layout, setUpAppPresenter is where the guest view is
    // handed to the presenter. Without both, fullscreen would again be applied
    // after the first visible frame.
    BOOL required = LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"setupDecoratedView"),
        (IMP)LCOSSetupDecoratedView, (void **)&orig_setupDecoratedView);
    required = LCOSReplaceInstanceMethod(sceneClass, NSSelectorFromString(@"setUpAppPresenter"),
        (IMP)LCOSSetUpAppPresenter, (void **)&orig_setUpAppPresenter) && required;
    if (required) {
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"updateVerticalConstraints"),
            (IMP)LCOSUpdateVerticalConstraints, (void **)&orig_updateVerticalConstraints);
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"viewDidLayoutSubviews"),
            (IMP)LCOSWindowDidLayoutSubviews, (void **)&orig_windowDidLayoutSubviews);
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"appSceneVCAppDidExit:"),
            (IMP)LCOSAppSceneVCAppDidExit, (void **)&orig_appSceneVCAppDidExit);
    }
    if (!required) {
        if (self.windowHookAttempts >= 40) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host presentation hooks unavailable; fullscreen takeover disabled"];
            return;
        }
        self.windowHookAttempts += 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installWindowHooksIfPossible];
        });
        return;
    }
    self.windowHooksInstalled = YES;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host presentation hooks installed (fullscreen takeover)"];
}

- (BOOL)isHostMultitaskWindow:(id)window {
    Class windowClass = [self windowClass];
    return [window isKindOfClass:UIViewController.class] && windowClass && [window isKindOfClass:windowClass];
}

+ (UIView *)hostViewForKey:(NSString *)key onController:(UIViewController *)controller {
    @try {
        id value = [controller valueForKey:key];
        return [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

// MARK: - Structural fullscreen

- (BOOL)applyStructuralFullscreenToWindow:(id)window allowLayout:(BOOL)allowLayout {
    if (![self isHostMultitaskWindow:window]) return NO;
    UIViewController *controller = (UIViewController *)window;
    if (!controller.isViewLoaded) return NO;
    if (self.applyingFullscreen) return [self.configuredWindows containsObject:controller];
    self.applyingFullscreen = YES;
    BOOL animationsWereEnabled = UIView.areAnimationsEnabled;
    if (animationsWereEnabled) [UIView setAnimationsEnabled:NO];
    BOOL applied = NO;
    @try {
        applied = [self reallyApplyStructuralFullscreen:controller allowLayout:allowLayout];
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: structural fullscreen failed %@", exception.name]];
    } @finally {
        if (animationsWereEnabled) [UIView setAnimationsEnabled:YES];
        self.applyingFullscreen = NO;
    }
    return applied;
}

- (BOOL)reallyApplyStructuralFullscreen:(UIViewController *)controller allowLayout:(BOOL)allowLayout {
    UIView *view = controller.view;
    if (!view) return NO;
    BOOL first = ![self.configuredWindows containsObject:controller];
    if (first) [self.configuredWindows addObject:controller];

    // 1. Lift the host's window container over the whole window. This is what
    //    removes LiveContainer's floating Dock strip: the container normally
    //    lives inside the first SwiftUI subview, inset by the tab/Dock area.
    [LCOSHostingViewLift liftForWindow:controller];

    UIView *hosting = view.superview;
    if (hosting) {
        CGRect bounds = hosting.bounds;
        if (bounds.size.width > 0 && bounds.size.height > 0 && !CGRectEqualToRect(view.frame, bounds)) {
            view.frame = bounds;
        }
    }
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    view.layer.cornerRadius = 0;
    view.layer.borderWidth = 0;

    // 2. Declare the window maximized in the host's own terms, so its layout,
    //    safe-area and settings paths all agree with what is on screen.
    @try { [controller setValue:@YES forKey:@"isMaximized"]; } @catch (NSException *exception) {}
    SEL scaleSelector = NSSelectorFromString(@"setScaleRatio:");
    if ([controller respondsToSelector:scaleSelector]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(controller, scaleSelector, 1.0);
    }

    // 3. Remove both pieces of host chrome. The host only ever animates
    //    navigationBar to alpha 0 when its Dock is collapsed; a one-shot frame
    //    write loses that race, so the chrome is hidden here every pass.
    UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
    UIView *handle = [LCOSVirtualWindowCoordinator hostViewForKey:@"resizeHandle" onController:controller];
    if (bar) { bar.hidden = YES; bar.alpha = 0; }
    if (handle) { handle.hidden = YES; handle.alpha = 0; }

    // 4. Reset the guest content transform so no windowed scale survives.
    @try {
        id scene = [controller valueForKey:@"appSceneVC"];
        if ([scene isKindOfClass:UIViewController.class]) {
            UIView *content = nil;
            SEL contentSelector = NSSelectorFromString(@"contentView");
            if ([scene respondsToSelector:contentSelector]) {
                id value = ((id (*)(id, SEL))objc_msgSend)(scene, contentSelector);
                if ([value isKindOfClass:UIView.class]) content = value;
            }
            if (content) {
                content.transform = CGAffineTransformIdentity;
                content.layer.sublayerTransform = CATransform3DIdentity;
            }
        }
    } @catch (NSException *exception) {}

    // 5. Replace the host's vertical constraints instead of editing the bar's
    //    frame: content top/bottom pinned to the window and a zero-height bar.
    [self installFullscreenConstraintsForWindow:controller];

    if (allowLayout) {
        [view setNeedsLayout];
        [view layoutIfNeeded];
    }
    if (first) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: fullscreen structural applied frame=%@ bounds=%@ bar=%d handle=%d",
            NSStringFromCGRect(view.frame), NSStringFromCGRect(hosting ? hosting.bounds : CGRectZero),
            bar ? 1 : 0, handle ? 1 : 0]];
    }
    return YES;
}

- (void)installFullscreenConstraintsForWindow:(UIViewController *)controller {
    UIView *view = controller.view;
    if (!view) return;
    id scene = nil;
    @try { scene = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { return; }
    if (![scene isKindOfClass:UIViewController.class]) return;
    UIView *sceneView = ((UIViewController *)scene).view;
    if (!sceneView || sceneView == view) return;
    NSArray *current = nil;
    @try {
        id value = [controller valueForKey:@"activatedVerticalConstraints"];
        if ([value isKindOfClass:NSArray.class]) current = value;
    } @catch (NSException *exception) {}
    NSArray *ours = objc_getAssociatedObject(controller, LCOSFullscreenConstraintsKey);
    if (!ours) {
        UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
        NSMutableArray *constraints = [NSMutableArray array];
        [constraints addObject:[sceneView.topAnchor constraintEqualToAnchor:view.topAnchor]];
        [constraints addObject:[sceneView.bottomAnchor constraintEqualToAnchor:view.bottomAnchor]];
        if (bar) [constraints addObject:[bar.heightAnchor constraintEqualToConstant:0]];
        ours = constraints;
        objc_setAssociatedObject(controller, LCOSFullscreenConstraintsKey, ours, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (current && [current isEqualToArray:ours]) return;
    if (current.count) [NSLayoutConstraint deactivateConstraints:current];
    @try { [controller setValue:ours forKey:@"activatedVerticalConstraints"]; } @catch (NSException *exception) {}
    [NSLayoutConstraint activateConstraints:ours];
}

- (void)assertSystemChromeForWindowIfNeeded:(id)window {
    if (![self isHostMultitaskWindow:window]) return;
    UIViewController *controller = (UIViewController *)window;
    if (![self.configuredWindows containsObject:controller]) return;
    if (self.applyingFullscreen) return;
    self.applyingFullscreen = YES;
    @try {
        UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
        UIView *handle = [LCOSVirtualWindowCoordinator hostViewForKey:@"resizeHandle" onController:controller];
        if (bar) { bar.hidden = YES; bar.alpha = 0; }
        if (handle) { handle.hidden = YES; handle.alpha = 0; }
        [self installFullscreenConstraintsForWindow:controller];
        if (![self.layoutSettledWindows containsObject:controller]) {
            [self.layoutSettledWindows addObject:controller];
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: fullscreen layout settled"];
        }
    } @finally {
        self.applyingFullscreen = NO;
    }
}

// MARK: - Reveal gate

- (BOOL)isFullscreenSettledForView:(UIView *)view {
    if (![view isKindOfClass:UIView.class]) return NO;
    if (!view.window) return NO;
    UIViewController *controller = nil;
    for (UIViewController *candidate in self.configuredWindows) {
        if (candidate.view == view) { controller = candidate; break; }
    }
    if (!controller) return NO;
    if (![self.layoutSettledWindows containsObject:controller]) return NO;
    UIView *sceneView = nil;
    @try {
        id scene = [controller valueForKey:@"appSceneVC"];
        if ([scene isKindOfClass:UIViewController.class]) sceneView = ((UIViewController *)scene).view;
    } @catch (NSException *exception) {}
    if (!sceneView) return NO;
    return sceneView.bounds.size.width > 0 && sceneView.bounds.size.height > 0;
}

- (void)awaitFullscreenSettledForView:(UIView *)view
                              timeout:(NSTimeInterval)timeout
                           completion:(void (^)(BOOL settled))completion {
    if (!completion) return;
    [self awaitFullscreenSettledForView:view remaining:MAX(0, timeout) attempts:0 completion:completion];
}

- (void)awaitFullscreenSettledForView:(UIView *)view
                            remaining:(NSTimeInterval)remaining
                             attempts:(NSUInteger)attempts
                           completion:(void (^)(BOOL settled))completion {
    if ([self isFullscreenSettledForView:view]) { completion(YES); return; }
    if (remaining <= 0) { completion(NO); return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(16 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self awaitFullscreenSettledForView:view remaining:remaining - 0.016 attempts:attempts + 1 completion:completion];
    });
}

// MARK: - Dock / chrome

- (BOOL)isHostDockCollapsed {
    id manager = [self dockManager];
    SEL getCollapsed = NSSelectorFromString(@"isCollapsed");
    if (!manager || ![manager respondsToSelector:getCollapsed]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(manager, getCollapsed);
}

- (void)prepareHostForFullscreenCreationWithCompletion:(void (^)(BOOL collapsed))completion {
    if (!completion) return;
    id manager = [self dockManager];
    SEL getCollapsed = NSSelectorFromString(@"isCollapsed");
    SEL toggleCollapsed = NSSelectorFromString(@"toggleDockCollapse");
    if (!manager || ![manager respondsToSelector:getCollapsed]) {
        completion(NO);
        return;
    }
    if (!self.savedHostCollapseValid) {
        self.savedHostCollapse = [self isHostDockCollapsed];
        self.savedHostCollapseValid = YES;
    }
    if ([self isHostDockCollapsed]) {
        completion(YES);
        return;
    }
    if (![manager respondsToSelector:toggleCollapsed]) {
        completion(NO);
        return;
    }
    self.hostCollapsePrepared = YES;
    ((void (*)(id, SEL))objc_msgSend)(manager, toggleCollapsed);
    [self waitForHostDockCollapseAttempt:0 completion:completion];
}

- (void)waitForHostDockCollapseAttempt:(NSUInteger)attempt completion:(void (^)(BOOL collapsed))completion {
    if ([self isHostDockCollapsed]) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: host dock collapsed before creation waits=%lu", (unsigned long)attempt]];
        completion(YES);
        return;
    }
    if (attempt >= 10) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Launch: host dock did not report collapsed before creation"];
        completion(NO);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self waitForHostDockCollapseAttempt:attempt + 1 completion:completion];
    });
}

- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller {
    id manager = [self dockManager];
    if (self.chromeSuppressed == suppressed) {
        if (suppressed) {
            SEL hide = NSSelectorFromString(@"hideDock");
            if ([manager respondsToSelector:hide]) ((void (*)(id, SEL))objc_msgSend)(manager, hide);
        }
        return;
    }
    self.chromeSuppressed = suppressed;
    SEL getCollapsed = NSSelectorFromString(@"isCollapsed");
    SEL toggleCollapsed = NSSelectorFromString(@"toggleDockCollapse");
    if (suppressed) {
        if (!self.savedHostCollapseValid && [manager respondsToSelector:getCollapsed]) {
            self.savedHostCollapse = ((BOOL (*)(id, SEL))objc_msgSend)(manager, getCollapsed);
            self.savedHostCollapseValid = YES;
        }
        if (!self.hostCollapsePrepared && self.savedHostCollapseValid && !self.savedHostCollapse && [manager respondsToSelector:toggleCollapsed]) {
            ((void (*)(id, SEL))objc_msgSend)(manager, toggleCollapsed);
        }
    } else if (self.savedHostCollapseValid && [manager respondsToSelector:toggleCollapsed]) {
        if (!self.savedHostCollapse) ((void (*)(id, SEL))objc_msgSend)(manager, toggleCollapsed);
        self.savedHostCollapseValid = NO;
        self.hostCollapsePrepared = NO;
        SEL notify = NSSelectorFromString(@"notifyDockCollapseChanged");
        if ([manager respondsToSelector:notify]) ((void (*)(id, SEL))objc_msgSend)(manager, notify);
    }
    SEL visibility = NSSelectorFromString(suppressed ? @"hideDock" : @"showDock");
    self.chromeSuppressed = suppressed;
    self.transitionGeneration++;
    NSUInteger generation = self.transitionGeneration;
    if (suppressed) {
        if ([manager respondsToSelector:visibility]) ((void (*)(id, SEL))objc_msgSend)(manager, visibility);
    } else {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (generation != self.transitionGeneration || self.chromeSuppressed || self.LCOSForeground) return;
            Class registryClass = NSClassFromString(@"LCOSTaskRegistry");
            SEL shared = NSSelectorFromString(@"shared");
            if (![registryClass respondsToSelector:shared]) return;
            id registry = ((id (*)(id, SEL))objc_msgSend)(registryClass, shared);
            SEL hasNative = NSSelectorFromString(@"hasRunningTasksFromLCOS:");
            BOOL nativeTasks = [registry respondsToSelector:hasNative] && ((BOOL (*)(id, SEL, BOOL))objc_msgSend)(registry, hasNative, NO);
            if (nativeTasks && [manager respondsToSelector:visibility]) ((void (*)(id, SEL))objc_msgSend)(manager, visibility);
        });
    }
}

- (void)restoreHostChromeIfNoLCOSTaskRemains {
    if (self.configuredTasks.count == 0) [self setHostChromeSuppressed:NO controller:nil];
}

static void LCOSShowDock(id self, SEL _cmd) {
    if (orig_showDock) orig_showDock(self, _cmd);
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    if (coordinator.LCOSForeground && !coordinator.chromeSuppressed) [coordinator setHostChromeSuppressed:YES controller:nil];
}

static void LCOSHideDock(id self, SEL _cmd) {
    if (orig_hideDock) orig_hideDock(self, _cmd);
}

// MARK: - Host presentation hooks

static void LCOSSetupDecoratedView(id self, SEL _cmd) {
    if (orig_setupDecoratedView) orig_setupDecoratedView(self, _cmd);
    [[LCOSVirtualWindowCoordinator shared] applyStructuralFullscreenToWindow:self allowLayout:YES];
}

static void LCOSUpdateVerticalConstraints(id self, SEL _cmd) {
    if (orig_updateVerticalConstraints) orig_updateVerticalConstraints(self, _cmd);
    [[LCOSVirtualWindowCoordinator shared] applyStructuralFullscreenToWindow:self allowLayout:NO];
}

static void LCOSWindowDidLayoutSubviews(id self, SEL _cmd) {
    if (orig_windowDidLayoutSubviews) orig_windowDidLayoutSubviews(self, _cmd);
    [[LCOSVirtualWindowCoordinator shared] assertSystemChromeForWindowIfNeeded:self];
}

static void LCOSSetUpAppPresenter(id self, SEL _cmd) {
    id window = nil;
    @try { window = [self delegate]; } @catch (NSException *exception) {}
    // Before: the guest view is shown by the original implementation, so the
    // fullscreen geometry has to be in place first. After: the presenter install
    // may rebuild constraints and reintroduce the window bar.
    [[LCOSVirtualWindowCoordinator shared] applyStructuralFullscreenToWindow:window allowLayout:NO];
    if (orig_setUpAppPresenter) orig_setUpAppPresenter(self, _cmd);
    [[LCOSVirtualWindowCoordinator shared] applyStructuralFullscreenToWindow:window allowLayout:YES];
}

static void LCOSAppSceneVCAppDidExit(id self, SEL _cmd, id scene) {
    if (orig_appSceneVCAppDidExit) orig_appSceneVCAppDidExit(self, _cmd, scene);
    if (![self isKindOfClass:UIViewController.class]) return;
    [LCOSHostingViewLift restoreForWindow:self];
}

// MARK: - Task lifecycle

- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS {
    if (![view isKindOfClass:UIView.class] || ![controller isKindOfClass:UIViewController.class]) return NO;
    @try {
        if (![self.configuredTasks containsObject:view]) [self.configuredTasks addObject:view];
        self.LCOSForeground = YES;
        if (fromLCOS) [self setHostChromeSuppressed:YES controller:controller];
        // The window may have been created before this call (an existing task
        // coming back from the background), so apply now and once more after the
        // host finishes its own activation pass for this task.
        [self applyStructuralFullscreenToWindow:controller allowLayout:YES];
        __weak LCOSVirtualWindowCoordinator *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCOSVirtualWindowCoordinator *coordinator = weakSelf;
            if (!coordinator || !view.superview || !view.window) return;
            [coordinator applyStructuralFullscreenToWindow:controller allowLayout:NO];
            BOOL settled = [coordinator isFullscreenSettledForView:view];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen re-asserted settled=%d", settled]];
        });
        return YES;
    } @catch (NSException *exception) {
        [self.configuredTasks removeObject:view];
        [self restoreHostChromeIfNoLCOSTaskRemains];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Window: maximize failed %@", exception.name]];
        return NO;
    }
}

- (void)taskDidExit:(UIView *)view {
    if (view) [self.configuredTasks removeObject:view];
    [self restoreHostChromeIfNoLCOSTaskRemains];
}

- (void)leaveLCOSForeground {
    self.LCOSForeground = NO;
    [self setHostChromeSuppressed:NO controller:nil];
}

@end
