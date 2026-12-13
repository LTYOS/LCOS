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

@interface LCOSLauncherView ()
/// 上一次真正排版用的尺寸。尺寸没变就不再重排：出场交接引起的布局原来每次都会
/// 落在起播第 1–2 帧，把整页 grid / dock 重写一遍，是起步掉帧的来源之一。
@property (nonatomic, assign) CGSize lastLayoutSize;
@property (nonatomic, assign) BOOL hasLaidOutOnce;
/// 启动图预渲染队列（v1.0.172）：先当前页，每 150ms 一张，出场动画期间暂停。
@property (nonatomic, strong) NSMutableArray<LCOSAppModel *> *launchImagePrewarmQueue;
- (void)scheduleLaunchImagePrewarm:(NSArray<LCOSAppModel *> *)apps;
- (void)prewarmNextLaunchImage;
- (void)rescheduleLaunchImagePrewarmAfter:(CFTimeInterval)delay;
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
        // 冷启动：点击那一刻就用应用自己的启动图起播，不等宿主把窗口建出来。
        // 已经在跑的应用（第二次打开）不走这条路——它本来就有活画面，出场链接直接播。
        // 判据用 dataUUID：LCOSAppModel.containerFolderName 就是它，和任务记录同一个键。
        if (launcher && launcher.view.window && appModel.containerFolderName.length > 0 &&
            ![[LCOSTaskRegistry shared] hasRunningTaskWithUUID:appModel.containerFolderName]) {
            CGRect tapIcon = [launcher.grid iconFrameForAppModel:appModel inView:launcher.view.window];
            [LCOSLaunchCoordinator startLaunchCurtainForModel:appModel iconFrame:tapIcon];
        }
        // 点击当下就让桌面页开始收缩：冷启动要等客进程起来（0.5–1.5 秒），
        // 这段时间屏幕上必须马上有反馈，否则就是"点了没反应"。
        // 出场那条显示链接会检查页面是否已经在 0.90，不会把它重起一次。
        [[LCOSCore sharedInstance] setDesktopPageScale:0.90 animated:YES duration:0.26];
        [appModel launch];
    };
    [self.pageContainer addSubview:self.grid];
    
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: app enumeration stage"];
    NSArray<LCOSAppModel *> *installedApps = [LCOSAppModel allInstalledApps];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher: grid population stage, apps=%lu", (unsigned long)installedApps.count]];
    [self.grid setApps:installedApps];
    // 启动图预渲染：点击那一刻只能用已经缓存的图（现场渲染 10–40ms 会压掉开场帧）。
    // v1.0.172：不再一上来就全量渲染——以前 55 个应用 × 每 80ms 一张，进桌面后
    // 整整 5 秒都在压主线程，用户点图标正好落在这串里（冷启动日志 07:24:18–23）。
    [self scheduleLaunchImagePrewarm:installedApps];

    [[LCOSLogManager sharedManager] forceLog:@"LCOS Launcher: dock allocation stage"];
    self.dock = [[LCOSDock alloc] initWithFrame:CGRectZero];
    [self.pageContainer addSubview:self.dock];
    
    // The shared floating button remains above the launcher and acts as its
    // close button. Do not create a second button with a different position.

    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher UI loaded, view bounds: %@", NSStringFromCGRect(self.view.bounds)]];
}

// 预热顺序：当前页优先（用户最可能点的就是这一页），其余排在后面。
// 桌面刚上屏的 0.6 秒先不渲，避开"进桌面"那几帧。
- (void)scheduleLaunchImagePrewarm:(NSArray<LCOSAppModel *> *)apps {
    NSArray *currentPage = [self.grid modelsForCurrentPage];
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:apps.count];
    NSMutableSet *seen = [NSMutableSet set];
    for (LCOSAppModel *model in currentPage) {
        if (![model isKindOfClass:LCOSAppModel.class] || [seen containsObject:model]) continue;
        [ordered addObject:model];
        [seen addObject:model];
    }
    for (LCOSAppModel *model in apps) {
        if (![model isKindOfClass:LCOSAppModel.class] || [seen containsObject:model]) continue;
        [ordered addObject:model];
        [seen addObject:model];
    }
    self.launchImagePrewarmQueue = ordered;
    [self rescheduleLaunchImagePrewarmAfter:0.60];
}

- (void)prewarmNextLaunchImage {
    if (self.launchImagePrewarmQueue.count == 0) return;
    // 出场/回桌面动画期间一张都不渲：单张 10–40ms，正好能压掉一帧。
    if ([LCOSLaunchCoordinator pendingVirtualLaunchActive] ||
        [LCOSVirtualWindowCoordinator shared].appearanceZoomActive) {
        [self rescheduleLaunchImagePrewarmAfter:0.20];
        return;
    }
    LCOSAppModel *model = self.launchImagePrewarmQueue.firstObject;
    [self.launchImagePrewarmQueue removeObjectAtIndex:0];
    (void)[model launchImage];   // 渲染一次，缓存在模型里
    [self rescheduleLaunchImagePrewarmAfter:0.15];
}

- (void)rescheduleLaunchImagePrewarmAfter:(CFTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf prewarmNextLaunchImage];
    });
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
    // 绝不先归零 transform 再写回 pageScale——那会把正在播的 1.0→0.90 动画当场
    // 掐掉，真机上就是"桌面图标啪一下闪现到 90%"。transform 只由 updatePageScale: 改。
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
