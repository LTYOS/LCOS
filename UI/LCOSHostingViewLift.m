#import "LCOSHostingViewLift.h"
#import "LCOSLogManager.h"
#import <objc/runtime.h>

@interface LCOSHostingPlacement : NSObject
@property (nonatomic, weak) UIView *parent;
@property (nonatomic, assign) NSUInteger index;
@property (nonatomic, assign) CGRect frame;
@property (nonatomic, assign) UIViewAutoresizing autoresizing;
@end
@implementation LCOSHostingPlacement
@end

static const void *LCOSHostingPlacementKey = &LCOSHostingPlacementKey;

@implementation LCOSHostingViewLift

+ (BOOL)isHostingView:(UIView *)view {
    return [NSStringFromClass(view.class).lowercaseString containsString:@"virtualwindowshostview"];
}

+ (UIView *)hostingViewInRoot:(UIView *)root {
    if (!root) return nil;
    for (UIView *subview in root.subviews) {
        if ([self isHostingView:subview]) return subview;
        UIView *found = [self hostingViewInRoot:subview];
        if (found) return found;
    }
    return nil;
}

+ (UIView *)liftedHostingViewInWindow:(UIWindow *)window {
    if (![window isKindOfClass:UIWindow.class] || !window) return nil;
    UIViewController *rootController = window.rootViewController;
    if (!rootController || !rootController.isViewLoaded) return nil;
    UIView *root = rootController.view;
    if (!root) return nil;
    UIView *hosting = [self hostingViewInRoot:root];
    if (!hosting) return nil;

    LCOSHostingPlacement *placement = objc_getAssociatedObject(hosting, LCOSHostingPlacementKey);
    if (!placement) {
        placement = [LCOSHostingPlacement new];
        placement.parent = hosting.superview;
        placement.index = [hosting.superview.subviews indexOfObjectIdenticalTo:hosting];
        placement.frame = hosting.frame;
        placement.autoresizing = hosting.autoresizingMask;
        objc_setAssociatedObject(hosting, LCOSHostingPlacementKey, placement, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (hosting.superview != root) [root addSubview:hosting];
    [root bringSubviewToFront:hosting];
    CGRect bounds = root.bounds;
    if (bounds.size.width > 0 && bounds.size.height > 0 && !CGRectEqualToRect(hosting.frame, bounds)) {
        hosting.frame = bounds;
    }
    hosting.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return hosting;
}

+ (void)liftForWindow:(UIViewController *)controller {
    if (![controller isKindOfClass:UIViewController.class] || !controller) return;
    UIView *view = controller.view;
    if (!view) return;
    UIWindow *window = view.window;
    if (!window) return;
    (void)[self liftedHostingViewInWindow:window];
}

+ (void)restoreForWindow:(UIViewController *)controller {
    if (![controller isKindOfClass:UIViewController.class] || !controller) return;
    [self restoreHostingView:controller.view.superview];
}

+ (void)restoreHostingView:(UIView *)hosting {
    if (![hosting isKindOfClass:UIView.class] || !hosting) return;
    LCOSHostingPlacement *placement = objc_getAssociatedObject(hosting, LCOSHostingPlacementKey);
    if (!placement) return;
    UIView *parent = placement.parent;
    if (parent && hosting.superview != parent) {
        NSUInteger index = MIN(placement.index, parent.subviews.count);
        [parent insertSubview:hosting atIndex:index];
    }
    if (placement.frame.size.width > 0 && placement.frame.size.height > 0) hosting.frame = placement.frame;
    hosting.autoresizingMask = placement.autoresizing;
    objc_setAssociatedObject(hosting, LCOSHostingPlacementKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end
