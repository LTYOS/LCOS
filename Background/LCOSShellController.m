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
#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchCoverWindow.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSLaunchProbe.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>


#import "LCOSShellController+Private.h"

// 冷启动卡挂在独立覆盖层窗口，任务还在宿主窗口：两个窗口坐标必须经窗口基准
// （屏幕坐标）换算，不能直接拿跨窗的 UIView 转换当同一坐标系用。
static CGPoint LCOSConvertPointBetweenViews(UIView *fromView, CGPoint point, UIView *toView) {
    if (!fromView || !toView) return point;
    UIWindow *fromWindow = fromView.window;
    UIWindow *toWindow = toView.window;
    if (!fromWindow || !toWindow || fromWindow == toWindow) {
        return [fromView convertPoint:point toView:toView];
    }
    CGPoint inFromWindow = [fromView convertPoint:point toView:fromWindow];
    CGPoint onScreen = [fromWindow convertPoint:inFromWindow toWindow:nil];
    CGPoint inToWindow = [toWindow convertPoint:onScreen fromWindow:nil];
    return [toView convertPoint:inToWindow fromView:toWindow];
}

static CGRect LCOSConvertRectBetweenViews(UIView *fromView, CGRect rect, UIView *toView) {
    if (!fromView || !toView) return rect;
    UIWindow *fromWindow = fromView.window;
    UIWindow *toWindow = toView.window;
    if (!fromWindow || !toWindow || fromWindow == toWindow) {
        return [fromView convertRect:rect toView:toView];
    }
    CGPoint origin = LCOSConvertPointBetweenViews(fromView, rect.origin, toView);
    CGPoint opposite = LCOSConvertPointBetweenViews(fromView,
        CGPointMake(CGRectGetMaxX(rect), CGRectGetMaxY(rect)), toView);
    return CGRectMake(MIN(origin.x, opposite.x), MIN(origin.y, opposite.y),
                      fabs(opposite.x - origin.x), fabs(opposite.y - origin.y));
}

// 取任务对应的客场景容器视图：DecoratedAppSceneViewController 的 appSceneVC（若可用）
// 以及它自己的 contentView。只用于揭卡前的动画清理和判据采样，拿不到就返回 nil。
static void LCOSCollectGuestSceneViews(UIView *task, UIView **outSceneView, UIView **outContentView) {
    if (outSceneView) *outSceneView = nil;
    if (outContentView) *outContentView = nil;
    if (![task isKindOfClass:UIView.class]) return;
    id controller = [[LCOSTaskRegistry shared] controllerForTask:task];
    if (![controller isKindOfClass:UIViewController.class]) return;
    id scene = nil;
    @try { scene = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { scene = nil; }
    if (![scene isKindOfClass:UIViewController.class]) return;
    UIView *sceneView = ((UIViewController *)scene).view;
    if (outSceneView) *outSceneView = sceneView;
    SEL contentSelector = NSSelectorFromString(@"contentView");
    if ([scene respondsToSelector:contentSelector]) {
        @try {
            id content = ((id (*)(id, SEL))objc_msgSend)(scene, contentSelector);
            if ([content isKindOfClass:UIView.class] && outContentView) *outContentView = content;
        } @catch (NSException *exception) {}
    }
}

@implementation LCOSShellController

- (instancetype)initWithOverlay:(UIWindow *)overlay fromLCOS:(BOOL)fromLCOS {
    self = [super init];
    if (self) {
        _fromLCOS = fromLCOS;
        _overlay = overlay;
        _gestureBaseScale = 1.0;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(hostTaskDidExit:) name:@"LCOSTaskDidExitNotification" object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationDidEnterBackground:)
                                                   name:UIApplicationDidEnterBackgroundNotification object:nil];
        [self setupNavigation];
    }
    return self;
}

- (UIView *)root { return self.overlay.rootViewController.view; }
- (LCOSTaskRegistry *)tasks { return [LCOSTaskRegistry shared]; }
- (NSString *)name { return self.fromLCOS ? @"LCOSShell" : @"NativeShell"; }

- (void)dealloc {
    [self stopAppearanceFinishProbe];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)applicationDidEnterBackground:(NSNotification *)notification {
    // v1.0.199：切后台走出场露出式兜底（失效 token、写规范全屏 alpha=1/交互开、撤卡），
    // 再把整层覆盖窗口销毁，避免回暖时残留半套出场状态。
    if (self.appearanceActive) [self finishAppearanceZoomWithReason:@"background"];
    [self removeAppearanceCurtain];
    [LCOSLaunchCoordinator cancelLaunchCurtain];
    [LCOSLaunchCoverWindow destroyCover];
    // 整层已经销毁，出场缩放不再继续占用宿主的几何锁。
    [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
    LCOSLaunchProbeEnd(@"background");
}

- (void)hostTaskDidExit:(NSNotification *)notification {
    UIView *task = [notification.object isKindOfClass:UIView.class] ? notification.object : nil;
    if (!task) return;
    // 正在出场/等真画面的那个任务退出了：中止出场且绝不露出旧任务，只撤卡撤 cover。
    if (self.appearanceActive && self.appearanceTask == task) {
        [self abortAppearanceWithoutExposingTaskWithReason:@"task-exit"];
    }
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

// 圆角通道的收件人：客进程只认"是我"的那一个，所以必须给一个进程级标识。
// LiveContainer 的客进程 HOME 就是它的数据容器（…/Data/Application/<LCDataUUID>），
// 用 UUID 最稳；拿不到（老数据 / 非容器模式）时退回 pid。
- (NSString *)guestIdentifierForTask:(UIView *)task model:(LCOSAppModel *)model {
    NSString *uuid = model.containerFolderName;
    if (uuid.length) return uuid;
    NSInteger pid = [[LCOSVirtualWindowCoordinator shared] guestPIDForTaskView:task];
    if (pid > 0) return [NSString stringWithFormat:@"%ld", (long)pid];
    return nil;
}

// v1.0.204：圆角契约"卡片及过渡为显示安全半径（系统回报值 − 2，本机 60），全屏落定 0"的统一写入口。
// 目标客进程优先用本次出场记下的标识（出场中），否则按任务模型/pid 现场求。
// timeout<=0 只写不等（起播预写/动画归零）；timeout>0 等客进程回执，有上限，超时只记录。
// radius<=0.5 且等过回执时，复核客 scene settings，仍不是 0 就补写一次并记日志。
- (BOOL)requestGuestCornerRadius:(CGFloat)radius forTask:(UIView *)task
                          reason:(NSString *)reason timeout:(CFTimeInterval)timeout
                        duration:(CFTimeInterval)duration delay:(CFTimeInterval)delay
                           curve:(LCOSCornerAnimationCurve)curve {
    if (!task) return NO;
    NSString *guest = nil;
    if (self.appearanceActive && self.appearanceTask == task && self.appearanceGuestIdentifier.length) {
        guest = self.appearanceGuestIdentifier;
    } else {
        LCOSAppModel *model = [self.tasks appModelForTask:task];
        guest = [self guestIdentifierForTask:task model:model];
    }
    if (!guest.length) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: guest corner request skipped (no guest) radius=%.1f reason=%@ t=%.3f",
            self.name, radius, reason ?: @"-", CACurrentMediaTime()]];
        return NO;
    }
    CFTimeInterval stamp = LCOSHostSetGuestCornerRadius(radius, guest, duration, delay, curve);
    if (stamp <= 0) return NO;
    BOOL acked = YES;
    if (timeout > 0) {
        acked = LCOSHostWaitForGuestCornerAck(stamp, guest, radius, timeout, reason);
        if (radius <= 0.5) {
            [[LCOSVirtualWindowCoordinator shared] confirmFullscreenSceneCornerRadiusForTaskView:task
                                                                                           reason:reason ?: @"fullscreen"];
        }
    }
    return acked;
}

// 已经由注册表（presentTaskIfReady）激活过宿主窗口的入口：presentTask 里不再重复激活。
- (void)presentTaskAlreadyActivated:(UIView *)task {
    self.presentedAfterActivation = YES;
    [self presentTask:task];
    self.presentedAfterActivation = NO;
}

- (void)presentTask:(UIView *)task {
    if (![self.tasks isTaskRunning:task] || !task.superview) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: task not ready for activation", self.name]];
        return;
    }
    // 同一个任务这一轮已经在出场：不能再起一次。已有任务重开时，注册与激活两条路
    // 各会调一次 presentTask，第二遍会把刚起播的动画强行收尾、再按新的起点从头播，
    // 用户看到的就是"缩放抖一下 / 不流畅"。这里直接拦掉并留判据日志。
    if (self.appearanceActive && self.appearanceTask == task) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance dedup (task already appearing)", self.name]];
        return;
    }
    // 换了一个任务：上一段出场如果还没走完，直接中止且绝不露出旧任务，别让两条路径
    // 同时写同一块几何，也不要把旧任务拍成全屏再露一帧。
    if (self.appearanceActive) [self abortAppearanceWithoutExposingTaskWithReason:@"superseded"];
    // 冷启动从开窗到起播态摆好之间有整整一帧的窗口默认底色（真机"最后一个冷启动
    // 打开会闪屏"）。进门先把任务压成透明，随后由出场状态机统一写全屏模型与透明度，
    // 中间不露任何一帧。
    if (task.alpha != 0.0) task.alpha = 0.0;
    self.activeTask = task;
    self.hasActiveTask = YES;
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL deferred = [coordinator isAppearanceDeferredForView:task];
    // 原生列表启动的窗口由宿主自己的 animateViewAppearance 负责出场，不要抢。
    // 从后台卡片回来的任务几何已经在 showBackground 前恢复，不再播"冷启动放大"。
    // 从桌面图标启动一律走出场动画：回桌面后任务只是几何被复位，hidden/alpha 仍是 1，
    // 判据不能看这两样（"再点同一个应用没有缩放"就是这么来的），只能看启动来源。
    BOOL appearing = !self.returningFromSwitcher && (deferred || self.fromLCOS);
    // v1.0.196 启动全程事务探针：从这个决定点开始记时间轴，pre-settle 里每次
    // 客设置写入（LCOSLogGuestSettingsBeat）都会以 beat 串进同一事务。
    if (appearing) {
        LCOSLaunchProbeBegin([NSString stringWithFormat:
            @"presentTask fromLCOS=%d deferred=%d", self.fromLCOS ? 1 : 0, deferred ? 1 : 0]);
    }
    // 图标矩形要在 activateTask 之前取：activateTask 会先撤桌面、再登记任务，
    // 之后桌面已经不在前台，取不到这一页的图标。
    // 第一次启动时任务注册表里的应用索引还没建好（它是启动完成之后才由
    // prepareAppIndex 生成的），这里退到这次启动请求自己的模型，
    // 否则取不到 bundle，图标矩形会被当成"没有"。
    LCOSAppModel *launchModel = appearing
        ? ([self.tasks appModelForTask:task] ?: [LCOSLaunchCoordinator pendingVirtualApp])
        : nil;
    // 模型挂到任务记录上：回桌面的图标落地动画不再依赖 prepareAppIndex 那张表
    //（它要 168ms 才建好，建好之前 appModelForTask: 返回 nil，图标就没有落地动画）。
    if (launchModel) [self.tasks attachAppModel:launchModel toTask:task];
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
    coordinator.appearanceZoomActive = appearing;
    // 宿主激活只允许发生一次：presentTaskIfReady 那条路进来时已经调过协调器，
    // 这里只补登记。否则一次打开会跑两遍 activateTask（真机日志里 46 条
    // fullscreen re-asserted / chrome re-asserted 就是这两遍各复查出来的）。
    if (self.presentedAfterActivation) {
        self.presentedAfterActivation = NO;
        [self.tasks recordTaskActivation:task fromLCOS:self.fromLCOS];
    } else {
        [self.tasks activateTask:task fromLCOS:self.fromLCOS];
    }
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
    coordinator.appearanceZoomActive = appearing;
    // 起播前把结构式全屏落定一次（含强制布局）：宿主那个 44pt 窗口条、content 的
    // transform 都在这一刻定型。之后 0.24 秒里不许任何人再动应用的约束与几何——
    // 动画期间的结构写入会让内容在"窗口条那套"和"全屏那套"之间来回重排，
    // 真机上看到的就是上下边被拉伸、全屏后又调一次（v1.0.160 的"两次缩放"）。
    if (appearing) {
        coordinator.appearanceZoomActive = NO;
        BOOL presettled = [coordinator reassertFullscreenForTaskView:task];
        [coordinator normalizeFullscreenGeometryForTaskView:task];
        // 客进程的布局尺寸与安全区也在这里一次写死：宿主在窗口条显隐时会把它们
        // 从"912 高 / 顶部 0"改成"956 高 / 顶部 62"，那次改写落在 0.24 秒里就是
        // "应用上下边被重新调整"。动画期间的所有 settings 写入都会被挡掉。
        [coordinator settleSceneSettingsForTaskView:task];
        coordinator.appearanceZoomActive = appearing;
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
        if (deferred) [coordinator clearDeferredAppearanceForView:task];
        [coordinator normalizeFullscreenGeometryForTaskView:task];
        CGPoint startCenter = CGPointZero;
        CGFloat startScale = 0.92;
        if (iconZoom) {
            startCenter = CGPointMake(CGRectGetMidX(launchIconInHost), CGRectGetMidY(launchIconInHost));
            // 起点 = 桌面图标本体（v1.0.185）：≈0.156。和协调器建卡用同一个取法。
            startScale = MAX(0.02, iconScale);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Desktop: app launch from icon=%@ scale=%.3f handoff=%d t=%.3f",
                NSStringFromCGRect(launchIconInHost), iconScale, deferred ? 1 : 0,
                CACurrentMediaTime()]];
        } else {
            // 取不到图标矩形：仍然是"打开应用 → 桌面页收 0.93"，只是从中心 0.92 放大。
            CGSize size = task.superview.bounds.size;
            startCenter = CGPointMake(size.width / 2.0, size.height / 2.0);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Desktop: app launch centered scale=0.920 icon=%@ handoff=%d t=%.3f",
                NSStringFromCGRect(launchIconInHost), deferred ? 1 : 0,
                CACurrentMediaTime()]];
        }
        // 桌面退场在起播前同步落定：hideLauncher 会触发布局，不能把它排到动画第一帧。
        if (self.fromLCOS) {
            [LCOSLaunchCoordinator beginDesktopHandoffVisuals];
            [[LCOSCore sharedInstance] hideLauncherForLaunchHandoff];
            LCOSLauncherView *handoffLauncher = [LCOSCore sharedInstance].launcherView;
            if (handoffLauncher && handoffLauncher.isViewLoaded) {
                UIView *desktop = handoffLauncher.view;
                [UIView performWithoutAnimation:^{ [desktop layoutIfNeeded]; }];
            }
        }
        // 圆角通知只发给这个客进程：优先用 LCDataUUID（客进程 HOME 最后一段），
        // 拿不到再用它的 pid。bundle id 在 LiveContainer 的 8 个客进程里是同一个
        // 宿主 id，用它判等于是全系统广播。
        self.appearanceGuestIdentifier = [self guestIdentifierForTask:task model:launchModel];
        LCOSLaunchCurtain *tapCurtain = [LCOSLaunchCoordinator currentLaunchCurtain];
        BOOL cold = tapCurtain != nil;
        CGPoint toCenter = CGPointMake(task.superview.bounds.size.width / 2.0,
                                       task.superview.bounds.size.height / 2.0);
        self.appearanceGeneration += 1;
        NSUInteger generation = self.appearanceGeneration;
        self.appearanceActive = YES;
        self.appearanceTask = task;
        self.appearanceCold = cold;
        self.appearanceLanded = NO;
        self.appearanceContentReady = !cold;
        self.appearanceFromCenter = startCenter;
        self.appearanceToCenter = toCenter;
        self.appearanceFromScale = startScale;
        self.appearanceCurtainView = cold ? tapCurtain : nil;
        self.appearanceCurtainRevealed = NO;
        self.appearanceGeometryRetried = NO;
        self.appearanceFirstFrameWarned = NO;
        self.appearanceAwaitStartedAt = 0;
        double launchMs = [LCOSLaunchCoordinator millisecondsSinceLaunchRequest];
        self.appearanceTapTime = launchMs >= 0 ? CACurrentMediaTime() - launchMs / 1000.0 : 0;
        self.appearanceAnchor = (cold && tapCurtain.animationBeginTime > 0)
            ? tapCurtain.animationBeginTime : 0;
        [self clearAppearanceSceneRetry];
        [self requestGuestCornerRadius:LCOSDisplayCornerRadius() forTask:task
                                reason:@"present" timeout:0 duration:0.0 delay:0.0
                                  curve:LCOSCornerAnimationCurveLinear];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance start cold=%d origin=%@ originScale=%.3f to=%@ card=%d contentReady=%d tap=%.0fms t=%.3f anchor=%.3f",
            self.name, cold ? 1 : 0, NSStringFromCGPoint(startCenter), startScale,
            NSStringFromCGPoint(toCenter), cold ? 1 : 0, self.appearanceContentReady ? 1 : 0,
            [LCOSLaunchCoordinator millisecondsSinceLaunchRequest], CACurrentMediaTime(), self.appearanceAnchor]];
        if (cold) {
            // 冷启动：卡负责画面，任务在揭盖前保持全屏模型 + alpha 0。
            task.alpha = 0.0;
            [self awaitAppearanceContentForTask:task];
            [LCOSLaunchCoordinator setLandingObserver:self];
        } else {
            // 热启动/无卡：task 模型恒全屏 identity / alpha 1，CA 组把它从图标位送到全屏。
            [UIView performWithoutAnimation:^{
                task.transform = CGAffineTransformIdentity;
                task.frame = task.superview.bounds;
                task.alpha = 1.0;
            }];
            // v1.0.206：先设落地观察者再安装动画组。热动画无 token 时会在
            // startHotAppearance… 里同步走 animation-skipped 收尾，观察者必须已在。
            [LCOSLaunchCoordinator setLandingObserver:self];
            [self startHotAppearanceIfSceneReadyForTask:task resumedFromPending:NO];
        }
        // v1.0.206：animation-skipped 可能已同步结束出场（appearanceActive=NO），
        // 别再给一段不存在的出场起探针。
        if (self.appearanceActive) {
            [self startAppearanceFinishProbeForTask:task anchor:self.appearanceAnchor];
        }
    } else {
        task.userInteractionEnabled = YES;
        task.alpha = 1;
    }
    // v1.0.172：原生列表启动的任务以前完全不进几何锁（没有 settle / lock / pin）。
    // 回桌面收缩时宿主的场景写入没人校正，客进程被按 1/transform 反算成 598×1300
    // （= 440×956 ÷ 0.735，正是收缩比例），再打开看到的就是放大画面。
    // 等宿主自己的 animateViewAppearance 弹簧走完再落几何并锁住，避免和它的动画抢。
    if (!self.fromLCOS && task) {
        [self scheduleNativeGeometryLockForTask:task];
    }
    // 桌面页的 0.93 只由点击那一刻起播（LCOSLauncherView 的 tap 回调），
    // 出场那条显示链接不再重起它。原来这里还挂过一个 0.34 秒后"补写 0.96 animated:NO"
    // 的块：条件恒成立，等于在桌面动画快收尾时把动画取消、直接拍成那一档，
    // 冷启动把起播推后时就是"桌面页噗一下掉下去"。已删除。
    if (appearing) {
        // 绝对兜底：正常出场 0.24 秒结束；真正起播后还有第一帧挂的 watchdog（1.2 秒）。
        // 这里只防"永远卡住"——冷启动把主线程占住时，绝不能按固定时间砍掉动画，
        // 但也不能让任务永久停在不可交互状态。
        // 代次：只收自己那一段动画。上一段动画挂的 4 秒兜底会在新动画刚起播时
        // 触发，把刚起播的动画当场收掉（真机 Guoguo 出现过 frames=0）。
        // v1.0.199：只保留 own-generation + !landed 的条件收尾（露出式兜底，由
        // finishAppearanceZoomWithReason: 自己把任务写成全屏可交互）；不再在尾部
        // 无条件解锁 live.userInteractionEnabled —— 那会把已结束出场的旧任务重新放开。
        NSUInteger fallbackGeneration = self.appearanceGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.appearanceActive && self.appearanceGeneration == fallbackGeneration && !self.appearanceLanded) {
                [self finishAppearanceZoomWithReason:@"fallback-4s"];
            }
        });
    }
    // refreshInteractionState 内部会刷新两个 shell 的边缘层并重新布局系统层级，
    // 原先这里还先单独 updateNavigation 一次，同一段里刷了两遍；现在只刷这一遍。
    [LCOSCore.sharedInstance refreshInteractionState];
    // 打开应用和从卡片回应用走同一套：条淡入，停 1.5 秒再淡出。
    // 窗口还没上屏时由 fadeInEdgeBarThenHold: 记下推迟，等合成门禁确认上屏后再补起。
    [[LCOSCore sharedInstance] fadeInEdgeBarThenHold:1.5];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: task active t=%.3f", self.name, CACurrentMediaTime()]];
    // 交付确认：LCOS 只写过 task 自己，父链（宿主的多任务容器）从没人验证过。
    // 读一次真实视图状态，不对就修，并留下判据日志。出场这条路推到动画结束之后
    // （0.40 秒）：让它和 prepareAppIndex 都别压在 0.24 秒的缩放里。
    __weak UIView *weakTask = task;
    CFTimeInterval verifyDelay = appearing ? 0.40 : 0.15;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(verifyDelay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIView *live = weakTask;
        if (!live) return;
        if (![[LCOSTaskRegistry shared] isTaskRunning:live]) return;
        UIView *host = live.superview;
        // 判据：落位之后客进程 scene / 内容视图的实际尺寸。350x872、440x894 这类值
        // 说明内容又被宿主按窗口化几何重排过（"像又调整了一次"就是它）。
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
            @"APP live task=%@ super=%@ interaction=%d hidden=%d alpha=%.2f transform=%.3f window=%@ superInteraction=%d %@ t=%.3f",
            NSStringFromClass(live.class), host ? NSStringFromClass(host.class) : @"nil",
            live.userInteractionEnabled ? 1 : 0, live.hidden ? 1 : 0, live.alpha,
            live.transform.a, live.window ? NSStringFromClass(live.window.class) : @"nil",
            host ? (host.userInteractionEnabled ? 1 : 0) : -1, sceneSizes, CACurrentMediaTime()]];
        // 后台已经接管、或正在从卡片回应用、或放大还没走完（含还在等首帧）：这里只读状态。
        if (self.isBackgroundVisible || self.returningFromSwitcher || self.appearanceActive) return;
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
}

#pragma mark - 出场放大（逐帧驱动）

// 原生列表启动的任务：等宿主的出场弹簧走完，再把几何落成全屏并锁住。
// 锁上之后宿主任何 settings 写入都会被 LCOSAppSceneUpdateSettings 就地改回
// 440×956 / 62·34，客进程的 FBScene 也会被 pin，回桌面/进后台都不再重排。
- (void)scheduleNativeGeometryLockForTask:(UIView *)task {
    __weak typeof(self) weakSelf = self;
    __weak UIView *weakTask = task;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSShellController *strongSelf = weakSelf;
        UIView *live = weakTask;
        if (!strongSelf || !live || !live.superview) return;
        if (![strongSelf.tasks isTaskRunning:live]) return;
        if (strongSelf.appearanceActive) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: native geometry lock skipped during appearance task=%@", strongSelf.name, live]];
            return;
        }
        LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
        [coordinator normalizeFullscreenGeometryForTaskView:live];
        [coordinator settleSceneSettingsForTaskView:live];
        BOOL applied = [coordinator reassertFullscreenForTaskView:live];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: native geometry locked after host appearance applied=%d", strongSelf.name, applied]];
    });
}

// MARK: - 出场状态机（v1.0.198：冷卡 / 热 task 共用一组 CAAnimationGroup）

static NSString *LCOSProbeWindowSummary(UIWindow *window) {
    if (!window) return @"nil";
    UIWindowScene *scene = window.windowScene;
    return [NSString stringWithFormat:@"scene=%p act=%ld hidden=%d level=%.1f",
            scene, scene ? (long)scene.activationState : -1L,
            window.hidden ? 1 : 0, window.windowLevel];
}

static NSString *LCOSProbeViewLayerSummary(NSString *name, UIView *view) {
    if (!view) return [NSString stringWithFormat:@"%@=nil", name];
    NSArray<NSString *> *keys = view.layer.animationKeys;
    CALayer *presentation = (CALayer *)[view.layer presentationLayer];
    CGFloat ms = view.layer.transform.m11;
    CGFloat mx = view.layer.position.x;
    CGFloat my = view.layer.position.y;
    CGFloat ma = view.layer.opacity;
    if (keys.count == 0) {
        return [NSString stringWithFormat:@"%@(model) s=%.4f x=%.1f y=%.1f a=%.2f",
                name, ms, mx, my, ma];
    }
    NSString *key = keys.firstObject;
    CAAnimation *animation = [view.layer animationForKey:key];
    CGFloat ps = presentation ? presentation.transform.m11 : ms;
    CGFloat px = presentation ? presentation.position.x : mx;
    CGFloat py = presentation ? presentation.position.y : my;
    CGFloat pa = presentation ? presentation.opacity : ma;
    return [NSString stringWithFormat:
            @"%@ s=model->%.4f p=presentation->%.4f x=%.1f/%.1f y=%.1f/%.1f a=%.2f/%.2f anim=%lu key=%@ begin=%.3f dur=%.3f",
            name, ms, ps, mx, px, my, py, ma, pa,
            (unsigned long)keys.count, key ?: @"none",
            animation ? animation.beginTime : -1.0, animation ? animation.duration : -1.0];
}

// 动画组 delegate 回调：只认这一条落地证据（completionBlock 不作落地信号）。
- (void)launchAnimationDidLand:(BOOL)finished
                    finalScale:(CGFloat)scale
                   finalCenter:(CGPoint)center
                    finalAlpha:(CGFloat)alpha {
    if (!self.appearanceActive || !self.appearanceTask) return;
    if (self.appearanceLanded) return;
    self.appearanceLanded = YES;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: launch animation landed finished=%d cold=%d scale=%.3f center=%@ alpha=%.2f bounds=%@ t=%.3f",
        self.name, finished ? 1 : 0, self.appearanceCold ? 1 : 0, scale,
        NSStringFromCGPoint(center), alpha,
        self.appearanceTask ? NSStringFromCGRect(self.appearanceTask.bounds) : @"nil",
        CACurrentMediaTime()]];
    LCOSLaunchProbeMark(@"landed", [NSString stringWithFormat:
        @"finished=%d cold=%d scale=%.3f center=%@ alpha=%.2f bounds=%@",
        finished ? 1 : 0, self.appearanceCold ? 1 : 0, scale,
        NSStringFromCGPoint(center), alpha,
        self.appearanceTask ? NSStringFromCGRect(self.appearanceTask.bounds) : @"nil"]);
    [self finishAppearanceZoomWithReason:@"animation-complete"];
}

- (void)clearAppearanceSceneRetry {
    self.appearanceSceneRetryPending = NO;
    if (self.appearanceSceneRetryObserver) {
        [NSNotificationCenter.defaultCenter removeObserver:self.appearanceSceneRetryObserver];
        self.appearanceSceneRetryObserver = nil;
    }
}

// 热启动/无卡：task 自己挂动画组。目标 scene 未前台激活时挂起，等激活通知重试。
- (void)startHotAppearanceIfSceneReadyForTask:(UIView *)task resumedFromPending:(BOOL)resumedFromPending {
    if (!self.appearanceActive || self.appearanceCold || self.appearanceTask != task) return;
    UIWindowScene *scene = task.window.windowScene;
    if (scene && scene.activationState != UISceneActivationStateForegroundActive) {
        // pending 期间不能什么都不挂：把 task 固定在动画组首帧（图标位、alpha 0），
        // 等 scene 激活后再重锚时间轴、换正式动画组，避免用过期锚一装上就跳过整段。
        [LCOSLaunchCoordinator holdHotLaunchStartForTask:task
                                              fromCenter:self.appearanceFromCenter
                                               fromScale:self.appearanceFromScale
                                                toCenter:self.appearanceToCenter];
        if (!self.appearanceSceneRetryPending) {
            self.appearanceSceneRetryPending = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: hot appearance pending scene activation state=%ld t=%.3f",
                self.name, (long)scene.activationState, CACurrentMediaTime()]];
            __weak typeof(self) weakSelf = self;
            __weak UIView *weakTask = task;
            self.appearanceSceneRetryObserver = [NSNotificationCenter.defaultCenter
                addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    LCOSShellController *strongSelf = weakSelf;
                    if (!strongSelf || !strongSelf.appearanceSceneRetryPending) return;
                    UIWindowScene *activated = [note.object isKindOfClass:UIWindowScene.class] ? note.object : nil;
                    if (!activated || activated.activationState != UISceneActivationStateForegroundActive) return;
                    [strongSelf clearAppearanceSceneRetry];
                    if (!strongSelf.appearanceActive || strongSelf.appearanceCold ||
                        strongSelf.appearanceTask != weakTask) return;
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"%@: hot appearance resumed after scene activated", strongSelf.name]];
                    [strongSelf startHotAppearanceIfSceneReadyForTask:weakTask resumedFromPending:YES];
                }];
        }
        return;
    }
    [self clearAppearanceSceneRetry];
    if (resumedFromPending) {
        // pending 恢复：先按 now 重锚时间轴（beginTime=now），再装正式组；正常热启动不重锚、不 hold。
        [LCOSLaunchCoordinator rebaseHotLaunchTimelineForPendingResume];
    }
    // v1.0.206：返回 NO 表示没有动画 token（空 task 或组构建失败）。立刻按
    // animation-skipped 收尾：清掉出场状态并立即把圆角归零，不再空等 4s 兜底。
    BOOL armed = [LCOSLaunchCoordinator startHotLaunchAnimationForTask:task
                                                            fromCenter:self.appearanceFromCenter
                                                             fromScale:self.appearanceFromScale
                                                              toCenter:self.appearanceToCenter];
    if (!armed) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: hot appearance animation unavailable (no token installed) -> animation-skipped cold=0 resumed=%d t=%.3f",
            self.name, resumedFromPending ? 1 : 0, CACurrentMediaTime()]];
        [self finishAppearanceZoomWithReason:@"animation-skipped"];
        return;
    }
    // v1.0.208：放大动画最后一段把客窗口圆角连续收到 0；落地时还会发一次
    // duration=0、timeout=0.04 的归零请求，完成回执与 scene settings 复核。
    CFTimeInterval remaining = [LCOSLaunchCoordinator hotLaunchAnimationRemainingDuration];
    if (remaining > 0.02) {
        CFTimeInterval fadeDuration = MIN(0.12, remaining);
        CFTimeInterval fadeDelay = MAX(0.0, remaining - fadeDuration);
        [self requestGuestCornerRadius:0.0 forTask:task reason:@"fullscreen-hot"
                               timeout:0.0 duration:fadeDuration delay:fadeDelay
                                 curve:LCOSCornerAnimationCurveEaseOut];
    }
}

- (void)awaitAppearanceContentForTask:(UIView *)task {
    if (!task) return;
    CFTimeInterval now = CACurrentMediaTime();
    self.appearanceAwaitStartedAt = now;
    self.appearanceFirstFrameWarned = NO;
    self.appearanceGeometryRetried = NO;
    self.appearanceContentReady = NO;
    self.appearanceCurtainRevealed = NO;
    [self pollAppearanceFirstFrameForTask:task deadline:now + 8.0 polls:0];
}

// 落地且首帧就绪：任务露出来，占位卡/开场覆盖层 0.12 秒淡出后移除。
- (void)revealAppearanceContentForTask:(UIView *)task {
    if (!self.appearanceActive || !self.appearanceCold || !task || self.appearanceTask != task) return;
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    if (!curtain || self.appearanceCurtainRevealed) return;
    if (!self.appearanceLanded || !self.appearanceContentReady) return;
    LCOSLaunchCoverWindow *cover = [LCOSLaunchCoverWindow coverContainingCurtain:curtain];
    UIWindowScene *scene = cover.windowScene ?: task.window.windowScene;
    if (scene && scene.activationState != UISceneActivationStateForegroundActive) {
        if (!self.appearanceSceneRetryPending) {
            self.appearanceSceneRetryPending = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: reveal pending scene activation state=%ld t=%.3f",
                self.name, (long)scene.activationState, CACurrentMediaTime()]];
            __weak typeof(self) weakSelf = self;
            __weak UIView *weakTask = task;
            __weak LCOSLaunchCurtain *weakCurtain = curtain;
            self.appearanceSceneRetryObserver = [NSNotificationCenter.defaultCenter
                addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue
                usingBlock:^(NSNotification *note) {
                    LCOSShellController *strongSelf = weakSelf;
                    if (!strongSelf || !strongSelf.appearanceSceneRetryPending) return;
                    UIWindowScene *activated = [note.object isKindOfClass:UIWindowScene.class] ? note.object : nil;
                    if (!activated || activated.activationState != UISceneActivationStateForegroundActive) return;
                    [strongSelf clearAppearanceSceneRetry];
                    if (!strongSelf.appearanceActive || !strongSelf.appearanceCold ||
                        strongSelf.appearanceTask != weakTask || strongSelf.appearanceCurtainView != weakCurtain) return;
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"%@: reveal resumed after scene activated", strongSelf.name]];
                    [strongSelf revealAppearanceContentForTask:weakTask];
                }];
        }
        return;
    }
    [self clearAppearanceSceneRetry];
    self.appearanceCurtainRevealed = YES;
    UIView *superview = task.superview;
    LCOSLaunchProbeMark(@"reveal-pre", [NSString stringWithFormat:
        @"task=%@ super=%@ frame=%@ bounds=%@ alpha=%.2f transform=%.3f card=%@ link=%@ t=%.3f",
        NSStringFromClass(task.class), superview ? NSStringFromClass(superview.class) : @"nil",
        NSStringFromCGRect(task.frame), superview ? NSStringFromCGRect(superview.bounds) : @"nil",
        task.alpha, task.transform.a, NSStringFromClass(curtain.class), @"curtain-only",
        CACurrentMediaTime()]);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        [self clearHostAppearanceAnimationsForTask:task normalizeGeometry:YES];
        task.transform = CGAffineTransformIdentity;
        if (superview) task.frame = superview.bounds;
        task.alpha = 1.0;
        task.userInteractionEnabled = YES;
    }];
    [CATransaction commit];
    [CATransaction flush];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance reveal seam card=%@ cover=%@ task=frame=%@ bounds=%@ alpha=%.2f interaction=%d t=%.3f",
        self.name, curtain.opaqueBase ? @"opaque" : @"live", cover ? @"present" : @"absent",
        NSStringFromCGRect(task.frame), task.bounds.size.width > 0 ?
        NSStringFromCGRect(task.bounds) : @"zero", task.alpha,
        task.userInteractionEnabled ? 1 : 0, CACurrentMediaTime()]];
    UIView *fadeView = cover ?: curtain;
    // v1.0.208：揭盖前就给客窗口写 0 圆角并确认 scene settings（不再等 0.5 秒）；
    // 宿主幕布仍在屏上，淡出的 0.12 秒里幕布圆角同步 60→0，四角由物理屏遮罩裁切。
    [self requestGuestCornerRadius:0.0 forTask:task reason:@"fullscreen-reveal"
                           timeout:0.04 duration:0.0 delay:0.0 curve:LCOSCornerAnimationCurveLinear];
    if (fadeView.layer) {
        CALayer *fadeLayer = fadeView.layer;
        CGFloat fromRadius = fadeLayer.presentationLayer ? fadeLayer.presentationLayer.cornerRadius : LCOSDisplayCornerRadius();
        CABasicAnimation *revealCorner = [CABasicAnimation animationWithKeyPath:@"cornerRadius"];
        revealCorner.fromValue = @(fromRadius);
        revealCorner.toValue = @(0.0);
        revealCorner.duration = 0.12;
        revealCorner.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        revealCorner.fillMode = kCAFillModeBoth;
        revealCorner.removedOnCompletion = YES;
        fadeLayer.cornerRadius = 0.0;
        fadeLayer.masksToBounds = YES;
        [fadeLayer addAnimation:revealCorner forKey:@"lcos.revealCorner"];
    }
    __weak typeof(self) weakSelf = self;
    __weak UIView *weakTask = task;
    [UIView animateWithDuration:0.12 delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        fadeView.alpha = 0.0;
    } completion:^(BOOL finished) {
        LCOSShellController *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (strongSelf.appearanceCurtainView == curtain) {
            // 手势已在淡出期间接管时 appearanceActive 已是 NO、探针也已在 gesture-handoff
            // 结束；这里只清残留的卡/状态，别去结束可能属于新一段出场的探针。
            BOOL stillActive = strongSelf.appearanceActive;
            [strongSelf removeAppearanceCurtain];
            // v1.0.204：覆盖层撤掉、全屏已稳定，客窗口切到 0 圆角（方形内容铺到物理屏边缘）；
            // 若手势已接管（stillActive=NO），圆角已由手势路径写回安全半径，绝不能在这里改 0。
            [strongSelf resetAppearanceState];
            [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
            if (stillActive) {
                LCOSLaunchProbeEnd(@"reveal-complete");
            }
            // v1.0.201：删掉这里揭盖后 0.4 秒再建索引的路径——进后台本来就同步建、
            // 再补 0.35 秒刷新，这一条只会在冷启动 idle 时把 150ms 主线程卡顿排在
            // 揭盖之后（日志事件 212：count=49 cost=152ms），功能上完全被
            // backgroundPresented 的同步 prepareAppIndex 覆盖。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance reveal complete card removed task=%@ t=%.3f",
                strongSelf.name, weakTask ? NSStringFromClass(weakTask.class) : @"nil",
                CACurrentMediaTime()]];
        } else if (fadeView && fadeView != strongSelf.appearanceCurtainView) {
            [fadeView removeFromSuperview];
        }
    }];
}

// 立刻撤掉占位卡（新一段出场、回桌面、进后台、任务退出、动画异常收尾都要调）。
- (void)removeAppearanceCurtain {
    [self clearAppearanceSceneRetry];
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    self.appearanceCurtainView = nil;
    self.appearanceCurtainRevealed = NO;
    [self stopAppearanceFinishProbe];
    // v1.0.199：先失效回调、再让协调器撤自己的时间轴和动画组，最后才摘卡。
    // 否则 removeAllAnimations 触发的 finished=NO 会迟到旧的续接/落地路径，甚至误撤
    // 协调器里刚起播的新一轮动画。
    [LCOSLaunchCoordinator invalidateLaunchAnimationWithReason:@"remove-appearance-curtain"];
    if (curtain && [LCOSLaunchCoordinator currentLaunchCurtain] == curtain) {
        [LCOSLaunchCoordinator cancelLaunchCurtain];
    }
    if (curtain) {
        [curtain.layer removeAllAnimations];
        [curtain removeFromSuperview];
        [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
    }
}

- (void)resetAppearanceState {
    if (self.appearanceActive) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance active YES->NO cold=%d task=%@ t=%.3f",
            self.name, self.appearanceCold ? 1 : 0,
            self.appearanceTask ? NSStringFromClass(self.appearanceTask.class) : @"nil",
            CACurrentMediaTime()]];
    }
    [self clearAppearanceSceneRetry];
    self.appearanceActive = NO;
    self.appearanceTask = nil;
    self.appearanceCold = NO;
    self.appearanceLanded = NO;
    self.appearanceContentReady = NO;
    self.appearanceFromCenter = CGPointZero;
    self.appearanceToCenter = CGPointZero;
    self.appearanceFromScale = 0.0;
    self.appearanceGuestIdentifier = nil;
    self.appearanceAnchor = 0;
    self.appearanceTapTime = 0;
    self.appearanceFirstFrameWarned = NO;
    self.appearanceAwaitStartedAt = 0;
    self.appearanceGeometryRetried = NO;
}

- (BOOL)appearanceTaskGeometryIsFullscreen:(UIView *)task {
    if (!task || !task.superview) return NO;
    if (!CGAffineTransformIsIdentity(task.transform)) return NO;
    CGRect bounds = task.superview.bounds;
    CGRect frame = task.frame;
    return fabs(frame.origin.x) < 0.5 && fabs(frame.origin.y) < 0.5 &&
           fabs(frame.size.width - bounds.size.width) < 0.5 &&
           fabs(frame.size.height - bounds.size.height) < 0.5;
}

// 只清任务层与客场景宿主容器层上的 CA 动画（白名单，不递归客应用内部 sublayers）。
// 只在动画结束后（落地 / 异常兜底 / 揭盖）调用；动画期间不碰 task.layer。
- (void)clearHostAppearanceAnimationsForTask:(UIView *)task normalizeGeometry:(BOOL)normalize {
    if (![task isKindOfClass:UIView.class]) return;
    UIView *controllerView = nil;
    id controller = [self.tasks controllerForTask:task];
    if ([controller isKindOfClass:UIViewController.class]) {
        UIViewController *viewController = (UIViewController *)controller;
        if (viewController.isViewLoaded) controllerView = viewController.view;
    }
    UIView *sceneView = nil;
    UIView *contentView = nil;
    LCOSCollectGuestSceneViews(task, &sceneView, &contentView);
    [UIView performWithoutAnimation:^{
        [task.layer removeAllAnimations];
        if (controllerView && controllerView != task) [controllerView.layer removeAllAnimations];
        if (sceneView && sceneView != task) [sceneView.layer removeAllAnimations];
        if (contentView && contentView != task) [contentView.layer removeAllAnimations];
        if (normalize) [[LCOSVirtualWindowCoordinator shared] normalizeFullscreenGeometryForTaskView:task];
    }];
}

- (void)pollAppearanceFirstFrameForTask:(UIView *)task deadline:(CFTimeInterval)deadline polls:(NSUInteger)polls {
    if (!self.appearanceActive || self.appearanceTask != task) return;
    CFTimeInterval now = CACurrentMediaTime();
    // 8 秒绝对清理：无论如何都不能让开场覆盖层继续盖着应用。
    if (self.appearanceCurtainView && !self.appearanceCurtainRevealed && now >= deadline) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance timeout 8.0s absolute cleanup", self.name]];
        [self finishAppearanceZoomWithReason:@"timeout-8s"];
        return;
    }
    if (!task || !task.superview) {
        if (self.appearanceCurtainView && now < deadline) {
            __weak typeof(self) weakSelf = self;
            __weak UIView *weakTask = task;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.016 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [weakSelf pollAppearanceFirstFrameForTask:weakTask deadline:deadline polls:polls + 1];
            });
        }
        return;
    }
    CFTimeInterval stamp = LCOSHostAppearanceFirstFrameStampFresh();
    BOOL hasFirstFrame = stamp > 0;
    // 首帧戳必须属于这一次启动：晚于点击时刻（留 20ms 时钟容差）；拿不到点击时刻时退回
    // 旧的 3 秒新鲜度判断。上一次启动留下的戳即使还在 3 秒内也不能当成这一次的首帧。
    BOOL stampBelongsToTap = self.appearanceTapTime <= 0 || stamp >= self.appearanceTapTime - 0.02;
    BOOL stampFresh = self.appearanceTapTime > 0 ? (stamp <= now + 1.0) : (now - stamp < 3.0);
    BOOL stampValid = hasFirstFrame && stampBelongsToTap && stampFresh;
    UIEdgeInsets guestInsets = LCOSHostAppearanceFirstFrameInsets();
    BOOL insetsKnown = guestInsets.top >= 0.0;
    UIEdgeInsets hostInsets = task.window ? task.window.safeAreaInsets : UIEdgeInsetsZero;
    BOOL insetsSettled = YES;
    if (insetsKnown && task.window) {
        insetsSettled = fabs(guestInsets.top - hostInsets.top) < 1.5 &&
                        fabs(guestInsets.bottom - hostInsets.bottom) < 1.5 &&
                        fabs(guestInsets.left - hostInsets.left) < 1.5 &&
                        fabs(guestInsets.right - hostInsets.right) < 1.5;
    }
    BOOL geometrySettled = [self appearanceTaskGeometryIsFullscreen:task];
    if (!geometrySettled && !self.appearanceGeometryRetried && self.appearanceTask == task) {
        self.appearanceGeometryRetried = YES;
        LCOSVirtualWindowCoordinator *geometryCoordinator = [LCOSVirtualWindowCoordinator shared];
        BOOL applied = [geometryCoordinator reassertFullscreenForTaskView:task];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance reveal geometry fixed applied=%d frame=%@ bounds=%@",
            self.name, applied ? 1 : 0, NSStringFromCGRect(task.frame), NSStringFromCGRect(task.bounds)]];
        geometrySettled = [self appearanceTaskGeometryIsFullscreen:task];
    }
    if (!stampValid && !self.appearanceFirstFrameWarned &&
        self.appearanceAwaitStartedAt > 0 && now - self.appearanceAwaitStartedAt >= 2.0) {
        self.appearanceFirstFrameWarned = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance warning 2.0s without valid guest first frame, continuing", self.name]];
    }
    // 5 秒仍没有本次启动的有效首帧：客进程可能已经卡死/被系统信号打断，信息上标记就绪（不提前落地）。
    if (!stampValid && self.appearanceAwaitStartedAt > 0 &&
        now - self.appearanceAwaitStartedAt >= 5.0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance timeout 5.0s no guest frame fallback ready=1", self.name]];
        self.appearanceContentReady = YES;
        LCOSLaunchProbeMark(@"content ready", @"fallback-5s no guest frame");
        if (self.appearanceLanded) [self revealAppearanceContentForTask:task];
        return;
    }
    BOOL ready = stampValid && insetsSettled && geometrySettled;
    if (ready) {
        self.appearanceContentReady = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance content ready after %lu polls age=%.3fs insets=%@ geometry=%d",
            self.name, (unsigned long)polls, stamp > 0 ? (now - stamp) : -1.0,
            insetsKnown ? NSStringFromUIEdgeInsets(guestInsets) : @"none", geometrySettled ? 1 : 0]];
        LCOSLaunchProbeMark(@"content ready", [NSString stringWithFormat:
            @"polls=%lu age=%.0fms geometry=%d insets=%d",
            (unsigned long)polls, stamp > 0 ? (now - stamp) * 1000.0 : -1.0,
            geometrySettled ? 1 : 0, insetsSettled ? 1 : 0]);
        if (self.appearanceLanded) [self revealAppearanceContentForTask:task];
        return;
    }
    if (now < deadline) {
        __weak typeof(self) weakSelf = self;
        __weak UIView *weakTask = task;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.008 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf pollAppearanceFirstFrameForTask:weakTask deadline:deadline polls:polls + 1];
        });
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance timeout 8.0s waiting content stampValid=%d insets=%d geometry=%d t=%.3f",
        self.name, stampValid ? 1 : 0, insetsSettled ? 1 : 0, geometrySettled ? 1 : 0,
        CACurrentMediaTime()]];
    [self finishAppearanceZoomWithReason:@"timeout-8s"];
}

// 带判据的收尾（v1.0.199 起按出口分类；v1.0.208 起圆角不再延后 0.5s 调度）：
//   - animation-complete：动画组自然落地。热启动：撤协调器、露出全屏可交互任务，归零写入排在
//     放大动画最后 0.12s；冷启动：不撤卡、不结束出场，只把任务冻结成全屏静态等首帧，
//     就绪后由 reveal 揭盖（揭盖前即写 0 并等回执，0.12s 淡出期间保持 0）。
//   - animation-skipped（v1.0.206）/ fallback-4s / timeout-8s / background：露出式兜底。
//     先失效回调 token，把任务写成全屏可交互（alpha=1、interaction=YES），再撤卡撤 cover、
//     结束探针（background 也走这里），立即写 0 并复核回执。
//   - gesture-handoff 不走本方法：Edge 接管时自行写显示安全半径并清掉出场状态，不排归零。
//   - return-home / task-exit / superseded / switcher：调用 abortAppearanceWithoutExposingTaskWithReason:，
//     绝不露出任务。
- (void)finishAppearanceZoomWithReason:(NSString *)reason {
    if (!self.appearanceActive) return;
    BOOL natural = [reason isEqualToString:@"animation-complete"];
    BOOL cold = self.appearanceCold;
    UIView *task = self.appearanceTask;
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    if (natural) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (task) {
            [UIView performWithoutAnimation:^{
                [self clearHostAppearanceAnimationsForTask:task normalizeGeometry:YES];
                if (task.superview) {
                    task.transform = CGAffineTransformIdentity;
                    task.frame = task.superview.bounds;
                }
                task.userInteractionEnabled = !cold;
                task.alpha = cold ? 0.0 : 1.0;
            }];
        }
        if (cold) {
            // 冷启动落地：不撤卡、不取消协调器；只保持卡底静态（有启动图继续显示启动图），
            // 卡后桌面快照/模糊保留。等首帧就绪再揭盖；未就绪保持全屏静态。
            LCOSLaunchCoverWindow *cover = curtain ? [LCOSLaunchCoverWindow coverContainingCurtain:curtain] : nil;
            [cover holdCurtain];
            [CATransaction commit];
            [CATransaction flush];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance finish reason=animation-complete cold=1 natural=1 holding card=%d contentReady=%d t=%.3f",
                self.name, curtain ? 1 : 0, self.appearanceContentReady ? 1 : 0, CACurrentMediaTime()]];
            if (self.appearanceContentReady) [self revealAppearanceContentForTask:task];
            return;
        }
        // 热启动落地：动画组自然结束（removedOnCompletion=YES 已只剩全屏终点），
        // 清掉协调器里的时间轴/observer，再清出场逻辑状态。
        [LCOSLaunchCoordinator cancelLaunchCurtain];
        [CATransaction commit];
        [CATransaction flush];
        [self removeAppearanceCurtain];
        [self stopAppearanceFinishProbe];
        [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
        // v1.0.208：热启动落地立即写 0 圆角、等回执并确认 scene settings，不再等 0.5 秒。
        [self requestGuestCornerRadius:0.0 forTask:task reason:@"fullscreen-hot"
                               timeout:0.04 duration:0.0 delay:0.0 curve:LCOSCornerAnimationCurveLinear];
        [self resetAppearanceState];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance finish reason=animation-complete cold=0 natural=1 card=0 task=%@ alpha=%.2f interaction=%d t=%.3f",
            self.name, task ? NSStringFromClass(task.class) : @"nil",
            task ? task.alpha : -1.0, task ? (task.userInteractionEnabled ? 1 : 0) : -1,
            CACurrentMediaTime()]];
        LCOSLaunchProbeEnd(reason);
        return;
    }
    // 露出式兜底：先失效回调 token，避免撤动画组时的 finished=NO 走回旧路径。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [LCOSLaunchCoordinator invalidateLaunchAnimationWithReason:
        [NSString stringWithFormat:@"appearance-%@", reason ?: @"finish"]];
    if (task) {
        [UIView performWithoutAnimation:^{
            [self clearHostAppearanceAnimationsForTask:task normalizeGeometry:YES];
            if (task.superview) {
                task.transform = CGAffineTransformIdentity;
                task.frame = task.superview.bounds;
            }
            task.userInteractionEnabled = YES;
            task.alpha = 1.0;
        }];
    }
    if (cold) {
        if (curtain && [LCOSLaunchCoordinator currentLaunchCurtain] == curtain) {
            [LCOSLaunchCoordinator cancelLaunchCurtain];
        } else {
            if (curtain) {
                [curtain.layer removeAllAnimations];
                [curtain removeFromSuperview];
                [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
            }
            [LCOSLaunchCoordinator cancelLaunchCurtain];
        }
    } else {
        [LCOSLaunchCoordinator cancelLaunchCurtain];
    }
    [CATransaction commit];
    [CATransaction flush];
    [self removeAppearanceCurtain];
    [self stopAppearanceFinishProbe];
    [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
    // v1.0.208：露出式兜底立即写 0 圆角并确认 scene settings（含 animation-skipped）。
    [self requestGuestCornerRadius:0.0 forTask:task
                           reason:[NSString stringWithFormat:@"expose-%@", reason ?: @"unspecified"]
                          timeout:0.04 duration:0.0 delay:0.0 curve:LCOSCornerAnimationCurveLinear];
    [self resetAppearanceState];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance finish reason=%@ cold=%d natural=0 expose=1 card=%d task=%@ alpha=%.2f interaction=%d t=%.3f",
        self.name, reason ?: @"unspecified", cold ? 1 : 0,
        curtain ? 1 : 0, task ? NSStringFromClass(task.class) : @"nil",
        task ? task.alpha : -1.0, task ? (task.userInteractionEnabled ? 1 : 0) : -1,
        CACurrentMediaTime()]];
    LCOSLaunchProbeEnd(reason);
}

// 中止出场且绝不露出任务（v1.0.199）：回桌面、新任务顶替、任务退出、后台页撞上时用。
// 只失效回调、停探针、撤 scene 重试、撤卡/cover、清出场逻辑状态；不写 task 的几何/alpha/
// 可见性，不 commit/flush —— 调用方放进自己的 disableActions 事务里一次提交。
- (void)abortAppearanceWithoutExposingTaskWithReason:(NSString *)reason {
    if (!self.appearanceActive) return;
    BOOL cold = self.appearanceCold;
    UIView *task = self.appearanceTask;
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    [self clearAppearanceSceneRetry];
    [LCOSLaunchCoordinator invalidateLaunchAnimationWithReason:
        [NSString stringWithFormat:@"appearance-abort-%@", reason ?: @"unspecified"]];
    [self stopAppearanceFinishProbe];
    // 撤协调器时间轴（含 task 上的动画组、curtain 上的动画组、observer）。
    [LCOSLaunchCoordinator cancelLaunchCurtain];
    if (curtain) {
        [curtain.layer removeAllAnimations];
        [curtain removeFromSuperview];
        [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
    }
    self.appearanceCurtainView = nil;
    self.appearanceCurtainRevealed = NO;
    [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
    // v1.0.208：取消可能已经发出的"最后一段归零"动画，把客圆角拉回卡片安全半径；
    // 否则中止后任务进后台卡片时客画面还是方形。任务已退出/无线索时这步只记 skipped。
    if (task) {
        [self requestGuestCornerRadius:LCOSDisplayCornerRadius() forTask:task
                                reason:[NSString stringWithFormat:@"appearance-abort-%@", reason ?: @"unspecified"]
                               timeout:0.0 duration:0.0 delay:0.0 curve:LCOSCornerAnimationCurveLinear];
    }
    // resetAppearanceState 只清逻辑状态，不碰 task 的几何/alpha/可见性。
    [self resetAppearanceState];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance abort reason=%@ cold=%d card=%d task=%@ (task untouched) t=%.3f",
        self.name, reason ?: @"unspecified", cold ? 1 : 0, curtain ? 1 : 0,
        task ? NSStringFromClass(task.class) : @"nil", CACurrentMediaTime()]];
}

#pragma mark - 只读出场探针（v1.0.198）

- (void)startAppearanceFinishProbeForTask:(UIView *)task anchor:(CFTimeInterval)anchor {
    [self stopAppearanceFinishProbe];
    self.appearanceProbeTask = task;
    self.appearanceProbeAnchor = anchor;
    CFTimeInterval now = CACurrentMediaTime();
    self.appearanceProbeStartedAt = now;
    self.appearanceProbeLastSampleAt = now;
    self.appearanceProbeLastHeartbeat = now;
    self.appearanceProbeLastState = nil;
    self.appearanceProbeGeneration += 1;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(sampleAppearanceFinishProbe)];
    if (@available(iOS 15.0, *)) {
        link.preferredFrameRateRange = CAFrameRateRangeMake(80.0, 120.0, 120.0);
    }
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.appearanceProbeLink = link;
    NSUInteger generation = self.appearanceProbeGeneration;
    __weak typeof(self) weakSelf = self;
    [self sampleAppearanceFinishProbe];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCOSShellController *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.appearanceProbeGeneration != generation) return;
        [strongSelf stopAppearanceFinishProbe];
    });
}

- (void)stopAppearanceFinishProbe {
    if (self.appearanceProbeLink) {
        [self.appearanceProbeLink invalidate];
        self.appearanceProbeLink = nil;
    }
    self.appearanceProbeLastState = nil;
    self.appearanceProbeTask = nil;
    self.appearanceProbeLastSampleAt = 0;
    self.appearanceProbeLastHeartbeat = 0;
}

- (void)sampleAppearanceFinishProbe {
    if (!self.appearanceProbeLink) return;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval gap = self.appearanceProbeLastSampleAt > 0 ? now - self.appearanceProbeLastSampleAt : 0.0;
    self.appearanceProbeLastSampleAt = now;

    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    UIView *task = self.appearanceProbeTask;
    LCOSCore *core = [LCOSCore sharedInstance];
    UIWindow *hostWindow = [LCOSCore capturedHostMainWindow];
    UIWindow *overlay = self.overlay;
    LCOSLaunchCoverWindow *cover = [LCOSLaunchCoverWindow currentCover];
    UIWindow *taskWindow = task.window;
    UIWindowScene *taskScene = taskWindow.windowScene;
    UIWindowScene *coverScene = cover.windowScene;
    UIWindowScene *hostScene = hostWindow.windowScene;
    UIWindowScene *overlayScene = overlay.windowScene;
    NSString *windowState = [NSString stringWithFormat:
        @"cover[%@] host[%@] overlay[%@] edge[%@] task[scene=%p act=%ld winHidden=%d viewHidden=%d]",
        LCOSProbeWindowSummary(cover), LCOSProbeWindowSummary(hostWindow),
        LCOSProbeWindowSummary(overlay), [[LCOSCore sharedInstance] edgeWindowStateString],
        taskScene, taskScene ? (long)taskScene.activationState : -1L,
        taskWindow ? (taskWindow.hidden ? 1 : 0) : -1, task ? (task.hidden ? 1 : 0) : -1];
    NSString *curtainState = LCOSProbeViewLayerSummary(@"cur", curtain);
    NSString *taskState = LCOSProbeViewLayerSummary(@"task", task);
    NSString *state = [NSString stringWithFormat:@"%@ %@ %@", windowState, curtainState, taskState];

    BOOL heartbeatDue = now - self.appearanceProbeLastHeartbeat >= 0.25;
    if (gap > 0.040) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Probe: display link gap=%.1fms t=%.3f el=%.0fms since=%.0fms %@",
            gap * 1000.0, now,
            self.appearanceProbeAnchor > 0 ? (now - self.appearanceProbeAnchor) * 1000.0 : -1.0,
            (now - self.appearanceProbeStartedAt) * 1000.0, state]];
    }
    if (heartbeatDue) {
        self.appearanceProbeLastHeartbeat = now;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Probe: heartbeat t=%.3f el=%.0fms %@", now,
            self.appearanceProbeAnchor > 0 ? (now - self.appearanceProbeAnchor) * 1000.0 : -1.0,
            state]];
    }
    if ([state isEqualToString:self.appearanceProbeLastState]) return;
    self.appearanceProbeLastState = state;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Probe: state t=%.3f el=%.0fms since=%.0fms %@", now,
        self.appearanceProbeAnchor > 0 ? (now - self.appearanceProbeAnchor) * 1000.0 : -1.0,
        (now - self.appearanceProbeStartedAt) * 1000.0, state]];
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
    // v1.0.199：出场动画期间/手势接管后的 task 层也不再保留起播动画组：热出场接管时
    // 调用方已把 presentation 采样写回模型并撤掉了 lcos.launch.task.group。
    [task.layer removeAllAnimations];
    UIView *stage = task.superview;
    self.taskStage = stage;
    // taskState 一律记录"规范全屏"：取消手势时应用要回到全屏，而不是接管瞬间的
    // S0/C0/A0；热出场接管时模型暂留在 S0/C0/A0 作为拖动起点，这里不覆盖它。
    CGPoint fullCenter = stage ? CGPointMake(CGRectGetMidX(stage.bounds), CGRectGetMidY(stage.bounds)) : task.center;
    CGRect fullFrame = stage ? stage.bounds : task.frame;
    self.taskState = [@{
        @"center": [NSValue valueWithCGPoint:fullCenter],
        @"frame": [NSValue valueWithCGRect:fullFrame],
        @"transform": [NSValue valueWithCGAffineTransform:CGAffineTransformIdentity],
        @"alpha": @(1.0),
        @"hidden": @(task.hidden),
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
    }
    self.taskState = nil;
    self.taskStage = nil;
}

- (void)returnHome {
    // v1.0.199：回桌面是 abort 出口——中止出场且绝不露出任务（不把旧任务拍成全屏、
    // 不让撤动画组的 finished=NO 走回旧路径），只清出场逻辑、探针与卡/cover。
    if (self.appearanceActive) [self abortAppearanceWithoutExposingTaskWithReason:@"return-home"];
    UIView *returningTask = self.activeTask;
    // 没有 taskState（冷启动未揭盖/无卡）也要回桌面：不能停在"no verified task stage"。
    // 桌面盖住宿主窗口，所以桌面恢复、任务归位/隐藏、恢复窗口交互、撤占位卡必须在
    // 同一个 disableActions 事务里一次提交，合成器不会看到既没有桌面也没有任务的一帧。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        [self restoreTaskStage];
        if (self.fromLCOS) [LCOSCore.sharedInstance reassertDesktopLayerOrder];
        if (self.fromLCOS) [self restoreLCOShomeRefreshingInteraction:NO];
        for (UIView *task in [self.tasks runningTasksFromLCOS:self.fromLCOS]) {
            task.hidden = YES;
            task.alpha = 0;
            task.userInteractionEnabled = NO;
        }
        [self restoreNativeWindowInteraction];
        // 冷启动 0.12 秒淡出中的占位卡/cover 也一并撤掉，不能留在回桌面的第一帧上。
        [self removeAppearanceCurtain];
    }];
    [CATransaction commit];
    if (self.fromLCOS) [LCOSCore.sharedInstance refreshInteractionState];
    self.activeTask = returningTask;
    // 任务已经 hidden，不在台上。继续标成"有活动任务"会让下一次桌面滑动走进
    // "应用进后台"分支：背景一装就是 alpha=1，表现就是第一次滑动先看到后台背景。
    self.hasActiveTask = NO;
    // 回桌面**不**放开几何锁定：桌面只是把任务藏起来，它随时会被下一次点击重新拿上台。
    // 以前这里调 -leaveLCOSForeground（= unlockAllGeometry + 恢复宿主 chrome），宿主
    // 立刻按窗口化几何把客进程改成 894 / 顶部 0，下次出场 settle 又写回 956 / 62·34——
    // 每次打开都要重排一次 62pt 安全区，重的应用就在放大里"内容跳一下"（v1.0.170 实测：
    // 10 次回桌面有 8 次客进程记到 440x894）。解锁只留两个出口：任务退出
    // （-taskDidExit:）与退回 LiveContainer 原生界面（桌面被拆掉时）。
    if (self.fromLCOS) {
        [self removeAppearanceCurtain];
        // 回桌面时卡与出场缩放一起结束；下一次打开会重新置位。
        [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
        LCOSLaunchProbeEnd(@"return-home");
    }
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
    [self restoreTaskStage];
    self.activeTask.userInteractionEnabled = YES;
    [self resetTransition];
}

- (void)resetTransition {
    self.transitionActive = NO;
    self.launchingBackground = NO;
    self.openingSwitcher = NO;
    self.edgeGestureActive = NO;
    self.edgeRejected = NO;
    self.emptyDesktopSwipe = NO;
    self.coldLaunchSwipePending = NO;
    self.gestureBaseProgress = 0;
    self.gestureBaseScale = 1.0;
    self.transitionArmedAt = 0;
    self.travel = 0;
    // 进后台时条要保持手势里的缩放，才能跟着卡片缩进卡片位；其余路径才归一。
    if (!self.isBackgroundVisible) self.navigationBar.transform = CGAffineTransformIdentity;
    // 这里不再碰 alpha：条的亮与淡只由 LCOSCore 的 flashEdgeBar / fadeEdgeBar 管。
    // 以前清零，后台点卡片回应用时条刚被 presentTask 点亮就被抹掉，要等下一次事件才出现。
    // 起手时关掉的窗口交互：没进后台就还回去（进了后台由触摸幕接管，退出后台时统一恢复）。
    if (!self.isBackgroundVisible && self.edgeBlockedTaskWindow) {
        self.edgeBlockedTaskWindow.userInteractionEnabled = YES;
        self.edgeBlockedTaskWindow = nil;
    }
    // 桌面滑动取消：页面从拖动中的缩放回到 100%，和背景撤离同一段 0.20 秒。
    // 已经在目标值上就不要再起一段：回桌面这条路 finishTransitionHome 已经发过
    // 同目标的动画，这里重发一次就是日志里那条多余的 page scale=1.000。
    if (!self.isBackgroundVisible) {
        LCOSLauncherView *desktop = [LCOSCore sharedInstance].launcherView;
        if (!desktop || !desktop.isViewLoaded || fabs(desktop.pageScale - 1.0) > 0.002) {
            [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
        }
        if (!desktop || !desktop.isViewLoaded || desktop.backdropBlurProgress > 0.002) {
            [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.20];
        }
    }
    [self updateNavigation];
}

- (void)showBackground {
    // v1.0.199：出场还没结束就撞上后台页：先 abort（不按旧的异常露出路径把任务拍成
    // 全屏）；冷启动未揭盖时任务还是 alpha=0，不能塞进 switcher，按取消启动回桌面。
    if (self.appearanceActive) {
        BOOL coldUnrevealed = self.appearanceCold && !self.appearanceCurtainRevealed;
        [self abortAppearanceWithoutExposingTaskWithReason:@"switcher"];
        if (coldUnrevealed) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: switcher during unrevealed cold launch -> cancel launch, return home", self.name]];
            [self returnHome];
            return;
        }
    }
    // 占位卡只属于出场那一段，进后台一律撤掉；同时结束出场缩放对宿主几何的占用。
    [self removeAppearanceCurtain];
    [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
    LCOSLaunchProbeEnd(@"background-page");
    if (self.standardGuest) {
        [self resetTransition];
        return;
    }
    if (self.isBackgroundVisible) return;
    self.launchingBackground = YES;
    // 进后台不再放开几何锁定：卡片就是这张全屏任务视图缩小后的样子，客进程在后台
    // 也保持 956 / 62·34。以前这里解锁，宿主会用 0.3 秒动画把客进程改成 894 / 顶部 0，
    // 于是"从后台打开"每次都要再改回来——轻的应用一帧排完看不出来，重的应用就在
    // 放大动画里重排一次（真机上的"内容跳一下"）。解锁只剩任务退出与退回原生界面两个出口。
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
    // 后台背景 = 桌面页自己那一层模糊：应用在前台时桌面是 hidden 的，这里把它
    // 显示回来（仍在任务窗口之下）。v1.0.183 起宿主不再往任务宿主里装第二层材质，
    // 屏幕上只有这一层模糊，进后台不换层、也不再额外压暗。
    // 原生界面（fromLCOS=NO）的归途是 LiveContainer，不属于桌面页这一套。
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] showDesktopBehindBackground];
        // 松手进后台：桌面页从拖动中的位置收回到 LCOSDesktopPageScale（0.93）。
        // v1.0.185 起缩放与模糊用**同一个时长**，并且目标值已经在那一档就不再发：
        // 以前是 0.30 秒缩放 + 0.24 秒模糊两条曲线，从应用进后台时缩放还在走、
        // 模糊早已到位（也可能是反过来），屏幕上就是"背景动了两次"。
        // 目标值判断：从应用进后台时桌面本来就是 0.93/全模糊（打开那一刻拉满的），
        // 整段跳过；从桌面起手时两样都在拖动中途，一起用同一条曲线补齐。
        LCOSLauncherView *desktop = [LCOSCore sharedInstance].launcherView;
        BOOL desktopLoaded = desktop && desktop.isViewLoaded;
        BOOL pageAtTarget = desktopLoaded && fabs(desktop.pageScale - LCOSDesktopPageScale) < 0.002;
        BOOL blurAtTarget = desktopLoaded && desktop.backdropBlurProgress > 0.998;
        if (!pageAtTarget) {
            [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:YES duration:0.24];
        }
        if (!blurAtTarget) {
            [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:1.0 animated:YES duration:0.24];
        }
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: switcher backdrop settle applied=%d scale=%.3f blur=%.2f", self.name,
            (pageAtTarget && blurAtTarget) ? 0 : 1,
            desktopLoaded ? desktop.pageScale : -1.0,
            desktopLoaded ? desktop.backdropBlurProgress : -1.0]];
        // 绝不能在这里清零：清零等于把后台背景变回清晰桌面。
    }
    self.isBackgroundVisible = YES;
    // 卡片就是活任务视图（舞台每帧在写它们的 transform），"原生回弹看门狗"必须让路。
    [[LCOSVirtualWindowCoordinator shared] setSwitcherActive:YES];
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
    // 后台页整页透明：背景是桌面页自己那层模糊，卡片是活视图，宿主不留底色。
    self.switcher.backgroundColor = UIColor.clearColor;
    // The desktop is never re-parented. It stays inside its container and the
    // layer contract puts it below the switcher and the chrome.
    self.switcher.onHome = ^{ [self hideBackground]; };
    // 退场第一帧就把桌面页放大回 100%：和卡片滑出/淡出同一条曲线，不再等退场结束。
    self.switcher.onExitBegan = ^(NSTimeInterval duration) {
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:duration];
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:duration];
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
        // 后台退场到应用：桌面页 0.93 → 1.00，和卡片放大同一段 0.30 秒。
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.30];
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.30];
        // 任务从后台回到前台，桌面必须像"从桌面启动应用"一样退场。否则
        // isLauncherVisible 一直停在 YES：应用收不到手指，右滑还会被判成"桌面进后台"。
        [[LCOSCore sharedInstance] hideLauncherForLaunchHandoff];
        weakSelf.hasActiveTask = YES;
        weakSelf.returningFromSwitcher = YES;
        [weakSelf presentTask:task];
        weakSelf.returningFromSwitcher = NO;
        [weakSelf resetTransition];
        // v1.0.208：卡片全屏落定立即写 0 圆角并确认 scene settings，不再等 0.5 秒。
        [weakSelf requestGuestCornerRadius:0.0 forTask:task reason:@"switcher-return"
                                    timeout:0.04 duration:0.0 delay:0.0
                                      curve:LCOSCornerAnimationCurveLinear];
    };
    // v1.0.204：卡片→全屏动画开始前把客窗口圆角写回显示安全半径（系统回报值 − 2，本机 60）并等回执（有上限），
    // 动画期间四角始终是圆的；动画结束由 onTaskPresented 切 0。
    self.switcher.onTaskWillPresent = ^(UIView *task) {
        if (!task) return;
        [weakSelf requestGuestCornerRadius:LCOSDisplayCornerRadius() forTask:task
                                    reason:@"switcher-present" timeout:0.04 duration:0.0 delay:0.0
                                      curve:LCOSCornerAnimationCurveLinear];
        // v1.0.208：0.30 秒卡片放大动画的最后 0.12 秒把客窗口圆角连续收到 0。
        [weakSelf requestGuestCornerRadius:0.0 forTask:task reason:@"switcher-return"
                                    timeout:0.0 duration:0.12 delay:0.18
                                      curve:LCOSCornerAnimationCurveEaseInOut];
    };
    NSMutableArray<UIView *> *tasks = [[self.tasks tasksByRecencyFromLCOS:self.fromLCOS] mutableCopy];
    // 这里原来每张任务都跑一遍 reassertFullscreenForTaskView（8 个任务就是 8 次布局）。
    // 它防的是"宿主把客进程还原成窗口化几何"，而几何现在整段锁着、宿主写不进去，
    // 只剩进后台时的一次无用开销——删掉。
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
        // 桌面页 0.93 → 100% 由后台页的第一帧回调 onExitBegan 启动，和卡片同一条曲线。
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
    [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.20];
    [self finishHideBackground];
}

- (void)finishHideBackground {
    if (!self.isBackgroundVisible) return;
    [[LCOSVirtualWindowCoordinator shared] setSwitcherActive:NO];
    LCOSBackgroundView *switcher = self.switcher;
    // 收尾兜底：桌面落回 100%，避免任何中断把它停在 0.93。
    [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:NO duration:0];
    [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:NO duration:0];
    self.isBackgroundVisible = NO;
    [switcher restoreTaskGeometry];
    [switcher removeFromSuperview];
    self.switcher = nil;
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