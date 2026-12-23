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
    // 切后台时开场覆盖层不能留在窗口里等回来再补一帧：整层直接收掉。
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
    // 正在等真画面的那个任务退出了：占位卡不能留在屏上等一个不会来的首帧。
    if (task == self.appearanceCurtainTask) {
        [self removeAppearanceCurtain];
        // 卡已经销毁，出场缩放也随之结束，别把宿主几何继续锁着。
        [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
        LCOSLaunchProbeEnd(@"task-exit");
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
    if (self.appearanceLink && self.appearanceTask == task) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance dedup (task already appearing)", self.name]];
        return;
    }
    // 换了一个任务：上一段放大如果还没走完，先落定，别让两条显示链接同时写同一块几何。
    if (self.appearanceLink) [self finishAppearanceZoomWithReason:@"superseded"];
    // 冷启动从开窗到起播态摆好之间有整整一帧的窗口默认底色（真机"最后一个冷启动
    // 打开会闪屏"）。进门先把任务压成透明，起播态由 -poseAppearanceForTask: 摆好后
    // 才给它 alpha（透明卡 = 0.25 起算，不透明卡 = 0 等揭示），中间不露任何一帧。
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
    coordinator.appearanceZoomActive = (appearing && self.fromLCOS && !CGRectIsEmpty(iconInWindow));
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
    coordinator.appearanceZoomActive = iconZoom;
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
        if (iconZoom) {
            startCenter = CGPointMake(CGRectGetMidX(launchIconInHost), CGRectGetMidY(launchIconInHost));
            // 起点 = 桌面图标本体（v1.0.185）：≈0.156。以前抬到最小卡片 0.25，
            // 热启动第一帧就是从 110×239 起，屏幕上"卡先闪现一下"。
            // 和协调器建卡用同一个取法（图标宽 ÷ 屏宽）。
            startScale = MAX(0.02, iconScale);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Desktop: app launch from icon=%@ scale=%.3f handoff=%d",
                NSStringFromCGRect(launchIconInHost), iconScale, deferred ? 1 : 0]];
        } else {
            // 取不到图标矩形：仍然是"打开应用 → 桌面页收 0.93"，只是从中心 0.92 放大。
            CGSize size = task.superview.bounds.size;
            startCenter = CGPointMake(size.width / 2.0, size.height / 2.0);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Desktop: app launch centered scale=0.920 icon=%@ handoff=%d",
                NSStringFromCGRect(launchIconInHost), deferred ? 1 : 0]];
        }
        // 先把起播态摆好（透明 + 图标位置），等首帧的这段时间里窗口不会露白。
        // 兜底标记每轮清零：只有等不到首帧时才会被 -beginAppearancePresentationForTask: 打开。
        self.appearanceFastFallback = NO;
        // 圆角通知只发给这个客进程：优先用 LCDataUUID（客进程 HOME 最后一段），
        // 拿不到再用它的 pid。bundle id 在 LiveContainer 的 8 个客进程里是同一个
        // 宿主 id，用它判等于是全系统广播。
        self.appearanceGuestIdentifier = [self guestIdentifierForTask:task model:launchModel];
        // 点击那一刻已经起播的那张卡：冷启动（窗口里还是白纸）和热启动（已经有活画面）
        // 都接管它，两条路从此只有"卡里装什么"的区别。先把它从驱动器里取回来再摆
        // 任务起播态——顺序反了就等于接管一张已经被摘掉的卡。
        CFTimeInterval tapElapsed = 0;
        LCOSLaunchCurtain *tapCurtain = [LCOSLaunchCoordinator takeLaunchCurtainWithElapsed:&tapElapsed];
        if (!tapCurtain) {
            // 没有点击卡：上一段出场遗留的卡（比如被顶掉的那次）在这里撤掉。
            [self removeAppearanceCurtain];
            tapElapsed = 0;
        }
        // 显示链接和卡共用**同一个时钟**：0 点 = 卡那条 CA 时间轴的 beginTime
        //（点击 + 50ms），不是壳自己的第一帧。交接时用卡自己的 animationBeginTime
        // 摆位，第一帧起拿它当基准算 elapsed，两边一格不差。
        // v1.0.184 从第一帧重播 0.34 秒（热启动比冷启动慢一整段）；
        // v1.0.185–188 从第一帧反推（冷启动落地回退一次）。
        self.appearanceTapElapsed = MAX(0.0, tapElapsed);
        // 时间轴基准永远是**路径起点**（图标大小），pose 也按它摆；接管时再把
        // 这一帧的几何摆到"卡已经走到的位置"（下面 posedScale/posedCenter），
        // 第一帧起显示链接按同一个进度接着走，一帧不差。
        [self poseAppearanceForTask:task fromCenter:startCenter scale:startScale];
        // 摆位要用**卡此刻在 CA 上真正走到的那一格**：交接时卡还没撤帧，它按 anchor
        // 的墙钟走，比协调器交出来的行程多"交接这一瞬"的一点点。拿行程摆位，
        // 热启动会看到卡比活画面大一圈（差 60ms 行程的那一圈边）。
        CFTimeInterval posedElapsed = MAX(0.0, tapCurtain.animationBeginTime > 0
            ? CACurrentMediaTime() - tapCurtain.animationBeginTime : tapElapsed);
        CFTimeInterval posedProgress = (iconZoom && posedElapsed > 0.001)
            ? LCOSLaunchTimelineProgressForElapsed(posedElapsed, startScale) : 0.0;
        if (posedProgress > 0.001) {
            CGFloat posedScale = startScale + (1.0 - startScale) * posedProgress;
            CGSize hostSize = task.superview.bounds.size;
            CGPoint posedCenter = CGPointMake(startCenter.x + (hostSize.width / 2.0 - startCenter.x) * posedProgress,
                                              startCenter.y + (hostSize.height / 2.0 - startCenter.y) * posedProgress);
            [UIView performWithoutAnimation:^{
                task.transform = CGAffineTransformMakeScale(posedScale, posedScale);
                task.center = posedCenter;
            }];
        }
        if (tapCurtain) {
            // 初始基准 = 卡提交给 CA 的那条时间轴的 0 点，第一帧先按它取值；
            // 第一帧 handoff 时再用呈现层反算的 elapsed 重设 appearanceStartTime，
            // 后续显示链接从屏幕上真正走到的那一格继续，不再沿旧墙钟追上/越过呈现进度。
            self.appearanceAnchor = tapCurtain.animationBeginTime;
            self.appearanceHandoffAt = CACurrentMediaTime();
            self.appearanceHandoffPending = YES;
            // 不透明卡（冷启动）由卡负责画面，任务在揭示前一直是 0；透明卡（热启动）
            // 底下就是活画面，alpha 直接跟上时间轴，中间不黑一帧。
            task.alpha = tapCurtain.opaqueBase
                ? 0.0
                : LCOSLaunchTimelineCardAlphaForElapsed(posedElapsed, startScale);
            [self adoptAppearanceCurtain:tapCurtain forTask:task];
        } else if (deferred) {
            [self attachAppearanceCurtainForTask:task model:launchModel];
        }
        [self beginAppearancePresentationForTask:task contentReady:YES];
        if (deferred) {
            // 冷启动：卡里是黑底或应用启动图，等宿主首帧戳与几何都落定再换画面。
            [self awaitAppearanceContentForTask:task];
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
        __weak UIView *weakAnimated = task;
        // 代次：只收自己那一段动画。上一段动画挂的 4 秒兜底会在新动画刚起播时
        // 触发，把刚起播的动画当场收掉（真机 Guoguo 出现过 frames=0）。
        NSUInteger fallbackGeneration = self.appearanceGeneration;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.appearanceLink && self.appearanceGeneration == fallbackGeneration) {
                [self finishAppearanceZoomWithReason:@"fallback-4s"];
            }
            UIView *live = weakAnimated;
            if (!live) return;
            if (self.isBackgroundVisible) return;
            if (!live.userInteractionEnabled) live.userInteractionEnabled = YES;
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
        LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
        [coordinator normalizeFullscreenGeometryForTaskView:live];
        [coordinator settleSceneSettingsForTaskView:live];
        BOOL applied = [coordinator reassertFullscreenForTaskView:live];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: native geometry locked after host appearance applied=%d", strongSelf.name, applied]];
    });
}

// 摆好起播态：透明、按图标矩形缩小。此时还没有显示链接，窗口不会露出来。
- (void)poseAppearanceForTask:(UIView *)task fromCenter:(CGPoint)center scale:(CGFloat)scale {
    if (!task || !task.superview) return;
    // 这里**不**撤卡：调用方先把点击那一刻起播的卡取回来（它就在屏幕上），
    // 摆任务起播态时它必须还在，否则接管到的是一张已经被摘掉的卡。
    [self stopAppearanceZoom];
    self.appearanceTask = task;
    self.appearanceFromCenter = center;
    self.appearanceFromScale = MAX(0.02, scale);
    self.appearanceToCenter = CGPointMake(task.superview.bounds.size.width / 2.0,
                                          task.superview.bounds.size.height / 2.0);
    // 计时基准 = 卡那条 CA 时间轴的 0 点（-appearanceTick: 第一帧里按 appearanceAnchor
    // 取）；第一帧 handoff 后会按呈现层反算的 elapsed 重设。没有点击卡时才从这一帧起算。
    self.appearanceStartTime = 0;
    self.appearanceLastTick = 0;
    self.appearanceAnchor = 0;
    self.appearanceHandoffAt = 0;
    self.appearanceHandoffPending = NO;
    self.appearanceElapsed = 0;
    self.appearanceTickCount = 0;
    self.appearanceDetachedCount = 0;
    [task.layer removeAllAnimations];
    // 等比缩放：卡片的比例就是这个任务的比例（440×956），从图标中心、宽 = 图标宽
    // 滚到全屏；卡和任务写同一组 scale / center，所以永远严丝合缝。
    // 起播态 = 调用方算好的那一格：路径起点是图标位，接管时调用方再把它摆到
    // "卡眼前的位置"。这里绝不再二次插值——先摆图标位、下一帧再跳过来，屏幕上
    // 就是热启动那下"很小的跳动"。
    task.transform = CGAffineTransformMakeScale(self.appearanceFromScale, self.appearanceFromScale);
    task.center = self.appearanceFromCenter;
    task.alpha = LCOSLaunchTimelineStartAlpha;
    // 圆角只有客进程窗口一个 owner（常驻 62，屏幕上看到的是 62 × scale）。
    // 宿主这一层绝不加遮罩：它装的是另一个进程的图层，加遮罩等于每帧多一次离屏
    // 合成；而且遮罩半径和画面半径只要差一点，四个角就露出宿主底色——v1.0.173
    // 真机的"四角黑边 / 弧度变了"就是宿主遮罩和客进程 62 对不上。
    task.layer.masksToBounds = NO;
    task.layer.cornerRadius = 0;
    // 任务底色清空：客进程窗口的圆角是透明的，底下这层留着宿主的 systemBackground，
    // 落地后四个角就是黑块。
    task.backgroundColor = UIColor.clearColor;
    self.appearanceGeneration += 1;
    // 圆角通道只在每次冷启动告诉新客进程一次（它自己的默认是 0），整段缩放不再改写。
    if (self.appearanceGuestIdentifier.length) {
        LCOSHostSetGuestCornerRadius(LCOSDisplayCornerRadius(), self.appearanceGuestIdentifier);
    }
}

#pragma mark - 占位卡

// 兜底：点击那一刻起播的卡没接住（超时撤掉、被新一次启动顶掉）时自己建一张。
// 几何和点击卡完全一样：同一个类、同一个比例、同一个圆角，只是起步晚一点。
- (void)attachAppearanceCurtainForTask:(UIView *)task model:(LCOSAppModel *)model {
    [self removeAppearanceCurtain];
    if (!task || !task.superview) return;
    // 兜底卡只能挂在独立的开场覆盖层里；覆盖层不可用就不建卡，不把它塞回宿主 root。
    LCOSLaunchCoverWindow *cover = [LCOSLaunchCoverWindow coverForLaunchWithLauncher:
        [LCOSCore sharedInstance].launcherView];
    if (!cover) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance curtain fallback skipped (cover unavailable)", self.name]];
        return;
    }
    UIView *container = cover.rootViewController.view;
    if (!container) {
        [cover destroyCover];
        return;
    }
    CGRect hostRect = container.bounds;
    if (hostRect.size.width < 1 || hostRect.size.height < 1) {
        [cover destroyCover];
        return;
    }
    UIImage *base = [model cachedLaunchImage];
    LCOSLaunchCurtain *curtain = [LCOSLaunchCurtain curtainWithBaseImage:base
                                                              opaqueBase:YES];
    curtain.frame = hostRect;
    [curtain layoutIfNeeded];
    self.appearanceCurtainView = curtain;
    self.appearanceCurtainTask = task;
    self.appearanceCurtainShownAt = CACurrentMediaTime();
    self.appearanceCurtainRevealed = NO;
    [cover attachCurtain:curtain];
    [cover startHandoffVisualsIfNeeded];
    // 卡和任务在同一帧摆同一个 scale / center，第一帧就重合。
    [curtain applyScale:MAX(0.02, task.transform.a)
                 center:LCOSConvertPointBetweenViews(task.superview, task.center, container)];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance curtain fallback base=%d container=cover t=%.3f", self.name, base ? 1 : 0,
        CACurrentMediaTime()]];
}

// 接管点击那一刻起播的卡。冷启动卡挂在独立开场覆盖层；热启动卡仍挂宿主主窗口 root。
// 冷启动卡绝不搬回宿主（任务父视图可能带 transform，坐标会错一帧）；热启动若宿主窗口
// 重建或点击卡还在旧容器里，这里按首选容器补挂一次，再以卡当前父视图做坐标换算。
- (void)adoptAppearanceCurtain:(LCOSLaunchCurtain *)curtain
                       forTask:(UIView *)task {
    [self removeAppearanceCurtain];
    if (!curtain || !task || !task.superview) return;
    self.appearanceCurtainView = curtain;
    self.appearanceCurtainTask = task;
    self.appearanceCurtainShownAt = CACurrentMediaTime();
    self.appearanceCurtainRevealed = NO;
    UIView *cardHost = curtain.superview;
    if (![LCOSLaunchCoverWindow coverContainingCurtain:curtain]) {
        UIView *preferred = [LCOSLaunchCurtain preferredContainerForOverlay:self.overlay];
        if (!cardHost || (preferred && cardHost != preferred)) {
            [curtain mountInContainer:preferred];
            cardHost = curtain.superview;
        }
    }
    if (!cardHost) return;
    // 接管这一刻直接抄任务眼前的缩放与中心：同一帧就和应用画面严丝合缝，
    // 等下一帧显示链接再算的话，中间会有一帧错位。
    [curtain applyScale:MAX(0.02, task.transform.a)
                 center:LCOSConvertPointBetweenViews(task.superview, task.center, cardHost)];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance curtain adopted base=%d elapsed=%.0fms scale=%.3f container=%@ t=%.3f anchor=%.3f",
        self.name, curtain.opaqueBase ? 1 : 0, self.appearanceTapElapsed * 1000.0,
        task.transform.a, NSStringFromClass(cardHost.class),
        CACurrentMediaTime(), self.appearanceAnchor]];
}

// 首帧到了：真画面露出来，占位卡淡出。两者此刻同尺寸、同位、同圆角，
// 所以这次切换只换内容，不产生位移或形状变化。
- (void)revealAppearanceContentForTask:(UIView *)task {
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    if (!curtain) return;
    if (self.appearanceCurtainRevealed) return;
    // v1.0.195：揭盖前先清掉任务与客场景宿主容器层上的 CA 动画（不递归客应用内部）。
    // 宿主重建/布局时的 UIView 动画若挂在任务或场景容器层上，模型几何已经是全屏，
    // 屏幕上的呈现层却还在缩放；撤掉动画即回到模型几何。显示链接还在跑时不能归位
    // 模型几何（会打断出场缩放），落地后（link=nil）才把任务几何再归一成全屏。
    [self clearHostAppearanceAnimationsForTask:task normalizeGeometry:(self.appearanceLink == nil)];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: task presentation gate pre %@", self.name,
        [self appearanceTaskPresentationProbeForTask:task]]];
    // 换画面必须同时满足三件事：出场缩放模型至少 94%、任务模型铺满宿主、
    // 任务呈现层（presentationLayer）视觉几何也确实到了全屏。早于这一档揭盖，
    // 屏幕四周露出来的就是应用自己的缩放画面（"卡片全屏后边缘一条缝 / 揭盖时
    // 客任务还在缩"）。门禁用独立的 0.40 秒超时：落地时 appearanceStartTime
    // 已经清零，不能复用 2.5 秒兜底；每 16ms 重试，延后日志限频 50ms 一条。
    CFTimeInterval gateNow = CACurrentMediaTime();
    BOOL gateMorph = [self appearanceMorphSettledForTask:task];
    BOOL gateFullscreen = [self appearanceTaskGeometryIsFullscreen:task];
    BOOL gatePresent = [self appearanceTaskPresentationIsFullscreen:task];
    CGFloat marker = [self appearanceCurtainPresentationProgress];
    // v1.0.197：呈现标记仍由落地显示链接驱动、还没到 94% 时，不启动 0.40s 超时，
    // 避免屏幕还在缩放就靠超时揭盖；等标记到 94% 或落地门禁 0.6s 兜底停链后自然解除。
    BOOL gateMarker = YES;
    if (marker >= 0.0 && self.appearanceLink != nil) gateMarker = (marker >= 0.94);
    if (!gateMorph || !gateFullscreen || !gatePresent || !gateMarker) {
        BOOL timedOut = YES;
        if (!gateMarker) {
            self.appearanceRevealPresentationUntil = 0;
            timedOut = NO;
        } else {
            if (self.appearanceRevealPresentationUntil <= 0) {
                self.appearanceRevealPresentationUntil = gateNow + 0.40;
            }
            timedOut = (gateNow >= self.appearanceRevealPresentationUntil);
        }
        if (!timedOut) {
            if (self.appearanceRevealPresentationLogAt <= 0 ||
                gateNow - self.appearanceRevealPresentationLogAt >= 0.050) {
                self.appearanceRevealPresentationLogAt = gateNow;
                CFTimeInterval gateStamp = LCOSHostAppearanceFirstFrameStampFresh();
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"%@: task presentation gate deferred morph=%d fullscreen=%d present=%d marker=%.3f frame=%@ bounds=%@ stampAge=%.0fms, retry",
                    self.name, gateMorph ? 1 : 0, gateFullscreen ? 1 : 0, gatePresent ? 1 : 0,
                    marker, NSStringFromCGRect(task.frame), NSStringFromCGRect(task.bounds),
                    gateStamp > 0 ? (gateNow - gateStamp) * 1000.0 : -1.0]];
            }
            if (!self.appearanceRevealRetryPending) {
                self.appearanceRevealRetryPending = YES;
                __weak typeof(self) weakSelf = self;
                __weak UIView *weakTask = task;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.016 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    LCOSShellController *strongSelf = weakSelf;
                    if (strongSelf) strongSelf.appearanceRevealRetryPending = NO;
                    [strongSelf revealAppearanceContentForTask:weakTask];
                });
            }
            return;
        }
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: task presentation gate timeout morph=%d fullscreen=%d present=%d marker=%.3f frame=%@ bounds=%@, reveal anyway",
            self.name, gateMorph ? 1 : 0, gateFullscreen ? 1 : 0, gatePresent ? 1 : 0,
            marker, NSStringFromCGRect(task.frame), NSStringFromCGRect(task.bounds)]];
    }
    self.appearanceRevealPresentationUntil = 0;
    self.appearanceRevealPresentationLogAt = 0;
    self.appearanceRevealRetryPending = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: task presentation gate post result=%@ %@", self.name,
        (!gateMorph || !gateFullscreen || !gatePresent || !gateMarker) ? @"timeout" : @"pass",
        [self appearanceTaskPresentationProbeForTask:task]]];
    CFTimeInterval revealNow = CACurrentMediaTime();
    CFTimeInterval gateStamp = LCOSHostAppearanceFirstFrameStampFresh();
    // 首帧戳只作判据、不作门禁：它是客进程**第一次**画出来的时刻，一次性写入，
    // 本来就会越等越旧。戳太旧只说明"这一帧早就画好、宿主一直没摆好"。
    if (gateStamp > 0 && (revealNow - gateStamp) >= 0.060) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance reveal with stale stamp age=%.0fms", self.name,
            (revealNow - gateStamp) * 1000.0]];
    }
    // 淡出之前先把卡按任务眼前的几何摆一次，并留一条判据：逐帧抄的 scale/center
    // 只要差 0.001（956pt 高就是 0.6pt，3x 屏上一像素），淡出那一帧四周
    // 露出来的就是应用画面。
    CGRect taskRect = task ? LCOSConvertRectBetweenViews(task.superview, task.bounds, curtain.superview) : CGRectZero;
    CGFloat taskScale = (task && task.bounds.size.width > 1.0)
        ? taskRect.size.width / task.bounds.size.width : 0.0;
    CGPoint taskCenter = CGPointMake(CGRectGetMidX(taskRect), CGRectGetMidY(taskRect));
    CGPoint cardCenter = curtain.center;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance seam card=%.4f@%@ task=%.4f@%@ d=%.2f,%.2f", self.name,
        curtain.transform.a, NSStringFromCGPoint(cardCenter),
        taskScale, NSStringFromCGPoint(taskCenter),
        cardCenter.x - taskCenter.x, cardCenter.y - taskCenter.y]];
    LCOSLaunchProbeMark(@"reveal-pre", [NSString stringWithFormat:
        @"card=%.3f task=%.3f", curtain.transform.a, taskScale]);
    if (taskScale > 0.0) [curtain applyScale:MAX(0.02, taskScale) center:taskCenter];
    self.appearanceCurtainRevealed = YES;
    CFTimeInterval shown = self.appearanceCurtainShownAt;
    // 判据：客进程首帧戳有多新。"内容等太久"和"换了画面又闪一下"要靠这一条分辨：
    // 戳很新（<60ms）还闪，就是客进程那一帧本身还是启动屏/白帧；戳很旧就不是。
    CFTimeInterval stamp = LCOSHostAppearanceFirstFrameStampFresh();
    CFTimeInterval now = CACurrentMediaTime();
    self.appearanceCurtainTask = nil;
    if (task) task.alpha = 1.0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance content overlaid %.0fms at %.2f stampAge=%.0fms t=%.3f", self.name,
        shown > 0 ? (now - shown) * 1000.0 : -1.0, self.appearanceLastEased,
        stamp > 0 ? (now - stamp) * 1000.0 : -1.0, now]];
    __weak typeof(self) weakSelf = self;
    // 换画面淡出 0.12 秒 + easeIn：0.05 秒在真机上就是硬切，卡上那张启动图和应用的
    // 活画面之间没有过渡，冷启动看着"闪一下"；线性起手也和缩放收尾的减速对不上。
    LCOSLaunchCoverWindow *cover = [LCOSLaunchCoverWindow coverContainingCurtain:curtain];
    UIView *fadeView = cover ?: curtain;
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseIn
                     animations:^{ fadeView.alpha = 0.0; }
                     completion:^(BOOL finished) {
        LCOSShellController *strongSelf = weakSelf;
        // 淡出期间显示链接还在抄几何（两张画面必须同步移动），这里才真正放手。
        BOOL sameCurtain = strongSelf.appearanceCurtainView == curtain;
        if (sameCurtain) {
            strongSelf.appearanceCurtainView = nil;
            strongSelf.appearanceCurtainShownAt = 0;
            strongSelf.appearanceCurtainRevealed = NO;
            strongSelf.appearanceRevealPresentationUntil = 0;
            strongSelf.appearanceRevealPresentationLogAt = 0;
            strongSelf.appearanceRevealRetryPending = NO;
            [strongSelf stopAppearanceFinishProbe];
        }
        [curtain removeFromSuperview];
        [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
        // v1.0.195：出场缩放的几何锁一直保留到 cover 真正销毁之后才放开；
        // 淡出途中新一段出场已经把卡换成新的（sameCurtain=NO）时不碰它的锁。
        if (sameCurtain) {
            [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
            LCOSLaunchProbeEnd(@"reveal-complete");
        }
    }];
    LCOSLaunchProbeMark(@"reveal-post", cover ? @"fadeView=cover" : @"fadeView=curtain");
}

// 立刻撤掉（新一段出场、回桌面、进后台、任务退出、动画异常收尾都要调）。
- (void)removeAppearanceCurtain {
    self.appearancePendingReveal = NO;
    self.appearanceRevealPresentationUntil = 0;
    self.appearanceRevealPresentationLogAt = 0;
    self.appearanceRevealRetryPending = NO;
    self.appearanceFirstFrameWarned = NO;
    self.appearanceAwaitStartedAt = 0;
    self.appearanceLiveAlphaStartTime = 0;
    self.appearancePresentationGateStart = 0;
    self.appearancePresentationFullTicks = 0;
    self.appearancePresentationGateHoldLogged = NO;
    self.appearancePresentationLagAtModelEnd = 0;
    self.appearancePresentationGateTimedOut = NO;
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    self.appearanceCurtainView = nil;
    self.appearanceCurtainTask = nil;
    self.appearanceCurtainShownAt = 0;
    self.appearanceCurtainRevealed = NO;
    [self stopAppearanceFinishProbe];
    [curtain removeFromSuperview];
    if (curtain) [LCOSLaunchCoverWindow destroyCoverIfContainingCurtain:curtain];
}

// v1.0.197：cover 上与出场动画同起点同时长的呈现标记。返回 -1 表示没有合法锚点
// （热启动透明卡 / 兜底重建卡），调用方沿用模型进度旧逻辑。
- (CGFloat)appearanceCurtainPresentationProgress {
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    if (!curtain || !curtain.opaqueBase) return -1.0;
    LCOSLaunchCoverWindow *cover = [LCOSLaunchCoverWindow coverContainingCurtain:curtain];
    if (!cover) return -1.0;
    return [cover presentationMarkerProgress];
}

- (CGFloat)appearanceBarPresentedAlpha {
    LCOSNavigationBar *bar = [[LCOSCore sharedInstance] edgeBar];
    if (!bar) return -1.0;
    CALayer *presentation = (CALayer *)[bar.layer presentationLayer];
    return presentation ? presentation.opacity : bar.layer.opacity;
}

// 只在导航条按自己的 0.18s 淡入时间轴"该呈现到 ≥0.80"之后才要求它的 presentation
// alpha 也到 0.80：合法淡入中或还没开始淡入的条不阻挡落地，避免把正常的条淡入
// 拖成整段延迟。模型/预期已到 0.80 而呈现仍低，才是渲染服务器卡住同一个证据。
- (BOOL)appearanceBarPresentationCaughtAt:(CFTimeInterval)now {
    LCOSNavigationBar *bar = [[LCOSCore sharedInstance] edgeBar];
    if (!bar || bar.hidden) return YES;
    CGFloat model = bar.alpha;
    if (model < 0.80) return YES;
    CGFloat expected = model;
    for (NSString *key in bar.layer.animationKeys) {
        CAAnimation *animation = [bar.layer animationForKey:key];
        if (![animation isKindOfClass:[CAPropertyAnimation class]]) continue;
        if (![((CAPropertyAnimation *)animation).keyPath isEqualToString:@"opacity"]) continue;
        CFTimeInterval begin = animation.beginTime;
        CFTimeInterval duration = animation.duration > 0.001 ? animation.duration : 0.001;
        if (begin > 0.0) {
            if (now <= begin) {
                expected = 0.0;
            } else {
                CGFloat t = (CGFloat)((now - begin) / duration);
                if (t >= 1.0) expected = model;
                else if (t <= 0.0) expected = 0.0;
                else {
                    // UIView easeOut 的近似；只用于判断"是否该呈现到 0.80"。
                    CGFloat inv = 1.0 - t;
                    expected = model * (1.0 - inv * inv);
                }
            }
        }
        break;
    }
    if (expected < 0.80) return YES;
    CGFloat presented = [self appearanceBarPresentedAlpha];
    if (presented < 0.0) return YES;
    return presented >= 0.80;
}

- (BOOL)appearanceMorphSettledForTask:(UIView *)task {
    if (!task) return YES;
    CALayer *presentation = task.layer.presentationLayer ?: task.layer;
    CATransform3D transform = presentation.transform;
    if (transform.m11 >= 0.94 && transform.m22 >= 0.94) return YES;
    return self.appearanceStartTime > 0 && CACurrentMediaTime() - self.appearanceStartTime >= 2.5;
}

// 等客进程报到首帧。读到的时刻必须是这次启动前后写下的（3 秒内），
// 否则说明是上一个应用留下的，当作没有。
// 占位卡这条路：起播已经发生，这里等的是"什么时候把真画面淡进来"。
// v1.0.194：首帧戳、安全区与任务几何落定就揭；客进程的内容 settled 第二戳只进
// 判据日志、不再当门禁（它比首帧戳晚 0.08 秒以上，且日志里根视图子视图数始终是 1，
// 只会让不透明全屏卡白多留 100–150ms）。2 秒无首帧只告警，5 秒完全无首帧
// 兜底露画面，8 秒绝对清理（覆盖层绝不长期盖住应用）。
- (void)awaitAppearanceContentForTask:(UIView *)task {
    if (!task || !task.superview) return;
    CFTimeInterval now = CACurrentMediaTime();
    self.appearanceAwaitStartedAt = now;
    self.appearanceFirstFrameWarned = NO;
    [self pollAppearanceFirstFrameForTask:task
                                 deadline:now + 8.00
                                    polls:0];
}

- (BOOL)appearanceTaskGeometryIsFullscreen:(UIView *)task {
    if (!task || !task.superview) return NO;
    CGSize hostSize = task.superview.bounds.size;
    CGSize taskSize = task.bounds.size;
    if (taskSize.width < 1.0 || taskSize.height < 1.0) return NO;
    // 只问"宿主把任务铺到宿主尺寸了没有"，不问"完全相等"：真机上任务窗口比宿主
    // 多出几 pt（就是顶部那条缝）也是一种落定状态，拿它去等会每趟都等到 0.40 秒
    // 兜底——黑卡一直盖着，比缝更难接受。多出来的部分由换画面前那次
    // `appearance seam` 对齐（按任务眼前的几何把卡摆过去）负责。
    return taskSize.width >= hostSize.width - 0.5 && taskSize.height >= hostSize.height - 0.5;
}

// v1.0.195：进度只看模型几何不够——宿主动画挂在任务/场景容器层上时，模型已经
// 全屏而 presentationLayer 仍是缩放中的视觉几何。这里按呈现层实际的 bounds × m11/m22
// 与 position 算出视觉矩形，要求与宿主全屏矩形误差 ≤1pt，或缩放 ≥0.999 且中心对齐。
- (BOOL)appearanceTaskPresentationIsFullscreen:(UIView *)task {
    if (!task || !task.superview) return NO;
    if (![self appearanceTaskGeometryIsFullscreen:task]) return NO;
    CALayer *presentation = task.layer.presentationLayer ?: task.layer;
    if (!presentation) return NO;
    CATransform3D transform = presentation.transform;
    CGFloat scaleX = transform.m11;
    CGFloat scaleY = transform.m22;
    CGSize presentationSize = presentation.bounds.size;
    CGPoint position = presentation.position;
    if (presentationSize.width < 1.0 || presentationSize.height < 1.0) return NO;
    CGRect target = task.superview.bounds;
    CGRect visual = CGRectMake(position.x - presentationSize.width * scaleX / 2.0,
                               position.y - presentationSize.height * scaleY / 2.0,
                               presentationSize.width * scaleX,
                               presentationSize.height * scaleY);
    BOOL rectMatches = fabs(CGRectGetMinX(visual) - CGRectGetMinX(target)) <= 1.0 &&
                       fabs(CGRectGetMinY(visual) - CGRectGetMinY(target)) <= 1.0 &&
                       fabs(CGRectGetWidth(visual) - CGRectGetWidth(target)) <= 1.0 &&
                       fabs(CGRectGetHeight(visual) - CGRectGetHeight(target)) <= 1.0;
    BOOL scaleFull = scaleX >= 0.999 && scaleY >= 0.999;
    BOOL centerMatches = fabs(position.x - CGRectGetMidX(target)) <= 1.0 &&
                         fabs(position.y - CGRectGetMidY(target)) <= 1.0;
    return rectMatches || (scaleFull && centerMatches);
}

// 判据串：任务与客场景容器（AppSceneViewController.view / contentView）的模型缩放、
// presentationLayer 缩放与位置、animationKeys。探针和揭盖门禁日志共用同一条格式。
- (NSString *)appearanceTaskPresentationProbeForTask:(UIView *)task {
    if (![task isKindOfClass:UIView.class]) return @"task=nil";
    CALayer *presentation = task.layer.presentationLayer ?: task.layer;
    CATransform3D transform = presentation.transform;
    UIView *sceneView = nil;
    UIView *contentView = nil;
    LCOSCollectGuestSceneViews(task, &sceneView, &contentView);
    NSString *sceneState = @"guest.scene=nil";
    if (sceneView) {
        CALayer *scenePresentation = sceneView.layer.presentationLayer ?: sceneView.layer;
        sceneState = [NSString stringWithFormat:
            @"guest.scene.s=%.4f guest.scene.ps=%.4f guest.scene.anim=%lu",
            sceneView.transform.a, scenePresentation.transform.m11,
            (unsigned long)sceneView.layer.animationKeys.count];
    }
    NSString *contentState = @"guest.content=nil";
    if (contentView) {
        CALayer *contentPresentation = contentView.layer.presentationLayer ?: contentView.layer;
        contentState = [NSString stringWithFormat:
            @"guest.content.s=%.4f guest.content.ps=%.4f guest.content.anim=%lu",
            contentView.transform.a, contentPresentation.transform.m11,
            (unsigned long)contentView.layer.animationKeys.count];
    }
    return [NSString stringWithFormat:
        @"task.s=%.4f task.ps=%.4f task.x=%.1f task.y=%.1f task.px=%.1f task.py=%.1f task.anim=%lu task.frame=%@ task.bounds=%@ %@ %@",
        task.transform.a, transform.m11, task.center.x, task.center.y,
        presentation.position.x, presentation.position.y,
        (unsigned long)task.layer.animationKeys.count,
        NSStringFromCGRect(task.frame), NSStringFromCGRect(task.bounds),
        sceneState, contentState];
}

// 只清任务层与客场景宿主容器层上的 CA 动画（白名单，不递归客应用内部 sublayers）。
// normalizeGeometry 只在没有出场显示链接时打开：显示链接期间模型几何由 tick 驱动，
// 在这里归位会把缩放直接截断到全屏。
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
    // 收尾（0.24 秒）会把 appearanceTask 置空，但占位卡可能还在等真画面：
    // 只看"这段动画已经结束"就把轮询停掉，占位卡会永远盖在应用上。
    if (self.appearanceTask != task && !self.appearanceCurtainView) return;
    CFTimeInterval now = CACurrentMediaTime();
    // 8 秒绝对清理：无论如何都不能让开场覆盖层继续盖着应用。
    if (self.appearanceCurtainView && !self.appearanceCurtainRevealed && now >= deadline) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance timeout 8.0s absolute cleanup", self.name]];
        if (task) task.alpha = 1.0;
        [self removeAppearanceCurtain];
        // 8 秒绝对清理已经销毁覆盖层，出场缩放同时结束。
        [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
        LCOSLaunchProbeEnd(@"timeout-8s");
        return;
    }
    if (!task || !task.superview) {
        // 宿主偶尔会把任务摘下来再挂回去。占位卡还盖着的时候，不能因为这一下就
        // 停掉轮询——停了就等于把启动图永远留在屏上。
        if (self.appearanceCurtainView && now < deadline) {
            __weak typeof(self) weakSelf = self;
            __weak UIView *weakTask = task;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.016 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf pollAppearanceFirstFrameForTask:weakTask deadline:deadline polls:polls + 1];
            });
        }
        return;
    }
    // 等待期间直读文件：缓存版有 50ms 命中窗口，等于每次冷启动白等最多 50ms。
    CFTimeInterval stamp = LCOSHostAppearanceFirstFrameStampFresh();
    BOOL hasFirstFrame = stamp > 0;
    BOOL stampValid = hasFirstFrame && (now - stamp < 3.0);
    CFTimeInterval settledStamp = LCOSHostAppearanceContentSettledStampFresh();
    BOOL settledValid = settledStamp > 0 && (now - settledStamp < 3.0) &&
        (!hasFirstFrame || settledStamp >= stamp - 0.001);
    // v1.0.194：settled 第二戳只进判据日志、不再挡揭卡。v1.0.193 要求它到位后
    // 才揭，而客进程落地后还要再画 6–8 帧（≥0.08s）才写这一行，日志里 rootSubviews
    // 始终是 1，等于让不透明全屏卡白多留 100–150ms；闪帧就落在这段停顿里。
    // 首帧戳本身已要求客进程画满 10 帧 / 0.22s 且根视图挂上子视图，露出来的不再
    // 是白纸；安全区一致性仍由 insetsSettled 单独把关，不再追加以时间为准的 33ms 等待。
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
    // 几何：任务视图必须已经是整个父视图。结构式全屏第一次落点可能还是
    // {{0,62},{440,894}}，那时揭卡露出来的应用画面边缘会差一条。只修一次。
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
    BOOL ready = stampValid && insetsSettled && geometrySettled;
    // 2 秒没有首帧：只告警一次，继续等（不撤卡，避免露白纸）。
    if (!hasFirstFrame && !self.appearanceFirstFrameWarned &&
        self.appearanceAwaitStartedAt > 0 && now - self.appearanceAwaitStartedAt >= 2.0) {
        self.appearanceFirstFrameWarned = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance warning 2.0s without guest first frame, continuing", self.name]];
    }
    // 5 秒完全无首帧：客进程可能已经卡死/被系统信号打断，兜底把画面露出来。
    if (!hasFirstFrame && self.appearanceAwaitStartedAt > 0 &&
        now - self.appearanceAwaitStartedAt >= 5.0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance timeout 5.0s no guest frame", self.name]];
        if (self.appearanceCurtainView) {
            [self revealAppearanceContentForTask:task];
        } else {
            [self beginAppearancePresentationForTask:task contentReady:NO];
        }
        return;
    }
    if (!ready && now < deadline) {
        __weak typeof(self) weakSelf = self;
        __weak UIView *weakTask = task;
        // 8ms 一问：戳一到就接上真画面。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.008 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf pollAppearanceFirstFrameForTask:weakTask deadline:deadline polls:polls + 1];
        });
        return;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance content %@ after %lu polls age=%.3fs settledAge=%.3fs settledValid=%d insets=%@ settled=%d geometry=%d stampValid=%d",
        self.name,
        ready ? @"ready (frame)" : (stampValid ? @"timeout (waiting insets/geometry)" : @"timeout (no first frame)"),
        (unsigned long)polls, stamp > 0 ? (now - stamp) : -1.0,
        settledStamp > 0 ? (now - settledStamp) : -1.0,
        settledValid ? 1 : 0,
        insetsKnown ? NSStringFromUIEdgeInsets(guestInsets) : @"none",
        insetsSettled ? 1 : 0, geometrySettled ? 1 : 0, stampValid ? 1 : 0]];
    if (ready) {
        LCOSLaunchProbeMark(@"guest-first-frame-gate", [NSString stringWithFormat:
            @"polls=%lu age=%.0fms settled=%d geometry=%d insets=%d",
            (unsigned long)polls, stamp > 0 ? (now - stamp) * 1000.0 : -1.0,
            settledValid ? 1 : 0, geometrySettled ? 1 : 0, insetsSettled ? 1 : 0]);
    }
    // 占位卡这条路：起播早就发生了，这里只决定"什么时候露真画面"。
    if (self.appearanceCurtainView) {
        CGFloat marker = [self appearanceCurtainPresentationProgress];
        if (ready && marker >= 0.0 && marker < 0.94 && self.appearanceLink != nil) {
            // 真画面已就绪但呈现标记还没到 94%：记下来，由 appearanceTick 到 94%
            // 后重放揭盖检查（真正揭盖仍要求 task presentationLayer 全屏）；
            // 不到 94% 不提前露画面。8s 超时/落地兜底停链后走旧逻辑。
            if (!self.appearancePendingReveal) {
                self.appearancePendingReveal = YES;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"%@: appearance content ready pending presentation=%.3f",
                    self.name, marker]];
            }
            return;
        }
        [self revealAppearanceContentForTask:task];
        return;
    }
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
                              scale:0.92];
        self.appearanceFastFallback = YES;
    }
    // 桌面页的收缩/失焦只由 LCOSLaunchCoordinator 发出一次（和卡起播同一帧）。
    // 这里不再重发：以前那一段"拉回 1.0 再重播 0.93"是第二套时间轴，卡接管得早时
    // 桌面页会被重置两次，真机上就是起播那下"跳一下"。
    if (self.fromLCOS) [LCOSLaunchCoordinator beginDesktopHandoffVisuals];
    // 桌面留在任务层之下（结构式层级，alpha 仍是 1）：出场整段要能看见桌面页
    // 跟着 1.0→0.93 缩小，才有"从图标位置长出来"的参照。
    [[LCOSCore sharedInstance] hideLauncherForLaunchHandoff];
    // 把这次交接引起的布局在起播前跑完：它原来会被排到下一个 runloop，
    // 正好落在起播第 1–2 帧（167 日志里每次出场都有一条
    // "layout during page scale animation"）。现在先同步排完再开显示链接。
    LCOSLauncherView *handoffLauncher = [LCOSCore sharedInstance].launcherView;
    if (handoffLauncher && handoffLauncher.isViewLoaded) {
        UIView *desktop = handoffLauncher.view;
        [UIView performWithoutAnimation:^{ [desktop layoutIfNeeded]; }];
    }
    // 这里不再垫模糊层。以前一上来就把整屏换成模糊，第一帧那条桌面页缩放
    // 播在模糊层下面，用户看到的是"先变模糊再缩放"：既看不到桌面页缩放，
    // 也看不出卡片是从图标位置出来的。
    [self startAppearanceLinkForTask:task contentReady:contentReady];
}

// 只负责开显示链接：起播态已经在 -poseAppearanceForTask: 里摆好。
// 为什么不用 UIView 动画块：协调器、宿主的最大化布局、卡片收尾都会在 0.24 秒内
// 写同一个视图的 frame/transform，UIView 那条路一旦被打断就停在最后一帧，用户看到的是
// "没有缩放，应用直接出现"。这里每帧自己写一遍目标值，谁都顶不掉。
- (void)startAppearanceLinkForTask:(UIView *)task contentReady:(BOOL)contentReady {
    if (!task || !task.superview) return;
    [self stopAppearanceZoom];
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(appearanceTick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    // 120Hz 屏上系统默认把显示链接按在 60Hz（要宿主 Info.plist 开
    // CADisableMinimumFrameDurationOnPhone 才能往上走）。这里显式申请上限，
    // 并把屏幕能力写进判据：收尾日志里的 fps 如果还是 60，就是宿主那边的开关。
    if (@available(iOS 15.0, *)) {
        link.preferredFrameRateRange = CAFrameRateRangeMake(80.0, 120.0, 120.0);
    }
    self.appearanceLink = link;
    self.appearanceWorstGap = 0;
    self.appearanceSlowFrames = 0;
    self.appearanceLastEased = 0;
    self.appearancePendingReveal = NO;
    self.appearancePresentationGateStart = 0;
    self.appearancePresentationFullTicks = 0;
    self.appearancePresentationGateHoldLogged = NO;
    self.appearancePresentationLagAtModelEnd = 0;
    self.appearancePresentationGateTimedOut = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: appearance start origin=%@ originScale=%.3f currentScale=%.3f card=%d contentReady=%d fast=%d maxFPS=%ld sinceStart=%.0fms t=%.3f anchor=%.3f", self.name,
        NSStringFromCGPoint(self.appearanceFromCenter), self.appearanceFromScale,
        task.transform.a,
        self.appearanceCurtainView ? 1 : 0, contentReady ? 1 : 0, self.appearanceFastFallback ? 1 : 0,
        (long)UIScreen.mainScreen.maximumFramesPerSecond,
        [LCOSLaunchCoordinator millisecondsSinceLaunchRequest],
        CACurrentMediaTime(), self.appearanceAnchor]];
    // 只读探针从起播第一帧就跟着显示链接跑：模型≥.99 而呈现明显更小 / 窗口状态跳变时
    // 才能当场抓到 old frame，而不是等到落地之后。
    [self startAppearanceFinishProbeForTask:task anchor:self.appearanceAnchor];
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
    // 和 UI/LCOSLaunchTimeline.h 是同一条时间轴：一条 easeInOut 曲线 0.34 秒，
    // 图标大小 → 最小卡片 → 全屏；alpha 挂在行程上（起点 0，最小卡片正好 1）。
    // 等不到首帧的兜底：0.18 秒淡入，不再从图标位置放大一张白纸。
    static const CFTimeInterval kFastDuration = 0.18;
    // 正常一帧 16.7ms；超过 100ms 就按"主线程被占住"处理，记一条判据日志。
    static const CFTimeInterval kHitch = 0.10;
    CFTimeInterval now = CACurrentMediaTime();
    BOOL firstTick = self.appearanceStartTime <= 0;
    if (firstTick) {
        // 基准 = 卡那条 CA 时间轴的 **0 点**（起播时提交的 beginTime），不是这一帧：
        // 显示链接的第一次回调只能排在交接那一轮 runloop 走完之后，主线程被宿主建窗
        // 占住时就是 60–70ms。用第一帧反推（= now − 交接行程）会让模型整体落后这段差，
        // 撤关键帧那一帧屏幕上就是卡已经放大到全屏又缩回去。
        // 两次错在同一处：v1.0.184 从第一帧重播 0.34 秒（热启动比冷启动慢一整段），
        // v1.0.185–188 从第一帧反推（冷启动落地回退）。
        if (self.appearanceAnchor > 0) {
            self.appearanceStartTime = self.appearanceAnchor;
        } else {
            // 没有点击卡（居中兜底 / 等不到首帧）：只能从这一帧起算。
            self.appearanceStartTime = now - MAX(0.0, self.appearanceTapElapsed);
        }
        self.appearanceLastTick = now;
        self.appearanceLiveAlphaStartTime = now;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance first tick elapsed=%.0fms anchor=%d t=%.3f",
            self.name,
            (now - self.appearanceStartTime) * 1000.0, self.appearanceAnchor > 0 ? 1 : 0, now]];
        [self armAppearanceWatchdogForTask:task];
    } else {
        CFTimeInterval gap = now - self.appearanceLastTick;
        self.appearanceLastTick = now;
        // 帧间隔判据：最差值 + 丢帧数（60Hz 下正常间隔 16.7ms，>20ms 就是丢了至少一帧）。
        if (gap > self.appearanceWorstGap) self.appearanceWorstGap = gap;
        if (gap > 0.020) self.appearanceSlowFrames += 1;
        if (gap > kHitch) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance hitch %.3fs (timeline follows wall clock)", self.name, gap]];
        }
        // 桌面页的 0.93 只由 LCOSLaunchCoordinator 发一次（和卡起播同一帧），
        // 这里绝不补第二段：BeginFromCurrentState 只是把跳变小，真机上就是热启动
        // 那下很小的跳动。
    }
    // 按当前时间基准（初始为 CA 锚点；handoff 后为呈现层反算出的起点）取同一格。
    // 主线程卡顿的那几百毫秒不再让应用比卡晚一整段。
    self.appearanceElapsed = MAX(0.0, now - self.appearanceStartTime);
    // 等不到首帧的兜底走短版：它只是"应用淡入"，不需要 0.34 秒那趟放大行程。
    CGFloat e;
    if (self.appearanceFastFallback) {
        CGFloat t = (CGFloat)(self.appearanceElapsed / kFastDuration);
        if (t < 0) t = 0;
        if (t > 1) t = 1;
        e = LCOSLaunchTimelineEased(t);
    } else {
        // 一条曲线：图标大小 → 最小卡片 → 全屏，和卡的关键帧同一组函数、同一个时钟。
        e = LCOSLaunchTimelineProgressForElapsed(self.appearanceElapsed, self.appearanceFromScale);
    }
    if (e + 0.0005 < self.appearanceLastEased) {
        // 回退判据：模型本该单调往前，走回头路就说明基准或轨道被别人动过。
        // handoff 已按呈现层重设基准，本版应为 0 条；仍有说明交接反算或首帧几何仍不一致。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance backstep e=%.4f was=%.4f elapsed=%.0fms", self.name,
            e, self.appearanceLastEased, self.appearanceElapsed * 1000.0]];
    }
    if (e < self.appearanceLastEased) e = self.appearanceLastEased;
    // v1.0.185 去掉了"每帧最多 0.055"的封顶：它让 60Hz 把 0.34 秒拖成 0.33 秒以上，
    // 热启动（这里）与冷启动（CA 真曲线）同一条曲线，且 handoff 后时间基准
    // 由呈现层反算，两边从同一格、同一速度继续。
    // 落点钳到 1.0：曲线上最后几帧是 0.9992–0.9994，956pt 高的卡就是 0.6pt 的缝。
    // 到这一档直接写 1.0，最后那一帧卡和任务都是满屏。
    if (e >= 0.999) e = 1.0;
    self.appearanceLastEased = e;
    CGFloat scale = self.appearanceFromScale + (1.0 - self.appearanceFromScale) * e;
    CGPoint center = CGPointMake(self.appearanceFromCenter.x + (self.appearanceToCenter.x - self.appearanceFromCenter.x) * e,
                                 self.appearanceFromCenter.y + (self.appearanceToCenter.y - self.appearanceFromCenter.y) * e);
    // 卡跟着任务写同一组 scale / center（坐标换算到卡当前父视图：冷启动是独立覆盖层
    // 窗口，热启动是宿主 root / overlay）。跨窗口时经屏幕坐标显式换算，几何仍对齐。
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    BOOL handedOverNow = NO;
    if (curtain && firstTick && self.appearanceHandoffPending) {
        // 第一帧接过 CA 关键帧：撤帧和写同一格模型在同一事务里，一起上屏。
        // v1.0.191：模型层写的是 presentationLayer 的实际几何（scale + position），
        // 后续帧以它为基准做单调包络，不再另算一份可能偏小的模型值。
        UIView *cardHost = curtain.superview ?: self.overlay;
        if (cardHost) {
            self.appearanceHandoffPending = NO;
            CGPoint cardCenter = LCOSConvertPointBetweenViews(task.superview, center, cardHost);
            CGFloat presentedScale = [curtain handOverFromAnimationWithScale:scale center:cardCenter];
            CGPoint presentedCenter = curtain.handedOverCenter;
            CGFloat modelScale = scale;
            CGFloat d = fabs(presentedScale - modelScale);
            handedOverNow = YES;
            CFTimeInterval presentedElapsed = self.appearanceElapsed;
            BOOL rebased = NO;
            if (curtain.handedOverFromPresentation && presentedScale > 0.001) {
                CGFloat fromScale = self.appearanceFromScale;
                CGFloat baselineE = fromScale < 0.999 ? (presentedScale - fromScale) / (1.0 - fromScale) : 1.0;
                baselineE = MAX(0.0, MIN(1.0, baselineE));
                if (baselineE >= 0.999) baselineE = 1.0;
                // 交接这一帧以呈现层为准：卡已经写回同一格，任务必须也写这一格，
                // 不能按墙钟往前抢一帧，否则两者会在屏幕上错开一格。
                e = baselineE;
                // 把显示链接的时间基准对齐到屏幕上真正走到的进度：否则下一帧
                // 墙钟 elapsed 会跨过"交接→首帧"那段 gap，模型进度突然前跳，
                // 卡和任务在屏幕上就是"缩放过程又缩放一次"。
                presentedElapsed = LCOSLaunchTimelineElapsedForProgress(baselineE);
                if (self.appearanceFastFallback) {
                    presentedElapsed *= kFastDuration / LCOSLaunchTimelineTotalDuration;
                }
                self.appearanceStartTime = now - presentedElapsed;
                self.appearanceElapsed = presentedElapsed;
                rebased = YES;
                CGPoint presentedTaskCenter = LCOSConvertPointBetweenViews(cardHost, presentedCenter, task.superview);
                if (e >= 0.999) {
                    scale = 1.0;
                    center = self.appearanceToCenter;
                } else {
                    scale = presentedScale;
                    // 反推起点：让后续逐帧插值的轨迹正好穿过呈现中心，避免下一帧跳位。
                    CGFloat remain = MAX(0.001, 1.0 - e);
                    self.appearanceFromCenter = CGPointMake(
                        (presentedTaskCenter.x - self.appearanceToCenter.x * e) / remain,
                        (presentedTaskCenter.y - self.appearanceToCenter.y * e) / remain);
                    center = presentedTaskCenter;
                }
                self.appearanceLastEased = e;
            }
            // 判据：gap = 首帧比交接晚了多久；d = CA 呈现值与模型目标值之差。
            // 同一条时间轴上 d 应 ≤0.005；d > 0.005 打 handoff mismatch。
            // presentedElapsed 是呈现层反算出的行程时间；rebased=1 表示时间基准已重设。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance handoff gap=%.0fms ca=%.3f model=%.3f d=%.4f fromPresentation=%d rebased=%d presentedElapsed=%.0fms elapsed=%.0fms t=%.3f", self.name,
                self.appearanceHandoffAt > 0 ? (now - self.appearanceHandoffAt) * 1000.0 : -1.0,
                presentedScale, modelScale, d, curtain.handedOverFromPresentation ? 1 : 0, rebased ? 1 : 0,
                presentedElapsed * 1000.0, self.appearanceElapsed * 1000.0, now]];
            if (d > 0.005) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"%@: appearance handoff mismatch ca=%.3f model=%.3f d=%.4f elapsed=%.0fms t=%.3f",
                    self.name, presentedScale, modelScale, d, self.appearanceElapsed * 1000.0, now]];
            }
        }
    }
    // v1.0.197 呈现门禁：模型进度可以走到 100%，但只要渲染服务器上的呈现标记还
    // 落后（卡顿/重建中的旧帧），任务和卡都跟着**实际呈现**的那一格走，不抢跑到全屏。
    // 呈现进度由 cover 上同时长透明标记的 presentationLayer.opacity 提供；热启动
    // 透明卡/兜底卡没有标记（-1），保留模型进度旧逻辑。
    CGFloat rawE = e;
    CGFloat presentationProgress = [self appearanceCurtainPresentationProgress];
    BOOL presentationGateActive = (presentationProgress >= 0.0);
    if (presentationGateActive && presentationProgress < e) {
        e = presentationProgress;
        if (e >= 0.999) e = 1.0;
        self.appearanceLastEased = e;
        if (e >= 0.999) {
            scale = 1.0;
            center = self.appearanceToCenter;
        } else {
            scale = self.appearanceFromScale + (1.0 - self.appearanceFromScale) * e;
            center = CGPointMake(
                self.appearanceFromCenter.x + (self.appearanceToCenter.x - self.appearanceFromCenter.x) * e,
                self.appearanceFromCenter.y + (self.appearanceToCenter.y - self.appearanceFromCenter.y) * e);
        }
    }
    task.transform = CGAffineTransformMakeScale(scale, scale);
    task.center = center;
    if (curtain && !handedOverNow) {
        UIView *cardHost = curtain.superview ?: self.overlay;
        CGPoint cardCenter = LCOSConvertPointBetweenViews(task.superview, task.center, cardHost);
        [curtain applyScale:scale center:cardCenter];
    }
    // 首帧早就到了、当时被 94% 门槛挡下来的那次：到这一档后重放揭盖检查，
    // 是否真正揭盖仍由 revealAppearanceContentForTask: 的 task 呈现全屏门禁决定。
    if (self.appearancePendingReveal && [self appearanceMorphSettledForTask:task]) {
        self.appearancePendingReveal = NO;
        [self revealAppearanceContentForTask:task];
    }
    // 冷启动（不透明卡）整段压住任务：卡上那张黑底/启动图才是画面，任务在下面还是
    // 客进程的白纸，露出来就是白卡。只有等不到首帧的兜底（fast=1）用后半段淡入。
    //
    // 热启动（透明卡，card.opaqueBase=NO）：卡底就是应用自己的活画面，
    // -poseAppearanceForTask: 从 alpha 0 起，之后挂**行程**走（LCOSLaunchTimeline
    // CardAlphaForElapsed），到最小卡片那一档正好 1——和冷启动卡底同一条曲线。
    CGFloat alpha;
    CFTimeInterval liveElapsed = 0;
    if (self.appearanceFastFallback) {
        alpha = (e - 0.25) / 0.75;
    } else if (self.appearanceCurtainView.opaqueBase) {
        alpha = 1.0;
    } else {
        // 热启动：应用画面就是这张卡的底，和冷启动的黑卡/启动图**共用同一条**
        // 行程曲线：从本段显示链接的第一帧开始计时，起点 0，缩到最小卡片那一档
        // 正好 1，之后保持实心到全屏。
        liveElapsed = MAX(0.0, now - self.appearanceLiveAlphaStartTime);
        alpha = LCOSLaunchTimelineCardAlphaForElapsed(liveElapsed, self.appearanceFromScale);
    }
    if (alpha < 0.0) alpha = 0.0;
    if (alpha > 1.0) alpha = 1.0;
    // 只有"不透明的卡"（冷启动的黑卡/启动图）才需要把任务压住：它盖着真视图，
    // 里面还是客进程的那张白纸，露出来就是白卡。热启动的卡是透明的，底下就是活的，
    // 压成 0 就等于整个应用不显示。
    if (self.appearanceCurtainView.opaqueBase && !self.appearanceCurtainRevealed) alpha = 0.0;
    task.alpha = alpha;
    if (!self.appearanceLiveLogged && !self.appearanceCurtainView.opaqueBase) {
        self.appearanceLiveLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance live card alpha elapsed=%.0fms liveElapsed=%.0fms e=%.3f alpha=%.2f",
            self.name, self.appearanceElapsed * 1000.0, liveElapsed * 1000.0, e, alpha]];
    }
    // 任务视图自己的圆角整段不动（见 -poseAppearanceForTask:）：它装的是客进程的
    // 窗口图层，可见半径 = 62 × scale，落地那一帧正好 62；卡是同一比例同一圆角，
    // 所以两张画面全程重合。
    self.appearanceTickCount += 1;
    if (!presentationGateActive) {
        if (e >= 0.999) [self finishAppearanceZoomWithReason:@"complete"];
        return;
    }
    // 模型还没到终点：继续按呈现进度走，不落地。
    if (rawE < 0.999) return;
    if (self.appearancePresentationGateStart <= 0) {
        self.appearancePresentationGateStart = now;
        // 模型刚到终点时呈现落后了多少（秒）：健康时接近 0；卡顿时就是被门禁
        // 等回来的那一截。记录一次，落地日志用 presentationLagMs 输出。
        CFTimeInterval modelElapsed = LCOSLaunchTimelineElapsedForProgress(MIN(1.0, rawE));
        CFTimeInterval presentedElapsed = LCOSLaunchTimelineElapsedForProgress(MAX(0.0, MIN(1.0, presentationProgress)));
        if (self.appearanceFastFallback) {
            CGFloat ratio = kFastDuration / LCOSLaunchTimelineTotalDuration;
            modelElapsed *= ratio;
            presentedElapsed *= ratio;
        }
        self.appearancePresentationLagAtModelEnd = MAX(0.0, modelElapsed - presentedElapsed);
    }
    BOOL markerFull = presentationProgress >= 0.999;
    BOOL barCaught = [self appearanceBarPresentationCaughtAt:now];
    if (markerFull && barCaught) {
        self.appearancePresentationFullTicks += 1;
    } else {
        self.appearancePresentationFullTicks = 0;
        if (!self.appearancePresentationGateHoldLogged) {
            self.appearancePresentationGateHoldLogged = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: appearance presentation gate hold marker=%.3f barBlocked=%d barPresented=%.2f lag=%.0fms",
                self.name, presentationProgress, barCaught ? 0 : 1,
                [self appearanceBarPresentedAlpha],
                self.appearancePresentationLagAtModelEnd * 1000.0]];
        }
    }
    // 连续两帧确认呈现真的到了全屏（而非单帧毛刺），才落地。
    if (self.appearancePresentationFullTicks >= 2) {
        [self finishAppearanceZoomWithReason:@"complete"];
        return;
    }
    // 0.6 秒兜底：渲染服务器极端情况下不推进呈现标记，也必须落地走旧逻辑，
    // 不能让黑卡无限停在屏幕上。超时前先把卡摆回全屏，切静态黑时不会缩着。
    if (self.appearancePresentationGateStart > 0 &&
        now - self.appearancePresentationGateStart >= 0.60) {
        self.appearancePresentationGateTimedOut = YES;
        if (curtain) {
            UIView *cardHost = curtain.superview ?: self.overlay;
            CGPoint cardCenter = LCOSConvertPointBetweenViews(task.superview, self.appearanceToCenter, cardHost);
            [curtain applyScale:1.0 center:cardCenter];
        }
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance presentation gate timeout marker=%.3f barPresented=%.2f lag=%.0fms waited=%.0fms, fallback",
            self.name, presentationProgress, [self appearanceBarPresentedAlpha],
            self.appearancePresentationLagAtModelEnd * 1000.0,
            (now - self.appearancePresentationGateStart) * 1000.0]];
        [self finishAppearanceZoomWithReason:@"complete"];
    }
}

- (void)stopAppearanceZoom {
    [self.appearanceLink invalidate];
    self.appearanceLink = nil;
}

- (void)finishAppearanceZoomWithReason:(NSString *)reason {
    self.appearanceFinishReason = reason ?: @"unspecified";
    // 判据要在撤卡**之前**取值：v1.0.179 是先撤再读，热启动每次收尾都打 "card=0"，
    // 看上去像"这一趟根本没有卡"，排查时会被它带偏。
    LCOSLaunchCurtain *finishCard = self.appearanceCurtainView;
    BOOL finishHadCard = finishCard != nil;
    BOOL finishCardOpaque = finishCard.opaqueBase;
    // 只有"冷启动那张不透明的卡"要留到真画面接上；热启动的卡是透明的（底下就是
    // 活画面），落地就该撤；被顶掉 / 任务没了 / 兜底都要立刻撤掉。
    if (![(reason ?: @"") isEqualToString:@"complete"] || !finishCardOpaque) {
        [self removeAppearanceCurtain];
    }
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    // v1.0.195：出场缩放对宿主几何的占用不再在这一帧撤销，而是等覆盖层真正销毁。
    // 不透明冷启动卡还要留到真画面接上（揭盖淡出完成才销毁 cover）；其余路径卡已经
    // 撤了（或本来就没有卡），这里立即放开宿主。
    if (!self.appearanceCurtainView) coordinator.appearanceZoomActive = NO;
    UIView *task = self.appearanceTask;
    CFTimeInterval started = self.appearanceStartTime;
    CFTimeInterval anchor = self.appearanceAnchor;
    CFTimeInterval tapElapsed = self.appearanceTapElapsed;
    NSUInteger frames = self.appearanceTickCount;
    // v1.0.197 呈现门禁判据：在下面清零之前先保存，落地日志统一输出。
    CFTimeInterval gateStartForLog = self.appearancePresentationGateStart;
    CFTimeInterval gateLagSecondsForLog = self.appearancePresentationLagAtModelEnd;
    BOOL gateTimedOutForLog = self.appearancePresentationGateTimedOut;
    [self stopAppearanceZoom];
    self.appearanceTask = nil;
    self.appearanceStartTime = 0;
    self.appearanceLastTick = 0;
    self.appearanceElapsed = 0;
    self.appearanceTickCount = 0;
    self.appearanceDetachedCount = 0;
    self.appearanceFastFallback = NO;
    self.appearanceTapElapsed = 0;
    self.appearanceAnchor = 0;
    self.appearanceHandoffAt = 0;
    self.appearanceHandoffPending = NO;
    self.appearanceLiveLogged = NO;
    self.appearanceGeometryRetried = NO;
    self.appearanceRevealPresentationUntil = 0;
    self.appearancePresentationGateStart = 0;
    self.appearancePresentationFullTicks = 0;
    self.appearancePresentationGateHoldLogged = NO;
    self.appearancePresentationLagAtModelEnd = 0;
    self.appearancePresentationGateTimedOut = NO;
    self.appearanceRevealPresentationLogAt = 0;
    self.appearanceRevealRetryPending = NO;
    self.appearanceLiveAlphaStartTime = 0;
    self.appearanceFirstFrameWarned = NO;
    self.appearanceAwaitStartedAt = 0;
    self.appearanceGuestIdentifier = nil;
    // 落地不再改客进程的圆角：屏幕上看到的 R × scale 在最后一帧正好等于屏幕圆角，
    // 这一帧再改写只会让四个角"跳"一下。客进程自己的 1.5 秒自愈会在全屏状态下
    // 把它清回 0，那时已经是全屏，看不出差别。
    if (!task || !task.superview) {
        LCOSLaunchProbeMark(@"landed", @"task=nil");
        LCOSLaunchProbeEnd(@"landed-no-task");
        return;
    }
    [UIView performWithoutAnimation:^{
        // 先清任务/客场景宿主容器层上残存的 CA 动画，再写全屏模型几何：否则一条
        // 还在跑的 transform/position 动画会让呈现层继续缩放（揭盖时客任务仍缩小）。
        [self clearHostAppearanceAnimationsForTask:task normalizeGeometry:NO];
        task.transform = CGAffineTransformIdentity;
        if (!CGRectEqualToRect(task.frame, task.superview.bounds)) {
            [coordinator normalizeFullscreenGeometryForTaskView:task];
        }
        task.alpha = 1.0;
        // 遮罩与圆角都归客进程窗口：宿主这一层不留 mask，也不再写半径。
        task.layer.masksToBounds = NO;
        task.layer.cornerRadius = 0;
        // 底色保持透明：应用自己的 62 圆角外侧露出来的必须是下面的桌面，
        // 不能是宿主那层不透明 systemBackground（那就是"四角黑边"）。
        task.backgroundColor = UIColor.clearColor;
        task.userInteractionEnabled = YES;
    }];
    // 落位这一帧不再做任何结构式全屏：几何已经在起播前落定（appearance pre-settle），
    // 动画期间宿主的重排也被挡住了。这里再落一遍，就是"落地后又缩一次"的第二次运动。
    // 真正需要重排的时机交给下一次进后台 / 回桌面（那两条路本来就会 reassert）。
    // elapsed = 从卡起播（时间轴 0 点）到落地，这一趟的真正长度；adopted = 交接时卡
    // 已经走过的时间。fps 要按 elapsed − adopted 算，否则热启动接管得晚，帧率会被算低。
    CFTimeInterval finishedAt = CACurrentMediaTime();
    CFTimeInterval elapsed = started > 0 ? (finishedAt - started) : 0.0;
    CFTimeInterval tickSpan = MAX(0.001, elapsed - tapElapsed);
    CFTimeInterval gateLagMs = gateStartForLog > 0 ? gateLagSecondsForLog * 1000.0 : 0.0;
    CFTimeInterval gateDelayMs = gateStartForLog > 0
        ? MAX(0.0, finishedAt - gateStartForLog) * 1000.0 : 0.0;
    NSString *gateResult = gateTimedOutForLog ? @"timeout"
        : (gateStartForLog > 0 ? @"pass" : @"none");
    CGFloat landingBarPresented = [self appearanceBarPresentedAlpha];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: task appearance animated scale=%.3f frame=%@ frames=%lu elapsed=%.3fs adopted=%.0fms card=%d base=%d reason=%@ fps=%.1f worst=%.3fs slow=%lu t=%.3f anchor=%.3f presentationLagMs=%.0f landingDelayMs=%.0f barPresented=%.2f gate=%@", self.name,
        task.transform.a, NSStringFromCGRect(task.frame), (unsigned long)frames,
        elapsed, tapElapsed * 1000.0,
        finishHadCard ? 1 : 0, finishCardOpaque ? 1 : 0,
        self.appearanceFinishReason ?: @"unspecified",
        (started > 0 && frames > 0) ? (double)frames / tickSpan : 0.0,
        self.appearanceWorstGap, (unsigned long)self.appearanceSlowFrames,
        finishedAt, anchor, gateLagMs, gateDelayMs, landingBarPresented, gateResult]];
    self.appearanceFinishReason = nil;
    // v1.0.196 止血：落地后把 cover 内部（壁纸/页面快照、模糊层、卡底启动图）切成
    // 静态纯黑，仍走原来的揭盖门禁与 0.12s 淡出；不改层级、不撤 cover、不改时长。
    if (self.appearanceCurtainView && finishCardOpaque) {
        LCOSLaunchCoverWindow *landingCover =
            [LCOSLaunchCoverWindow coverContainingCurtain:self.appearanceCurtainView];
        if (landingCover) {
            [landingCover freezeToStaticBlack];
            LCOSLaunchProbeMark(@"cover-static-black", @"card=1");
        }
    }
    LCOSLaunchProbeMark(@"landed", [NSString stringWithFormat:
        @"reason=%@ card=%d opaque=%d frames=%lu",
        reason ?: @"unspecified", finishHadCard ? 1 : 0, finishCardOpaque ? 1 : 0,
        (unsigned long)frames]);
    if (!self.appearanceCurtainView) {
        LCOSLaunchProbeEnd([NSString stringWithFormat:@"landed-%@", reason ?: @"unspecified"]);
    }
    // 判据探针：v1.0.191 起从出场起播一路跟到落地与揭示淡出完成（f36 那种
    // "上屏即旧帧"两段都覆盖），显示链接每帧采样，只在值变化时记一行；只读。
    if (self.appearanceCurtainView) {
        [self startAppearanceFinishProbeForTask:task anchor:anchor];
    } else {
        [self stopAppearanceFinishProbe];
    }
    // 首帧早到了、但被"等落地"挡下来的那次：现在已经在全屏，换画面。
    if (self.appearancePendingReveal) {
        self.appearancePendingReveal = NO;
        [self revealAppearanceContentForTask:task];
    }
}

#pragma mark - 只读探针（v1.0.191：显示链接每帧，仅变化时打印）

// 每帧拍一张：host/overlay/edge/task 窗口状态、curtain 模型 vs presentation、task
// 模型与呈现层、客场景容器的呈现与动画、bar 模型/呈现、dock 视图状态、keyWindow
// 手势数。值变化才写一行；额外判定"模型≥.99 且呈现明显更小 / 窗口状态跳变"并打
// old frame detected。
- (void)startAppearanceFinishProbeForTask:(UIView *)task anchor:(CFTimeInterval)anchor {
    [self stopAppearanceFinishProbe];
    self.appearanceProbeTask = task;
    self.appearanceProbeAnchor = anchor;
    self.appearanceProbeStartedAt = CACurrentMediaTime();
    self.appearanceProbeLastState = nil;
    self.appearanceProbeLastWindowState = nil;
    self.appearanceProbeOldFrameLogged = NO;
    self.appearanceProbeBarPeakPresented = 0.0;
    self.appearanceProbeBarReplayLogged = NO;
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
    self.appearanceProbeLastWindowState = nil;
    self.appearanceProbeOldFrameLogged = NO;
    self.appearanceProbeBarPeakPresented = 0.0;
    self.appearanceProbeBarReplayLogged = NO;
    self.appearanceProbeTask = nil;
}

- (void)sampleAppearanceFinishProbe {
    if (!self.appearanceProbeLink) return;
    LCOSLaunchCurtain *curtain = self.appearanceCurtainView;
    UIView *task = self.appearanceProbeTask;
    LCOSCore *core = [LCOSCore sharedInstance];
    UIWindow *hostWindow = [LCOSCore capturedHostMainWindow];
    UIWindow *overlay = self.overlay;
    UIView *hostRoot = hostWindow.rootViewController.view;
    UIView *overlayRoot = overlay.rootViewController.view;
    UIWindow *keyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) { keyWindow = window; break; }
        }
        if (keyWindow) break;
    }
    NSUInteger keyGestures = keyWindow ? keyWindow.gestureRecognizers.count : 0;

    CGFloat curtainPresentedScale = -1.0;
    NSUInteger curtainAnimationCount = 0;
    NSString *curtainState = @"cur=nil";
    if (curtain) {
        CALayer *presentation = (CALayer *)[curtain.layer presentationLayer];
        CATransform3D presented = presentation ? presentation.transform : curtain.layer.transform;
        CGPoint presentedPosition = presentation ? presentation.position : curtain.center;
        curtainPresentedScale = presented.m11;
        NSArray<NSString *> *keys = curtain.layer.animationKeys;
        curtainAnimationCount = keys.count;
        CAAnimation *animation = keys.count ? [curtain.layer animationForKey:keys.firstObject] : nil;
        curtainState = [NSString stringWithFormat:
            @"cur.s=%.4f cur.ps=%.4f cur.x=%.1f cur.y=%.1f cur.px=%.1f cur.py=%.1f cur.a=%.2f cur.pa=%.2f cur.anim=%lu cur.begin=%.3f",
            curtain.transform.a, presented.m11, curtain.center.x, curtain.center.y,
            presentedPosition.x, presentedPosition.y,
            curtain.alpha, presentation ? presentation.opacity : -1.0,
            (unsigned long)keys.count, animation ? animation.beginTime : 0.0];
    }
    UIWindow *taskWindow = task.window;
    NSString *taskWindowState = taskWindow
        ? [NSString stringWithFormat:@"task.win.h=%d task.win.scene=%d task.win.level=%.0f task.win.key=%d",
            taskWindow.hidden ? 1 : 0, taskWindow.windowScene ? 1 : 0, taskWindow.windowLevel, taskWindow.isKeyWindow ? 1 : 0]
        : @"task.win=nil";
    NSString *taskState = @"task=nil";
    if (task) {
        // v1.0.195：补采任务 presentationLayer（transform/position/animationKeys）
        // 与客场景容器（scene/content）的呈现与动画，定位"揭盖时客任务仍在缩放"。
        taskState = [NSString stringWithFormat:
            @"task.a=%.2f task.h=%d task.sup=%@ %@",
            task.alpha, task.hidden ? 1 : 0,
            task.superview ? NSStringFromClass(task.superview.class) : @"nil",
            [self appearanceTaskPresentationProbeForTask:task]];
    }
    NSString *hostState = [NSString stringWithFormat:
        @"host.h=%d host.scene=%d host.level=%.0f host.key=%d host.root=%@",
        hostWindow ? (hostWindow.hidden ? 1 : 0) : -1,
        hostWindow && hostWindow.windowScene ? 1 : 0,
        hostWindow ? hostWindow.windowLevel : -1.0f,
        hostWindow && hostWindow.isKeyWindow ? 1 : 0,
        hostRoot ? NSStringFromClass(hostRoot.class) : @"nil"];
    NSString *overlayState = [NSString stringWithFormat:
        @"ov.h=%d ov.scene=%d ov.level=%.0f ov.key=%d ov.root=%@",
        overlay ? (overlay.hidden ? 1 : 0) : -1,
        overlay && overlay.windowScene ? 1 : 0,
        overlay ? overlay.windowLevel : -1.0f,
        overlay && overlay.isKeyWindow ? 1 : 0,
        overlayRoot ? NSStringFromClass(overlayRoot.class) : @"nil"];
    NSString *edgeWindowState = [core edgeWindowStateString];
    // v1.0.194：冷启动的卡挂在开场覆盖层窗口里（Normal+74），此前探针只采宿主/overlay/
    // edge/task.win，看不到真正承载启动场景的那一层，闪帧区间因此没有任何窗口证据。
    LCOSLaunchCoverWindow *cover = [LCOSLaunchCoverWindow currentCover];
    NSString *coverState = cover
        ? [NSString stringWithFormat:@"cover.h=%d cover.scene=%d cover.level=%.0f cover.a=%.2f cover.key=%d cover.sub=%lu cover.frame=%@",
            cover.hidden ? 1 : 0, cover.windowScene ? 1 : 0, cover.windowLevel, cover.alpha,
            cover.isKeyWindow ? 1 : 0, (unsigned long)cover.subviews.count, NSStringFromCGRect(cover.frame)]
        : @"cover=nil";
    NSString *windowState = [NSString stringWithFormat:@"%@ %@ %@ %@ %@ keyWin=%@ key.gestures=%lu",
        hostState, overlayState, edgeWindowState, coverState, taskWindowState,
        keyWindow ? NSStringFromClass(keyWindow.class) : @"nil", (unsigned long)keyGestures];
    LCOSLauncherView *launcher = core.launcherView;
    NSString *desktopState = launcher ? [NSString stringWithFormat:
        @"desk.scale=%.3f desk.blur=%.2f desk.h=%d",
        launcher.pageScale, launcher.backdropBlurProgress,
        launcher.view.hidden ? 1 : 0] : @"desk=nil";
    NSString *dockState = [[LCOSVirtualWindowCoordinator shared] dockProbeStateString];
    NSString *state = [NSString stringWithFormat:@"%@ %@ %@ %@ %@ %@",
        curtainState, taskState, windowState, [core edgeProbeStateString], dockState, desktopState];

    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval anchor = self.appearanceProbeAnchor;
    // v1.0.197：旧判据改名 bar-presented-fell-back。窗口签名与模型值都可能不变，
    // 只有导航条呈现层在动画结束后从峰值跌回低值；单看条不能断言"整屏旧帧"，
    // 日志里同时带出 cover 呈现标记与整屏呈现 lag，由两项一起判断。
    CGFloat coverMarker = cover ? [cover presentationMarkerProgress] : -1.0;
    CFTimeInterval coverLagMs = coverMarker >= 0.0
        ? (LCOSLaunchTimelineTotalDuration -
           LCOSLaunchTimelineElapsedForProgress(MIN(1.0, coverMarker))) * 1000.0
        : -1.0;
    LCOSNavigationBar *bar = [core edgeBar];
    CALayer *barPresentation = (CALayer *)[bar.layer presentationLayer];
    CGFloat barModelAlpha = bar.alpha;
    CGFloat barPresentedAlpha = barPresentation ? barPresentation.opacity : -1.0;
    NSArray<NSString *> *barAnimationKeys = bar.layer.animationKeys;
    NSString *barAnimationKey = barAnimationKeys.count ? barAnimationKeys.firstObject : @"-";
    CAAnimation *barAnimation = barAnimationKeys.count ? [bar.layer animationForKey:barAnimationKey] : nil;
    CGFloat barPresentedX = barPresentation ? barPresentation.transform.m41 : 0.0;
    if (barModelAlpha >= 0.8 && barPresentedAlpha >= 0.0) {
        if (barPresentedAlpha > self.appearanceProbeBarPeakPresented) {
            self.appearanceProbeBarPeakPresented = barPresentedAlpha;
        }
        if (!self.appearanceProbeBarReplayLogged &&
            self.appearanceProbeBarPeakPresented >= 0.5 &&
            barPresentedAlpha < 0.5 &&
            self.appearanceProbeBarPeakPresented - barPresentedAlpha > 0.25) {
            self.appearanceProbeBarReplayLogged = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Probe: screen old frame detected reason=bar-presented-fell-back model=%.2f presented=%.2f peak=%.2f anim=%lu key=%@ begin=%.3f px=%.2f marker=%.3f lag=%.0fms t=%.3f",
                barModelAlpha, barPresentedAlpha, self.appearanceProbeBarPeakPresented,
                (unsigned long)barAnimationKeys.count, barAnimationKey ?: @"-",
                barAnimation ? barAnimation.beginTime : 0.0, barPresentedX,
                coverMarker, coverLagMs, now]];
        }
    } else if (barModelAlpha < 0.8) {
        self.appearanceProbeBarPeakPresented = 0.0;
    }
    NSString *windowSignature = [NSString stringWithFormat:@"%@ %@ %@ %@ %@",
        hostState, overlayState, edgeWindowState, coverState, taskWindowState];
    BOOL windowJump = self.appearanceProbeLastWindowState != nil &&
        ![windowSignature isEqualToString:self.appearanceProbeLastWindowState];
    // 关键帧还在跑（起播 CA 段）时模型写的是终点 scale=1，呈现层当然更小：
    // 这是正常动画，不能算旧帧。接管第一帧会撤掉 transform/position 关键帧，之后
    // 模型≥.99 而呈现仍明显更小，才是"卡已经全屏、屏幕却还在放小卡"的旧帧。
    // 只看 transform/position 关键帧：落地后揭示淡出会给 layer 加 opacity 动画，
    // 用 animationKeys.count 会把最需要抓旧帧的淡出窗口一起排除掉。
    BOOL caSegmentActive = NO;
    if (curtain) {
        for (NSString *key in curtain.layer.animationKeys) {
            CAAnimation *anim = [curtain.layer animationForKey:key];
            if ([anim isKindOfClass:[CAPropertyAnimation class]]) {
                NSString *keyPath = ((CAPropertyAnimation *)anim).keyPath;
                if ([keyPath isEqualToString:@"transform"] || [keyPath isEqualToString:@"position"]) {
                    caSegmentActive = YES;
                    break;
                }
            }
        }
    }
    BOOL modelFull = curtain && !caSegmentActive && curtain.transform.a >= 0.99;
    BOOL presentedTooSmall = curtain && curtainPresentedScale > 0.001 &&
        (curtainPresentedScale < 0.95 || curtain.transform.a - curtainPresentedScale > 0.05);
    BOOL oldFrame = modelFull && presentedTooSmall;
    if (oldFrame || windowJump) {
        if (!self.appearanceProbeOldFrameLogged || windowJump) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Probe: old frame detected reason=%@ model=%.4f presented=%.4f windowJump=%d window=%@ cur=%@ task=%@ t=%.3f",
                oldFrame ? @"presented-smaller" : @"window-jump",
                curtain ? curtain.transform.a : -1.0, curtainPresentedScale,
                windowJump ? 1 : 0, windowSignature, curtainState, taskState, now]];
        }
        self.appearanceProbeOldFrameLogged = YES;
    } else if (!oldFrame) {
        self.appearanceProbeOldFrameLogged = NO;
    }
    self.appearanceProbeLastWindowState = windowSignature;
    if ([state isEqualToString:self.appearanceProbeLastState]) return;
    self.appearanceProbeLastState = state;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Probe: state t=%.3f el=%.0fms since=%.0fms %@", now,
        anchor > 0 ? (now - anchor) * 1000.0 : -1.0,
        (now - self.appearanceProbeStartedAt) * 1000.0, state]];
}

// 真正起播之后才挂的看门狗：显示链接被系统停掉（应用被盖住、切后台）时必须在
// 1.2 秒内收尾，绝不把任务留在半透明、半尺寸或不可交互的状态。
- (void)armAppearanceWatchdogForTask:(UIView *)task {
    __weak LCOSShellController *weakSelf = self;
    __weak UIView *weakTask = task;
    NSUInteger generation = self.appearanceGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSShellController *strongSelf = weakSelf;
        UIView *live = weakTask;
        if (!strongSelf || !live) return;
        if (strongSelf.appearanceGeneration != generation) return;
        if (!strongSelf.appearanceLink || strongSelf.appearanceTask != live) return;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: appearance watchdog forced finish", strongSelf.name]];
        [strongSelf finishAppearanceZoomWithReason:@"watchdog"];
        if (strongSelf.isBackgroundVisible) return;
        if (!live.userInteractionEnabled) live.userInteractionEnabled = YES;
    });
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