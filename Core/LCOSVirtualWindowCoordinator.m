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
@property (nonatomic, assign) BOOL LCOSForeground;
@property (nonatomic, assign) NSUInteger transitionGeneration;
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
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
        if (self.savedHostCollapseValid && !self.savedHostCollapse && [manager respondsToSelector:toggleCollapsed]) {
            // Public host action: collapse once, then notifyDockCollapseChanged
            // recalculates the maximized window's real constraints and insets.
            ((void (*)(id, SEL))objc_msgSend)(manager, toggleCollapsed);
        }
        if ([controller respondsToSelector:@selector(updateVerticalConstraints)]) [controller updateVerticalConstraints];
    } else if (self.savedHostCollapseValid && [manager respondsToSelector:toggleCollapsed]) {
        if (!self.savedHostCollapse) ((void (*)(id, SEL))objc_msgSend)(manager, toggleCollapsed);
        self.savedHostCollapseValid = NO;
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

- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS {
    if (!fromLCOS) return YES;
    if (![view isKindOfClass:UIView.class] || ![controller isKindOfClass:UIViewController.class]) return NO;
    SEL maximize = @selector(maximizeWindow);
    SEL maximized = @selector(isMaximized);
    if (![controller respondsToSelector:maximize] || ![controller respondsToSelector:maximized]) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: real host maximize interface unavailable"];
        return NO;
    }
    BOOL firstConfigure = ![self.configuredTasks containsObject:view];
    @try {
        if (firstConfigure) [self.configuredTasks addObject:view];
        self.LCOSForeground = YES;
        BOOL alreadyMaximized = ((BOOL (*)(id, SEL))objc_msgSend)(controller, maximized);
        if (!alreadyMaximized) {
            [controller viewIfLoaded];
            // Nothing of this transition may be visible: the app has to appear
            // already filling the desktop, never windowed then shrinking.
            BOOL animationsEnabled = UIView.areAnimationsEnabled;
            [UIView setAnimationsEnabled:NO];
            @try { ((void (*)(id, SEL))objc_msgSend)(controller, maximize); }
            @finally { [UIView setAnimationsEnabled:animationsEnabled]; }
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host maximize requested for LCOS task"];
        }
        [self setHostChromeSuppressed:YES controller:controller];
        if (firstConfigure) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!view.superview || !view.window) return;
                [self setHostChromeSuppressed:YES controller:controller];
                // The host decorates its window before it is attached, so trust
                // geometry rather than isMaximized: a windowed frame is repaired
                // here, silently, before the user can see it.
                CGRect bounds = view.superview.bounds;
                BOOL covers = fabs(view.frame.size.width - bounds.size.width) <= 1.0 &&
                              fabs(view.frame.size.height - bounds.size.height) <= 1.0;
                BOOL maximizedNow = ((BOOL (*)(id, SEL))objc_msgSend)(controller, maximized);
                if (!covers) {
                    BOOL animationsEnabled = UIView.areAnimationsEnabled;
                    [UIView setAnimationsEnabled:NO];
                    @try { ((void (*)(id, SEL))objc_msgSend)(controller, maximize); }
                    @finally { [UIView setAnimationsEnabled:animationsEnabled]; }
                    maximizedNow = ((BOOL (*)(id, SEL))objc_msgSend)(controller, maximized);
                }
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS Window: maximize check frame=%@ bounds=%@ isMaximized=%d covers=%d",
                    NSStringFromCGRect(view.frame), NSStringFromCGRect(bounds), maximizedNow, covers]];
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
