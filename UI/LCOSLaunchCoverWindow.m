#import "LCOSLaunchCoverWindow.h"
#import "LCOSCore.h"
#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchCoordinator.h"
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
/// 落地后已经保持卡底静态（幂等）。v1.0.200 起只处理卡底，不改卡后的桌面快照/模糊层。
@property (nonatomic, assign) BOOL curtainHeld;
@property (nonatomic, assign) BOOL becameVisibleLogged;
/// v1.0.205：启动图标跟飞期间 hide 掉 cover 的壁纸/页面/模糊快照层。
@property (nonatomic, assign) BOOL handoffBackdropHidden;
+ (UIWindowScene *)launchSceneForLauncher:(nullable LCOSLauncherView *)launcher;
- (instancetype)initWithScene:(UIWindowScene *)scene;
- (void)configureCoverLayers;
- (void)clearSnapshotHosts;
- (void)enterIdlePrewarmState;
- (void)coverDidBecomeVisible:(NSNotification *)notification;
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
    // 后台回来时如果刚才把 cover 销毁了（applicationDidEnterBackground），桌面仍在前台
    // 不会重新走 showLauncher；应用回到前台补建一张空闲上屏窗，保持"点击时窗口已在场"。
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *notification) {
            if (LCOSSharedLaunchCover) return;
            LCOSCore *core = [LCOSCore sharedInstance];
            if (!core.isLauncherVisible) return;
            LCOSLauncherView *launcher = core.launcherView;
            if (!launcher || !launcher.isViewLoaded || !launcher.view.window) return;
            if ([LCOSLaunchCoordinator currentLaunchCurtain]) return;
            [LCOSLaunchCoverWindow prewarmForLauncher:launcher];
        }];
    });
    UIWindowScene *scene = [self launchSceneForLauncher:launcher];
    if (!scene) return nil;
    if (LCOSSharedLaunchCover) {
        LCOSLaunchCoverWindow *existing = LCOSSharedLaunchCover;
        // 正在启动的 cover 属于本次点击，prewarm（空闲路径）绝不碰它。
        if (existing.prepared) return existing;
        // 空闲窗口绑定场景：launcher 换了 scene 就销毁旧窗口重建，绝不搬在屏窗口。
        if (existing.windowScene != scene) {
            [existing destroyCover];
        } else {
            [existing enterIdlePrewarmState];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launch: cover prewarmed onscreen=1 reused=1 scene=%@ level=%.0f t=%.3f",
                NSStringFromClass(scene.class), existing.windowLevel, CACurrentMediaTime()]];
            return existing;
        }
    }
    LCOSLaunchCoverWindow *cover = [[LCOSLaunchCoverWindow alloc] initWithScene:scene];
    if (!cover) return nil;
    LCOSSharedLaunchCover = cover;
    [cover enterIdlePrewarmState];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover prewarmed onscreen=1 reused=0 scene=%@ level=%.0f t=%.3f",
        NSStringFromClass(scene.class), cover.windowLevel, CACurrentMediaTime()]];
    return cover;
}

/// 空闲预热态：窗口已上屏（提前绑定渲染表面），rootView 隐藏、窗口透明不可交互。
/// 这样点击拉起启动时不再临时建窗/等第一帧，只需要把 rootView 显示出来并拍快照。
- (void)enterIdlePrewarmState {
    self.backgroundColor = UIColor.clearColor;
    self.userInteractionEnabled = NO;
    self.alpha = 1.0;
    UIView *rootView = self.rootViewController.view;
    rootView.hidden = YES;
    rootView.accessibilityElementsHidden = YES;
    self.hidden = NO;
}

- (void)coverDidBecomeVisible:(NSNotification *)notification {
    if (notification.object != self || self.becameVisibleLogged) return;
    self.becameVisibleLogged = YES;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover became visible t=%.3f", CACurrentMediaTime()]];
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
    UIWindowScene *launcherScene = launcher.view.window.windowScene;
    if (cover && (cover.prepared || (launcherScene && cover.windowScene != launcherScene))) {
        // 上一张没有正常收尾，或不在同一场景：先销毁，避免旧快照/旧卡混进这次启动。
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
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(coverDidBecomeVisible:)
                                                 name:UIWindowDidBecomeVisibleNotification
                                               object:self];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (BOOL)canBecomeKeyWindow { return NO; }

- (BOOL)canBecomeFocused { return NO; }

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
    // v1.0.198：windowScene 只在空闲态绑定；launcher/cover 场景不同时
    // coverForLaunchWithLauncher 会先销毁重建，这里绝不重设窗口的 scene。
    UIWindowScene *launcherScene = launcher.view.window.windowScene;
    if (launcherScene && launcherScene != self.windowScene) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: cover scene mismatch cover=%@ launcher=%@ t=%.3f",
            NSStringFromClass(self.windowScene.class), NSStringFromClass(launcherScene.class),
            CACurrentMediaTime()]];
        return NO;
    }
    BOOL alreadyOnScreen = !self.hidden;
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
    self.curtainHeld = NO;
    self.alpha = 1.0;
    _handoffBackdropHidden = NO;
    self.wallpaperHost.hidden = NO;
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

    rootView.hidden = NO;
    rootView.accessibilityElementsHidden = NO;
    self.prepared = YES;
    self.hidden = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover prepared wallpaper=%d page=%d scale=%.2f blur=%.2f bounds=%@ alreadyOnScreen=%d t=%.3f",
        wallpaperSnapshotPresent ? 1 : 0, pageSnapshotPresent ? 1 : 0,
        scale, launcher.backdropBlurProgress, NSStringFromCGRect(self.bounds),
        alreadyOnScreen ? 1 : 0, CACurrentMediaTime()]];
    return YES;
}

- (void)attachCurtain:(LCOSLaunchCurtain *)curtain {
    if (!curtain || !self.rootViewController) return;
    if (self.coverCurtain && self.coverCurtain != curtain) {
        [self.coverCurtain removeFromSuperview];
    }
    self.coverCurtain = curtain;
    UIView *rootView = self.rootViewController.view;
    rootView.hidden = NO;
    rootView.accessibilityElementsHidden = NO;
    [curtain mountInContainer:rootView];
    self.alpha = 1.0;
    self.hidden = NO;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover curtain attached options=%@ t=%.3f",
        curtain.opaqueBase ? @"opaque" : @"transparent", CACurrentMediaTime()]];
}

- (void)startHandoffVisualsIfNeededWithDelay:(CFTimeInterval)delay {
    if (!self.prepared || self.handoffVisualsStarted) return;
    self.handoffVisualsStarted = YES;
    CFTimeInterval clampedDelay = MAX(0.0, delay);
    UIView *pageHost = self.pageHost;
    UIView *blurView = self.blurView;
    [UIView animateWithDuration:LCOSLaunchTimelineTotalDuration delay:clampedDelay
         options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{
        pageHost.transform = CGAffineTransformMakeScale(LCOSDesktopPageScale, LCOSDesktopPageScale);
        blurView.alpha = 1.0;
    } completion:nil];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover handoff scale=%.2f blur=1 duration=%.2fs delay=%.0fms t=%.3f",
        LCOSDesktopPageScale, LCOSLaunchTimelineTotalDuration, clampedDelay * 1000.0, CACurrentMediaTime()]];
}

- (void)setHandoffBackdropHidden:(BOOL)hidden {
    if (!self.prepared) return;
    if (_handoffBackdropHidden == hidden) return;
    // v1.0.206：必须直接写 ivar。v1.0.205 这里写 self.handoffBackdropHidden，走的就是
    // 本 setter 自己，冷启首应用 kickoff 时无限递归把宿主栈打爆（SIGSEGV）。
    _handoffBackdropHidden = hidden;
    self.wallpaperHost.hidden = hidden;
    self.pageHost.hidden = hidden;
    self.blurView.hidden = hidden;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover backdrop hidden=%d reason=launch-icon-follow t=%.3f",
        hidden ? 1 : 0, CACurrentMediaTime()]];
}

- (void)holdCurtain {
    if (!self.prepared || self.curtainHeld) return;
    self.curtainHeld = YES;
    // v1.0.202：保持卡底静态，有启动图继续显示启动图（不再清空成纯黑）；卡后桌面快照/
    // 页面/模糊层保持原样，不碰窗口 hidden/alpha/层级，也不改揭盖门禁与时长。
    LCOSLaunchCurtain *curtain = self.coverCurtain;
    BOOL hasImage = curtain.hasLaunchImage;
    [curtain holdBaseStatic];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover hold base=%@ image=%d curtain=%d desktopBehind=1 t=%.3f",
        hasImage ? @"launch" : @"black", hasImage ? 1 : 0, curtain ? 1 : 0, CACurrentMediaTime()]];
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
    // 销毁时直接复位 ivar：prepared 已为 NO，setter 会 no-op，也不该再碰已拆掉的快照层。
    _handoffBackdropHidden = NO;
    self.curtainHeld = NO;
    self.becameVisibleLogged = NO;
    self.windowScene = nil;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover destroyed t=%.3f", CACurrentMediaTime()]];
    // v1.0.200：销毁后下一 runloop 若桌面仍在前台且没有正在启动的冷卡，
    // 立即重建一张空闲上屏 cover，保证下一次点击仍走"窗口已上屏"路径。
    dispatch_async(dispatch_get_main_queue(), ^{
        if (LCOSSharedLaunchCover) return;
        LCOSCore *core = [LCOSCore sharedInstance];
        if (!core.isLauncherVisible) return;
        LCOSLauncherView *launcher = core.launcherView;
        if (!launcher || !launcher.isViewLoaded || !launcher.view.window) return;
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
        if ([LCOSLaunchCoordinator currentLaunchCurtain]) return;
        [LCOSLaunchCoverWindow prewarmForLauncher:launcher];
    });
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
