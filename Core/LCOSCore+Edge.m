#import "LCOSCore+Private.h"
#import "LCOSShellController+Private.h"
#import "LCOSNavigationBar.h"
#import "LCOSEdgeZone.h"
#import "LCOSLogManager.h"
#import "LCOSTaskRegistry.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>

#pragma mark - 边缘层专用窗口

// 独立一层窗口：overlay 是否被系统命中、宿主窗口怎么重排，都和它无关。
// 热区几何由 core 算好后写进 stripRect，窗口只做几何判断：落在右边缘 32×238 就
// 强制把触摸交给 LCOSEdgeZone，其余位置一律返回 nil，触摸照常穿透给应用。
//
// 铁律：一扇窗口里如果没有任何可见内容，系统就不再把触摸派发给它（1.0.130 实测：
// 条 alpha=0 之后应用内整段没有 EDGE，hitTest 连一次都没被调用）。
//
// 1.0.135 用 1×1、alpha 0.01 的锚点保活，实测无效——判定看的是覆盖面积，1pt
// 等于没有（1.0.136 用整块热区铺 1% 白才恢复）。
// 1.0.136 的问题是颜色：白色只会提亮，1% 白在深色背景上是一条明显可见的长方形。
// 现在换成**纯黑 alpha 0.004**（1/255），面积与视觉导航条同尺寸（宽=热区宽，
// 高=条高 150）：暗底黑叠黑等于没画，亮底只压暗 1/255。
// 整屏铺底（1.0.132–1.0.134）会让窗口压在所有应用之上，那是应用内点按异常的
// 起因，永远不要恢复。
static const CGFloat kLCOSEdgeVeilAlpha = 0.004;
/// 保活铺底的高度与视觉导航条一致。
static const CGFloat kLCOSEdgeVeilHeight = 150.0;
// 条的空闲透明度：彻底消失。窗口的"活着"只由铺底负责。
static const CGFloat kLCOSEdgeBarIdleAlpha = 0.0;

@interface LCOSEdgeWindow : UIWindow
@property (nonatomic, weak) UIView *touchZone;
@property (nonatomic, assign) CGRect stripRect;
@end

@implementation LCOSEdgeWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *zone = self.touchZone;
    if (!zone || zone.window != self) return nil;
    CGRect strip = self.stripRect;
    if (CGRectIsEmpty(strip) || !CGRectContainsPoint(strip, point)) return nil;
    // 只按几何判断：触摸面自己被谁设成 hidden/透明，都不影响它接住这一下；
    // 返回前再保证一次 UIKit 的派发条件（hidden/alpha/交互三者缺一不可）。
    zone.hidden = NO;
    zone.alpha = 1;
    zone.userInteractionEnabled = YES;
    static NSUInteger LCOSEdgeHitLogs = 0;
    if (LCOSEdgeHitLogs < 80) {
        LCOSEdgeHitLogs += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"EDGE win hit x=%.0f y=%.0f strip=%@", point.x, point.y, NSStringFromCGRect(strip)]];
    }
    return zone;
}
@end

#pragma mark - 条与触摸面的统一容器

// 容器里只装导航条（纯视觉）。将来"应用进后台按卡片实时缩放"时，只对这一层
// 做 transform，视觉条跟着卡片走；触摸面是窗口里的另一块独立视图，永远不动。
// 容器本身不接收触摸。
@interface LCOSEdgeContainerView : UIView
@end

@implementation LCOSEdgeContainerView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || self.alpha < 0.01 || !self.isUserInteractionEnabled) return nil;
    for (UIView *subview in self.subviews.reverseObjectEnumerator) {
        if (subview.hidden || subview.alpha < 0.01 || !subview.isUserInteractionEnabled) continue;
        CGPoint localPoint = [subview convertPoint:point fromView:self];
        UIView *hit = [subview hitTest:localPoint withEvent:event];
        if (hit) return hit;
    }
    return nil;
}
@end

#pragma mark - Core 侧：一个模式、一条条、一块面

// 触摸面是一块真实视图（1.0.118 用过的 LCOSEdgeZone）。1.0.124–1.0.127 先后
// 试过窗口级手势、宿主窗口挂载，都因为"overlay 不是触摸目标"或"宿主把应用容器
// 提到最前"而失效。这版固定在 overlay：它是唯一始终在所有内容之上的窗口，每次
// 边缘触摸都会进它的 hitTest，由 hitTest 直接把触摸交给视图。仍然只有一块面，
// 标准模式与后台页没有它。

// 文件内先用后定义的方法，提前声明，避免编译告警。
@interface LCOSCore (EdgeInternal)
- (void)edgeSurfaceTouchedAtPoint:(CGPoint)point;
- (void)edgeSurfacePanned:(UIPanGestureRecognizer *)gesture;
- (void)logEdgeSurfaceStateWithMode:(LCOSNavigationMode)mode
                          available:(BOOL)available
                              modal:(BOOL)modal
                             hidden:(BOOL)hidden
                           barAlpha:(CGFloat)barAlpha
                              scene:(BOOL)hasScene;
- (void)beginEdgeCompositeGateWithReason:(NSString *)reason;
- (void)validateEdgeWindowCompositeWithAttempt:(NSUInteger)attempt;
- (void)scheduleEdgeWindowCompositeValidationWithAttempt:(NSUInteger)attempt;
- (void)resumePendingEdgeFadeInIfReady;
- (void)clearEdgePendingFadeIn;
- (void)registerEdgeFadeInObserver;
@end


// 一次手势只归一个 shell：起手时定下来，Changed/Ended 都交给它。
// 以前每个事件都重新解析 edgeTargetShell，手势中途进了后台，抬手那一下就被
// 换成"后台页"处理，同一段位移就成了"后台右滑回桌面"。
static __weak LCOSShellController *LCOSEdgeGestureShell = nil;

// 边缘层状态判据：刷新出口只在值变化时记一行。谁把窗口藏起来、谁把条清零，
// 日志里必须能对上时刻（v1.0.190 起用来定位冷启动白条硬亮）。
static NSString *LCOSEdgeSurfaceLastState = nil;

// 打开应用时的淡入若因窗口还没上屏被推迟，把 hold 记在这里，等上屏校验通过
// 补起一次；只补一次，被模式/模态/触摸取消即清。
static NSTimeInterval LCOSEdgePendingFadeInHold = 0;
static id LCOSEdgeFadeInObserver = nil;
static NSUInteger LCOSEdgeBarFadeGeneration = 0;

// v1.0.191 真上屏门禁：unhide 只代表模型层"想显示"，不等于窗口已经合成上屏。
// 由 -beginEdgeCompositeGateWithReason: 在 CATransaction completion + 下一 runloop
// 校验 windowScene/isHidden/alpha/presentationLayer，通过后记下 stamp；淡入只认 stamp。
static CFTimeInterval LCOSEdgeWindowFirstComposite = 0;
static CFTimeInterval LCOSEdgeCompositeRequestedAt = 0;
static BOOL LCOSEdgeCompositeArmed = NO;
static NSUInteger LCOSEdgeCompositeGeneration = 0;

@implementation LCOSCore (Edge)

// 模式是唯一判据：条在不在、返回去哪、后台开不开，全都由它决定。
- (LCOSNavigationMode)navigationMode {
    if (self.isBackgroundVisible) return LCOSNavigationModeBackground;
    // 桌面只有在"舞台上没有任务"时才算桌面。从后台点卡片恢复应用的一瞬间，
    // isLauncherVisible 可能还没退下来，这里用任务标记兜住，避免把应用判成桌面。
    BOOL taskOnStage = self.lcosShell.hasActiveTask || self.nativeShell.hasActiveTask;
    if (self.isLauncherVisible && !taskOnStage) return LCOSNavigationModeDesktop;
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    if ([registry activeTaskFromLCOS:YES] != nil) {
        return self.lcosShell.standardGuest ? LCOSNavigationModeStandardApp : LCOSNavigationModeMultitaskApp;
    }
    if ([registry activeTaskFromLCOS:NO] != nil) {
        return self.nativeShell.standardGuest ? LCOSNavigationModeStandardApp : LCOSNavigationModeMultitaskApp;
    }
    if (self.isLauncherVisible) return LCOSNavigationModeDesktop;
    return LCOSNavigationModeLiveContainer;
}

// 触摸面此刻要不要工作：后台页也要，但那里不显示导航条。
- (BOOL)edgeSurfaceEnabled {
    LCOSNavigationMode mode = [self navigationMode];
    return mode == LCOSNavigationModeDesktop ||
           mode == LCOSNavigationModeLiveContainer ||
           mode == LCOSNavigationModeMultitaskApp ||
           mode == LCOSNavigationModeBackground;
}

// 导航条此刻要不要显示：后台页不显示，摸到也不亮。
- (BOOL)edgeBarVisible {
    LCOSNavigationMode mode = [self navigationMode];
    return mode == LCOSNavigationModeDesktop ||
           mode == LCOSNavigationModeLiveContainer ||
           mode == LCOSNavigationModeMultitaskApp;
}

// 边缘层自己的窗口：绑到当前前台内容所在的场景，层级压在系统弹窗之下。
// 1.0.128 用 overlay 时，应用稳定后系统不再把边缘触摸交给它（日志里连 HIT
// 都没有），所以改成独立窗口，不再赌"哪个窗口被命中"。
- (UIWindowScene *)edgeActiveScene {
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    UIWindow *overlay = self.overlayWindow;
    UIView *launcher = self.launcherContainer.view;
    UIWindow *launcherWindow = launcher.window;
    // 宿主主窗口 / overlay / launcher 的场景优先，且必须是前台激活的；
    // 任务窗口所在场景只在前台激活时才算候选（后台/已断开场景不迁移窗口）。
    UIWindow *windows[3] = { host, overlay, launcherWindow };
    for (NSUInteger i = 0; i < 3; i++) {
        UIWindowScene *scene = windows[i].windowScene;
        if (scene && scene.activationState == UISceneActivationStateForegroundActive) return scene;
    }
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    UIView *task = [registry activeTaskFromLCOS:YES] ?: [registry activeTaskFromLCOS:NO];
    UIWindowScene *taskScene = task.window.windowScene;
    if (taskScene && taskScene.activationState == UISceneActivationStateForegroundActive) return taskScene;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class] &&
            scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
    }
    // 没有前台激活场景时保留边缘窗口现有场景，避免把在屏窗口搬到后台 scene。
    LCOSEdgeWindow *current = objc_getAssociatedObject(self, @selector(edgeWindow));
    if (current.windowScene) return current.windowScene;
    for (NSUInteger i = 0; i < 3; i++) {
        UIWindow *window = windows[i];
        if (window.windowScene) return window.windowScene;
    }
    if (taskScene) return taskScene;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if ([scene isKindOfClass:UIWindowScene.class]) return (UIWindowScene *)scene;
    }
    return nil;
}

- (LCOSEdgeWindow *)edgeWindow {
    LCOSEdgeWindow *window = objc_getAssociatedObject(self, @selector(edgeWindow));
    if (window) return window;
    UIWindowScene *scene = [self edgeActiveScene];
    if (!scene) return nil;
    window = [[LCOSEdgeWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelAlert - 1.0;
    window.backgroundColor = UIColor.clearColor;
    window.hidden = YES;
    UIViewController *root = [[UIViewController alloc] init];
    // 根视图保持完全透明：整屏可见内容会让窗口挡在所有应用之上。
    // 保活交给 refreshEdgeSurface 里那颗 1×1 锚点。
    root.view.backgroundColor = UIColor.clearColor;
    window.rootViewController = root;
    objc_setAssociatedObject(self, @selector(edgeWindow), window, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: window created level=%.0f", window.windowLevel]];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(edgeSceneDidChange:)
                                               name:UISceneDidActivateNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(edgeSceneDidChange:)
                                               name:UISceneWillDeactivateNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(edgeSceneDidChange:)
                                               name:UISceneWillConnectNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(edgeSceneDidChange:)
                                               name:UISceneDidDisconnectNotification object:nil];
    return window;
}

- (void)edgeSceneDidChange:(NSNotification *)notification {
    UIWindowScene *scene = [notification.object isKindOfClass:UIWindowScene.class] ? notification.object : nil;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: host scene notification=%@ scene=%@ state=%ld windows=%lu t=%.3f",
        notification.name, scene ? NSStringFromClass(scene.class) : @"none",
        scene ? (long)scene.activationState : -1L,
        scene ? (unsigned long)scene.windows.count : 0UL, CACurrentMediaTime()]];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshEdgeSurface];
    });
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
        case LCOSNavigationModeBackground:
            // 后台页也归"谁在显示后台"的 shell 管：右滑回桌面由它执行。
            return self.lcosShell.isBackgroundVisible ? self.lcosShell : self.nativeShell;
        default: return nil;
    }
}

// 保活铺底：与视觉导航条同高（150）、与热区同宽（32），纯黑 alpha 0.004。
// 条空闲时是 0，这扇窗口靠它"有内容"；它不接收触摸，命中全交给 LCOSEdgeZone。
// 只有 0.004 的纯黑：暗色背景上等于没画，亮色背景上只压暗 1/255，肉眼不可见。
- (UIView *)edgeVeilView {
    UIView *veil = objc_getAssociatedObject(self, @selector(edgeVeilView));
    if (veil) return veil;
    veil = [[UIView alloc] initWithFrame:CGRectZero];
    veil.userInteractionEnabled = NO;
    veil.backgroundColor = [UIColor colorWithWhite:0.0 alpha:kLCOSEdgeVeilAlpha];
    objc_setAssociatedObject(self, @selector(edgeVeilView), veil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return veil;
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

// 只装导航条的容器。未来做"跟随应用窗口缩放"时，对这一层设置 transform。
- (UIView *)edgeContainerView {
    UIView *container = objc_getAssociatedObject(self, @selector(edgeContainerView));
    if (container) return container;
    container = [[LCOSEdgeContainerView alloc] initWithFrame:CGRectZero];
    container.backgroundColor = UIColor.clearColor;
    container.userInteractionEnabled = YES;
    objc_setAssociatedObject(self, @selector(edgeContainerView), container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return container;
}

// 预留接口：应用卡片实时缩放时把同一个 transform 交给"只装条"的容器，
// 视觉条跟随卡片；触摸面在窗口里独立一块，永远不动。这一版不调用，恒为 identity。
- (void)setEdgeChromeTransform:(CGAffineTransform)transform {
    [self edgeContainerView].transform = transform;
}

- (LCOSEdgeZone *)edgeSurface {
    LCOSEdgeZone *zone = objc_getAssociatedObject(self, @selector(edgeSurface));
    if (zone) return zone;
    zone = [[LCOSEdgeZone alloc] initWithFrame:CGRectZero];
    // 接收面本身保持透明：保活交给同尺寸的黑色铺底（见 edgeVeilView）。
    zone.backgroundColor = UIColor.clearColor;
    zone.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
                            UIViewAutoresizingFlexibleTopMargin |
                            UIViewAutoresizingFlexibleBottomMargin;
    __weak typeof(self) weakSelf = self;
    zone.onTouchDown = ^(CGPoint point) { [weakSelf edgeSurfaceTouchedAtPoint:point]; };
    zone.onTap = ^{ [weakSelf flashEdgeBar]; };
    zone.onPan = ^(UIPanGestureRecognizer *gesture) { [weakSelf edgeSurfacePanned:gesture]; };
    objc_setAssociatedObject(self, @selector(edgeSurface), zone, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return zone;
}

- (void)logEdgeSurfaceStateWithMode:(LCOSNavigationMode)mode
                          available:(BOOL)available
                              modal:(BOOL)modal
                             hidden:(BOOL)hidden
                           barAlpha:(CGFloat)barAlpha
                              scene:(BOOL)hasScene {
    NSString *state = [NSString stringWithFormat:
        @"mode=%ld available=%d modal=%d hidden=%d bar=%.2f scene=%d retract=%d",
        (long)mode, available ? 1 : 0, modal ? 1 : 0, hidden ? 1 : 0,
        barAlpha, hasScene ? 1 : 0, self.edgeBarRetractPending ? 1 : 0];
    if ([state isEqualToString:LCOSEdgeSurfaceLastState]) return;
    LCOSEdgeSurfaceLastState = state;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: surface changed %@ t=%.3f", state, CACurrentMediaTime()]];
}

- (void)refreshEdgeSurface {
    LCOSEdgeZone *zone = [self edgeSurface];
    LCOSNavigationBar *bar = [self edgeBar];
    UIView *container = [self edgeContainerView];
    LCOSEdgeWindow *window = [self edgeWindow];
    LCOSNavigationMode mode = [self navigationMode];
    // 面是否工作与条是否显示是两件事：后台页面要工作（右滑回桌面），但条不显示。
    BOOL available = [self edgeSurfaceEnabled];
    // 模态页面（设置、弹窗）优先接收触摸，边缘层这时整体退出。
    BOOL modal = (self.overlayWindow.rootViewController.presentedViewController != nil);
    if (!available || modal) [self clearEdgePendingFadeIn];
    if (!window || !available || modal) {
        BOOL wasShown = window && !window.hidden;
        window.hidden = YES;
        bar.alpha = 0;
        if (wasShown || LCOSEdgeWindowFirstComposite > 0 || LCOSEdgeCompositeArmed) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Edge: window hidden mode=%ld available=%d modal=%d compositeReset=1 t=%.3f",
                (long)mode, available ? 1 : 0, modal ? 1 : 0, CACurrentMediaTime()]];
        }
        LCOSEdgeWindowFirstComposite = 0;
        LCOSEdgeCompositeArmed = NO;
        LCOSEdgeCompositeGeneration += 1;
        [self logEdgeSurfaceStateWithMode:mode available:available modal:modal
                                   hidden:YES barAlpha:0 scene:(window.windowScene != nil)];
        return;
    }
    if (![self edgeBarVisible]) [self clearEdgePendingFadeIn];
    if (![self edgeBarVisible] && !self.edgeBarRetractPending) bar.alpha = 0;
    UIWindowScene *scene = [self edgeActiveScene];
    BOOL sceneChanged = scene && window.windowScene != scene;
    BOOL wasHidden = window.hidden;
    // 把"换 scene + unhide + 挂条"和门禁的 completion 放进同一个 CATransaction：
    // 以前 completion 挂在一个空事务上，和窗口变更不是同一次提交，校验可能
    // 早于窗口真正提交。retry 没有窗口变更，也走同一条路。
    BOOL needsGate = sceneChanged || wasHidden ||
        (LCOSEdgeWindowFirstComposite <= 0 && !LCOSEdgeCompositeArmed);
    if (needsGate) [CATransaction begin];
    if (sceneChanged) {
        // 迁移先隐藏：同一个 CATransaction 内 hidden→换 scene→unhide，只提交一次。
        window.hidden = YES;
        window.windowScene = scene;
        LCOSEdgeWindowFirstComposite = 0;
        LCOSEdgeCompositeArmed = NO;
        LCOSEdgeCompositeGeneration += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: window moved to active scene state=%ld hiddenTransition=1 t=%.3f",
            scene ? (long)scene.activationState : -1L, CACurrentMediaTime()]];
    }
    UIView *root = window.rootViewController.view ?: window;
    window.hidden = NO;
    window.touchZone = zone;
    CGRect strip = [self edgeStripRectInWindow:window];
    // 铺底：宽=热区宽（32），高=条高（150），垂直居中——和条的位置完全一致。
    UIView *veil = [self edgeVeilView];
    if (veil.superview != root) {
        [veil removeFromSuperview];
        [root addSubview:veil];
    }
    veil.frame = CGRectMake(CGRectGetMinX(strip),
                            CGRectGetMidY(strip) - kLCOSEdgeVeilHeight / 2.0,
                            strip.size.width, kLCOSEdgeVeilHeight);
    BOOL moved = (container.superview != root);
    if (moved) {
        [container removeFromSuperview];
        [root addSubview:container];
    }
    // 容器只装条：跟随卡片缩放时只对它做 transform，触摸面永远不动。
    container.frame = window.bounds;
    if (bar.superview != container) {
        [bar removeFromSuperview];
        [container addSubview:bar];
    }
    // transform 不是 identity 时不能改 frame：进场跟手阶段条正带着缩放，
    // 这时候写 frame 会把条的尺寸/位置算歪。等它回到 identity 再对位。
    if (CGAffineTransformIsIdentity(bar.transform)) {
        bar.frame = [self edgeBarRectInWindow:window];
    }
    [container bringSubviewToFront:bar];
    if (zone.superview != root) {
        [zone removeFromSuperview];
        [root addSubview:zone];
    }
    zone.frame = strip;
    // 窗口 hitTest 只看这一份几何，别再自己算一遍。
    window.stripRect = strip;
    [root bringSubviewToFront:container];
    [root bringSubviewToFront:zone];
    if (moved) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: chrome ready mode=%ld strip=%@ level=%.0f t=%.3f",
            (long)mode, NSStringFromCGRect(strip), window.windowLevel, CACurrentMediaTime()]];
    }
    if (needsGate) {
        // 上次校验次数用尽后还没拿到 stamp：这次 refresh 的 retry 再试一轮（最多 3 次）。
        NSString *reason = sceneChanged ? @"scene-change" : (wasHidden ? @"unhide" : @"retry");
        [self beginEdgeCompositeGateWithReason:reason];
        [CATransaction commit];
    }
    [self logEdgeSurfaceStateWithMode:mode available:available modal:modal
                               hidden:window.hidden barAlpha:bar.alpha
                                scene:(window.windowScene != nil)];
    // 上一次因窗口未上屏被推迟的淡入：确认条真的在屏上就补起，只补一次。
    [self resumePendingEdgeFadeInIfReady];
}

- (void)clearEdgePendingFadeIn {
    LCOSEdgePendingFadeInHold = 0;
    LCOSEdgeBarFadeGeneration += 1;
    if (LCOSEdgeFadeInObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:LCOSEdgeFadeInObserver];
        LCOSEdgeFadeInObserver = nil;
    }
}

- (void)registerEdgeFadeInObserver {
    if (LCOSEdgeFadeInObserver) return;
    __weak typeof(self) weakSelf = self;
    LCOSEdgeFadeInObserver = [NSNotificationCenter.defaultCenter
        addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *note) {
            LCOSCore *strongSelf = weakSelf;
            if (!strongSelf || LCOSEdgePendingFadeInHold <= 0) return;
            UIWindowScene *scene = [note.object isKindOfClass:UIWindowScene.class] ? note.object : nil;
            if (!scene || scene.activationState != UISceneActivationStateForegroundActive) return;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Edge: bar fade-in scene activated retry hold=%.2f t=%.3f",
                LCOSEdgePendingFadeInHold, CACurrentMediaTime()]];
            [strongSelf refreshEdgeSurface];
            [strongSelf resumePendingEdgeFadeInIfReady];
        }];
}

- (void)resumePendingEdgeFadeInIfReady {
    if (LCOSEdgePendingFadeInHold <= 0) return;
    if (![self edgeBarOnScreen]) {
        [self registerEdgeFadeInObserver];
        return;
    }
    NSTimeInterval hold = LCOSEdgePendingFadeInHold;
    LCOSEdgePendingFadeInHold = 0;
    if (LCOSEdgeFadeInObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:LCOSEdgeFadeInObserver];
        LCOSEdgeFadeInObserver = nil;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: bar fade-in resumed (window on screen) hold=%.2f t=%.3f",
        hold, CACurrentMediaTime()]];
    [self fadeInEdgeBarThenHold:hold];
}

- (void)edgeSurfaceTouchedAtPoint:(CGPoint)point {
    if (![self edgeSurfaceEnabled]) return;
    LCOSEdgeZone *zone = [self edgeSurface];
    UIWindow *window = zone.window;
    CGPoint inWindow = window ? [zone convertPoint:point toView:window] : point;
    LCOSShellController *shell = [self edgeTargetShell];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"EDGE surface touch window=%@ x=%.0f y=%.0f",
        window ? NSStringFromClass(window.class) : @"none", inWindow.x, inWindow.y]];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"EDGE touch down mode=%ld p=(%.0f,%.0f) bar=%.2f tr=%d",
        (long)[self navigationMode], inWindow.x, inWindow.y, self.edgeBar.alpha, shell.transitionActive]];
    // 后台页没有条：摸到只记日志，不点亮。
    if ([self edgeBarVisible]) [self flashEdgeBar];
}

- (void)edgeSurfacePanned:(UIPanGestureRecognizer *)gesture {
    UIWindow *window = gesture.view.window;
    if (gesture.state == UIGestureRecognizerStateBegan) {
        CGPoint translation = [gesture translationInView:window];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"EDGE pan began t=(%.0f,%.0f)", translation.x, translation.y]];
    } else if (gesture.state == UIGestureRecognizerStateEnded ||
               gesture.state == UIGestureRecognizerStateCancelled ||
               gesture.state == UIGestureRecognizerStateFailed) {
        CGPoint translation = [gesture translationInView:window];
        CGPoint velocity = [gesture velocityInView:window];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"EDGE pan ended state=%ld t=(%.0f,%.0f) v=(%.0f,%.0f)",
            (long)gesture.state, translation.x, translation.y, velocity.x, velocity.y]];
    }
    LCOSShellController *shell = nil;
    if (gesture.state == UIGestureRecognizerStateBegan) {
        shell = [self edgeTargetShell];
        LCOSEdgeGestureShell = shell;
        if (shell) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"EDGE gesture bound shell=%@", shell.name]];
        }
    } else {
        shell = LCOSEdgeGestureShell ?: [self edgeTargetShell];
    }
    BOOL finished = (gesture.state == UIGestureRecognizerStateEnded ||
                     gesture.state == UIGestureRecognizerStateCancelled ||
                     gesture.state == UIGestureRecognizerStateFailed);
    if (!shell) {
        if (finished) LCOSEdgeGestureShell = nil;
        return;
    }
    if (gesture.state == UIGestureRecognizerStateBegan) {
        // 真正开始拖动：停掉点亮时的回弹，条从此交给跟手进度控制。
        LCOSNavigationBar *bar = self.edgeBar;
        [bar.layer removeAllAnimations];
        bar.transform = CGAffineTransformIdentity;
        bar.alpha = 1.0;
    }
    [shell handleEdge:gesture];
    if (finished) LCOSEdgeGestureShell = nil;
}

// 点一下的反馈沿用 1.0.118 的动画：先亮到 0.85，往左顶 3pt，再弹簧回位，
// 1.5 秒后淡出。不是硬切 alpha。
- (void)flashEdgeBar {
    if (![self edgeBarVisible]) return;
    [self clearEdgePendingFadeIn];
    LCOSNavigationBar *bar = self.edgeBar;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeEdgeBar) object:nil];
    [bar.layer removeAllAnimations];
    bar.transform = CGAffineTransformIdentity;
    bar.alpha = 0.85;
    [UIView animateWithDuration:0.12 delay:0
        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
        animations:^{
            bar.transform = CGAffineTransformMakeTranslation(-3, 0);
        } completion:^(BOOL finished) {
            // 动画被打断（例如手指已经开始拖动）就不再回弹，条交给跟手进度。
            if (!finished) return;
            [UIView animateWithDuration:0.42 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.15
                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                animations:^{
                    bar.transform = CGAffineTransformIdentity;
                } completion:nil];
        }];
    [self performSelector:@selector(fadeEdgeBar) withObject:nil afterDelay:1.5];
}

- (void)fadeEdgeBar {
    LCOSEdgeBarFadeGeneration += 1;
    // 条可以真正淡到 0：窗口靠那块黑色铺底保持"有内容"，不再需要条兼职。
    // 若这一版条又摸不出来，只调 kLCOSEdgeVeilAlpha（0.004 → 0.01）即可。
    if (![self edgeBarVisible]) { self.edgeBar.alpha = kLCOSEdgeBarIdleAlpha; return; }
    [UIView animateWithDuration:0.3 animations:^{ self.edgeBar.alpha = kLCOSEdgeBarIdleAlpha; }];
}

- (void)beginEdgeCompositeGateWithReason:(NSString *)reason {
    LCOSEdgeWindow *window = [self edgeWindow];
    if (!window) return;
    LCOSEdgeWindowFirstComposite = 0;
    LCOSEdgeCompositeArmed = YES;
    LCOSEdgeCompositeRequestedAt = CACurrentMediaTime();
    LCOSEdgeCompositeGeneration += 1;
    NSUInteger generation = LCOSEdgeCompositeGeneration;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: window composite gate armed reason=%@ hidden=%d scene=%d alpha=%.2f t=%.3f",
        reason, window.hidden ? 1 : 0, window.windowScene ? 1 : 0, window.alpha,
        LCOSEdgeCompositeRequestedAt]];
    __weak typeof(self) weakSelf = self;
    // 调用方（-refreshEdgeSurface）已经把窗口变更放进同一个 CATransaction；
    // 这里只给当前事务挂 completion。等它提交后再下一 runloop 校验呈现层。
    [CATransaction setCompletionBlock:^{
        dispatch_async(dispatch_get_main_queue(), ^{
            LCOSCore *strongSelf = weakSelf;
            if (!strongSelf || LCOSEdgeCompositeGeneration != generation) return;
            [strongSelf scheduleEdgeWindowCompositeValidationWithAttempt:1];
        });
    }];
}

- (void)scheduleEdgeWindowCompositeValidationWithAttempt:(NSUInteger)attempt {
    __weak typeof(self) weakSelf = self;
    NSUInteger generation = LCOSEdgeCompositeGeneration;
    // 一次 1/60 秒的等待：给渲染服务器一拍把窗口真正合成上屏。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC / 60.0)),
                   dispatch_get_main_queue(), ^{
        LCOSCore *strongSelf = weakSelf;
        if (!strongSelf || LCOSEdgeCompositeGeneration != generation) return;
        [strongSelf validateEdgeWindowCompositeWithAttempt:attempt];
    });
}

- (void)validateEdgeWindowCompositeWithAttempt:(NSUInteger)attempt {
    LCOSEdgeWindow *window = [self edgeWindow];
    if (!window) return;
    BOOL valid = NO;
    if (!window.hidden && window.windowScene != nil && window.alpha >= 0.99) {
        CALayer *presentation = (CALayer *)[window.layer presentationLayer];
        UIView *root = window.rootViewController.view;
        if (presentation && !presentation.hidden && presentation.opacity >= 0.99 &&
            root && root.window == window) {
            valid = YES;
        }
    }
    CFTimeInterval now = CACurrentMediaTime();
    if (valid) {
        LCOSEdgeWindowFirstComposite = now;
        LCOSEdgeCompositeArmed = NO;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: edgeWindowFirstComposite windowScene=%d hidden=%d alpha=%.2f presented=%d attempt=%lu delay=%.1fms t=%.3f",
            window.windowScene ? 1 : 0, window.hidden ? 1 : 0, window.alpha, 1,
            (unsigned long)attempt, (now - LCOSEdgeCompositeRequestedAt) * 1000.0, now]];
        [self resumePendingEdgeFadeInIfReady];
        return;
    }
    if (attempt < 3) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: composite not ready attempt=%lu hidden=%d scene=%d alpha=%.2f rootInWindow=%d t=%.3f",
            (unsigned long)attempt, window.hidden ? 1 : 0, window.windowScene ? 1 : 0,
            window.alpha, window.rootViewController.view.window == window ? 1 : 0, now]];
        [self scheduleEdgeWindowCompositeValidationWithAttempt:attempt + 1];
        return;
    }
    // 3 次都没拿到呈现层：放弃本轮 stamp；下一次 refreshEdgeSurface 会重新起门禁。
    LCOSEdgeCompositeArmed = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: edgeWindowFirstComposite failed attempts=%lu hidden=%d scene=%d alpha=%.2f t=%.3f",
        (unsigned long)attempt, window.hidden ? 1 : 0, window.windowScene ? 1 : 0,
        window.alpha, now]];
}

// 条此刻是不是真的在屏幕上：模式可见、边缘窗口已显示并绑好场景、窗口已经过
// 合成校验（stamp > 0）、条在窗内。淡入只认这条判据：窗口还没呈现就起 0.18 秒
// 动画，动画会在上屏之前跑完，上屏那一帧条直接是 0.85（冷启动"白条硬亮一下"）。
- (BOOL)edgeBarOnScreen {
    if (![self edgeBarVisible]) return NO;
    LCOSEdgeWindow *window = [self edgeWindow];
    if (!window || window.hidden || !window.windowScene) return NO;
    if (window.windowScene.activationState != UISceneActivationStateForegroundActive) return NO;
    if (LCOSEdgeWindowFirstComposite <= 0) return NO;
    LCOSNavigationBar *bar = self.edgeBar;
    if (bar == nil || bar.hidden || bar.window != window) return NO;
    CALayer *windowPresentation = (CALayer *)[window.layer presentationLayer];
    if (!windowPresentation || windowPresentation.hidden || windowPresentation.opacity < 0.99) return NO;
    return YES;
}

- (NSString *)edgeWindowStateString {
    LCOSEdgeWindow *window = [self edgeWindow];
    UIWindowScene *scene = window.windowScene;
    return [NSString stringWithFormat:
        @"edge.h=%d edge.scene=%p edge.act=%ld edge.level=%.0f edge.key=%d",
        window ? (window.hidden ? 1 : 0) : -1,
        scene, scene ? (long)scene.activationState : -1L,
        window ? window.windowLevel : -1.0,
        window && window.isKeyWindow ? 1 : 0];
}

- (NSString *)edgeProbeStateString {
    LCOSEdgeWindow *window = [self edgeWindow];
    LCOSNavigationBar *bar = self.edgeBar;
    CALayer *presentation = (CALayer *)[bar.layer presentationLayer];
    CGFloat presented = presentation ? presentation.opacity : -1.0;
    // v1.0.196 屏面旧帧判据：除了呈现值，还记录条上现有动画的 key / beginTime 与
    // 呈现层位移。旧帧重放时模型与窗口签名都可能不变，只有呈现层会在动画结束后
    // 整段回退再重播；有 beginTime 才能分辨"新的淡入"还是"旧的动画在重放"。
    NSArray<NSString *> *animationKeys = bar.layer.animationKeys;
    NSString *animationKey = animationKeys.count ? animationKeys.firstObject : @"-";
    CAAnimation *animation = animationKeys.count ? [bar.layer animationForKey:animationKey] : nil;
    CFTimeInterval beginTime = animation ? animation.beginTime : 0.0;
    CGFloat presentedX = presentation ? presentation.transform.m41 : 0.0;
    UIWindowScene *scene = window.windowScene;
    return [NSString stringWithFormat:
        @"edge.h=%d edge.scene=%p edge.act=%ld edge.level=%.0f edge.key=%d edge.bar=%d bar.a=%.2f bar.p=%.2f bar.anim=%lu bar.key=%@ bar.begin=%.3f bar.px=%.2f bar.on=%d edge.comp=%d edge.compT=%.3f edge.armed=%d",
        window ? (window.hidden ? 1 : 0) : -1,
        scene, scene ? (long)scene.activationState : -1L,
        window ? window.windowLevel : -1.0,
        window && window.isKeyWindow ? 1 : 0,
        window ? 1 : 0,
        bar ? bar.alpha : -1.0,
        presented,
        (unsigned long)animationKeys.count,
        animationKey ?: @"-",
        beginTime,
        presentedX,
        [self edgeBarOnScreen] ? 1 : 0,
        LCOSEdgeWindowFirstComposite > 0 ? 1 : 0,
        LCOSEdgeWindowFirstComposite,
        LCOSEdgeCompositeArmed ? 1 : 0];
}

// 打开应用 / 从卡片回应用：同一套淡入 → 停 hold 秒 → 淡出。
- (void)fadeInEdgeBarThenHold:(NSTimeInterval)hold {
    LCOSNavigationBar *bar = self.edgeBar;
    if (![self edgeBarOnScreen]) {
        // 窗口未上屏或目标 scene 未前台激活：只记 hold，等上屏/scene 激活回调再起播；
        // 条淡入不作呈现门禁，也不让 0.18 秒动画在不可见时白跑。
        LCOSEdgePendingFadeInHold = hold;
        [bar.layer removeAllAnimations];
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        bar.alpha = 0;
        [CATransaction commit];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: bar fade-in deferred (window/scene not ready) hold=%.2f bar.a=%.2f edge.comp=%d armed=%d sceneAct=%ld hidden=%d t=%.3f",
            hold, bar.alpha, LCOSEdgeWindowFirstComposite > 0 ? 1 : 0,
            LCOSEdgeCompositeArmed ? 1 : 0,
            bar.window.windowScene ? (long)bar.window.windowScene.activationState : -1L,
            bar.window ? (bar.window.hidden ? 1 : 0) : -1, CACurrentMediaTime()]];
        if (!LCOSEdgeFadeInObserver) [self registerEdgeFadeInObserver];
        return;
    }
    LCOSEdgePendingFadeInHold = 0;
    if (LCOSEdgeFadeInObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:LCOSEdgeFadeInObserver];
        LCOSEdgeFadeInObserver = nil;
    }
    LCOSEdgeBarFadeGeneration += 1;
    NSUInteger generation = LCOSEdgeBarFadeGeneration;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Edge: bar fade-in start hold=%.2f layer=opacity duration=0.18 t=%.3f",
        hold, CACurrentMediaTime()]];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(fadeEdgeBar) object:nil];
    [bar.layer removeAllAnimations];
    bar.transform = CGAffineTransformIdentity;
    // 单条 CA layer opacity 动画：模型立刻是终值，presentation 从 0 走到 0.85。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    bar.alpha = 0.85;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(0.0);
    fade.toValue = @(0.85);
    fade.duration = 0.18;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [bar.layer addAnimation:fade forKey:@"lcos.edge.bar.fadein"];
    [CATransaction commit];
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCOSCore *strongSelf = weakSelf;
        if (!strongSelf || LCOSEdgeBarFadeGeneration != generation) return;
        CFTimeInterval completionNow = CACurrentMediaTime();
        if (![strongSelf edgeBarOnScreen]) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Edge: bar fade-in abandoned (window/scene off screen) edge.comp=%d armed=%d t=%.3f",
                LCOSEdgeWindowFirstComposite > 0 ? 1 : 0, LCOSEdgeCompositeArmed ? 1 : 0,
                completionNow]];
            return;
        }
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Edge: bar fade-in completed hold=%.2f edge.comp=%d t=%.3f",
            hold, LCOSEdgeWindowFirstComposite > 0 ? 1 : 0, completionNow]];
        [strongSelf performSelector:@selector(fadeEdgeBar) withObject:nil afterDelay:MAX(0.3, hold)];
    });
}

@end
