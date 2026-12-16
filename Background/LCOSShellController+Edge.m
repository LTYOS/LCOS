//
//  LCOSShellController+Edge.m
//  LCOS.dylib
//  右边缘的起手、门槛、返回桌面 / 进后台，以及跟手进度。
//
//  铁律：热区几何不动（32 x (150+88)），导航条淡出不影响热区；这里只负责
//  "这次触摸算不算一次手势"。手指轻点不会进入转场，移动超过 8pt 才起手。
//

#import "LCOSShellController+Private.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSCore+Private.h"
#import "LCOSAppModel.h"
#import "LCOSTaskRegistry.h"
#import "LCOSBackgroundView.h"
#import "LCOSLauncherView.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSLaunchTimeline.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

// 桌面页绕屏幕中心等比缩放。返回桌面时页面从 LCOSDesktopPageScale 长回 100%，
// 应用要落在"图标最终会在的位置"，所以这里把此刻的视觉矩形反算回 100% 的矩形：
// F = C + (V - C) / s（宽高同时除以 s）。
static CGRect LCOSRectMappedToFullPage(CGRect rect, CGPoint center, CGFloat scale) {
    if (CGRectIsEmpty(rect) || scale <= 0.01 || scale >= 0.999) return rect;
    return CGRectMake(center.x + (CGRectGetMidX(rect) - center.x) / scale - rect.size.width / (2.0 * scale),
                      center.y + (CGRectGetMidY(rect) - center.y) / scale - rect.size.height / (2.0 * scale),
                      rect.size.width / scale, rect.size.height / scale);
}

// 落地比例：卡片和任务缩到"图标大小 × 0.94"，停一帧，再把桌面图标从 0.94 长回 1.0。
// 这样最后一帧是"放大回桌面图标大小"，不再是 v1.0.180 的 1.0 → 1.06 → 1.0（最后在缩，
// 真机上看起来像弹一下）。
static const CGFloat kLCOSHomeLandingScale = 0.94;

// 回桌面这段的透明度关键帧（见 -finishTransitionHome:cancelled:）。
static NSString * const kLCOSHomeFadeKey = @"lcos.home.fade";

// 淡出起点：卡片缩到"最小卡片"（LCOSLaunchTimelineMinCardScale，0.25 = 110×239）
// 那一刻才开始淡，和起播的 alpha 0→1 正好相反。
// 松手时已经比最小卡片小就整段淡（fraction = 0）。
// v1.0.184 去掉了"最晚 55% 起步"的上限：0.25 已经比后台卡片位（0.681）低得多，
// 从全屏缩到它要走完 87.8% 的行程（ease-in 上约 0.75 的时间点），还留 25% 时长
// 淡出——上限留着反而会把 0.878 夹回 0.55，在后台卡片大小就开始淡。
static CGFloat LCOSHomeFadeStartFraction(CGFloat startScale, CGFloat endScale) {
    if (startScale <= LCOSLaunchTimelineMinCardScale + 0.001 || startScale - endScale <= 0.001) return 0.0;
    CGFloat fraction = (startScale - LCOSLaunchTimelineMinCardScale) / (startScale - endScale);
    return MAX(0.0, MIN(1.0, fraction));
}

// ease-in = cubic-bezier(0.42, 0, 1, 1)：y(t) = 3t² − 2t³，x(t) = 1.26t + 0.48t² − 0.74t³。
// 关键帧的 keyTimes 走时间，而"缩到卡片大小"是行程比例，ease-in 下两者不是一回事：
// 给行程比例，二分反解 y(t)，再返回 x(t)。
static CGFloat LCOSEaseInTimeForProgress(CGFloat progress) {
    if (progress <= 0.0) return 0.0;
    if (progress >= 1.0) return 1.0;
    CGFloat lo = 0.0, hi = 1.0;
    for (NSInteger i = 0; i < 20; i++) {
        CGFloat mid = (lo + hi) * 0.5;
        CGFloat y = 3.0 * mid * mid - 2.0 * mid * mid * mid;
        if (y < progress) lo = mid; else hi = mid;
    }
    CGFloat t = (lo + hi) * 0.5;
    return 1.26 * t + 0.48 * t * t - 0.74 * t * t * t;
}

// 卡片回桌面时的淡出：前段整段保持 1.0（这一段还在缩），缩到最小卡片那一刻
// 才开始淡到 0。以前直接在 UIView 块里写 alpha = 0，等于从第一帧就淡——
// 卡片还没缩到卡片位就已经半透明（真机上"没缩完就淡掉了"）。
static void LCOSInstallHomeFade(UIView *view, CGFloat startScale, CGFloat endScale, CFTimeInterval duration) {
    if (!view || duration <= 0.001) return;
    CGFloat fraction = LCOSHomeFadeStartFraction(startScale, endScale);
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    if (fraction <= 0.001) {
        fade.values = @[@1.0, @0.0];
        fade.keyTimes = @[@0.0, @1.0];
        fade.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear]];
    } else {
        CGFloat start = MAX(0.001, MIN(0.999, LCOSEaseInTimeForProgress(fraction)));
        fade.values = @[@1.0, @1.0, @0.0];
        fade.keyTimes = @[@0.0, @(start), @1.0];
        fade.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                                 [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear]];
    }
    fade.duration = duration;
    fade.beginTime = CACurrentMediaTime();
    [view.layer addAnimation:fade forKey:kLCOSHomeFadeKey];
    // 模型值同步写 0：关键帧收尾后落到 0，和以前 alpha=0 的结果一致。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    view.alpha = 0.0;
    [CATransaction commit];
}


@implementation LCOSShellController (Edge)

// 真正开始一次转场：点按路径不会走到这里。
- (void)armEdgeTransition {
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: edge arm enter travel=%.0f tr=%d task=%d state=%d",
        self.name, self.travel, self.transitionActive, self.hasActiveTask, self.taskState != nil]];
    if (self.transitionActive) return;
    self.transitionArmedAt = CFAbsoluteTimeGetCurrent();
    // 有任务真的在舞台上才不是"桌面进后台"。回桌面后 activeTask 只是为了下次
    // 恢复留着，任务已经 hidden；只看 hasActiveTask 会把第一下滑动误判成
    // "应用进后台"，背景一装就是 alpha=1，表现就是先看到后台背景。
    BOOL taskOnStage = self.hasActiveTask && self.activeTask && !self.activeTask.hidden;
    if (self.isDesktopFrontmost && !taskOnStage) {
        self.transitionActive = YES;
        self.openingSwitcher = YES;
        self.navigationBar.transform = CGAffineTransformIdentity;
        self.navigationBar.alpha = 1;
        // 桌面滑动：后台背景就是桌面页自己那层模糊，起手时它还是清晰的，
        // 之后按滑动距离变模糊（见 -handleEdge: 里那条 blur 进度）。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin (desktop to switcher)", self.name]];
        return;
    }
    self.transitionActive = YES;
    [self prepareTaskStage];
    if (self.hasActiveTask && !self.taskState) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (no verified task stage)", self.name]];
        [self resetTransition];
        return;
    }
    // 起手就关掉应用所在窗口的交互：dwell 到点把后台拉起来时，那根手指还在按着，
    // 它的后续事件仍然属于应用窗口。呈现后台前会先恢复成 YES，再由触摸幕统一接管，
    // 所以后台收尾记录到的原值不会是被关掉的状态。
    UIWindow *taskWindow = self.activeTask.window;
    if (taskWindow) {
        self.edgeBlockedTaskWindow = taskWindow;
        taskWindow.userInteractionEnabled = NO;
    }
    // 手势一起手就把后台背景摆好：应用开始变小时，四周露出来的就是"0.93 + 全模糊"
    // 的桌面页（v1.0.183 起宿主不再往任务宿主里装第二层材质，后台背景只有这一层）。
    // 这会儿应用还是整屏，摆档位看不见；不摆的话，从后台点卡片回应用之后桌面
    // 已经被还原成 1.0/清晰，再滑进来就会看到一张又大又清楚的桌面。
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] showDesktopBehindBackground];
        [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:NO duration:0];
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:1.0 animated:NO duration:0];
    }
    self.navigationBar.transform = CGAffineTransformIdentity;
    self.navigationBar.alpha = 1;
    // 接下来这 0.26 秒是我们自己在改任务 transform：让原生回弹看门狗让路。
    [[LCOSVirtualWindowCoordinator shared] noteInteractiveTransition];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: navigation began", self.name]];
}

- (void)handleEdge:(UIPanGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self.overlay];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.edgeGestureActive = YES;
        self.edgeRejected = NO;
        self.travel = 0;
        self.lastTaskIsBackground = NO;
        // 一次手势只归一个起点：从应用起手就是应用手势，从后台起手才是后台手势。
        // 中途进后台不会改写它，抬手的尾巴也就不会再把刚打开的后台关掉。
        self.edgeStartedInBackground = self.isBackgroundVisible;
        self.edgeGestureConsumed = NO;
        if (self.overlay.rootViewController.presentedViewController) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (modal)", self.name]];
            [self resetTransition];
            // 不再用 gesture.enabled = NO/YES 重置识别器：那会吞掉 Ended，
            // edgeGestureActive 就永远停在 YES，后面的触摸全被当成"手势还在飞"。
            self.edgeGestureActive = NO;
            return;
        }
        if (self.isBackgroundVisible) {
            // 后台页面没有导航条，但右缘向左滑一次就回到桌面。
            // 这里不跟手缩放：后台本身已经是卡片态，只做一次干净切换。
            self.edgeRejected = NO;
            self.travel = 0;
            self.startX = point.x;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: background edge armed", self.name]];
            return;
        }
        if (self.transitionActive) {
            // 上一次手势被系统打断时可能留下转场状态；新触摸必须能自己恢复，
            // 否则条淡出之后每一次触摸都被静默丢弃。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin recovered stale transition", self.name]];
            [self resetTransition];
            // resetTransition 会清掉"手势在飞"的标记，当前这一根手指要重新记上。
            self.edgeGestureActive = YES;
        }
        self.launchingBackground = NO;
        self.dwellReached = NO;
        self.openingSwitcher = NO;
        self.startX = point.x;
        // 桌面且没有后台任务：不打开后台，但桌面页照样跟着滑动缩小（不出模糊），松手回 100%。
        if (self.isDesktopFrontmost && ![self.tasks hasRunningTasksFromLCOS:self.fromLCOS]) {
            self.emptyDesktopSwipe = YES;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: empty desktop swipe armed", self.name]];
            return;
        }
        // 只亮条，不进转场：是否起手由 Changed 的距离决定。
        self.navigationBar.transform = CGAffineTransformIdentity;
        self.navigationBar.alpha = 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge armed", self.name]];
        return;
    }

    if (gesture.state == UIGestureRecognizerStateChanged) {
        if (self.edgeRejected || self.edgeGestureConsumed) return;
        CGPoint translation = [gesture translationInView:self.overlay];
        if (self.emptyDesktopSwipe) {
            // 只缩放桌面页：和进后台同一个进度，但不装背景层、不进后台。
            CGFloat travel = MAX(0, -translation.x);
            CGFloat progress = MIN(1.0, travel / MAX(20.0, self.overlay.bounds.size.width * 0.105));
            [[LCOSCore sharedInstance] setDesktopPageScale:(1.0 - (1.0 - LCOSDesktopPageScale) * progress) animated:NO duration:0];
            return;
        }
        if (self.edgeStartedInBackground) {
            // 只记位移，不碰卡片：后台页的手势只有一个结果——回桌面。
            self.travel = MAX(0, -translation.x);
            return;
        }
        if (!self.transitionActive) {
            // 方向必须偏左（竖向滚动、轻点都留在应用手里），但距离不再卡 8pt：
            // 手指一动，应用就开始跟着缩，不必先"空走"一段。
            BOOL leftward = translation.x <= -2.0 &&
                fabs(translation.y) <= fabs(translation.x) * 0.6;
            if (!leftward) return;
            [self armEdgeTransition];
            if (!self.transitionActive) return;
        }
        if (translation.x >= -1 || fabs(translation.y) > fabs(translation.x) * 2.0) {
            self.travel = 0;
            [self cancelDwell];
            self.dwellReached = NO;
            return;
        }
        self.travel = MAX(0, -translation.x);
        if (self.openingSwitcher) {
            // 桌面起手：背景随距离淡入，松手后卡片进场；取消时 resetTransition 会把这一层移除。
            // 到全模糊的距离只需屏宽的 10.5%（440 宽约 46pt），比上一版再短一半。
            CGFloat progress = MIN(1.0, self.travel / MAX(20.0, self.overlay.bounds.size.width * 0.105));
            [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:progress animated:NO duration:0];
            // 桌面页和模糊同步：100% → 0.93（progress=1），松手由 showBackground 收回到 0.93。
            [[LCOSCore sharedInstance] setDesktopPageScale:(1.0 - (1.0 - LCOSDesktopPageScale) * progress) animated:NO duration:0];
            return;
        }
        if (self.launchingBackground) return;
        // 不再靠"按住不动 0.55 秒"进后台：进不进后台只看松手时缩到哪一档，
        // 中途也没有"后台在手指还按着时被打开"这条尾巴。
        [self updateInteractiveProgress];
        return;
    }

    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled ||
        gesture.state == UIGestureRecognizerStateFailed) {
        self.edgeGestureActive = NO;
        [self cancelDwell];
        if (self.emptyDesktopSwipe) {
            self.emptyDesktopSwipe = NO;
            [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.20];
            [self resetTransition];
            return;
        }
        BOOL startedInBackground = self.edgeStartedInBackground;
        BOOL consumed = self.edgeGestureConsumed;
        self.edgeStartedInBackground = NO;
        self.edgeGestureConsumed = NO;
        if (startedInBackground) {
            CGFloat backgroundTravel = MAX(0, -[gesture translationInView:self.overlay].x);
            BOOL backHome = gesture.state == UIGestureRecognizerStateEnded && backgroundTravel >= 40;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: background edge travel=%.0f -> home=%d", self.name, backgroundTravel, backHome]];
            if (backHome) {
                [self hideBackground];
                // 回到桌面后条该出现一下，和从应用返回桌面一致。
                [self flashNavigationBar];
            }
            [self resetTransition];
            return;
        }
        if (consumed) {
            // 这次手势在 Changed 里已经进了后台（dwell 到点），抬手只收尾。
            // 以前这里会掉进下面的分支：背景页已经可见，于是把整段位移当成
            // "后台右滑回桌面"，刚打开的后台被同一根手指关掉。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: edge gesture consumed (background presented mid-gesture)", self.name]];
            [self resetTransition];
            return;
        }
        if (!self.transitionActive) {
            // 只是一次点按：亮条并留出 1.5 秒可见窗口，不返回、不进后台。
            // 亮与淡都交给 core 的单一调度：flashEdgeBar 会取消上一次的淡出，
            // 不再出现"两个主人各排一个定时器、互相把对方按下去"。
            self.navigationBar.transform = CGAffineTransformIdentity;
            [self flashNavigationBar];
            return;
        }
        if (self.openingSwitcher) {
            self.openingSwitcher = NO;
            CGFloat edgeVelocity = [gesture velocityInView:self.overlay].x;
            BOOL swipe = gesture.state == UIGestureRecognizerStateEnded &&
                (self.travel >= 8 || (self.travel >= 4 && edgeVelocity < -120));
            if (swipe) {
                [self showBackground];
            } else {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"%@: desktop edge cancelled travel=%.1f velocity=%.0f state=%ld",
                    self.name, self.travel, edgeVelocity, (long)gesture.state]];
                [self resetTransition];
            }
            return;
        }
        self.dwellReached = NO;
        CGFloat velocity = [gesture velocityInView:self.overlay].x;
        BOOL ended = gesture.state == UIGestureRecognizerStateEnded;
        // 松手结果只看缩放到哪一档（p＝0 全屏，1＝卡片位）：
        //   p < 0.2           → 回应用（几乎没缩，约 26pt）
        //   0.2 ≤ p ≤ 1.5     → 进后台，抬手立即进
        //   p > 1.5           → 回桌面（已经缩过卡片位一大截）
        // 快速左滑仍然直接回桌面，和以前一致。
        CGFloat progress = [self interactiveProgress];
        // 松手只看"应用当前缩放到多大"（与 updateInteractiveProgress 同一条曲线）：
        // 卡片位 = LCOSSwitcherCardScale。收到卡片的一半以内 → 回应用；
        // 卡片位上下各半个档 → 进后台；缩过卡片位再半个档 → 回桌面。
        CGFloat cardScale = LCOSSwitcherCardScale;
        CGFloat appliedScale = (progress <= 1.0)
            ? 1.0 - (1.0 - cardScale) * progress
            : MAX(LCOSLaunchTimelineMinCardScale,
                  cardScale + (LCOSLaunchTimelineMinCardScale - cardScale) * MIN(1.0, (progress - 1.0) / 0.5));
        CGFloat band = (1.0 - cardScale) * 0.5;
        BOOL backToApp = appliedScale > 1.0 - band;
        BOOL backHomeScale = appliedScale < cardScale - band;
        BOOL fast = self.travel > 24 && velocity < -120;
        BOOL home = ended && !self.launchingBackground && (fast || backHomeScale);
        BOOL toBackground = ended && !self.launchingBackground && !home && !backToApp;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: edge release travel=%.0f progress=%.2f scale=%.3f v=%.0f -> %@",
            self.name, self.travel, progress, appliedScale, velocity,
            toBackground ? @"background" : (home ? @"home" : @"app")]];
        if (toBackground) {
            [self showBackground];
            return;
        }
        if (self.isBackgroundVisible) { [self resetTransition]; return; }
        if (self.standardGuest && home) {
            [LCOSCore.sharedInstance returnToLiveContainer];
            [self resetTransition];
            return;
        }
        if (!self.taskState) home = NO;
        [self finishTransitionHome:home cancelled:gesture.state != UIGestureRecognizerStateEnded];
    }
}

- (CGFloat)interactiveProgress {
    // 一个"卡片距离"：440 宽约 106pt。全屏 → 卡片位就是 p=1。
    // 1.0.154：距离从 0.30 收到 0.24，前段更快跟手；26pt 左右就开始明显缩放。
    CGFloat distance = MAX(48.0, self.overlay.bounds.size.width * 0.24);
    return MAX(0.0, self.travel / distance);
}

- (void)updateInteractiveProgress {
    if (!self.taskState || !self.activeTask) return;
    // 后台已经展示：卡片是截图，任何尾巴事件都不许再改活视图的尺寸和圆角。
    if (self.isBackgroundVisible || self.launchingBackground) return;
    // 跟手全程都让看门狗让路，否则它每 50ms 把我们刚缩好的视图掰回 1.0。
    [[LCOSVirtualWindowCoordinator shared] noteInteractiveTransition];
    self.lastTaskIsBackground = self.dwellTimer != nil || self.dwellReached;
    // 跟手缩放：进度只由位移决定。以前 dwell 一到就整段 return，视图会先弹回
    // 1.0 再进后台，看起来像"按了没反应，然后突然跳一下"。
    CGFloat progress = [self interactiveProgress];
    // p=1 正好缩到卡片位；继续往下拖到 p=1.5 缩到最小卡片（0.25）。
    // 下限就是起播那张卡的起点：两个方向在同一个尺寸上交接。
    CGFloat cardScale = LCOSSwitcherCardScale;
    CGFloat scale = 1.0;
    if (progress <= 1.0) {
        scale = 1.0 - (1.0 - cardScale) * progress;
    } else {
        scale = MAX(LCOSLaunchTimelineMinCardScale,
                    cardScale + (LCOSLaunchTimelineMinCardScale - cardScale) * MIN(1.0, (progress - 1.0) / 0.5));
    }
    self.activeTask.transform = CGAffineTransformMakeScale(scale, scale);
    self.activeTask.alpha = 1;
    // 圆角只有客进程窗口一个 owner（常驻 62，屏幕上看到的是 62 × 当前缩放）。
    // 以前这里给任务写 sheetRadius + masksToBounds：宿主遮罩裁的是另一个进程的图层，
    // 半径又和 62 对不上，缩小的过程中四个角会露出宿主底色（真机的"四角黑边"）。
    // 条固定在原位：不再跟随应用画面缩放或平移。
}

- (void)finishTransitionHome:(BOOL)home cancelled:(BOOL)cancelled {
    if (!home) {
        // 这次手势没有进后台：应用弹回全屏。后台背景现在是桌面页本身，它一直在
        // 任务层下面，应用一铺满就看不见了——以前那层"按住材质、等应用铺满再淡出"
        // 的尾巴（0.12 秒淡出 + 0.16 秒后清理）连同材质一起删掉。
        CGAffineTransform original = self.taskState ? [self.taskState[@"transform"] CGAffineTransformValue] : CGAffineTransformIdentity;
        CGFloat originalAlpha = self.taskState ? [self.taskState[@"alpha"] doubleValue] : 1;
        CGFloat originalRadius = self.taskState ? [self.taskState[@"radius"] doubleValue] : 0;
        [UIView animateWithDuration:0.20 animations:^{
            self.activeTask.transform = original;
            self.activeTask.alpha = originalAlpha;
            self.activeTask.layer.cornerRadius = originalRadius;
            self.navigationBar.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            [self cancelTransition];
            // 手势没走成也要留下"条在这里"的提示：交给 core 的单一调度，1.5 秒后淡出，
            // 而不是自己再排一个没人取消的定时器。
            self.navigationBar.transform = CGAffineTransformIdentity;
            [self flashNavigationBar];
        }];
        return;
    }
    if (!LCOSCore.sharedInstance.desktopInHostWindow) {
        // 退回模式：桌面藏在 overlay 里，任何淡出都会先露出 LiveContainer。
        [self returnHome];
        return;
    }
    // 应用直接回桌面：桌面从 0.93 长回 100%，和应用淡出、背景模糊淡出同一条 0.24 秒曲线。
    // 桌面先显示出来（仍在任务层之下），淡出过程中才看得到它在放大。
    // 原生界面（fromLCOS=NO）回的是 LiveContainer，不属于桌面页这一套。
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] showDesktopBehindBackground];
        [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:NO duration:0];
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:0.24];
        // 模糊必须和收缩同一条曲线退掉。以前它只在收尾的 -resetTransition 里才归 0，
        // 也就是卡片已经落到图标之后才「解模糊」——真机上看到的就是
        // 「卡到图标还在 缩放模糊3，然后桌面才出来」。
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:0.24];
    }
    // 结构式层级：桌面就在任务层下面，任务缩小、淡出时露出的是桌面页本身。
    // 从当前缩放继续缩一点再淡出，不能先弹回 0.94 再淡（那会先放大一下）。
    CGFloat currentScale = self.activeTask.transform.a;
    // 应用回桌面：它在当前页有图标就缩回图标位置，没有就维持原来的中心收缩。
    CGRect homeIcon = CGRectZero;
    LCOSAppModel *homeModel = nil;
    if (self.fromLCOS && self.activeTask) {
        homeModel = [self.tasks appModelForTask:self.activeTask];
        UIView *taskWindow = self.activeTask.window;
        if (homeModel.bundleIdentifier.length && taskWindow && LCOSCore.sharedInstance.launcherView) {
            CGRect iconInWindow = [LCOSCore.sharedInstance.launcherView iconFrameForAppModel:homeModel onCurrentPageInView:taskWindow];
            if (!CGRectIsEmpty(iconInWindow)) {
                homeIcon = [self.activeTask.superview convertRect:iconInWindow fromView:taskWindow];
            }
        }
    }
    // 桌面随后会从 0.93 长回 100%：图标最终的位置要按 100% 反算，卡片才落在
    // 桌面图标真正会停的地方，而不是 0.93 那一帧的位置。
    CGPoint pageCenter = CGPointMake(CGRectGetMidX(self.overlay.bounds), CGRectGetMidY(self.overlay.bounds));
    CGFloat pageScale = LCOSCore.sharedInstance.launcherView.pageScale;
    CGRect finalIcon = LCOSRectMappedToFullPage(homeIcon, pageCenter, pageScale);
    CGFloat homeIconScale = (CGRectIsEmpty(finalIcon) || self.activeTask.bounds.size.width < 1)
        ? 0.0 : finalIcon.size.width / self.activeTask.bounds.size.width;
    BOOL iconShrink = homeIconScale >= 0.05 && homeIconScale <= 0.6;
    if (iconShrink) {
        CGFloat landingScale = homeIconScale * kLCOSHomeLandingScale;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOSShell: home shrink icon=%@ scale=%.3f landing=%.3f pageScale=%.3f model=%d",
            NSStringFromCGRect(finalIcon), homeIconScale, landingScale, pageScale, homeModel ? 1 : 0]];
        // 回桌面 = 出场反向：任务视图（应用内容）等比缩回图标位、同一条曲线。
        // v1.0.182：不再另建一张"图标副本卡"。副本（落地 0.94）压在真图标（1.0）上，
        // 最后 0.11 秒真图标四周露 6%，落地那一帧真图标又从 1.0 掰到 0.94——
        // 一份图标两条时间轴，真机上就是"卡片图标挡住了桌面图标的缩小放大"。
        // 现在只有一个 owner：真图标跟着同一个动画块缩到 0.94，落地后再长回 1.0。
        [self.activeTask.layer removeAllAnimations];
        self.activeTask.backgroundColor = UIColor.clearColor;
        LCOSLauncherView *launcher = LCOSCore.sharedInstance.launcherView;
        // 这段是我们自己在缩任务视图：原生回弹看门狗必须让路，收尾时再放开。
        [[LCOSVirtualWindowCoordinator shared] beginHostTransformHold];
        UIView *fadingTask = self.activeTask;
        [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
            fadingTask.transform = CGAffineTransformMakeScale(landingScale, landingScale);
            fadingTask.center = CGPointMake(CGRectGetMidX(finalIcon), CGRectGetMidY(finalIcon));
            self.navigationBar.alpha = 0;
            // 真图标自己缩到落地大小：和任务同一条曲线，落地那一帧它正好等于任务落点。
            [launcher setIconScale:kLCOSHomeLandingScale forAppModel:homeModel];
        } completion:^(BOOL finished) {
            [fadingTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
            [[LCOSVirtualWindowCoordinator shared] endHostTransformHold];
            [self returnHome];
            // 图标落地：停在 0.94，从同一个 0.94 长回 1.0（单向，不回缩）。
            if (homeModel) [launcher bounceIconForAppModel:homeModel fromScale:kLCOSHomeLandingScale];
        }];
        // 透明度单独一条关键帧：先实心缩小，缩到最小卡片那一档才开始淡。
        LCOSInstallHomeFade(fadingTask, currentScale, landingScale, 0.24);
        return;
    }
    CGFloat endScale = currentScale * 0.86;
    [[LCOSVirtualWindowCoordinator shared] beginHostTransformHold];
    UIView *fadingTask = self.activeTask;
    [UIView animateWithDuration:0.24 delay:0 options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState animations:^{
        fadingTask.transform = CGAffineTransformMakeScale(endScale, endScale);
        self.navigationBar.alpha = 0;
    } completion:^(BOOL finished) {
        [fadingTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
        [[LCOSVirtualWindowCoordinator shared] endHostTransformHold];
        [self returnHome];
    }];
    LCOSInstallHomeFade(fadingTask, currentScale, endScale, 0.24);
    return;
}

@end
