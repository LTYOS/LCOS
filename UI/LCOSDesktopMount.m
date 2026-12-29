#import "LCOSDesktopMount.h"
#import "LCOSHostingViewLift.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSCore+Private.h"

@implementation LCOSDesktopMount {
    __weak UIView *_mountView;
    __weak UIView *_hostRoot;
    __weak UIView *_hostingView;
    BOOL _mounted;
    NSUInteger _reassertCount;
}

+ (instancetype)shared {
    static LCOSDesktopMount *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[LCOSDesktopMount alloc] init];
    });
    return shared;
}

- (BOOL)isMounted {
    return _mounted && _mountView != nil;
}

- (UIView *)mountView {
    return _mountView;
}

- (BOOL)mountView:(UIView *)view hostWindow:(UIWindow *)window {
    if (![view isKindOfClass:UIView.class] || !view) return NO;
    if (![window isKindOfClass:UIWindow.class] || !window) return NO;
    UIViewController *hostRoot = window.rootViewController;
    if (!hostRoot || !hostRoot.isViewLoaded) return NO;
    UIView *root = hostRoot.view;
    if (!root) return NO;

    // 先把宿主的任务容器抬到窗口根视图并置前，桌面才有明确的"下面"。
    UIView *hosting = [LCOSHostingViewLift liftedHostingViewInWindow:window];

    if (view.superview != root) [root addSubview:view];
    CGRect bounds = root.bounds;
    if (bounds.size.width > 0 && bounds.size.height > 0 && !CGRectEqualToRect(view.frame, bounds)) {
        view.frame = bounds;
    }
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;

    if (hosting && hosting.superview == root) {
        [root insertSubview:view belowSubview:hosting];
    } else {
        // 任务容器还没建出来：桌面先在最上面，等它出现时再插到它下面。
        [root bringSubviewToFront:view];
    }

    _mountView = view;
    _hostRoot = root;
    _hostingView = hosting;
    _mounted = YES;
    _reassertCount = 0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Desktop: mounted in host window index=%lu hosting=%d",
        (unsigned long)[root.subviews indexOfObjectIdenticalTo:view], hosting != nil]];
    return YES;
}

- (void)reassert {
    if (!_mounted) return;
    UIView *view = _mountView;
    UIView *root = _hostRoot;
    if (!view || !root) return;

    UIView *hosting = _hostingView;
    if (!hosting || hosting.superview != root) {
        hosting = [LCOSHostingViewLift hostingViewInRoot:root];
        if (hosting) _hostingView = hosting;
    }

    BOOL moved = NO;
    if (view.superview != root) {
        [root addSubview:view];
        moved = YES;
    }
    // v1.0.212：只有“桌面前台且屏幕上真的没有任何任务”才把桌面提到任务容器之上；
    // 其余情况（启动交接 isLauncherVisible=NO 且冷启动 task alpha=0、后台、任务在台上）
    // 一律把桌面垫在任务容器下面。旧规则在冷启动 presentTask 时把 0.93+全模糊的桌面
    // 提到最上，hideLauncher 后 anyTaskVisible=NO/launcherVisible=NO 又什么都不做，
    // 结果冷启动全屏后看到的是模糊桌面。
    BOOL anyTaskVisible = [[LCOSCore sharedInstance] anyTaskViewOnScreen];
    BOOL launcherVisible = [LCOSCore sharedInstance].isLauncherVisible;
    BOOL desktopShouldBeFront = launcherVisible && !anyTaskVisible;
    if (hosting && hosting.superview == root) {
        if (desktopShouldBeFront) {
            if (root.subviews.lastObject != view) {
                [root bringSubviewToFront:view];
                moved = YES;
            }
        } else {
            NSUInteger hostingIndex = [root.subviews indexOfObjectIdenticalTo:hosting];
            NSUInteger viewIndex = [root.subviews indexOfObjectIdenticalTo:view];
            if (viewIndex == NSNotFound || hostingIndex == NSNotFound || viewIndex > hostingIndex) {
                [root insertSubview:view belowSubview:hosting];
                moved = YES;
            }
            // 宿主自己的 SwiftUI 子视图会不时冒到最前，任务容器必须保持在桌面之上。
            if (root.subviews.lastObject != hosting) {
                [root bringSubviewToFront:hosting];
                moved = YES;
            }
        }
    } else if (launcherVisible) {
        [root bringSubviewToFront:view];
    }

    CGRect bounds = root.bounds;
    if (bounds.size.width > 0 && bounds.size.height > 0 && !CGRectEqualToRect(view.frame, bounds)) {
        view.frame = bounds;
        moved = YES;
    }
    if (!moved) return;

    _reassertCount += 1;
    if (_reassertCount <= 16) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Desktop: mount re-asserted index=%lu hosting=%d tasks=%d front=%d launcher=%d",
            (unsigned long)[root.subviews indexOfObjectIdenticalTo:view], hosting != nil,
            anyTaskVisible ? 1 : 0, desktopShouldBeFront ? 1 : 0, launcherVisible ? 1 : 0]];
    }
}

- (void)unmount {
    UIView *view = _mountView;
    if (view && view.superview) [view removeFromSuperview];
    if (_mounted) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Desktop: unmounted from host window"];
    }
    _mountView = nil;
    _hostRoot = nil;
    _hostingView = nil;
    _mounted = NO;
}

@end
