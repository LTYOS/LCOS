#import "LCOSCore+Private.h"
#import "LCOSShellController+Private.h"
#import "LCOSNavigationBar.h"
#import "LCOSLogManager.h"
#import "LCOSTaskRegistry.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

#pragma mark - 单一触摸面

// 一块面，挂在"内容窗口"上的窗口级手势。它不是视图，所以不会因为视图层级把
// 触摸吞掉；也不需要第二份镜像。多指一律不参与：三指下滑退出桌面、以后的
// 桌面双指编辑手势都不会被它吃掉。
@interface LCOSEdgeSurface : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, assign) CGRect stripRect;
@property (nonatomic, readonly) UIWindow *attachedWindow;
@property (nonatomic, copy) void (^onTouchDown)(CGPoint pointInWindow);
@property (nonatomic, copy) void (^onPan)(UIPanGestureRecognizer *gesture);
@property (nonatomic, copy) void (^onTap)(void);
- (void)attachToWindow:(UIWindow *)window;
- (void)detach;
@end

@implementation LCOSEdgeSurface {
    __weak UIWindow *_window;
    UIPanGestureRecognizer *_pan;
    UITapGestureRecognizer *_tap;
    UILongPressGestureRecognizer *_press;
}

- (UIWindow *)attachedWindow {
    return _window;
}

- (void)attachToWindow:(UIWindow *)window {
    if (!window) return;
    if (_window == window && _pan && _pan.view == window) return;
    // 手势在飞时绝不重建：1.0.124 就是因为反复 detach/attach 导致永远识别不了。
    if (_pan && (_pan.state == UIGestureRecognizerStateBegan || _pan.state == UIGestureRecognizerStateChanged)) return;
    [self detach];
    _window = window;

    _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    _pan.maximumNumberOfTouches = 1;
    _pan.delegate = self;
    // 条内起手先把触摸压住；认出横滑后取消应用的触摸，这就是"不穿透"。
    _pan.delaysTouchesBegan = YES;
    _pan.cancelsTouchesInView = YES;
    [window addGestureRecognizer:_pan];

    _tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    _tap.delegate = self;
    _tap.cancelsTouchesInView = YES;
    [_tap requireGestureRecognizerToFail:_pan];
    [window addGestureRecognizer:_tap];

    // 只用来"摸到就亮"，不取消、不延迟任何触摸。
    _press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handlePress:)];
    _press.minimumPressDuration = 0.0;
    _press.allowableMovement = CGFLOAT_MAX;
    _press.numberOfTouchesRequired = 1;
    _press.delegate = self;
    _press.cancelsTouchesInView = NO;
    _press.delaysTouchesBegan = NO;
    [window addGestureRecognizer:_press];
}

- (void)detach {
    if (_pan.view) [_pan.view removeGestureRecognizer:_pan];
    if (_tap.view) [_tap.view removeGestureRecognizer:_tap];
    if (_press.view) [_press.view removeGestureRecognizer:_press];
    _pan = nil;
    _tap = nil;
    _press = nil;
    _window = nil;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    UIWindow *window = _window;
    if (!window) return NO;
    CGPoint point = [touch locationInView:window];
    if (!CGRectContainsPoint(self.stripRect, point)) return NO;
    static NSUInteger LCOSSurfaceTouchLogs = 0;
    if (LCOSSurfaceTouchLogs < 40) {
        LCOSSurfaceTouchLogs += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"EDGE surface touch x=%.0f y=%.0f window=%@", point.x, point.y, NSStringFromClass(window.class)]];
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return NO;
}

// 识别器层不做速度门槛：起手瞬间的速度经常还没起来，那会把慢速手势全部挡死。
// "8pt + 方向偏左"的判定放在 -handleEdge: 的 Changed 里。
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer {
    return YES;
}

- (void)handlePress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan) return;
    CGPoint point = [gesture locationInView:_window];
    if (self.onTouchDown) self.onTouchDown(point);
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateEnded && self.onTap) self.onTap();
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    if (gesture.state == UIGestureRecognizerStateBegan) {
        CGPoint point = [gesture locationInView:_window];
        if (self.onTouchDown) self.onTouchDown(point);
    }
    if (self.onPan) self.onPan(gesture);
}

@end

#pragma mark - Core 侧：一个模式、一条条、一块面

// 文件内先用后定义的方法，提前声明，避免编译告警。
@interface LCOSCore (EdgeInternal)
- (void)edgeSurfaceTouchedAtPoint:(CGPoint)point;
- (void)edgeSurfacePanned:(UIPanGestureRecognizer *)gesture;
@end


@implementation LCOSCore (Edge)

// 模式是唯一判据：条在不在、返回去哪、后台开不开，全都由它决定。
- (LCOSNavigationMode)navigationMode {
    if (self.isBackgroundVisible) return LCOSNavigationModeBackground;
    if (self.isLauncherVisible) return LCOSNavigationModeDesktop;
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    if ([registry activeTaskFromLCOS:YES] != nil) {
        return self.lcosShell.standardGuest ? LCOSNavigationModeStandardApp : LCOSNavigationModeMultitaskApp;
    }
    if ([registry activeTaskFromLCOS:NO] != nil) {
        return self.nativeShell.standardGuest ? LCOSNavigationModeStandardApp : LCOSNavigationModeMultitaskApp;
    }
    return LCOSNavigationModeLiveContainer;
}

- (BOOL)edgeBarAvailable {
    LCOSNavigationMode mode = [self navigationMode];
    return mode == LCOSNavigationModeDesktop ||
           mode == LCOSNavigationModeLiveContainer ||
           mode == LCOSNavigationModeMultitaskApp;
}

// 条和触摸面永远挂在"内容所在的那个窗口"：桌面、LCOS 界面、多任务应用的视图
// 都在宿主窗口里；标准模式应用有自己的窗口盖在我们上面，所以那里天然没有条。
- (UIWindow *)edgeHostWindow {
    // overlay 在宿主窗口之上，1.0.123 的日志证明应用内、桌面、LCOS 界面的边缘触摸
    // 都是它收到的；内容窗口（task.window）一次都没收到过，不能再把它当主窗口。
    UIWindow *overlay = self.overlayWindow;
    if (overlay && !overlay.hidden) return overlay;
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    UIView *task = [registry activeTaskFromLCOS:YES] ?: [registry activeTaskFromLCOS:NO];
    if (task.window) return task.window;
    if (self.launcherContainer.view.window) return self.launcherContainer.view.window;
    return overlay;
}

- (BOOL)edgeSurfaceEnabled {
    return [self edgeBarAvailable];
}

- (CGRect)edgeStripRectInWindow:(UIWindow *)window {
    CGFloat width = window.bounds.size.width;
    CGFloat height = window.bounds.size.height;
    CGFloat zoneWidth = MAX(32.0, width * 0.07);
    CGFloat barHeight = 150.0;
    return CGRectMake(width - zoneWidth, (height - barHeight) / 2 - 44, zoneWidth, barHeight + 88);
}

- (CGRect)edgeBarRectInWindow:(UIWindow *)window {
    CGFloat width = window.bounds.size.width;
    CGFloat height = window.bounds.size.height;
    return CGRectMake(width - 2 - 23.0, (height - 150.0) / 2, 23.0, 150.0);
}

// 谁拥有前台，这次手势就归谁。标准和后台没有目标。
- (LCOSShellController *)edgeTargetShell {
    switch ([self navigationMode]) {
        case LCOSNavigationModeDesktop: return self.lcosShell;
        case LCOSNavigationModeMultitaskApp: {
            LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
            return [registry activeTaskFromLCOS:YES] != nil ? self.lcosShell : self.nativeShell;
        }
        case LCOSNavigationModeLiveContainer: return self.nativeShell;
        default: return nil;
    }
}

- (LCOSNavigationBar *)edgeBar {
    LCOSNavigationBar *bar = objc_getAssociatedObject(self, @selector(edgeBar));
    if (bar) return bar;
    bar = [[LCOSNavigationBar alloc] initWithFrame:CGRectZero];
    bar.userInteractionEnabled = NO;
    bar.alpha = 0;
    objc_setAssociatedObject(self, @selector(edgeBar), bar, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return bar;
}

- (LCOSEdgeSurface *)edgeSurface {
    LCOSEdgeSurface *surface = objc_getAssociatedObject(self, @selector(edgeSurface));
    if (surface) return surface;
    surface = [[LCOSEdgeSurface alloc] init];
    __weak typeof(self) weakSelf = self;
    surface.onTouchDown = ^(CGPoint point) { [weakSelf edgeSurfaceTouchedAtPoint:point]; };
    surface.onTap = ^{ [weakSelf flashEdgeBar]; };
    surface.onPan = ^(UIPanGestureRecognizer *gesture) { [weakSelf edgeSurfacePanned:gesture]; };
    objc_setAssociatedObject(self, @selector(edgeSurface), surface, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return surface;
}

- (void)refreshEdgeSurface {
    UIWindow *window = [self edgeHostWindow];
    BOOL available = [self edgeBarAvailable];
    LCOSNavigationBar *bar = [self edgeBar];
    LCOSEdgeSurface *surface = [self edgeSurface];
    if (!window || !available) {
        [surface detach];
        [bar removeFromSuperview];
        bar.alpha = 0;
        return;
    }
    BOOL windowChanged = (surface.attachedWindow != window);
    surface.stripRect = [self edgeStripRectInWindow:window];
    [surface attachToWindow:window];
    if (bar.superview != window) {
        [bar removeFromSuperview];
        [window addSubview:bar];
    }
    bar.frame = [self edgeBarRectInWindow:window];
    [window bringSubviewToFront:bar];
    if (windowChanged) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: surface ready mode=%ld window=%@ strip=%@",
            (long)[self navigationMode], NSStringFromClass(window.class),
            NSStringFromCGRect(surface.stripRect)]];
    }
}

- (void)edgeSurfaceTouchedAtPoint:(CGPoint)point {
    if (![self edgeBarAvailable]) return;
    LCOSShellController *shell = [self edgeTargetShell];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"EDGE touch down mode=%ld p=(%.0f,%.0f) bar=%.2f tr=%d",
        (long)[self navigationMode], point.x, point.y, self.edgeBar.alpha, shell.transitionActive]];
    [self flashEdgeBar];
}

- (void)edgeSurfacePanned:(UIPanGestureRecognizer *)gesture {
    LCOSShellController *shell = [self edgeTargetShell];
    if (!shell) return;
    [shell handleEdge:gesture];
}

- (void)flashEdgeBar {
    if (![self edgeBarAvailable]) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeEdgeBar) object:nil];
    [self.edgeBar.layer removeAllAnimations];
    self.edgeBar.alpha = 1.0;
    [self performSelector:@selector(fadeEdgeBar) withObject:nil afterDelay:1.5];
}

- (void)fadeEdgeBar {
    if (![self edgeBarAvailable]) { self.edgeBar.alpha = 0; return; }
    [UIView animateWithDuration:0.3 animations:^{ self.edgeBar.alpha = 0; }];
}

@end
