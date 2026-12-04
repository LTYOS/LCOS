#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSLogManager.h"
#import <objc/runtime.h>
#import <objc/message.h>

@interface UIViewController (LCOSVirtualWindow)
@property (nonatomic, readonly) BOOL isMaximized;
- (void)maximizeWindow;
- (void)updateVerticalConstraints;
@end

@interface LCOSVirtualWindowCoordinator ()
@property (nonatomic, assign) BOOL hooksInstalled;
@property (nonatomic, strong) NSHashTable<UIView *> *configuredTasks;
@property (nonatomic, assign) BOOL savedHostCollapseValid;
@property (nonatomic, assign) BOOL savedHostCollapse;
@property (nonatomic, assign) BOOL chromeSuppressed;
@property (nonatomic, assign) BOOL hostCollapsePrepared;
@property (nonatomic, assign) BOOL LCOSForeground;
@property (nonatomic, assign) NSUInteger transitionGeneration;
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
- (void)waitForHostDockCollapseAttempt:(NSUInteger)attempt completion:(void (^)(BOOL collapsed))completion;
@end

static void (*orig_showDock)(id, SEL);
static void (*orig_hideDock)(id, SEL);
static void LCOSHideDock(id self, SEL _cmd);
static void LCOSShowDock(id self, SEL _cmd);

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
        _configuredTasks = [NSHashTable weakObjectsHashTable];
        [self installDockHooksIfPossible];
    }
    return self;
}

- (Class)dockClass {
    return NSClassFromString(@"MultitaskDockManager") ?: NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager");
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

- (BOOL)isHostDockCollapsed {
    id manager = [self dockManager];
    SEL getCollapsed = NSSelectorFromString(@"isCollapsed");
    if (!manager || ![manager respondsToSelector:getCollapsed]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(manager, getCollapsed);
}

// The host's own rule is hideWindowBar = MultitaskDockManager.isCollapsed &&
// isMaximized, evaluated in setupDecoratedView's first layout. Collapsing the
// Dock in the same turn as the dispatch is too late (toggleDockCollapse is
// async) and leaves one windowed frame on screen. Collapse first, wait for the
// published state, then dispatch.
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
        // Repeated lifecycle callbacks must not toggle the host Dock again.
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
            // Public host action: collapse once, then notifyDockCollapseChanged
            // recalculates the maximized window's real constraints and insets.
            ((void (*)(id, SEL))objc_msgSend)(manager, toggleCollapsed);
        }
        // Never call updateVerticalConstraints here. toggleDockCollapse flips
        // isCollapsed one runloop later, so a call in this turn evaluates
        // hideWindowBar as NO and writes the window bar back to visible.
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
        // Wait out the host's own 0.3 s Dock animation. Never use private
        // hostingController/apps properties just to force visibility.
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

// The host hides its 44pt window bar only after its Dock collapses, through a
// 0.3s animation, which is the flash a desktop launch used to show. Apply the
// final fullscreen state directly instead, the way the proven fullscreen
// multitasking implementation does, and never ask the host to animate a
// maximize (that method also toggles back to windowed when already maximized).
+ (UIView *)hostViewForKey:(NSString *)key onController:(UIViewController *)controller {
    @try {
        id value = [controller valueForKey:key];
        return [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

+ (BOOL)applyFullscreenToTaskView:(UIView *)view controller:(UIViewController *)controller {
    if (!view.superview) return NO;
    UIView *hosting = view.superview;
    BOOL animationsEnabled = UIView.areAnimationsEnabled;
    [UIView setAnimationsEnabled:NO];
    @try {
        if (!CGRectEqualToRect(view.frame, hosting.bounds)) view.frame = hosting.bounds;
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        view.layer.cornerRadius = 0;
        view.layer.borderWidth = 0;
        @try { [controller setValue:@YES forKey:@"isMaximized"]; } @catch (NSException *exception) {}
        // The host hides its own navigationBar and resizeHandle in the first
        // layout when MultitaskDockManager.isCollapsed && isMaximized are both
        // true. The Dock is collapsed before the dispatch, so that state is
        // already correct here; writing the bar from this side only races the
        // host's layout animation, which is what produced the visible bar.
        UIView *bar = [self hostViewForKey:@"navigationBar" onController:controller];
        // Collapse the stack view here, inside the same pass, so the first frame
        // that can be seen never carries the 44pt window-bar slot.
        [view setNeedsLayout];
        [view layoutIfNeeded];
        return bar != nil;
    } @finally {
        [UIView setAnimationsEnabled:animationsEnabled];
    }
}

- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS {
    if (!fromLCOS) return YES;
    if (![view isKindOfClass:UIView.class] || ![controller isKindOfClass:UIViewController.class]) return NO;
    BOOL firstConfigure = ![self.configuredTasks containsObject:view];
    @try {
        if (firstConfigure) [self.configuredTasks addObject:view];
        self.LCOSForeground = YES;
        [self setHostChromeSuppressed:YES controller:controller];
        [LCOSVirtualWindowCoordinator applyFullscreenToTaskView:view controller:controller];
        // Runs on every activation, foregrounded tasks included: a task that
        // comes back from the background may still carry the bar the host drew
        // while its Dock was expanded again.
        {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!view.superview || !view.window) return;
                [self setHostChromeSuppressed:YES controller:controller];
                // The host decides the bar on its own (collapsed && maximized).
                // Only restate that decision when it left the bar visible, and
                // never write the opposite state.
                BOOL barFound = [LCOSVirtualWindowCoordinator applyFullscreenToTaskView:view controller:controller];
                UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
                UIView *handle = [LCOSVirtualWindowCoordinator hostViewForKey:@"resizeHandle" onController:controller];
                BOOL collapsed = [self isHostDockCollapsed];
                if (collapsed && bar && !bar.hidden) {
                    BOOL animationsEnabled = UIView.areAnimationsEnabled;
                    [UIView setAnimationsEnabled:NO];
                    bar.hidden = YES;
                    bar.alpha = 0;
                    if (handle) { handle.hidden = YES; handle.alpha = 0; }
                    [view layoutIfNeeded];
                    [UIView setAnimationsEnabled:animationsEnabled];
                    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: chrome re-asserted (host left bar visible while collapsed)"];
                }
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS Window: fullscreen applied bar=%d handleHidden=%d collapsed=%d layout=1 frame=%@ bounds=%@ hidden=%d",
                    barFound, handle.hidden, collapsed, NSStringFromCGRect(view.frame),
                    NSStringFromCGRect(view.superview ? view.superview.bounds : CGRectZero),
                    view.hidden]];
            });
        }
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
