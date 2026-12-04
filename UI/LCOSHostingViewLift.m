#import "LCOSHostingViewLift.h"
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

+ (void)liftForWindow:(UIViewController *)controller {
    if (![controller isKindOfClass:UIViewController.class]) return;
    UIView *hosting = controller.view.superview;
    if (!hosting || ![self isHostingView:hosting]) return;
    UIView *root = controller.parentViewController.view;
    if (!root || root == hosting || [root isDescendantOfView:hosting]) return;
    UIWindow *host = root.window;
    if (!host) return;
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
    CGRect bounds = [root convertRect:host.bounds fromView:host];
    if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
    if (!CGRectEqualToRect(hosting.frame, bounds)) hosting.frame = bounds;
    hosting.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
}

+ (void)restoreForWindow:(UIViewController *)controller {
    if (![controller isKindOfClass:UIViewController.class]) return;
    UIView *hosting = controller.view.superview;
    if (!hosting) return;
    LCOSHostingPlacement *placement = objc_getAssociatedObject(hosting, LCOSHostingPlacementKey);
    if (!placement) return;
    UIView *parent = placement.parent;
    if (parent && hosting.superview != parent) {
        [parent insertSubview:hosting atIndex:MIN(placement.index, parent.subviews.count)];
    }
    if (placement.frame.size.width > 0 && placement.frame.size.height > 0) hosting.frame = placement.frame;
    hosting.autoresizingMask = placement.autoresizing;
    objc_setAssociatedObject(hosting, LCOSHostingPlacementKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

@end
