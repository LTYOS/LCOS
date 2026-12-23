#import "LCOSLaunchCoverWindow.h"
#import "LCOSCore.h"
#import "LCOSLaunchCurtain.h"
#import "LCOSLauncherView.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSLogManager.h"
#import <QuartzCore/QuartzCore.h>

@interface UICustomBlurEffect : UIBlurEffect
+ (instancetype)effectWithBlurRadius:(CGFloat)radius;
@end

static LCOSLaunchCoverWindow *LCOSSharedLaunchCover = nil;
static const CGFloat kLCOSCoverBlurRadius = 26.0;

@interface LCOSLaunchCoverWindow ()
@property (nonatomic, strong) UIView *wallpaperHost;
@property (nonatomic, strong) UIView *pageHost;
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, weak, nullable) LCOSLaunchCurtain *coverCurtain;
@property (nonatomic, assign) BOOL prepared;
@property (nonatomic, assign) BOOL handoffVisualsStarted;
/// v1.0.196：落地后已经切过静态纯黑（幂等）。
@property (nonatomic, assign) BOOL staticBlack;
+ (UIWindowScene *)launchSceneForLauncher:(nullable LCOSLauncherView *)launcher;
- (instancetype)initWithScene:(UIWindowScene *)scene;
- (void)configureCoverLayers;
- (void)clearSnapshotHosts;
@end

@implementation LCOSLaunchCoverWindow

+ (UIWindowScene *)launchSceneForLauncher:(LCOSLauncherView *)launcher {
    if (launcher && launcher.isViewLoaded) {
        UIWindowScene *scene = launcher.view.window.windowScene;
        if (scene) return scene;
    }
    UIWindowScene *fallback = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if (![candidate isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *scene = (UIWindowScene *)candidate;
        if (scene.activationState == UISceneActivationStateForegroundActive) return scene;
        if (!fallback) fallback = scene;
    }
    return fallback;
}

+ (nullable instancetype)prewarmForLauncher:(nullable LCOSLauncherView *)launcher {
    UIWindowScene *scene = [self launchSceneForLauncher:launcher];
    if (!scene) return nil;
    if (LCOSSharedLaunchCover) {
        // 场景只在隐藏态绑定：launcher 换了 scene 就销毁旧窗口重建，绝不搬在屏窗口。
        if (LCOSSharedLaunchCover.isHidden && LCOSSharedLaunchCover.windowScene != scene) {
            [LCOSSharedLaunchCover destroyCover];
        } else {
            return LCOSSharedLaunchCover;
        }
    }
    LCOSLaunchCoverWindow *cover = [[LCOSLaunchCoverWindow alloc] initWithScene:scene];
    if (!cover) return nil;
    cover.hidden = YES;
    LCOSSharedLaunchCover = cover;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover prewarmed scene=%@ level=%.0f t=%.3f",
        NSStringFromClass(scene.class), cover.windowLevel, CACurrentMediaTime()]];
    return cover;
}

+ (nullable instancetype)currentCover {
    return LCOSSharedLaunchCover;
}

+ (nullable instancetype)coverContainingCurtain:(nullable LCOSLaunchCurtain *)curtain {
    if (!curtain || !LCOSSharedLaunchCover) return nil;
    if (!LCOSSharedLaunchCover.prepared) return nil;
    if (LCOSSharedLaunchCover.coverCurtain != curtain) return nil;
    return LCOSSharedLaunchCover;
}

+ (nullable instancetype)coverForLaunchWithLauncher:(nullable LCOSLauncherView *)launcher {
    if (!launcher || !launcher.isViewLoaded) return nil;
    LCOSLaunchCoverWindow *cover = LCOSSharedLaunchCover;
    if (cover && !cover.isHidden) {
        // 上一张没有正常收尾：先销毁，避免旧快照/旧卡混进这次启动。
        [cover destroyCover];
        cover = nil;
    }
    if (!cover) cover = [self prewarmForLauncher:launcher];
    if (!cover) return nil;
    if (![cover prepareWithLauncher:launcher]) {
        [cover destroyCover];
        return nil;
    }
    return cover;
}

- (instancetype)initWithScene:(UIWindowScene *)scene {
    self = [super initWithWindowScene:scene];
    if (!self) return nil;
    self.windowLevel = UIWindowLevelNormal + 74.0;
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    self.hidden = YES;
    [self configureCoverLayers];
    return self;
}

- (void)configureCoverLayers {
    UIWindowScene *scene = self.windowScene;
    CGRect sceneBounds = scene ? scene.coordinateSpace.bounds : UIScreen.mainScreen.bounds;
    if (CGRectIsEmpty(self.frame) || self.frame.size.width < 1.0) self.frame = sceneBounds;

    UIViewController *root = [[UIViewController alloc] init];
    root.view.backgroundColor = UIColor.clearColor;
    root.view.userInteractionEnabled = NO;
    root.view.frame = self.bounds;
    root.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.rootViewController = root;

    UIView *rootView = root.view;
    self.wallpaperHost = [[UIView alloc] initWithFrame:rootView.bounds];
    self.wallpaperHost.backgroundColor = UIColor.blackColor;
    self.wallpaperHost.clipsToBounds = YES;
    self.wallpaperHost.userInteractionEnabled = NO;
    self.wallpaperHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [rootView addSubview:self.wallpaperHost];

    self.pageHost = [[UIView alloc] initWithFrame:rootView.bounds];
    self.pageHost.backgroundColor = UIColor.clearColor;
    self.pageHost.clipsToBounds = NO;
    self.pageHost.userInteractionEnabled = NO;
    self.pageHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [rootView addSubview:self.pageHost];

    Class customBlur = NSClassFromString(@"UICustomBlurEffect");
    UIBlurEffect *effect = nil;
    BOOL custom = NO;
    if (customBlur && [customBlur respondsToSelector:@selector(effectWithBlurRadius:)]) {
        effect = [customBlur effectWithBlurRadius:kLCOSCoverBlurRadius];
        custom = effect != nil;
    }
    if (!effect) effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemUltraThinMaterial];
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:effect];
    blur.userInteractionEnabled = NO;
    blur.accessibilityElementsHidden = YES;
    blur.frame = rootView.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blur.alpha = 0.0;
    [rootView addSubview:blur];
    self.blurView = blur;

    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover layers wallpaper+page+blur custom=%d radius=%.0f bounds=%@ level=%.0f",
        custom ? 1 : 0, custom ? kLCOSCoverBlurRadius : -1.0,
        NSStringFromCGRect(self.bounds), self.windowLevel]];
}

- (BOOL)sceneForegroundActive {
    UIWindowScene *scene = self.windowScene;
    return scene != nil && scene.activationState == UISceneActivationStateForegroundActive;
}

- (void)clearSnapshotHosts {
    NSArray<UIView *> *wallpaperSubviews = [self.wallpaperHost.subviews copy];
    for (UIView *subview in wallpaperSubviews) [subview removeFromSuperview];
    NSArray<UIView *> *pageSubviews = [self.pageHost.subviews copy];
    for (UIView *subview in pageSubviews) [subview removeFromSuperview];
}

- (BOOL)prepareWithLauncher:(LCOSLauncherView *)launcher {
    if (!launcher || !launcher.isViewLoaded || !self.rootViewController) return NO;
    // v1.0.198：windowScene 只在隐藏态绑一次；launcher/cover 场景不同时
    // coverForLaunchWithLauncher 会先销毁重建，这里绝不重设可见窗口的 scene。
    UIWindowScene *launcherScene = launcher.view.window.windowScene;
    if (launcherScene && launcherScene != self.windowScene) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: cover scene mismatch cover=%@ launcher=%@ t=%.3f",
            NSStringFromClass(self.windowScene.class), NSStringFromClass(launcherScene.class),
            CACurrentMediaTime()]];
        return NO;
    }
    UIView *rootView = self.rootViewController.view;
    if (CGRectIsEmpty(rootView.bounds) || !CGRectEqualToRect(rootView.bounds, self.bounds)) {
        rootView.frame = self.bounds;
    }
    if (CGRectIsEmpty(self.wallpaperHost.bounds) || !CGRectEqualToRect(self.wallpaperHost.bounds, rootView.bounds)) {
        self.wallpaperHost.frame = rootView.bounds;
        self.pageHost.frame = rootView.bounds;
        self.blurView.frame = rootView.bounds;
    }

    [self clearSnapshotHosts];
    self.handoffVisualsStarted = NO;
    self.staticBlack = NO;
    self.alpha = 1.0;
    self.pageHost.hidden = NO;
    self.blurView.hidden = NO;
    self.rootViewController.view.backgroundColor = UIColor.clearColor;
    // 壁纸缺失/透明时，露出的应是桌面本来的底色而不是一块黑边。
    self.wallpaperHost.backgroundColor = launcher.view.backgroundColor ?: UIColor.systemBackgroundColor;

    UIImageView *wallpaper = launcher.wallpaperView;
    BOOL wallpaperSnapshotPresent = NO;
    BOOL pageSnapshotPresent = NO;
    UIView *wallpaperSnapshot = nil;
    if (wallpaper) {
        wallpaperSnapshot = [wallpaper snapshotViewAfterScreenUpdates:NO];
        if (!wallpaperSnapshot && wallpaper.image) {
            UIImageView *fallback = [[UIImageView alloc] initWithImage:wallpaper.image];
            fallback.contentMode = wallpaper.contentMode;
            fallback.clipsToBounds = wallpaper.clipsToBounds;
            fallback.backgroundColor = wallpaper.backgroundColor;
            wallpaperSnapshot = fallback;
        }
    }
    if (wallpaperSnapshot) {
        wallpaperSnapshot.frame = self.wallpaperHost.bounds;
        wallpaperSnapshot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.wallpaperHost addSubview:wallpaperSnapshot];
        wallpaperSnapshotPresent = YES;
    }

    UIView *pageContainer = launcher.pageContainer;
    if (pageContainer) {
        UIView *pageSnapshot = [pageContainer snapshotViewAfterScreenUpdates:NO];
        if (pageSnapshot) {
            pageSnapshot.frame = self.pageHost.bounds;
            pageSnapshot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self.pageHost addSubview:pageSnapshot];
            pageSnapshotPresent = YES;
        }
    }

    self.pageHost.transform = CGAffineTransformIdentity;
    self.pageHost.frame = rootView.bounds;
    CGFloat scale = launcher.pageScale;
    if (scale <= 0.0) scale = 1.0;
    self.pageHost.transform = CGAffineTransformMakeScale(scale, scale);
    self.blurView.alpha = launcher.backdropBlurProgress;
    [rootView layoutIfNeeded];

    self.prepared = YES;
    self.hidden = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover prepared wallpaper=%d page=%d scale=%.2f blur=%.2f bounds=%@ t=%.3f",
        wallpaperSnapshotPresent ? 1 : 0, pageSnapshotPresent ? 1 : 0,
        scale, launcher.backdropBlurProgress, NSStringFromCGRect(self.bounds), CACurrentMediaTime()]];
    return YES;
}

- (void)attachCurtain:(LCOSLaunchCurtain *)curtain {
    if (!curtain || !self.rootViewController) return;
    if (self.coverCurtain && self.coverCurtain != curtain) {
        [self.coverCurtain removeFromSuperview];
    }
    self.coverCurtain = curtain;
    UIView *rootView = self.rootViewController.view;
    [curtain mountInContainer:rootView];
    self.hidden = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover curtain attached options=%@ t=%.3f",
        curtain.opaqueBase ? @"opaque" : @"transparent", CACurrentMediaTime()]];
}

- (void)startHandoffVisualsIfNeeded {
    if (!self.prepared || self.handoffVisualsStarted) return;
    self.handoffVisualsStarted = YES;
    UIView *pageHost = self.pageHost;
    UIView *blurView = self.blurView;
    [UIView animateWithDuration:LCOSLaunchTimelineTotalDuration delay:0
         options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{
        pageHost.transform = CGAffineTransformMakeScale(LCOSDesktopPageScale, LCOSDesktopPageScale);
        blurView.alpha = 1.0;
    } completion:nil];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover handoff scale=%.2f blur=1 duration=%.2fs t=%.3f",
        LCOSDesktopPageScale, LCOSLaunchTimelineTotalDuration, CACurrentMediaTime()]];
}

- (void)freezeToStaticBlack {
    if (!self.prepared || self.staticBlack) return;
    self.staticBlack = YES;
    // 只改覆盖层内部画面，不碰窗口 hidden/alpha/层级，也不改揭盖门禁与时长。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self clearSnapshotHosts];
    [self.wallpaperHost.layer removeAllAnimations];
    self.wallpaperHost.backgroundColor = UIColor.blackColor;
    self.pageHost.hidden = YES;
    [self.pageHost.layer removeAllAnimations];
    self.blurView.hidden = YES;
    self.blurView.alpha = 0.0;
    [self.blurView.layer removeAllAnimations];
    [self.coverCurtain freezeBaseToStaticBlack];
    [CATransaction commit];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover switched to static black curtain=%d t=%.3f",
        self.coverCurtain ? 1 : 0, CACurrentMediaTime()]];
}

- (void)destroyCover {
    if (LCOSSharedLaunchCover == self) LCOSSharedLaunchCover = nil;
    [self clearSnapshotHosts];
    self.coverCurtain = nil;
    self.hidden = YES;
    self.alpha = 0.0;
    self.rootViewController = nil;
    self.prepared = NO;
    self.handoffVisualsStarted = NO;
    self.staticBlack = NO;
    self.windowScene = nil;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover destroyed t=%.3f", CACurrentMediaTime()]];
}

+ (void)destroyCover {
    LCOSLaunchCoverWindow *cover = LCOSSharedLaunchCover;
    if (cover) [cover destroyCover];
}

+ (void)destroyCoverIfContainingCurtain:(nullable LCOSLaunchCurtain *)curtain {
    LCOSLaunchCoverWindow *cover = [self coverContainingCurtain:curtain];
    if (cover) [cover destroyCover];
}

@end
