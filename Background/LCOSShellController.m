#import "LCOSShellController.h"
#import "LCOSTaskRegistry.h"
#import "LCOSBackgroundView.h"
#import "LCOSNavigationBar.h"
#import "LCOSLogManager.h"
#import "LCOSPassThroughWindow.h"
#import "LCOSLaunchBridge.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSAppModel.h"
#import "LCOSCore.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSEdgeZone.h"
#import "LCOSCore+Private.h"
#import "LCOSLauncherView.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>


#import "LCOSShellController+Private.h"

@implementation LCOSShellController

- (instancetype)initWithOverlay:(UIWindow *)overlay fromLCOS:(BOOL)fromLCOS {
    self = [super init];
    if (self) {
        _fromLCOS = fromLCOS;
        _overlay = overlay;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(hostTaskDidExit:) name:@"LCOSTaskDidExitNotification" object:nil];
        [self setupNavigation];
    }
    return self;
}

- (UIView *)root { return self.overlay.rootViewController.view; }
- (LCOSTaskRegistry *)tasks { return [LCOSTaskRegistry shared]; }
- (NSString *)name { return self.fromLCOS ? @"LCOSShell" : @"NativeShell"; }

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)hostTaskDidExit:(NSNotification *)notification {
    UIView *task = [notification.object isKindOfClass:UIView.class] ? notification.object : nil;
    if (!task) return;
    if (self.isBackgroundVisible) [self.switcher removeTaskFromCards:task];
    if (self.activeTask == task) {
        [self restoreTaskStage];
        self.activeTask = nil;
        self.hasActiveTask = NO;
        [self resetTransition];
    }
    // Closing the last app from the switcher lands on the LCOS desktop, never on
    // an empty switcher or the host's native interface.
    if (self.isBackgroundVisible && [self.tasks runningTasksFromLCOS:self.fromLCOS].count == 0) {
        [self hideBackground];
    }
}

- (void)setLauncherView:(UIView *)launcherView { _launcherView = launcherView; }

- (void)bringSystemChromeToFront {
    // 条与触摸面由 LCOSCore 挂在内容窗口上，shell 不再持有任何 chrome 视图。
    [LCOSCore.sharedInstance refreshEdgeSurface];
}

- (void)enableStandardGuestNavigation {
    self.standardGuest = YES;
    [self updateNavigation];
}

- (void)setupNavigation {
    // 条由 LCOSCore 唯一持有：桌面、LiveContainer 界面、应用内共用同一个实例。
    self.navigationBar = [LCOSCore.sharedInstance edgeBar];
    [self updateNavigation];
}

- (BOOL)isDesktopFrontmost {
    return self.fromLCOS && LCOSCore.sharedInstance.isLauncherVisible;
}

// 归属只看"此刻谁在前台"，不看历史任务。两套 shell 各算各的，谁都不借谁。
- (BOOL)ownsForeground {
    if (self.standardGuest) return YES;
    LCOSTaskRegistry *registry = self.tasks;
    if (self.fromLCOS) {
        return [registry activeTaskFromLCOS:YES] != nil || LCOSCore.sharedInstance.isLauncherVisible;
    }
    if ([registry activeTaskFromLCOS:NO] != nil) return YES;
    // LiveContainer 自己的列表：没有 LCOS 前台时，边缘归原生界面。
    return !LCOSCore.sharedInstance.isLauncherVisible && [registry activeTaskFromLCOS:YES] == nil;
}

- (void)updateNavigation {
    // 可见性、触控面、模式判定都归 LCOSCore；这里只负责"该不该收起后台"。
    [LCOSCore.sharedInstance refreshEdgeSurface];
}

- (void)presentTask:(UIView *)task {
    if (![self.tasks isTaskRunning:task] || !task.superview) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: task not ready for activation", self.name]];
        return;
    }
    // 同一个任务这一轮已经在出场：不能再起一次。已有任务重开时，注册与激活两条路
    // 各会调一次 presentTask，第二遍会把刚起播的动画强行收尾、再按新的起点从头播，
    // 用户看到的就是"缩放抖一下 / 不流畅"。这里直接拦掉并留判据日志。
    if (self.appearanceLink && self.appearanceTask == task) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance dedup (task already appearing)", self.name]];
        return;
    }
    // 换了一个任务：上一段放大如果还没走完，先落定，别让两条显示链接同时写同一块几何。
    if (self.appearanceLink) [self finishAppearanceZoomWithReason:@"superseded"];
    // 冷启动的应用在首帧之前是一张空窗口，而桌面就在它下面。从"不在台上"变成
    // 前台时用一次缩放淡入盖住那几帧：用户看到的是应用长出来，不是整屏黑一下。
    BOOL wasOffStage = task.hidden || task.alpha < 0.1;
    self.activeTask = task;
    self.hasActiveTask = YES;
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL deferred = [coordinator isAppearanceDeferredForView:task];
    // 原生列表启动的窗口由宿主自己的 animateViewAppearance 负责出场，不要抢。
    // 从后台卡片回来的任务几何已经在 showBackground 前恢复，不再播"冷启动放大"。
    // 从桌面图标启动一律走出场动画：回桌面后任务只是几何被复位，hidden/alpha 仍是 1，
    // 原来的 wasOffStage 判据在这条路径上永远是 NO，所以"再点同一个应用没有缩放"。
    BOOL appearing = !self.returningFromSwitcher && (deferred || self.fromLCOS);
    // 图标矩形要在 activateTask 之前取：activateTask 会先撤桌面、再登记任务，
    // 之后桌面已经不在前台，取不到这一页的图标。
    // 第一次启动时任务注册表里的应用索引还没建好（它是启动完成之后才由
    // prepareAppIndex 生成的），这里退到这次启动请求自己的模型，
    // 否则取不到 bundle，图标矩形会被当成"没有"。
    LCOSAppModel *launchModel = appearing
        ? ([self.tasks appModelForTask:task] ?: [LCOSLaunchCoordinator pendingVirtualApp])
        : nil;
    CGRect iconInWindow = CGRectZero;
    if (appearing) {
        iconInWindow = [[LCOSCore sharedInstance] consumeLaunchIconFrameForBundleIdentifier:launchModel.bundleIdentifier];
        if (CGRectIsEmpty(iconInWindow) && launchModel && task.window) {
            // 点图标那一刻桌面可能还没上屏/没排版，记录会落空——第一次打开应用就是这样
            // 没有缩放的。这里当场再向桌面要一次图标矩形。
            LCOSLauncherView *launcher = [LCOSCore sharedInstance].launcherView;
            if (launcher && launcher.isViewLoaded) {
                iconInWindow = [launcher iconFrameForAppModel:launchModel inView:task.window];
            }
        }
    }
    // 关键顺序：activateTask 内部第 665 行同步就会跑一遍结构式全屏
    // （setAnimationsEnabled:NO + 重装约束 + layoutIfNeeded）。1.0.157 把
    // appearanceZoomActive 放在它后面，于是那一遍照样把几何掰回窗口化尺寸，
    // 放大动画整段被吃掉。现在先置位，再激活。
    coordinator.appearanceZoomActive = (appearing && self.fromLCOS && !CGRectIsEmpty(iconInWindow));
    [self.tasks activateTask:task fromLCOS:self.fromLCOS];
    [LCOSCore.sharedInstance reassertDesktopLayerOrder];
    coordinator = [LCOSVirtualWindowCoordinator shared];
    deferred = [coordinator isAppearanceDeferredForView:task];
    // 先落定、再放大：把窗口几何无动画地写成全屏（先归零 transform 再写 bounds），
    // 之后任何结构式全屏都不会在动画中途改写它。
    if (appearing && task.superview) {
        [coordinator normalizeFullscreenGeometryForTaskView:task];
    }
    CGRect launchIconInHost = CGRectZero;
    if (appearing && !CGRectIsEmpty(iconInWindow) && task.window && task.superview) {
        launchIconInHost = [task.superview convertRect:iconInWindow fromView:task.window];
    }
    CGFloat iconScale = (CGRectIsEmpty(launchIconInHost) || task.bounds.size.width < 1)
        ? 0.0 : launchIconInHost.size.width / task.bounds.size.width;
    BOOL iconZoom = appearing && self.fromLCOS && iconScale >= 0.05 && iconScale <= 0.6;
    coordinator.appearanceZoomActive = iconZoom;
    // 起播前把结构式全屏落定一次（含强制布局）：宿主那个 44pt 窗口条、content 的
    // transform 都在这一刻定型。之后 0.26 秒里不许任何人再动应用的约束与几何——
    // 动画期间的结构写入会让内容在"窗口条那套"和"全屏那套"之间来回重排，
    // 真机上看到的就是上下边被拉伸、全屏后又调一次（v1.0.160 的"两次缩放"）。
    if (appearing) {
        coordinator.appearanceZoomActive = NO;
        BOOL presettled = [coordinator reassertFullscreenForTaskView:task];
        [coordinator normalizeFullscreenGeometryForTaskView:task];
        coordinator.appearanceZoomActive = iconZoom;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance pre-settle %d zoom=%d", self.name, presettled ? 1 : 0, iconZoom ? 1 : 0]];
        // pre-settle 里那一遍结构式全屏有机会把窗口重新登记成 deferred（宿主认为
        // 这还是首帧前的空窗口），后面等首帧、清 deferred 都以最新状态为准。
        deferred = [coordinator isAppearanceDeferredForView:task];
    }
    [task.layer removeAllAnimations];
    task.hidden = NO;
    // 出场动画期间保持不可交互：回应用/打开应用时，上一张卡的手指尾巴不能落进正在放大的应用。
    task.userInteractionEnabled = NO;
    if (appearing) {
        // 图标放大这条路自己负责露出，deferred 的 0.8 秒兜底留在原地当保险。
        if (deferred) [coordinator clearDeferredAppearanceForView:task];
        [coordinator normalizeFullscreenGeometryForTaskView:task];
        CGPoint startCenter = CGPointZero;
        CGFloat startScale = 0.92;
        CGFloat startRadius = 26.0;
        if (iconZoom) {
            startCenter = CGPointMake(CGRectGetMidX(launchIconInHost), CGRectGetMidY(launchIconInHost));
            startScale = iconScale;
            startRadius = MAX(6.0, launchIconInHost.size.width * 0.2237);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Desktop: app launch from icon=%@ scale=%.3f handoff=%d",
                NSStringFromCGRect(launchIconInHost), iconScale, deferred ? 1 : 0]];
        } else {
            // 取不到图标矩形：仍然是"打开应用 → 桌面页收 90%"，只是从中心 0.92 放大。
            CGSize size = task.superview.bounds.size;
            startCenter = CGPointMake(size.width / 2.0, size.height / 2.0);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Desktop: app launch centered scale=0.920 icon=%@ handoff=%d",
                NSStringFromCGRect(launchIconInHost), deferred ? 1 : 0]];
        }
        // 先把起播态摆好（透明 + 图标位置），等首帧的这段时间里窗口不会露白。
        // 兜底标记每轮清零：只有等不到首帧时才会被 -beginAppearancePresentationForTask: 打开。
        self.appearanceFastFallback = NO;
        [self poseAppearanceForTask:task fromCenter:startCenter scale:startScale radius:startRadius];
        if (deferred) {
            // 新启动的窗口在首帧之前是一张白纸：等客进程报到首帧再起播（最多 0.6 秒）。
            [self awaitAppearanceFirstFrameForTask:task];
        } else {
            [self beginAppearancePresentationForTask:task contentReady:YES];
        }
    } else {
        task.userInteractionEnabled = YES;
        task.alpha = 1;
    }
    // 桌面不在前台时背景统一 90%：卡片回应用是 90→100 的放大过程，落位后（隐藏状态下）
    // 回到 90%，下一次进后台一打开就是 90%。
    __weak typeof(self) weakLauncherState = self;
    __weak UIView *weakDesktopTask = task;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.34 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakLauncherState.isBackgroundVisible) return;
        // 出场还在等首帧/还没播完时不许硬写 0.90：否则桌面页会在动画中途被"啪"地压下去。
        // 起播后它的收缩由第一帧那条 0.26 秒动画自己收尾，结束时正好 0.90。
        if (weakLauncherState.appearanceLink || weakLauncherState.appearanceTask) return;
        // 刚落地那一帧也不补写：动画自己已经收到 0.90，这里再写一次等于让背景又动一下。
        UIView *live = weakDesktopTask;
        if (live && fabs(live.transform.a - 1.0) > 0.001) return;
        [[LCOSCore sharedInstance] setDesktopPageScale:0.90 animated:NO duration:0];
    });
    if (appearing) {
        // 绝对兜底：正常出场 0.26 秒结束；真正起播后还有第一帧挂的 watchdog（1.2 秒）。
        // 这里只防"永远卡住"——冷启动把主线程占住时，绝不能按固定时间砍掉动画，
        // 但也不能让任务永久停在不可交互状态。
        __weak UIView *weakAnimated = task;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.appearanceLink) [self finishAppearanceZoomWithReason:@"fallback-4s"];
            UIView *live = weakAnimated;
            if (!live) return;
            if (self.isBackgroundVisible) return;
            if (!live.userInteractionEnabled) live.userInteractionEnabled = YES;
        });
    }
    [self updateNavigation];
    [LCOSCore.sharedInstance refreshInteractionState];
    // 打开应用和从卡片回应用走同一套：条淡入，停 1.5 秒再淡出。
    [[LCOSCore sharedInstance] fadeInEdgeBarThenHold:1.5];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: task active", self.name]];
    // 交付确认：LCOS 只写过 task 自己，父链（宿主的多任务容器）从没人验证过。
    // 延后一帧读一次真实视图状态，不对就修，并留下判据日志。
    __weak UIView *weakTask = task;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *live = weakTask;
        if (!live) return;
        if (![[LCOSTaskRegistry shared] isTaskRunning:live]) return;
        UIView *host = live.superview;
        // 判据：动画进行到 0.15s 时客进程 scene / 内容视图的实际尺寸。落位后都应该是
        // 440x956；这一行里尺寸不同就说明内容在缩放中途被重排过——真机上"像又调整了一次"
        // 就是它，下一份日志能直接分辨（不改任何行为）。
        NSString *sceneSizes = @"scene=nil content=nil";
        @try {
            id controller = [[LCOSTaskRegistry shared] controllerForTask:live];
            id sceneVC = controller ? [controller valueForKey:@"appSceneVC"] : nil;
            if ([sceneVC isKindOfClass:UIViewController.class]) {
                UIView *sceneView = ((UIViewController *)sceneVC).view;
                id content = [sceneVC valueForKey:@"contentView"];
                sceneSizes = [NSString stringWithFormat:@"scene=%@ content=%@",
                    NSStringFromCGRect(sceneView ? sceneView.frame : CGRectZero),
                    NSStringFromCGRect([content isKindOfClass:UIView.class] ? ((UIView *)content).frame : CGRectZero)];
            }
        } @catch (NSException *exception) {}
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"APP live task=%@ super=%@ interaction=%d hidden=%d alpha=%.2f transform=%.3f window=%@ superInteraction=%d %@",
            NSStringFromClass(live.class), host ? NSStringFromClass(host.class) : @"nil",
            live.userInteractionEnabled ? 1 : 0, live.hidden ? 1 : 0, live.alpha,
            live.transform.a, live.window ? NSStringFromClass(live.window.class) : @"nil",
            host ? (host.userInteractionEnabled ? 1 : 0) : -1, sceneSizes]];
        // 趁应用还在前台，把后台卡片要用的应用索引建好（只建一次，约 0.2 秒）。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.60 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCOSTaskRegistry shared] prepareAppIndex];
        });
        // 后台已经接管、或正在从卡片回应用、或放大还没走完（含还在等首帧）：这里只读状态。
        if (self.isBackgroundVisible || self.returningFromSwitcher || self.appearanceLink || self.appearanceTask) return;
        BOOL repaired = NO;
        if (live.hidden) { live.hidden = NO; repaired = YES; }
        if (live.alpha < 0.001) { live.alpha = 1; repaired = YES; }
        // 出场动画还在跑（transform 不是 1）就先别开交互，等动画完成自己会开。
        BOOL animating = fabs(live.transform.a - 1.0) > 0.001 || fabs(live.transform.d - 1.0) > 0.001;
        if (!live.userInteractionEnabled && !animating) { live.userInteractionEnabled = YES; repaired = YES; }
        // 父链只修宿主的多任务容器，绝不碰应用自己的视图。
        if (host && [NSStringFromClass(host.class).lowercaseString containsString:@"virtualwindowshostview"]) {
            if (host.hidden) { host.hidden = NO; repaired = YES; }
            if (host.alpha < 0.001) { host.alpha = 1; repaired = YES; }
            if (!host.userInteractionEnabled) { host.userInteractionEnabled = YES; repaired = YES; }
        }
        if (repaired) {
            [[LCOSLogManager sharedManager] forceLog:@"APP repaired (task chain restored to interactive)"];
        }
    });
    (void)wasOffStage;
}

#pragma mark - 出场放大（逐帧驱动）

// 摆好起播态：透明、按图标矩形缩小。此时还没有显示链接，窗口不会露出来。
- (void)poseAppearanceForTask:(UIView *)task fromCenter:(CGPoint)center scale:(CGFloat)scale radius:(CGFloat)radius {
    if (!task || !task.superview) return;
    [self stopAppearanceZoom];
    self.appearanceTask = task;
    self.appearanceBackdropHost = task.superview;
    self.appearanceFromCenter = center;
    self.appearanceFromScale = MAX(0.02, scale);
    // 圆角必须换算到图层坐标：图层半径会跟着 transform 一起缩放，直接写图标半径
    // 16pt，在 0.164 的起始缩放下只有 2.6pt，肉眼就是"卡片没有弧度"。
    // 这里存"图标视觉半径 / 起始 scale"，起播时看到的就是图标那样的圆角卡片，
    // 逐帧再收到 0（见 -appearanceTick:）。
    self.appearanceFromRadius = radius / self.appearanceFromScale;
    self.appearanceToCenter = CGPointMake(task.superview.bounds.size.width / 2.0,
                                          task.superview.bounds.size.height / 2.0);
    // 计时不在这里开始：主线程接下来很可能被冷启动的工作占住，写死的起始时刻
    // 会让第一帧就算到终点。起播时刻由 -appearanceTick: 在第一帧里写。
    self.appearanceStartTime = 0;
    self.appearanceLastTick = 0;
    self.appearanceElapsed = 0;
    self.appearanceTickCount = 0;
    self.appearanceDetachedCount = 0;
    [task.layer removeAllAnimations];
    task.transform = CGAffineTransformMakeScale(self.appearanceFromScale, self.appearanceFromScale);
    task.center = center;
    task.alpha = 0.0f;
    // 第一轮新窗口、第二轮已在后台的真实画面，一律裁切到圆角卡片里：
    // 不裁切就没有卡片边缘（v1.0.160 为了帧率把这条关了，真机上就是方角）。
    task.layer.cornerRadius = self.appearanceFromRadius;
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    // 起播前就把起始圆角推给客进程的 scene：宿主只在窗口创建时按窗口态设过一次（10pt），
    // 不推这一段，卡片从头到尾都是方角——宿主 layer 的遮罩裁不到跨进程画面。
    self.appearanceSceneRadius = -1.0;
    self.appearanceSceneRadiusPushes = 0;
    [self pushAppearanceSceneRadius:self.appearanceFromRadius forTask:task];
}

// 等客进程报到首帧。读到的时刻必须是这次启动前后写下的（3 秒内），
// 否则说明是上一个应用留下的，当作没有。
- (void)awaitAppearanceFirstFrameForTask:(UIView *)task {
    if (!task || !task.superview) return;
    [self pollAppearanceFirstFrameForTask:task
                                 deadline:CACurrentMediaTime() + 0.60
                                    polls:0];
}

- (void)pollAppearanceFirstFrameForTask:(UIView *)task deadline:(CFTimeInterval)deadline polls:(NSUInteger)polls {
    if (!task || !task.superview) return;
    if (self.appearanceTask != task) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval stamp = LCOSHostAppearanceFirstFrameStamp();
    BOOL ready = (stamp > 0) && (now - stamp < 3.0);
    if (!ready && now < deadline) {
        __weak typeof(self) weakSelf = self;
        __weak UIView *weakTask = task;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf pollAppearanceFirstFrameForTask:weakTask deadline:deadline polls:polls + 1];
        });
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance content %@ after %lu polls age=%.3fs", self.name,
        ready ? @"ready (first-frame)" : @"timeout (no first frame)",
        (unsigned long)polls, stamp > 0 ? (now - stamp) : -1.0]];
    [self beginAppearancePresentationForTask:task contentReady:ready];
}

// 真正起播：撤桌面、垫后台层、开始逐帧放大。
- (void)beginAppearancePresentationForTask:(UIView *)task contentReady:(BOOL)contentReady {
    if (!task || !task.superview) return;
    if (self.appearanceTask != task) return;
    // 等不到首帧：绝不能把一张白纸从图标位置放大——真机上第 5 个应用看到的
    // "图标位置白色小卡片"、第 8 个的闪白都是这么来的。改回居中 0.92、0.18 秒
    // 淡入，屏幕上出现的是应用本身，只是没有"从图标长出来"那一段。
    if (!contentReady) {
        CGSize size = task.superview.bounds.size;
        [self poseAppearanceForTask:task
                         fromCenter:CGPointMake(size.width / 2.0, size.height / 2.0)
                              scale:0.92
                             radius:26.0];
        self.appearanceFastFallback = YES;
    }
    // 先把桌面放到任务层之下：不这么做，放大整段都播在桌面底下，
    // 用户只在动画结束时看到闪一下。
    [[LCOSCore sharedInstance] hideLauncherForLaunchHandoff];
    UIView *host = task.superview;
    // 放大期间外面就是后台那一层：桌面页 90% + 模糊。
    [LCOSBackgroundView installBackdropInHost:host];
    [LCOSBackgroundView setBackdropAlpha:1 inHost:host duration:0];
    [self startAppearanceLinkForTask:task contentReady:contentReady];
}

// 只负责开显示链接：起播态已经在 -poseAppearanceForTask: 里摆好。
// 为什么不用 UIView 动画块：协调器、宿主的最大化布局、卡片收尾都会在 0.26 秒内
// 写同一个视图的 frame/transform，UIView 那条路一旦被打断就停在最后一帧，用户看到的是
// "没有缩放，应用直接出现"。这里每帧自己写一遍目标值，谁都顶不掉。
- (void)startAppearanceLinkForTask:(UIView *)task contentReady:(BOOL)contentReady {
    if (!task || !task.superview) return;
    [self stopAppearanceZoom];
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(appearanceTick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.appearanceLink = link;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance start from=%@ scale=%.3f radius0=%.1f contentReady=%d fast=%d", self.name,
        NSStringFromCGPoint(self.appearanceFromCenter), self.appearanceFromScale,
        self.appearanceFromRadius, contentReady ? 1 : 0, self.appearanceFastFallback ? 1 : 0]];
}

- (void)appearanceTick:(CADisplayLink *)link {
    UIView *task = self.appearanceTask;
    if (!task) { [self finishAppearanceZoomWithReason:@"task-gone"]; return; }
    if (!task.superview) {
        // 宿主偶尔会把任务短暂摘下再挂回去。当场收尾就等于把卡片直接跳到全屏——
        // 上一版第 7 个应用只播了 9 帧 / 0.153 秒就是这么来的。给它 3 帧。
        self.appearanceDetachedCount += 1;
        if (self.appearanceDetachedCount == 1) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance detached (waiting for host)", self.name]];
        }
        if (self.appearanceDetachedCount > 3) [self finishAppearanceZoomWithReason:@"detached"];
        return;
    }
    self.appearanceDetachedCount = 0;
    static const CFTimeInterval kDuration = 0.26;
    // 等不到首帧的兜底：0.18 秒淡入，不再从图标位置放大一张白纸。
    static const CFTimeInterval kFastDuration = 0.18;
    // 正常一帧 16.7ms；超过 100ms 就按"主线程被占住"处理，记一条判据日志。
    static const CFTimeInterval kHitch = 0.10;
    CFTimeInterval now = CACurrentMediaTime();
    if (self.appearanceStartTime <= 0) {
        // 第一帧：到这里主线程才空出来——冷启动建窗口、拉客进程、宿主布局都在这之前。
        // 现在才开始计时，保证整段动画一定能被看见；桌面页收缩也放在这一帧起播，
        // 图标和放大起点始终对齐。
        self.appearanceStartTime = now;
        self.appearanceLastTick = now;
        self.appearanceElapsed = 0;
        [[LCOSCore sharedInstance] setDesktopPageScale:0.90 animated:YES duration:kDuration];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance first tick", self.name]];
        [self armAppearanceWatchdogForTask:task];
    } else {
        CFTimeInterval gap = now - self.appearanceLastTick;
        self.appearanceLastTick = now;
        // 单帧最多推进 50ms：主线程被占住时动画放慢播放，而不是跳过一大段
        // （按真实间隔直接算，卡 0.5 秒就等于一次性跳到终点）。
        CFTimeInterval step = gap;
        if (step > 0.05) step = 0.05;
        if (step < 0) step = 0;
        self.appearanceElapsed += step;
        if (gap > kHitch) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance hitch %.3fs (timeline held)", self.name, gap]];
        }
    }
    // 等不到首帧的兜底走短版：它只是"应用淡入"，不需要 0.26 秒的放大行程。
    CFTimeInterval duration = self.appearanceFastFallback ? kFastDuration : kDuration;
    CGFloat t = (CGFloat)(self.appearanceElapsed / duration);
    if (t < 0) t = 0;
    if (t > 1) t = 1;
    // ease out：起步快、落位慢，和 iOS 的图标放大一致。
    CGFloat e = 1.0 - pow(1.0 - t, 3.0);
    CGFloat scale = self.appearanceFromScale + (1.0 - self.appearanceFromScale) * e;
    task.transform = CGAffineTransformMakeScale(scale, scale);
    task.center = CGPointMake(self.appearanceFromCenter.x + (self.appearanceToCenter.x - self.appearanceFromCenter.x) * e,
                              self.appearanceFromCenter.y + (self.appearanceToCenter.y - self.appearanceFromCenter.y) * e);
    // 首帧已经就绪（contentReady=1）时用 v1.0.159 的曲线：约 61ms 就完全不透明，
    // 之后是实心卡片一路长大。1.0.160 为了压住白色首帧改成"整段淡入"，首帧门禁
    // 稳定生效后它就成了"不流畅"的唯一来源：真机 0.15s 时 alpha 只有 0.86，
    // 透过去的桌面还在收缩，看起来就是"缩放中途又调整了一次"。
    // 只有等不到首帧的兜底（fast=1）继续用"后半段才显形"，避免白纸长大。
    CGFloat alpha = self.appearanceFastFallback ? (e - 0.25) / 0.75 : MIN(1.0, e * 1.8);
    if (alpha < 0.0) alpha = 0.0;
    if (alpha > 1.0) alpha = 1.0;
    task.alpha = alpha;
    // 圆角也是图层坐标：从"图标的视觉圆角"连续收到 0，卡片一路都是有弧度的。
    // 宿主 layer 这一份只影响它自己的内容；客应用画面是另一个进程的 scene，
    // 它的圆角必须同时推给 scene，否则看上去永远是方角
    // （见 -pushAppearanceSceneRadius:）。
    CGFloat sceneRadius = self.appearanceFromRadius * (1.0 - e);
    task.layer.cornerRadius = sceneRadius;
    task.layer.masksToBounds = YES;
    // 半径变化 ≥4pt 才推一次（0.26 秒里约 10 次），跨进程设置不必每帧发。
    if (task.superview && fabs(sceneRadius - self.appearanceSceneRadius) >= 4.0) {
        [self pushAppearanceSceneRadius:sceneRadius forTask:task];
    }
    self.appearanceTickCount += 1;
    if (t >= 1) [self finishAppearanceZoomWithReason:@"complete"];
}

- (void)stopAppearanceZoom {
    [self.appearanceLink invalidate];
    self.appearanceLink = nil;
}

- (void)finishAppearanceZoom {
    [self finishAppearanceZoomWithReason:@"unspecified"];
}

- (void)finishAppearanceZoomWithReason:(NSString *)reason {
    self.appearanceFinishReason = reason ?: @"unspecified";
    UIView *task = self.appearanceTask;
    UIView *host = self.appearanceBackdropHost;
    CFTimeInterval started = self.appearanceStartTime;
    NSUInteger frames = self.appearanceTickCount;
    NSUInteger scenePushes = self.appearanceSceneRadiusPushes;
    // 收尾前先把遮罩状态记下来：mask=0 说明中途被谁关掉过（要去挡），
    // mask=1 还没弧度说明画面不吃宿主遮罩（要换 scene 圆角，见
    // -pushAppearanceSceneRadius:）。
    BOOL hadMask = task.layer.masksToBounds;
    CGFloat endRadius = task.layer.cornerRadius;
    [self stopAppearanceZoom];
    self.appearanceTask = nil;
    self.appearanceBackdropHost = nil;
    self.appearanceStartTime = 0;
    self.appearanceLastTick = 0;
    self.appearanceElapsed = 0;
    self.appearanceTickCount = 0;
    self.appearanceDetachedCount = 0;
    self.appearanceFastFallback = NO;
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    coordinator.appearanceZoomActive = NO;
    if (host) [LCOSBackgroundView removeBackdropFromHost:host];
    // 客进程 scene 的圆角收回 0：落位后是全屏方角，跟窗口态互不影响。
    if (task) [self pushAppearanceSceneRadius:0 forTask:task];
    if (!task || !task.superview) return;
    [UIView performWithoutAnimation:^{
        task.transform = CGAffineTransformIdentity;
        if (!CGRectEqualToRect(task.frame, task.superview.bounds)) {
            [coordinator normalizeFullscreenGeometryForTaskView:task];
        }
        task.alpha = 1.0;
        task.layer.cornerRadius = 0;
        task.layer.masksToBounds = NO;
        task.userInteractionEnabled = YES;
    }];
    // 落位这一帧不再做任何结构式全屏：几何已经在起播前落定（appearance pre-settle），
    // 动画期间宿主的重排也被挡住了。这里再落一遍，就是"落地后又缩一次"的第二次运动。
    // 真正需要重排的时机交给下一次进后台 / 回桌面（那两条路本来就会 reassert）。
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: task appearance animated scale=%.3f frame=%@ frames=%lu duration=%.3fs mask=%d radius0=%.1f endRadius=%.1f scenePushes=%lu reason=%@", self.name,
        task.transform.a, NSStringFromCGRect(task.frame), (unsigned long)frames,
        started > 0 ? (CACurrentMediaTime() - started) : 0.0,
        hadMask ? 1 : 0, self.appearanceFromRadius, endRadius,
        (unsigned long)scenePushes, self.appearanceFinishReason ?: @"unspecified"]];
    self.appearanceSceneRadius = 0;
    self.appearanceSceneRadiusPushes = 0;
    self.appearanceFinishReason = nil;
}

// 真正起播之后才挂的看门狗：显示链接被系统停掉（应用被盖住、切后台）时必须在
// 1.2 秒内收尾，绝不把任务留在半透明、半尺寸或不可交互的状态。
- (void)armAppearanceWatchdogForTask:(UIView *)task {
    __weak LCOSShellController *weakSelf = self;
    __weak UIView *weakTask = task;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSShellController *strongSelf = weakSelf;
        UIView *live = weakTask;
        if (!strongSelf || !live) return;
        if (!strongSelf.appearanceLink || strongSelf.appearanceTask != live) return;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance watchdog forced finish", strongSelf.name]];
        [strongSelf finishAppearanceZoomWithReason:@"watchdog"];
        if (strongSelf.isBackgroundVisible) return;
        if (!live.userInteractionEnabled) live.userInteractionEnabled = YES;
    });
}

// 客应用的画面是另一个进程里的 scene（宿主用 _UISceneHostingController 托管），
// 宿主 view 的 cornerRadius / masksToBounds 裁不到它；画面自己的圆角由 scene 设置里的
// cornerRadiusConfiguration 决定，宿主只在 setUpAppPresenter 时按窗口态设过一次（10pt）。
// 出场必须把半径直接推给 scene，否则逐帧写宿主 layer 永远看不到弧度
// （v1.0.159–1.0.162 真机都没有弧度、日志里 mask 又一直 = 1，就是这个原因）。
- (void)pushAppearanceSceneRadius:(CGFloat)radius forTask:(UIView *)task {
    if (!task) return;
    static BOOL loggedUnsupported = NO;
    void (^logUnsupported)(void) = ^{
        if (loggedUnsupported) return;
        loggedUnsupported = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance scene radius unsupported (host changed); layer mask only", self.name]];
    };
    id controller = nil;
    id sceneVC = nil;
    @try { controller = [[LCOSTaskRegistry shared] controllerForTask:task]; } @catch (NSException *exception) { controller = nil; }
    @try { if (controller) sceneVC = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { sceneVC = nil; }
    if (!sceneVC) { logUnsupported(); return; }
    Class cornerClass = NSClassFromString(@"BSCornerRadiusConfiguration");
    SEL cornerInit = NSSelectorFromString(@"initWithTopLeft:bottomLeft:bottomRight:topRight:");
    if (!cornerClass || ![cornerClass instancesRespondToSelector:cornerInit]) { logUnsupported(); return; }
    CGFloat value = MAX(0.0, radius);
    void (^apply)(id) = ^(id settings) {
        if (!settings) return;
        id configuration = ((id (*)(id, SEL, CGFloat, CGFloat, CGFloat, CGFloat))objc_msgSend)(
            [cornerClass alloc], cornerInit, value, value, value, value);
        if (!configuration) return;
        @try { [settings setValue:configuration forKey:@"cornerRadiusConfiguration"]; } @catch (NSException *exception) {}
    };
    // 只走 FBScene 这一条：AppSceneViewController 自己的 updateSettingsWithBlock: 在
    // iOS 18+ 托管路径上只改本地副本（不下发给客进程），scene 还没建好时还会把
    // contentView.frame 写成默认值。scene 拿不到就只保留宿主 layer 的遮罩。
    SEL update = NSSelectorFromString(@"updateSettingsWithBlock:");
    BOOL pushed = NO;
    @try {
        id presenter = [sceneVC valueForKey:@"presenter"];
        id scene = presenter ? [presenter valueForKey:@"scene"] : nil;
        if (scene && [scene respondsToSelector:update]) {
            ((void (*)(id, SEL, id))objc_msgSend)(scene, update, apply);
            pushed = YES;
        }
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance scene radius failed %@", self.name, exception.name]];
    }
    if (!pushed) { logUnsupported(); return; }
    self.appearanceSceneRadius = value;
    self.appearanceSceneRadiusPushes += 1;
}

- (void)prepareTaskStage {
    if (self.standardGuest) return;
    if (self.taskState) return;
    if (!self.activeTask) self.activeTask = [self.tasks activeTaskFromLCOS:self.fromLCOS];
    UIView *task = self.activeTask;
    if (!task || ![self.tasks isTaskRunning:task] || !task.superview) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: no verified active task for transition", self.name]];
        return;
    }
    [task.layer removeAllAnimations];
    self.taskStage = task.superview;
    self.taskState = [@{@"center": [NSValue valueWithCGPoint:task.center], @"frame": [NSValue valueWithCGRect:task.frame],
        @"transform": [NSValue valueWithCGAffineTransform:task.transform],
        @"alpha": @(task.alpha), @"hidden": @(task.hidden), @"radius": @(task.layer.cornerRadius),
        @"interaction": @(task.userInteractionEnabled)} mutableCopy];
    task.userInteractionEnabled = NO;
}

- (void)restoreTaskStage {
    UIView *task = self.activeTask;
    if (task && self.taskState) {
        task.frame = [self.taskState[@"frame"] CGRectValue];
        task.transform = [self.taskState[@"transform"] CGAffineTransformValue];
        task.center = [self.taskState[@"center"] CGPointValue];
        task.alpha = [self.taskState[@"alpha"] doubleValue];
        task.hidden = [self.taskState[@"hidden"] boolValue];
        task.userInteractionEnabled = [self.taskState[@"interaction"] boolValue];
        task.layer.cornerRadius = [self.taskState[@"radius"] doubleValue];
    }
    self.taskState = nil;
    self.taskStage = nil;
}

- (void)returnHome {
    [self cancelDwell];
    if (self.hasActiveTask && !self.taskState) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: home skipped, no verified task stage", self.name]];
        [self resetTransition];
        return;
    }
    UIView *returningTask = self.activeTask;
    [self restoreTaskStage];
    // The desktop covers the host window, so it must come back before the task
    // is hidden; the other order exposes LiveContainer's native interface for
    // exactly the frames the desktop needs to become visible again. Both flips
    // belong to one transaction, with no interaction refresh in between, so the
    // compositor never shows a frame with neither the desktop nor the task.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        if (self.fromLCOS) [LCOSCore.sharedInstance reassertDesktopLayerOrder];
        if (self.fromLCOS) [self restoreLCOShomeRefreshingInteraction:NO];
        for (UIView *task in [self.tasks runningTasksFromLCOS:self.fromLCOS]) {
            task.hidden = YES;
            task.alpha = 0;
            task.userInteractionEnabled = NO;
        }
        [self restoreNativeWindowInteraction];
    }];
    [CATransaction commit];
    if (self.fromLCOS) [LCOSCore.sharedInstance refreshInteractionState];
    self.activeTask = returningTask;
    // 任务已经 hidden，不在台上。继续标成"有活动任务"会让下一次桌面滑动走进
    // "应用进后台"分支：背景一装就是 alpha=1，表现就是第一次滑动先看到后台背景。
    self.hasActiveTask = NO;
    if (self.fromLCOS) [[LCOSVirtualWindowCoordinator shared] leaveLCOSForeground];
    [self resetTransition];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: returned home, tasks hidden", self.name]];
}

// "Home" in LCOS means the LCOS desktop. A launch handoff only suspends it, so
// returning from a task resumes the mounted desktop instantly; if that ever
// fails to mount, the return would land on LiveContainer's native interface.
- (void)restoreLCOShome {
    [self restoreLCOShomeRefreshingInteraction:YES];
}

- (void)restoreLCOShomeRefreshingInteraction:(BOOL)refresh {
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: restoring LCOS home", self.name]];
    [LCOSCore.sharedInstance showLauncherImmediately];
    if (refresh) [LCOSCore.sharedInstance refreshInteractionState];
    if (!LCOSCore.sharedInstance.isLauncherVisible) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: LCOS home mount failed; desktop retained", self.name]];
    }
}

- (void)cancelTransition {
    [self cancelDwell];
    [self restoreTaskStage];
    self.activeTask.userInteractionEnabled = YES;
    [self resetTransition];
}

- (void)resetTransition {
    self.transitionActive = NO;
    self.launchingBackground = NO;
    self.openingSwitcher = NO;
    self.dwellReached = NO;
    self.edgeGestureActive = NO;
    self.edgeRejected = NO;
    self.emptyDesktopSwipe = NO;
    self.transitionArmedAt = 0;
    self.travel = 0;
    [self cancelDwell];
    // 进后台时条要保持手势里的缩放，才能跟着卡片缩进卡片位；其余路径才归一。
    if (!self.isBackgroundVisible) self.navigationBar.transform = CGAffineTransformIdentity;
    // 这里不再碰 alpha：条的亮与淡只由 LCOSCore 的 flashEdgeBar / fadeEdgeBar 管。
    // 以前清零，后台点卡片回应用时条刚被 presentTask 点亮就被抹掉，要等下一次事件才出现。
    // 背景层只在"起手 → 进后台"这段存在：取消、回桌面、退出后台一律撤掉。
    if (!self.isBackgroundVisible) [self clearEdgeBackdrop];
    // 起手时关掉的窗口交互：没进后台就还回去（进了后台由触摸幕接管，退出后台时统一恢复）。
    if (!self.isBackgroundVisible && self.edgeBlockedTaskWindow) {
        self.edgeBlockedTaskWindow.userInteractionEnabled = YES;
        self.edgeBlockedTaskWindow = nil;
    }
    // 桌面滑动取消：页面从拖动中的缩放回到 100%，和背景撤离同一段 0.20 秒。
    if (!self.isBackgroundVisible) {
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
    }
    [self updateNavigation];
}

- (void)clearEdgeBackdrop {
    [LCOSBackgroundView removeBackdropFromHost:self.edgeBackdropHost];
    self.edgeBackdropHost = nil;
}

- (void)scheduleDwellAtPoint:(CGPoint)point {
    if (self.dwellTimer || self.launchingBackground || self.dwellReached || self.isBackgroundVisible) return;
    self.dwellPoint = point;
    self.dwellTimer = [NSTimer scheduledTimerWithTimeInterval:0.55 repeats:NO block:^(NSTimer *timer) {
        if (!self.transitionActive || self.isBackgroundVisible) return;
        self.dwellReached = YES;
        [self showBackground];
    }];
}

- (void)cancelDwell {
    [self.dwellTimer invalidate];
    self.dwellTimer = nil;
}

- (void)showBackground {
    if (self.standardGuest) {
        [self resetTransition];
        return;
    }
    if (self.isBackgroundVisible) return;
    self.launchingBackground = YES;
    // Standard mode and native-window tasks have no LCOS virtual switcher.
    // Never replace their real host lifecycle with an empty or borrowed view.
    NSArray<UIView *> *availableTasks = [self.tasks runningTasksFromLCOS:self.fromLCOS];
    UIView *currentTask = self.activeTask ?: [self.tasks activeTaskFromLCOS:self.fromLCOS];
    // Entering from the desktop: nothing is on stage, so the scene check below
    // does not apply and the desktop itself is the backdrop.
    BOOL desktopEntry = self.isDesktopFrontmost;
    if (!currentTask && availableTasks.count == 0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: switcher unavailable without virtual tasks", self.name]];
        [self resetTransition];
        return;
    }
    if (!desktopEntry && currentTask.window.windowScene && currentTask.window.windowScene != self.overlay.windowScene) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: native Scene left to host", self.name]];
        [self resetTransition];
        return;
    }
    // 起手时关掉的窗口交互先还回去：后台页的 blockTaskWindowsForTasks 记录不到
    // "进来之前是 YES"的话，收尾会把这个窗口永久留在不可交互状态。
    if (self.edgeBlockedTaskWindow) {
        self.edgeBlockedTaskWindow.userInteractionEnabled = YES;
        self.edgeBlockedTaskWindow = nil;
    }
    // 后台背景就是桌面页本身的模糊：应用在前台时桌面是 hidden 的，这里把它显示回来
    // （仍在任务窗口之下），否则背景层模糊到的是一层空窗口，看着就是一块深色材质。
    // 原生界面（fromLCOS=NO）的归途是 LiveContainer，不属于桌面页这一套。
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] showDesktopBehindBackground];
        // 松手进后台：桌面页从拖动中的位置（最低 85%）收回到标准 90%。
        [[LCOSCore sharedInstance] setDesktopPageScale:0.90 animated:YES duration:0.30];
    }
    self.isBackgroundVisible = YES;
    // 条要跟着卡片缩进卡片位再淡出：这段里边缘刷新别提前把它按成 0。
    [LCOSCore sharedInstance].edgeBarRetractPending = YES;
    // 桌面进入后台时 activeTask 还留着"上次返回桌面"的那一个，它并不在舞台上；
    // 只有应用真的在前台才算"应用进入"，否则 3 张卡会被当成 4 张、焦点也错位。
    UIView *presentedTask = desktopEntry ? nil : self.activeTask;
    // 进场起点：应用此刻在屏幕上的矩形（含手势缩放）和视觉圆角。
    // 截图卡片从这个矩形动画到卡片位，用户看到的就是"应用缩进后台"。
    CGRect entryRect = CGRectZero;
    CGFloat entryRadius = 0;
    if (presentedTask) {
        entryRect = [presentedTask convertRect:presentedTask.bounds toView:self.root];
        entryRadius = presentedTask.layer.cornerRadius * presentedTask.transform.a;
    }
    // 活视图卡片：任务保留手势里的尺寸，由后台页统一接管和收尾。
    // 这里只丢掉 baseline，不能再 restoreTaskStage，否则应用会先弹回全屏。
    self.taskState = nil;
    self.taskStage = nil;
    self.switcher = [[LCOSBackgroundView alloc] initWithFrame:self.root.bounds];
    self.switcher.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // 先挂进 overlay：卡片放在任务宿主里，坐标换算需要两个视图都在窗口上。
    [self.root addSubview:self.switcher];
    // 后台页刚出现的一小段时间里，落在它上面的输入只可能是"打开它的那根手指"的
    // 尾巴。记下时间，让后台页自己拒绝这段输入，而不是靠上层记得吞掉。
    self.switcher.presentedAt = CACurrentMediaTime();
    // 卡片左上角的图标与名称：dataUUID -> LCAppInfo，查不到就只显示卡片本身。
    self.switcher.taskInfoProvider = ^NSDictionary<NSString *, id> *(UIView *task) {
        LCOSAppModel *app = [[LCOSTaskRegistry shared] appModelForTask:task];
        if (!app) return nil;
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        if (app.displayName.length) info[@"name"] = app.displayName;
        if (app.icon) info[@"icon"] = app.icon;
        return info.count > 0 ? [info copy] : nil;
    };
    // 后台页整页透明：背景由任务宿主里的 SystemThinMaterialDark 负责，卡片是活视图。
    self.switcher.backgroundColor = UIColor.clearColor;
    // The desktop is never re-parented. It stays inside its container and the
    // layer contract puts it below the switcher and the chrome.
    self.switcher.onHome = ^{ [self hideBackground]; };
    // 退场第一帧就把桌面页放大回 100%：和卡片滑出/淡出同一条曲线，不再等退场结束。
    self.switcher.onExitBegan = ^(NSTimeInterval duration) {
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:duration];
    };
    self.switcher.onActivateTask = ^BOOL(UIView *task) {
        return [[LCOSTaskRegistry shared] isTaskRunning:task];
    };
    self.switcher.onCloseTask = ^BOOL(UIView *task) {
        BOOL closed = [[LCOSTaskRegistry shared] closeTask:task];
        if (!closed) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"无法退出应用" message:@"宿主暂未确认退出，请稍后重试。" preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
            [self.overlay.rootViewController presentViewController:alert animated:YES completion:nil];
        }
        return closed;
    };
    __weak typeof(self) weakSelf = self;
    self.switcher.onTaskPresented = ^(UIView *task) {
        [weakSelf restoreTaskStage];
        weakSelf.isBackgroundVisible = NO;
        weakSelf.switcher = nil;
        weakSelf.backgroundView = nil;
        ((LCOSPassThroughWindow *)weakSelf.overlay).backgroundView = nil;
        for (UIVisualEffectView *blur in weakSelf.hostBlurViews) [blur removeFromSuperview];
        [weakSelf.hostBlurViews removeAllObjects];
        // 后台退场到应用：桌面页 0.90 → 1.00，和卡片放大同一段 0.30 秒。
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.30];
        // 任务从后台回到前台，桌面必须像"从桌面启动应用"一样退场。否则
        // isLauncherVisible 一直停在 YES：应用收不到手指，右滑还会被判成"桌面进后台"。
        [[LCOSCore sharedInstance] hideLauncherForLaunchHandoff];
        weakSelf.hasActiveTask = YES;
        weakSelf.returningFromSwitcher = YES;
        [weakSelf presentTask:task];
        weakSelf.returningFromSwitcher = NO;
        [weakSelf resetTransition];
    };
    NSMutableArray<UIView *> *tasks = [[self.tasks tasksByRecencyFromLCOS:self.fromLCOS] mutableCopy];
    // 进后台前把每张任务的全屏几何重铺一次。宿主只要在某个时刻还原过
    // isMaximized / scaleRatio，客内容就会按窗口化几何画在卡片里（"卡片有时变短、
    // 重新进后台又正常"）。这一步幂等，代价只有一次布局。
    LCOSVirtualWindowCoordinator *geometryCoordinator = [LCOSVirtualWindowCoordinator shared];
    for (UIView *task in tasks) {
        [geometryCoordinator reassertFullscreenForTaskView:task];
    }
    if (presentedTask && [self.tasks isTaskRunning:presentedTask] && ![tasks containsObject:presentedTask]) [tasks addObject:presentedTask];
    // 桌面进入：3 张、从左侧滑入；应用进入：4 张、焦点是上一个应用。
    self.switcher.desktopEntry = desktopEntry;
    // 卡片的图标与名称来自应用索引。进后台前先建好（已建过就是空操作），
    // 标签才能和卡片一起滑进来，而不是 0.35 秒后突然跳出来。
    [[LCOSTaskRegistry shared] prepareAppIndex];
    // 当前应用保持手势里的尺寸，交给 animateEntry 弹簧回卡片位。
    self.switcher.entryTask = presentedTask;
    [self.switcher setLiveTaskViews:tasks];
    // 索引已在上面同步建好：能拿到的名称/图标这一刻就补齐，不等 0.35 秒那次。
    [self.switcher refreshCardBadges];
    UIView *host = self.fromLCOS ? self.launcherView : presentedTask.superview;
    [self.switcher setNeedsLayout];
    [self.switcher layoutIfNeeded];
    [self.switcher setTransitionProgress:1];
    if (presentedTask) {
        // 应用进入：当前应用的截图从屏幕上的位置缩到卡片位（0.26 秒）。
        [self.switcher animateEntryForTask:presentedTask fromRect:entryRect cornerRadius:entryRadius];
    } else {
        // 桌面进入：整排卡片从左侧滑入。
        [self.switcher animateDeckEntryFromLeft];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: switcher placements=%lu cards=%lu focus=%lu", self.name, (unsigned long)self.switcher.placementCount, (unsigned long)self.switcher.cardCount, (unsigned long)self.switcher.focusIndex]];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: switcher tasks=%lu bounds=%@ host=%@", self.name, (unsigned long)self.switcher.taskViews.count, NSStringFromCGRect(self.switcher.bounds), host ?: self.root]];
    _backgroundView = self.switcher;
    ((LCOSPassThroughWindow *)self.overlay).backgroundView = self.switcher;
    self.activeTask = nil;
    self.hasActiveTask = NO;
    [self resetTransition];
    // 条不再跟随：进后台直接淡出，回应用再淡入。
    [[LCOSCore sharedInstance] fadeEdgeBar];
    // 这次手势已经出了结果（进了后台）。抬手时只收尾，不能再判成一次"后台右滑"。
    self.edgeGestureConsumed = YES;
    [LCOSCore.sharedInstance layoutSystemLayers];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: background presented", self.name]];
    // 卡片先出场，图标与名称等索引建好再补：枚举应用列表要实例化 LCAppInfo，
    // 放在出场动画那一下会把后台页卡住。
    __weak typeof(self) weakIndexSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSShellController *shell = weakIndexSelf;
        if (!shell || !shell.isBackgroundVisible || !shell.switcher) return;
        [[LCOSTaskRegistry shared] prepareAppIndex];
        [shell.switcher refreshCardBadges];
    });
    // iOS 只在真正进入多任务（后台）时给一次轻震动；返回桌面、取消、点按都不给。
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic prepare];
    if (@available(iOS 13.0, *)) {
        [haptic impactOccurredWithIntensity:0.4];
    } else {
        [haptic impactOccurred];
    }
}

- (void)restoreNativeWindowInteraction {
    // Keep the real host window in place. Choosing an arbitrary visible window
    // and making it key can reorder LiveContainer's task and desktop layers.
    for (UIWindow *window in self.overlay.windowScene.windows) {
        if (window == self.overlay || window.hidden || window.alpha < 0.01) continue;
        window.userInteractionEnabled = YES;
    }
}

- (void)hideBackground {
    if (!self.isBackgroundVisible || self.hidingBackground) return;
    LCOSBackgroundView *switcher = self.switcher;
    if (switcher && !switcher.exiting) {
        // 统一退场：卡片和背景先淡出 0.3 秒再收尾，不再是"啪"一下换成桌面。
        // 桌面页 90% → 100% 由后台页的第一帧回调 onExitBegan 启动，和卡片同一条曲线。
        self.hidingBackground = YES;
        __weak typeof(self) weakSelf = self;
        [switcher fadeOutBackgroundWithCompletion:^{
            LCOSShellController *strongSelf = weakSelf;
            if (!strongSelf) return;
            strongSelf.hidingBackground = NO;
            [strongSelf finishHideBackground];
        }];
        return;
    }
    // 没有可退场的页面（或已经在退场）：兜底把桌面页放大回 100%。
    [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
    [self finishHideBackground];
}

- (void)finishHideBackground {
    if (!self.isBackgroundVisible) return;
    LCOSBackgroundView *switcher = self.switcher;
    // 收尾兜底：桌面落回 100%，避免任何中断把它停在 90%。
    [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:NO duration:0];
    self.isBackgroundVisible = NO;
    [switcher restoreTaskGeometry];
    [switcher removeFromSuperview];
    self.switcher = nil;
    for (UIVisualEffectView *blur in self.hostBlurViews) [blur removeFromSuperview];
    [self.hostBlurViews removeAllObjects];
    _backgroundView = nil;
    ((LCOSPassThroughWindow *)self.overlay).backgroundView = nil;
    [self restoreNativeWindowInteraction];
    // Same order as returnHome: the desktop is already mounted, resume it first
    // so hiding the tasks never exposes the host's native interface. One
    // transaction, no interaction refresh between the two flips.
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        if (self.fromLCOS) [self restoreLCOShomeRefreshingInteraction:NO];
        for (UIView *task in [self.tasks runningTasksFromLCOS:self.fromLCOS]) {
            task.hidden = YES;
            task.alpha = 0;
            task.userInteractionEnabled = NO;
        }
    }];
    [CATransaction commit];
    if (self.fromLCOS) [LCOSCore.sharedInstance refreshInteractionState];
    self.activeTask = nil;
    self.hasActiveTask = NO;
    [self resetTransition];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: background closed, interaction restored", self.name]];
}

@end