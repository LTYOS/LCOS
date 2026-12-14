//
//  LCOSLauncherView.m
//  LCOS.dylib
//

#import "LCOSLauncherView.h"
#import "LCOSFolder.h"
#import "LCOSGrid.h"
#import "LCOSDock.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSTaskRegistry.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSWallpaper.h"

// 纯高斯模糊、不带系统灰色调（和 dock 用的是同一个私有类）。
@interface UICustomBlurEffect : UIBlurEffect
+ (instancetype)effectWithBlurRadius:(CGFloat)radius;
@end

// 点图标的按压反馈要先把 70ms 走完，再起播：卡片、桌面页缩放、模糊、launch 一起从这里开始。
static const CFTimeInterval kLCOSLaunchKickoffDelay = 0.07;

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
    __weak typeof(self) weakLauncher = self;
    self.grid.onAppTapped = ^(LCOSAppModel *appModel) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher: app tapped - %@", appModel.displayName]];
        // 先把图标矩形记下来：任务就绪后 presentTask 用它做"从图标放大到全屏"。
        LCOSLauncherView *launcher = weakLauncher;
        if (launcher && launcher.view.window) {
            CGRect iconFrame = [launcher.grid iconFrameForAppModel:appModel inView:launcher.view.window];
            [[LCOSCore sharedInstance] recordLaunchIconFrame:iconFrame
                                         forBundleIdentifier:appModel.bundleIdentifier];
        }
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCOSLauncherVisible"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCOSLaunchFromDesktop"];
        // 点图标的按压反馈（LCOSAppIconView 里：按下压到 18% 黑、松手 70ms 恢复）
        // 走完才让"看得见的启动"开始——用户要的就是"图标暗一下、亮回来，然后才动"。
        // 冷启动：客进程立刻开始起（那是真实启动耗时，不能再加），只把卡片、桌面页、
        //        模糊押后 70ms；热启动：连 launch 一起等，因为宿主只要 35–72ms 就接管，
        //        请求先走会掉进"宿主先到、卡还没建"的竞态。这 70ms 里图标正在亮回来。
        BOOL hotStart = appModel.containerFolderName.length > 0 &&
            [[LCOSTaskRegistry shared] hasRunningTaskWithUUID:appModel.containerFolderName];
        if (!hotStart) [appModel launch];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLCOSLaunchKickoffDelay * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            LCOSLauncherView *liveLauncher = launcher;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launcher: launch kickoff after press pulse %.0fms - %@",
                kLCOSLaunchKickoffDelay * 1000.0, appModel.displayName]];
            // 点击那一刻就起播，冷热都一样：冷启动卡里是启动图（没有就黑卡），热启动卡里
            // 是透明底（底下就是应用活画面）。二者的几何、曲线、时长完全一致。
            // 判据用 dataUUID：LCOSAppModel.containerFolderName 就是它，和任务记录同一个键。
            if (liveLauncher && liveLauncher.view.window && appModel.containerFolderName.length > 0) {
                CGRect tapIcon = [liveLauncher.grid iconFrameForAppModel:appModel inView:liveLauncher.view.window];
                [LCOSLaunchCoordinator startLaunchCurtainForModel:appModel
                                                       iconFrame:tapIcon
                                                      opaqueBase:!hotStart];
            }
            // 桌面页收缩：冷启动要等客进程起来（0.5–1.5 秒），这段时间屏幕上必须有反馈。
            // 出场那条显示链接不再重起它。
            [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:YES duration:0.29];
            // 模糊和页面缩放是同时发生的两件事，不是先缩再糊。
            [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:1.0 animated:YES duration:0.10];
            if (hotStart) [appModel launch];
        });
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

- (void)bounceIconForAppModel:(LCOSAppModel *)appModel {
    [self.grid bounceIconForAppModel:appModel];
}

- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view {
    return [self.grid iconFrameForAppModel:appModel inView:view];
}

- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view {
    return [self.grid iconFrameForAppModel:appModel onCurrentPageInView:view];
}

// 整页失焦用的模糊层：挂在最上面，盖住壁纸、图标、dock；不接收触摸。
- (void)installBackdropBlurIfNeeded {
    if (self.backdropBlurView) return;
    Class customBlur = NSClassFromString(@"UICustomBlurEffect");
    UIBlurEffect *effect = nil;
    if (customBlur && [customBlur respondsToSelector:@selector(effectWithBlurRadius:)]) {
        effect = [customBlur effectWithBlurRadius:26.0];
    }
    if (!effect) effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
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
    CGFloat clamped = MAX(0.0, MIN(1.0, progress));
    self.backdropBlurProgress = clamped;
    UIVisualEffectView *blur = self.backdropBlurView;
    if (!blur) return;
    if (animated && duration > 0.001) {
        [UIView animateWithDuration:duration delay:0
             options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                          animations:^{ blur.alpha = clamped; }
                          completion:nil];
    } else {
        blur.alpha = clamped;
    }
}

- (void)updatePageScale:(CGFloat)scale {
    CGFloat clamped = MAX(0.5, MIN(1.0, scale));
    _pageScale = clamped;
    UIView *container = self.pageContainer;
    if (!container) return;
    // 容器本身就是全屏，绕自己的中心缩放等于绕屏幕中心缩放。
    container.transform = CGAffineTransformMakeScale(clamped, clamped);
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
