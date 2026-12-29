//
//  LCOSLauncherView.m
//  LCOS.dylib
//

#import "LCOSLauncherView.h"
#import "LCOSFolder.h"
#import "LCOSGrid.h"
#import "LCOSAppIconView.h"
#import "LCOSDock.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLaunchBridge.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSWallpaper.h"
#import "LCOSLocalTextShadow.h"

// 桌面这层模糊的半径：只在这个文件里用（后台背景就是它，见下面的注释）。
static const CGFloat kLCOSDesktopBlurRadius = 26.0;

// 纯高斯模糊、不带系统灰色调（和 dock 用的是同一个私有类）。
@interface UICustomBlurEffect : UIBlurEffect
+ (instancetype)effectWithBlurRadius:(CGFloat)radius;
@end

@interface LCOSLauncherView ()
/// 打开应用 / 进后台时盖在整页之上的模糊层。只模糊、不压暗：
/// 参考录像里桌面在开场那 0.3 秒只掉了一点点亮度，而且全部来自页面缩小露出的黑边。
@property (nonatomic, strong) UIVisualEffectView *backdropBlurView;
- (void)installBackdropBlurIfNeeded;
/// 上一次真正排版用的尺寸。尺寸没变就不再重排：出场交接引起的布局原来每次都会
/// 落在起播第 1–2 帧，把整页 grid / dock 重写一遍，是起步掉帧的来源之一。
@property (nonatomic, assign) CGSize lastLayoutSize;
/// setBackdropBlurProgress: 的落点，收尾时读它（只读对外，内部可写）。
@property (nonatomic, assign) CGFloat backdropBlurProgress;
@property (nonatomic, assign) BOOL hasLaidOutOnce;
@end

@implementation LCOSLauncherView

- (instancetype)initWithNibName:(NSString *)nibNameOrNil bundle:(NSBundle *)nibBundleOrNil {
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: designated init ENTRY"];
    self = [super initWithNibName:nibNameOrNil bundle:nibBundleOrNil];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: super init returned %@", self ? NSStringFromClass(self.class) : @"nil"]];
    if (!self) return nil;
    // This controller is embedded as a child, not presented modally. Avoid
    // changing presentation policy during its allocation-sensitive init path.
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: designated init EXIT"];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: viewDidLoad START"];
    
    // Stage logs identify the exact failing stage if a host API changes.
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: wallpaper stage"];
    self.wallpaperView = [[UIImageView alloc] initWithFrame:self.view.bounds];
    self.wallpaperView.contentMode = UIViewContentModeScaleAspectFill;
    self.wallpaperView.clipsToBounds = YES;
    self.wallpaperView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.wallpaperView];
    [self reloadWallpaper];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(reloadWallpaper) name:@"LCOSWallpaperDidChange" object:nil];

    // 页面容器：图标、页面指示器、dock 都装在这里，整体绕屏幕中心缩放。
    // 壁纸留在容器外，后台背景模糊到的就是"缩放后的这一页"。
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: page container stage"];
    self.pageContainer = [[UIView alloc] initWithFrame:self.view.bounds];
    self.pageContainer.backgroundColor = UIColor.clearColor;
    // 不交给 autoresizing：布局时写 frame 会把正在播的缩放动画打断（transform 非
    // identity 时写 frame 还是未定义行为）。尺寸统一在 viewDidLayoutSubviews 里
    // 用 bounds + center 写，transform 只由 updatePageScale: 改。
    self.pageContainer.autoresizingMask = UIViewAutoresizingNone;
    [self.view addSubview:self.pageContainer];
    _pageScale = 1.0;
    
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: grid allocation stage"];
    self.grid = [[LCOSGrid alloc] initWithFrame:self.pageContainer.bounds];
    self.grid.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.grid.wallpaperView = self.wallpaperView;
    __weak typeof(self) weakLauncher = self;
    self.grid.onAppTapped = ^(LCOSAppModel *appModel) {
        LCOSLauncherView *launcher = weakLauncher;
        if (appModel.isLaunching) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launcher: tap ignored, launch already pending app=%@ t=%.3f",
                appModel.displayName, CACurrentMediaTime()]];
            return;
        }
        // 首次安装时容器的 dataUUID 是宿主启动后才生成的；每次点击先重读，
        // 否则第二次点击仍按冷启动发深链，而宿主不会为已运行任务再回调。
        [appModel refreshContainerFolderNameFromHostInfo];
        NSString *bundleName = LCOSNormalizedBundleName(appModel.bundlePath.lastPathComponent);
        NSString *cachedUUID = appModel.containerFolderName;
        LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
        BOOL uuidHit = cachedUUID.length > 0 && [registry hasRunningTaskWithUUID:cachedUUID];
        NSString *bundleUUID = (!uuidHit && bundleName.length) ? [registry runningTaskUUIDForBundleName:bundleName] : nil;
        NSString *runningUUID = uuidHit ? cachedUUID : bundleUUID;
        if (runningUUID.length && ![runningUUID isEqualToString:appModel.containerFolderName]) {
            [appModel noteResolvedContainerFolderName:runningUUID];
        }
        BOOL running = runningUUID.length > 0;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launcher: app tapped - %@ bundle=%@ cachedUUID=%@ runningUUID=%@ running=%d launching=%d match=%@ t=%.3f",
            appModel.displayName, bundleName ?: @"none", cachedUUID ?: @"none", runningUUID ?: @"none",
            running, appModel.isLaunching, uuidHit ? @"uuid" : (bundleUUID.length ? @"bundle" : @"none"),
            CACurrentMediaTime()]];
        // 先把图标矩形记下来：任务就绪后 presentTask 用它做"从图标放大到全屏"。
        if (launcher && launcher.view.window) {
            CGRect iconFrame = [launcher.grid iconFrameForAppModel:appModel inView:launcher.view.window];
            [[LCOSCore sharedInstance] recordLaunchIconFrame:iconFrame
                                         forBundleIdentifier:appModel.bundleIdentifier];
        }
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCOSLauncherVisible"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCOSLaunchFromDesktop"];
        // 顺序固定为三道，全在同一次点击里：
        //   ① 冷启动：建卡摆到图标位，热启动：不建卡，只记时间轴 anchor（begin = 点击 + 0.05s）
        //   ② 起播：冷卡上屏 + 唯一一组 CA 动画 + 桌面页收缩/失焦；热启动只发桌面页收缩/失焦
        //   ③ 发启动请求
        // ② 必须在 ③ 之前：热启动的 presentTask 是同步跑完的（点击 → 启动请求 → 宿主
        // 回调都在同一个 runloop），晚一点热启动的时间轴就没有同一格 anchor 了。
        // ③ 不允许被任何动画押后：v1.0.176 把 launch 放进 70ms 的块里，等于"动画路径
        // 一坏，应用就打不开"，真机上每次从桌面打开应用都把宿主带走。
        NSString *cornerTarget = runningUUID.length ? runningUUID : cachedUUID;
        if (launcher && launcher.view.window && (cachedUUID.length > 0 || running)) {
            // v1.0.200：点击当下就把本轮出场圆角写进共享文件，客进程冷启动建窗时能更早拿到。
            if (cornerTarget.length > 0) {
                LCOSHostSetGuestCornerRadius(LCOSDisplayCornerRadius(), cornerTarget, 0.0, 0.0,
                                             LCOSCornerAnimationCurveLinear);
            }
            CGRect tapIcon = [launcher.grid iconFrameForAppModel:appModel inView:launcher.view.window];
            if (running) {
                [LCOSLaunchCoordinator noteLaunchTapForModel:appModel
                                                   iconFrame:tapIcon
                                                  opaqueBase:NO];
                [LCOSLaunchCoordinator beginDesktopHandoffVisuals];
            } else {
                [LCOSLaunchCoordinator prepareLaunchCurtainForModel:appModel
                                                          iconFrame:tapIcon
                                                         opaqueBase:YES];
                [LCOSLaunchCoordinator kickoffLaunchVisuals];
            }
        }
        [appModel launch];
    };
    [self.pageContainer addSubview:self.grid];
    
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: app enumeration stage"];
    NSArray<LCOSAppModel *> *installedApps = [LCOSAppModel allInstalledApps];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher: grid population stage, apps=%lu", (unsigned long)installedApps.count]];
    [self.grid setApps:installedApps];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: dock allocation stage"];
    self.dock = [[LCOSDock alloc] initWithFrame:CGRectZero];
    [self.pageContainer addSubview:self.dock];
    [self installBackdropBlurIfNeeded];
    
    // The shared floating button remains above the launcher and acts as its
    // close button. Do not create a second button with a different position.

    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher UI loaded, view bounds: %@", NSStringFromCGRect(self.view.bounds)]];
}

- (void)reloadWallpaper {
    UIImage *img = [[LCOSWallpaper shared] currentWallpaper];
    self.wallpaperView.image = img;
    self.wallpaperView.backgroundColor = img ? nil : [UIColor systemBackgroundColor];
    // 壁纸换了：清掉局部亮度网格缓存并打日志，按新壁纸重算标签局部阴影（清空壁纸则关阴影）。
    [LCOSLocalTextShadow invalidateCachedWallpaper];
    if (self.grid) [self.grid refreshLocalTextShadowsForAllPages];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGSize size = self.view.bounds.size;
    // 尺寸没变就直接返回：出场交接（hideLauncherForLaunchHandoff）留下的那一轮布局
    // 原来会把 grid / dock 的 frame 整段重写，正好落在起播第 1–2 帧上。
    // 页面容器是全屏、绕自己中心缩放，尺寸不变时 bounds / center 也不需要更新。
    if (self.hasLaidOutOnce && CGSizeEqualToSize(size, self.lastLayoutSize)) return;
    if (self.pageContainer.layer.animationKeys.count > 0) {
        // 判据：真的重排了、而且正压着页面缩放动画。只在这时记，避免把每次
        // "空跑一遍布局"都写成异常。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launcher: layout during page scale animation scale=%.3f", self.pageScale]];
    }
    self.hasLaidOutOnce = YES;
    self.lastLayoutSize = size;
    // 布局只排"没有 transform 的那一层"：pageContainer 用 bounds + center 落位，
    // 绝不先归零 transform 再写回 pageScale——那会把正在播的 1.0→0.93 动画当场
    // 掐掉，真机上就是"桌面图标啪一下闪现到 0.93"。transform 只由 updatePageScale: 改。
    UIView *container = self.pageContainer;
    if (container) {
        container.bounds = CGRectMake(0, 0, size.width, size.height);
        container.center = CGPointMake(size.width / 2.0, size.height / 2.0);
    }
    CGFloat w = size.width;
    CGFloat h = size.height;
    CGFloat bottomInset = self.view.safeAreaInsets.bottom;
    
    // iOS 26/27 dock: ~110pt tall, 16pt side insets, floats just above home indicator
    CGFloat dockHeight = 110.0;
    CGFloat dockSideInset = 16.0;
    CGFloat dockBottomGap = bottomInset > 0 ? bottomInset * 0.6 : 8.0;
    if (self.grid) {
        self.grid.frame = CGRectMake(0, 0, w, h - dockHeight - dockBottomGap);
    }
    if (self.dock) {
        self.dock.frame = CGRectMake(dockSideInset, h - dockHeight - dockBottomGap, w - dockSideInset * 2, dockHeight);
    }
}

- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view {
    return [self.grid iconFrameForAppModel:appModel inView:view];
}

- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view {
    return [self.grid iconFrameForAppModel:appModel onCurrentPageInView:view];
}

// 回桌面图标跟随卡片（v1.0.204）：真正的动作在 LCOSGrid / LCOSAppIconView 里——图标视图归
// 网格持有，只有它知道图标在哪一页、z-order 怎么恢复。这里只做路由与判据日志，不在
// launcher 里再遍历一遍页面：同一件事只留一条路径。找不到当前页图标返回 NO 让 Edge 走无图标路径。
- (BOOL)playHomeFollowForAppModel:(LCOSAppModel *)appModel
                        animation:(CAKeyframeAnimation *)animation
                      landingTime:(CFTimeInterval)landingTime
                    totalDuration:(CFTimeInterval)totalDuration {
    LCOSGrid *grid = self.grid;
    BOOL found = NO;
    if (appModel && animation && grid) {
        found = [grid playHomeFollowForAppModel:appModel
                                      animation:animation
                                    landingTime:landingTime
                                  totalDuration:totalDuration];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: home icon follow landing=%.0fms bounce=%.0fms total=%.0fms found=%d t=%.3f",
        landingTime * 1000.0, MAX(0.0, totalDuration - landingTime) * 1000.0,
        totalDuration * 1000.0, found, CACurrentMediaTime()]];
    return found;
}

- (BOOL)playLaunchFollowForAppModel:(LCOSAppModel *)appModel
                          animation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime
                      totalDuration:(CFTimeInterval)totalDuration {
    LCOSGrid *grid = self.grid;
    BOOL found = NO;
    if (appModel && animation && grid) {
        found = [grid playLaunchFollowForAppModel:appModel animation:animation
                                      landingTime:landingTime totalDuration:totalDuration];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: launch icon follow landing=%.0fms total=%.0fms found=%d pageScale=%.3f t=%.3f",
        landingTime * 1000.0, totalDuration * 1000.0, found, self.pageScale, CACurrentMediaTime()]];
    return found;
}

- (void)resetHomeIconAnimations {
    [self.grid resetHomeIconAnimations];
}

- (void)resetHomeIconAnimationsPreservingLaunchFollow {
    [self.grid resetHomeIconAnimationsPreservingLaunchFollow];
}

- (void)resetLaunchIconAnimations {
    [self.grid resetLaunchIconAnimations];
}

// 整页失焦用的模糊层：挂在最上面，盖住壁纸、图标、dock；不接收触摸。
// v1.0.183 起它同时就是"后台背景"——后台不再往任务宿主里装第二层材质，
// 所以全应用只有这一层模糊，且不带任何压暗（material 自带的暗色 tint 会发闷）。
- (void)installBackdropBlurIfNeeded {
    if (self.backdropBlurView) return;
    Class customBlur = NSClassFromString(@"UICustomBlurEffect");
    UIBlurEffect *effect = nil;
    BOOL custom = NO;
    if (customBlur && [customBlur respondsToSelector:@selector(effectWithBlurRadius:)]) {
        effect = [customBlur effectWithBlurRadius:kLCOSDesktopBlurRadius];
        custom = effect != nil;
    }
    if (!effect) effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    // 判据：桌面这层到底是"一层纯高斯"还是退回了 material（退回时没有 dim，只是糊得不一样）。
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS BG: desktop blur=%.0f custom=%d",
        custom ? kLCOSDesktopBlurRadius : -1.0, custom ? 1 : 0]];
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:effect];
    blur.userInteractionEnabled = NO;
    blur.accessibilityElementsHidden = YES;
    blur.frame = self.view.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blur.alpha = 0.0;
    [self.view insertSubview:blur aboveSubview:self.pageContainer];
    self.backdropBlurView = blur;
}

- (void)setBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration {
    [self setBackdropBlurProgress:progress animated:animated duration:duration delay:0];
}

- (void)setBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration delay:(NSTimeInterval)delay {
    CGFloat clamped = MAX(0.0, MIN(1.0, progress));
    self.backdropBlurProgress = clamped;
    UIVisualEffectView *blur = self.backdropBlurView;
    if (!blur) return;
    if (animated && duration > 0.001) {
        [UIView animateWithDuration:duration delay:MAX(0.0, delay)
             options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                          animations:^{ blur.alpha = clamped; }
                          completion:nil];
    } else {
        blur.alpha = clamped;
    }
}

- (void)updatePageScale:(CGFloat)scale {
    CGFloat clamped = MAX(0.5, MIN(1.0, scale));
    BOOL wasFullPage = fabs(_pageScale - 1.0) < 0.002;
    _pageScale = clamped;
    UIView *container = self.pageContainer;
    if (!container) return;
    // 容器本身就是全屏，绕自己的中心缩放等于绕屏幕中心缩放。
    container.transform = CGAffineTransformMakeScale(clamped, clamped);
    // 回到 1.0 后标签与壁纸的静止对应关系回到基准，全页重算一次局部文字阴影。
    if (!wasFullPage && fabs(clamped - 1.0) < 0.002) {
        [self.grid refreshLocalTextShadowsForAllPages];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher viewWillDisappear"];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher viewDidAppear"];
}

@end
