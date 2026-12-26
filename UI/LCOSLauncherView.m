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
#import "LCOSLaunchCoordinator.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSWallpaper.h"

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
        // 顺序固定为三道，全在同一次点击里：
        //   ① 冷启动：建卡摆到图标位，热启动：不建卡，只记时间轴 anchor（begin = 点击 + 0.05s）
        //   ② 起播：冷卡上屏 + 唯一一组 CA 动画 + 桌面页收缩/失焦；热启动只发桌面页收缩/失焦
        //   ③ 发启动请求
        // ② 必须在 ③ 之前：热启动的 presentTask 是同步跑完的（点击 → 启动请求 → 宿主
        // 回调都在同一个 runloop），晚一点热启动的时间轴就没有同一格 anchor 了。
        // ③ 不允许被任何动画押后：v1.0.176 把 launch 放进 70ms 的块里，等于"动画路径
        // 一坏，应用就打不开"，真机上每次从桌面打开应用都把宿主带走。
        BOOL running = appModel.containerFolderName.length > 0 &&
            [[LCOSTaskRegistry shared] hasRunningTaskWithUUID:appModel.containerFolderName];
        if (launcher && launcher.view.window && appModel.containerFolderName.length > 0) {
            // v1.0.200：点击当下就把本轮出场圆角写进共享文件，客进程冷启动建窗时能更早拿到。
            LCOSHostSetGuestCornerRadius(LCOSDisplayCornerRadius(), appModel.containerFolderName);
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

// 回桌面图标本体的动画：真正的动作在 LCOSGrid / LCOSAppIconView 里——图标视图归网格
// 持有，只有它知道图标在哪一页。这里只做路由与判据日志，不在 launcher 里再遍历一遍页面：
// 同一件事只留一条路径。
- (void)playHomeShrinkForAppModel:(LCOSAppModel *)appModel
                     landingScale:(CGFloat)landingScale
              shrinkStartFraction:(CGFloat)shrinkStartFraction
                         duration:(CFTimeInterval)duration
                         allowPop:(BOOL)allowPop {
    if (!appModel) return;
    LCOSGrid *grid = self.grid;
    if (!grid) return;
    // 判据：这行必须打出来。打出来就说明回桌面真的跑到这一步了，而不是宿主换了个 pid。
    BOOL found = !CGRectIsEmpty([grid iconFrameForAppModel:appModel inView:self.view]);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: home icon anim landing=%.3f shrinkStart=%.3f duration=%.3f pop=%d found=%d t=%.3f",
        landingScale, shrinkStartFraction, duration, allowPop ? 1 : 0, found, CACurrentMediaTime()]];
    [grid playHomeShrinkForAppModel:appModel
                       landingScale:landingScale
                shrinkStartFraction:shrinkStartFraction
                           duration:duration
                           allowPop:allowPop];
}

- (void)playHomeBounceForAppModel:(LCOSAppModel *)appModel fromScale:(CGFloat)fromScale {
    if (!appModel) return;
    LCOSGrid *grid = self.grid;
    if (!grid) return;
    // 判据：图标本体落地后有没有真的开始回弹（fromScale 应等于 0.94）。
    BOOL found = !CGRectIsEmpty([grid iconFrameForAppModel:appModel inView:self.view]);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launcher: home icon bounce from=%.3f to=1.000 duration=%.3f found=%d t=%.3f",
        fromScale, LCOSHomeIconBounceDuration, found, CACurrentMediaTime()]];
    [grid playHomeBounceForAppModel:appModel fromScale:fromScale];
}

- (void)resetHomeIconAnimations {
    [self.grid resetHomeIconAnimations];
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
