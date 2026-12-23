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
/// v1.0.197 呈现标记：独立透明小层，只让渲染服务器按同一条曲线推进它的 opacity，
/// ShellController 读 presentationLayer.opacity 判断画面是否真的呈现到全屏。
@property (nonatomic, strong) CALayer *presentationMarkerLayer;
@property (nonatomic, assign) BOOL presentationMarkerStarted;
+ (UIWindowScene *)launchSceneForLauncher:(nullable LCOSLauncherView *)launcher;
- (instancetype)initWithScene:(UIWindowScene *)scene;
- (void)configureCoverLayers;
- (void)clearSnapshotHosts;
- (void)startPresentationMarkerIfPossible;
- (void)resetPresentationMarker;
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
    if (LCOSSharedLaunchCover) return LCOSSharedLaunchCover;
    UIWindowScene *scene = [self launchSceneForLauncher:launcher];
    if (!scene) return nil;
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

    // v1.0.197：1×1 透明层只负责把出场时间轴交给渲染服务器；不改变任何可见画面。
    CALayer *markerLayer = [CALayer layer];
    markerLayer.name = @"lcos.cover.presentation-marker";
    markerLayer.frame = CGRectMake(0, 0, 1, 1);
    markerLayer.backgroundColor = UIColor.clearColor.CGColor;
    markerLayer.opacity = 0.0f;
    markerLayer.masksToBounds = YES;
    markerLayer.zPosition = 1.0f;
    [rootView.layer addSublayer:markerLayer];
    self.presentationMarkerLayer = markerLayer;

    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover layers wallpaper+page+blur custom=%d radius=%.0f bounds=%@ level=%.0f",
        custom ? 1 : 0, custom ? kLCOSCoverBlurRadius : -1.0,
        NSStringFromCGRect(self.bounds), self.windowLevel]];
}

- (void)clearSnapshotHosts {
    NSArray<UIView *> *wallpaperSubviews = [self.wallpaperHost.subviews copy];
    for (UIView *subview in wallpaperSubviews) [subview removeFromSuperview];
    NSArray<UIView *> *pageSubviews = [self.pageHost.subviews copy];
    for (UIView *subview in pageSubviews) [subview removeFromSuperview];
}

- (BOOL)prepareWithLauncher:(LCOSLauncherView *)launcher {
    if (!launcher || !launcher.isViewLoaded || !self.rootViewController) return NO;
    UIWindowScene *scene = launcher.view.window.windowScene;
    if (scene && scene != self.windowScene) {
        self.windowScene = scene;
        CGRect sceneBounds = scene.coordinateSpace.bounds;
        if (!CGRectIsEmpty(sceneBounds)) self.frame = sceneBounds;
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
    [self resetPresentationMarker];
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
    [self startPresentationMarkerIfPossible];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover handoff scale=%.2f blur=1 duration=%.2fs t=%.3f",
        LCOSDesktopPageScale, LCOSLaunchTimelineTotalDuration, CACurrentMediaTime()]];
}

// 和卡起播同一个锚点、同一条 0.34 秒 easeInOutCubic 曲线。只有真正接了点击卡
// （animationBeginTime 已由 LCOSLaunchCurtainDriver 设定）才启动；兜底重建的 cover 不启动。
- (void)startPresentationMarkerIfPossible {
    if (!self.presentationMarkerLayer || self.presentationMarkerStarted) return;
    LCOSLaunchCurtain *curtain = self.coverCurtain;
    if (!curtain || !curtain.opaqueBase) return;
    CFTimeInterval begin = curtain.animationBeginTime;
    if (begin <= 0.0) return;
    self.presentationMarkerStarted = YES;
    const NSUInteger steps = 24;
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:steps + 1];
    NSMutableArray<NSNumber *> *keyTimes = [NSMutableArray arrayWithCapacity:steps + 1];
    for (NSUInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        [values addObject:@(LCOSLaunchTimelineEased(t))];
        [keyTimes addObject:@(t)];
    }
    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    animation.values = values;
    animation.keyTimes = keyTimes;
    animation.duration = LCOSLaunchTimelineTotalDuration;
    animation.beginTime = begin;
    animation.fillMode = kCAFillModeBoth;
    animation.removedOnCompletion = NO;
    animation.calculationMode = kCAAnimationLinear;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.presentationMarkerLayer.opacity = 1.0f;
    [self.presentationMarkerLayer addAnimation:animation forKey:@"lcos.cover.presentation"];
    [CATransaction commit];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: cover presentation marker armed begin=%.3f duration=%.2f t=%.3f",
        begin, LCOSLaunchTimelineTotalDuration, CACurrentMediaTime()]];
}

- (void)resetPresentationMarker {
    if (!self.presentationMarkerLayer) return;
    [self.presentationMarkerLayer removeAllAnimations];
    self.presentationMarkerLayer.opacity = 0.0f;
    self.presentationMarkerStarted = NO;
}

- (CGFloat)presentationMarkerProgress {
    if (!self.presentationMarkerStarted || !self.presentationMarkerLayer) return -1.0;
    CALayer *presentation = (CALayer *)self.presentationMarkerLayer.presentationLayer;
    if (!presentation) return -1.0;
    CGFloat progress = presentation.opacity;
    if (progress < 0.0) progress = 0.0;
    if (progress > 1.0) progress = 1.0;
    return progress;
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
    [self resetPresentationMarker];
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
