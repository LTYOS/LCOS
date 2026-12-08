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
#import "LCOSWallpaper.h"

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
    self.pageContainer.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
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
            // 冷启动时任务窗口还没有画面，缩的是一张空窗。先把图标渲染成一张图，
            // presentTask 用它做占位，从图标位置长到全屏——用户看到的是图标在放大。
            UIView *iconView = [launcher.grid iconViewForAppModel:appModel];
            UIImage *iconImage = nil;
            if (iconView && iconView.bounds.size.width > 1 && iconView.bounds.size.height > 1) {
                UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
                format.opaque = NO;
                UIGraphicsImageRenderer *renderer =
                    [[UIGraphicsImageRenderer alloc] initWithSize:iconView.bounds.size format:format];
                iconImage = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
                    BOOL drawn = [iconView drawViewHierarchyInRect:iconView.bounds afterScreenUpdates:NO];
                    if (!drawn) [iconView.layer renderInContext:context.CGContext];
                }];
            }
            [[LCOSCore sharedInstance] recordLaunchIconImage:iconImage
                                         forBundleIdentifier:appModel.bundleIdentifier];
        }
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCOSLauncherVisible"];
        [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"LCOSLaunchFromDesktop"];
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
    // 排布局时 transform 必须先归位：transform 不是 identity 时写 frame 是未定义行为，
    // 会被拉歪。排完再按当前 pageScale 重新设一次。
    self.pageContainer.transform = CGAffineTransformIdentity;
    self.pageContainer.frame = self.view.bounds;
    CGFloat w = self.view.bounds.size.width;
    CGFloat h = self.view.bounds.size.height;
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
    
    if (self.closeButton) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Launcher: closeButton frame=%@", NSStringFromCGRect(self.closeButton.frame)]];
    }
    // 布局重排后按当前缩放重新应用（缩放中旋转/改布局也不会跳）。
    [self updatePageScale:self.pageScale];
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
