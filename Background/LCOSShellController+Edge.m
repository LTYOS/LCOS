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
#import "LCOSAppIconView.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSLaunchProbe.h"
#import "LCOSLayout.h"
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

// 页面比例 s 下的视觉矩形：桌面页绕屏幕中心缩放时，图标跟着从 100% 缩到 s。
static CGRect LCOSRectScaledAboutCenter(CGRect rect, CGPoint center, CGFloat scale) {
    if (CGRectIsEmpty(rect) || scale <= 0.0) return rect;
    return CGRectMake(center.x + (CGRectGetMidX(rect) - center.x) * scale - rect.size.width * scale / 2.0,
                      center.y + (CGRectGetMidY(rect) - center.y) * scale - rect.size.height * scale / 2.0,
                      rect.size.width * scale, rect.size.height * scale);
}

// 回桌面开头图标本体做的远边放大：离屏幕中心更远的边固定不动，只朝屏幕中心放大。
// 方向规则与 LCOSAppIconView 的 homeAnchorOffset 一致（图标中心相对屏幕中心）。
static CGRect LCOSRectPoppedAwayFromCenter(CGRect rect, CGPoint center, CGFloat scale) {
    if (CGRectIsEmpty(rect) || scale <= 0.0) return rect;
    BOOL farRight = CGRectGetMidX(rect) >= center.x;
    BOOL farBottom = CGRectGetMidY(rect) >= center.y;
    CGFloat w = rect.size.width * scale;
    CGFloat h = rect.size.height * scale;
    return CGRectMake(farRight ? CGRectGetMaxX(rect) - w : CGRectGetMinX(rect),
                      farBottom ? CGRectGetMaxY(rect) - h : CGRectGetMinY(rect),
                      w, h);
}

static BOOL LCOSPointInsideRoundedRect(CGPoint point, CGRect rect, CGFloat radius) {
    const CGFloat eps = 0.001;
    CGFloat minX = CGRectGetMinX(rect), maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect), maxY = CGRectGetMaxY(rect);
    if (point.x < minX - eps || point.x > maxX + eps ||
        point.y < minY - eps || point.y > maxY + eps) return NO;
    radius = MIN(radius, MIN(rect.size.width, rect.size.height) / 2.0);
    if (radius <= eps) return YES;
    CGFloat cx = point.x;
    if (cx < minX + radius) cx = minX + radius;
    else if (cx > maxX - radius) cx = maxX - radius;
    CGFloat cy = point.y;
    if (cy < minY + radius) cy = minY + radius;
    else if (cy > maxY - radius) cy = maxY - radius;
    CGFloat dx = point.x - cx, dy = point.y - cy;
    return dx * dx + dy * dy <= radius * radius + eps;
}

// 圆角矩形是凸集：内矩形四角都在里面，整块就在里面。
static BOOL LCOSRoundedRectContainsRect(CGRect outer, CGFloat radius, CGRect inner) {
    if (CGRectIsEmpty(inner)) return NO;
    return LCOSPointInsideRoundedRect(CGPointMake(CGRectGetMinX(inner), CGRectGetMinY(inner)), outer, radius) &&
           LCOSPointInsideRoundedRect(CGPointMake(CGRectGetMaxX(inner), CGRectGetMinY(inner)), outer, radius) &&
           LCOSPointInsideRoundedRect(CGPointMake(CGRectGetMinX(inner), CGRectGetMaxY(inner)), outer, radius) &&
           LCOSPointInsideRoundedRect(CGPointMake(CGRectGetMaxX(inner), CGRectGetMaxY(inner)), outer, radius);
}

// 卡片在 0–0.04 秒的放大期间是否始终完全盖住放大后的图标（决定开头的 1.0→1.05 会不会被看到）。
//  - 图标：桌面页此刻在 pageScale、0.04 秒内长回 1.0；不依赖桌面 easeOut 曲线，
//    取两端（当前 pageScale 与 1.0）各按远锚放大 1.05 的并集当包络，任何中间帧都在里面。
//  - 卡片：起点缩放/中心到落点缩放/中心之间线性推进；UIView easeInOut 在 0.04 秒走的
//    比例小于线性比例，检查起点与线性上界两个端点，中间每一帧都在两端之间。
//  - 圆角：视觉圆角由客进程 62 提供，按 LCOSDisplayCornerRadius() × 卡片缩放算。
static BOOL LCOSHomeIconPopHiddenByCard(CGRect finalIcon,
                                       CGFloat pageScale,
                                       CGPoint pageCenter,
                                       CGSize cardBoundsSize,
                                       CGFloat startScale,
                                       CGPoint startCenter,
                                       CGPoint endCenter,
                                       CGFloat endScale,
                                       CFTimeInterval totalDuration,
                                       CFTimeInterval popDuration) {
    if (CGRectIsEmpty(finalIcon) || totalDuration <= 0.0 || popDuration <= 0.0 ||
        popDuration >= totalDuration) return NO;
    CGFloat page = MAX(0.01, MIN(1.0, pageScale));
    CGRect iconNow = LCOSRectScaledAboutCenter(finalIcon, pageCenter, page);
    CGRect envelope = CGRectUnion(
        LCOSRectPoppedAwayFromCenter(iconNow, pageCenter, LCOSHomeIconPopScale),
        LCOSRectPoppedAwayFromCenter(finalIcon, pageCenter, LCOSHomeIconPopScale));
    CGFloat progresses[2] = { 0.0, (CGFloat)(popDuration / totalDuration) };
    for (NSInteger i = 0; i < 2; i++) {
        CGFloat progress = progresses[i];
        CGFloat cardScale = startScale + (endScale - startScale) * progress;
        if (cardScale <= 0.01) return NO;
        CGPoint cardCenter = CGPointMake(startCenter.x + (endCenter.x - startCenter.x) * progress,
                                         startCenter.y + (endCenter.y - startCenter.y) * progress);
        CGSize cardSize = CGSizeMake(cardBoundsSize.width * cardScale, cardBoundsSize.height * cardScale);
        CGRect cardRect = CGRectMake(cardCenter.x - cardSize.width / 2.0,
                                     cardCenter.y - cardSize.height / 2.0,
                                     cardSize.width, cardSize.height);
        if (!LCOSRoundedRectContainsRect(cardRect, LCOSDisplayCornerRadius() * cardScale, envelope)) return NO;
    }
    return YES;
}

// 回桌面 = 起播反向，**一条**曲线，总 0.28 秒（任务缩放/桌面页/模糊/alpha 曲线不变）：
//
//   t=0     alpha 1，全屏，桌面页 0.93、模糊 1
//   0–0.04s 图标本体只在卡片完全盖住它时做一次不可见的远边放大（1.0 → 1.05）；
//           卡片盖不住（边缘/起手已很小）就跳过放大，保持 1.0
//   t≈0.6–0.7 alpha 1，缩到最小卡片——从这一档才开始淡
//   holdEnd 卡片淡出到中段（alpha≈0.5）时图标本体才开始可见收缩（1.05 → 0.94，0.10 秒 easeInOut，回中心）
//   t=0.28  alpha 0，任务缩到图标位置并落地回桌面；图标收尾不跟任务一起结束，跨过落地继续播
//   holdEnd+0.10s 图标到 0.94；holdEnd+0.23s 图标从 0.94 回弹到 1.0（0.13 秒 easeOut），名称标签全程不动
//
// v1.0.185 是两段 UIView（0.18 ease-in 到最小卡片 + 0.10 ease-out 到图标，alpha
// 只淡到 0.25 再拍成 0）：两段速度在接缝处差 4 倍，最后 0.10 秒卡几乎不动、
// 又在落地那一帧被拍掉——真机上就是"卡在图标大小停一下"。现在一整段走完，
// alpha 单独挂一条关键帧（1 → 1 → 0，起点按行程反算），落点回到 0.94 倍图标；
// v1.0.203 起图标本体只挂一条 settle 关键帧（预放大 → 保持到淡出中段 → 缩回 0.94 → 回弹到 1.0），
// 不再等任务落地 completion 才起播回弹（那会让回弹比任务落地晚 324–356ms）。
static NSString *const kLCOSHomeFadeKey = @"lcos.home.fade";
static const CGFloat kLCOSHomeLandingScale = 0.94;

// 回桌面总时长：桌面页缩放与背景模糊都用这同一个时长，落地那一帧三者同时到位。
static const CFTimeInterval kLCOSHomeTotalDuration = 0.28;

// 淡出起点：按 easeInOutCubic（LCOSLaunchTimelineEased）扫行程找"缩到最小卡片"的瞬间。
// 注意 UIView 实际走的是 bezier easeInOut（kCAMediaTimingFunctionEaseInEaseOut），两者并不同曲线：
// 真实淡出起点时卡片 scale≈0.279–0.307，不是 0.25。本版不改算法，这个近似值只用于 alpha 淡出起点
// 与 allowPop 门槛（不参与卡片/图标几何）；后续若统一曲线要同时改图标收尾起点与真机验收。
static CGFloat LCOSHomeFadeStartFraction(CGFloat fromScale, CGFloat toScale) {
    if (toScale >= LCOSLaunchTimelineMinCardScale) return 1.0;      // 落点还在最小卡片之上：没有淡出段
    if (fromScale <= LCOSLaunchTimelineMinCardScale + 0.001) return 0.0;  // 起手就已经很小：整段淡出
    CGFloat span = fromScale - toScale;
    if (span < 0.001) return 0.0;
    for (NSInteger i = 0; i <= 100; i++) {
        CGFloat t = (CGFloat)i / 100.0;
        CGFloat scale = fromScale - span * LCOSLaunchTimelineEased(t);
        if (scale <= LCOSLaunchTimelineMinCardScale) return t;
    }
    return 1.0;
}

// 任务视图的 alpha 单独一条 CA 关键帧：前段恒 1，从最小卡片那一档开始淡到 0。
// 不能塞进 UIView 动画块——那会和缩放拆成两条曲线，起手就跟着变透明。
static void LCOSInstallHomeAlphaFade(UIView *task, CGFloat startFraction, CFTimeInterval duration) {
    if (!task) return;
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    CGFloat start = MAX(0.0, MIN(0.98, startFraction));
    if (start <= 0.001) {
        fade.values = @[@1.0, @0.0];
        fade.keyTimes = @[@0.0, @1.0];
    } else {
        fade.values = @[@1.0, @1.0, @0.0];
        fade.keyTimes = @[@0.0, @(start), @1.0];
    }
    fade.duration = duration;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    [task.layer addAnimation:fade forKey:kLCOSHomeFadeKey];
}


// 手势缩放/进度互转（v1.0.199）：与 updateInteractiveProgress 共用同一条两段曲线。
// p∈[0,1]：全屏(1) → 卡片位(LCOSSwitcherCardScale)；p∈[1,1.5]：卡片位 → 最小卡(0.25)。
static CGFloat LCOSGestureScaleForProgress(CGFloat progress, CGFloat cardScale) {
    if (progress <= 1.0) return 1.0 - (1.0 - cardScale) * MAX(0.0, progress);
    return MAX(LCOSLaunchTimelineMinCardScale,
               cardScale + (LCOSLaunchTimelineMinCardScale - cardScale) * MIN(1.0, (progress - 1.0) / 0.5));
}

// 热出场中途被手势接管时，presentation 只给得到当前缩放 S0；这里反解它在两段曲线上
// 对应的进度 p0，之后拖动从 p0 继续，接管那一帧不会跳回"全屏进度 0"。
static CGFloat LCOSGestureProgressForScale(CGFloat scale, CGFloat cardScale) {
    if (scale >= cardScale) {
        CGFloat span = 1.0 - cardScale;
        if (span < 0.001) return 0.0;
        return MAX(0.0, MIN(1.0, (1.0 - scale) / span));
    }
    if (scale > LCOSLaunchTimelineMinCardScale) {
        CGFloat span = cardScale - LCOSLaunchTimelineMinCardScale;
        if (span < 0.001) return 1.0;
        return 1.0 + ((cardScale - scale) / span) * 0.5;
    }
    return 1.5;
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
    // v1.0.199：出场还在跑就起手边缘手势，先按冷/热与是否揭盖移交 appearance：
    //  - 冷未揭盖：任务 alpha=0、卡还在屏上。只记 pending，不写任务/桌面/窗口/几何，
    //    不起手势缩放；仍按住期间揭盖或兜底露出都按正常出场继续，抬手再判。
    //  - 冷已揭盖（0.12s 淡出中）：只结束 appearance 逻辑，不写任务几何/alpha，也不撤
    //    正在淡出的卡（由淡出 completion 按 appearanceCurtainView == curtain 自清理）。
    //  - 热出场：采样 presentation 写回模型当拖动起点、失效回调 token、撤协调器时间轴。
    if (taskOnStage && self.appearanceActive) {
        if (self.appearanceCold) {
            if (!self.appearanceCurtainRevealed) {
                self.coldLaunchSwipePending = YES;
                self.transitionActive = YES;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"%@: cold launch swipe pending arm (unrevealed card) travel=%.0f t=%.3f",
                    self.name, self.travel, CACurrentMediaTime()]];
                return;
            }
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: cold launch swipe handoff (revealed fade) task=%@ t=%.3f",
                self.name, NSStringFromClass(self.activeTask.class), CACurrentMediaTime()]];
            [LCOSLaunchCoordinator invalidateLaunchAnimationWithReason:@"gesture-handoff"];
            [self stopAppearanceFinishProbe];
            [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
            LCOSLaunchProbeEnd(@"gesture-handoff");
            [self resetAppearanceState];
        } else {
            [self handoffHotAppearanceForGesture];
        }
    }
    [self prepareTaskStage];
    if (self.hasActiveTask && !self.taskState) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (no verified task stage)", self.name]];
        [self resetTransition];
        return;
    }
    // 起手就关掉应用所在窗口的交互：手势期间后续触摸事件由 overlay 的识别器接管。
    // 呈现后台前会先恢复成 YES，再由触摸幕统一接管，所以后台收尾记录到的原值
    // 不会是被关掉的状态。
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

// 热出场途中起手边缘手势（v1.0.199）：动画组此刻的 presentation 只给得到中间态，
// 先把 S0/C0/A0 采样写回模型作为拖动起点，再失效回调 token、撤协调器时间轴（含任务层
// 动画组）；之后 armEdgeTransition 会照常 prepareTaskStage（记录规范全屏 taskState）。
- (void)handoffHotAppearanceForGesture {
    UIView *task = self.appearanceTask ?: self.activeTask;
    if (!task) return;
    CALayer *presented = (CALayer *)[task.layer presentationLayer];
    CGFloat s0 = task.transform.a;
    CGPoint c0 = task.center;
    CGFloat a0 = task.alpha;
    if (presented) {
        CGFloat m11 = presented.transform.m11;
        if (isfinite(m11) && m11 > 0.02) s0 = m11;
        CGPoint pos = presented.position;
        if (isfinite(pos.x) && isfinite(pos.y)) c0 = pos;
        CGFloat opacity = presented.opacity;
        if (isfinite(opacity)) a0 = opacity;
    }
    if (!isfinite(s0) || s0 <= 0.02) s0 = 1.0;
    if (s0 > 1.0) s0 = 1.0;
    if (!isfinite(c0.x) || !isfinite(c0.y)) c0 = task.center;
    if (!isfinite(a0)) a0 = 1.0;
    a0 = MAX(0.0, MIN(1.0, a0));
    CGFloat p0 = LCOSGestureProgressForScale(s0, LCOSSwitcherCardScale);
    self.gestureBaseScale = s0;
    self.gestureBaseProgress = p0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"%@: hot appearance handoff to gesture S0=%.4f C0={%.1f,%.1f} A0=%.2f p0=%.3f task=%@ t=%.3f",
        self.name, s0, c0.x, c0.y, a0, p0,
        NSStringFromClass(task.class), CACurrentMediaTime()]];
    // 先失效回调：下面撤动画组时 CA 发出的 finished=NO 只会被 token 丢弃，不会续接/落地。
    [LCOSLaunchCoordinator invalidateLaunchAnimationWithReason:@"gesture-handoff"];
    [self stopAppearanceFinishProbe];
    // 同一 disableActions 事务：模型写回采样值，并撤掉协调器装在任务层上的动画组
    // （含 curtain 时间轴与 observer）。组已 removedOnCompletion=YES，先撤组再写模型
    // 会瞬间跳回全屏终点，所以模型必须和撤组同一事务提交。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        task.transform = CGAffineTransformMakeScale(s0, s0);
        task.center = c0;
        task.alpha = a0;
    }];
    [LCOSLaunchCoordinator cancelLaunchCurtain];
    [CATransaction commit];
    [CATransaction flush];
    [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
    LCOSLaunchProbeEnd(@"gesture-handoff");
    [self resetAppearanceState];
}

- (void)handleEdge:(UIPanGestureRecognizer *)gesture {
    CGPoint point = [gesture locationInView:self.overlay];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.edgeGestureActive = YES;
        self.edgeRejected = NO;
        self.travel = 0;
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
        self.openingSwitcher = NO;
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
        if (self.coldLaunchSwipePending) {
            // 冷启动未揭盖的起手：只记位移，不碰任务/卡/桌面/窗口，也不起 updateInteractiveProgress。
            BOOL rejected = translation.x >= -1 || fabs(translation.y) > fabs(translation.x) * 2.0;
            self.travel = rejected ? 0 : MAX(0, -translation.x);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: cold launch swipe pending travel=%.1f state=changed t=%.3f",
                self.name, self.travel, CACurrentMediaTime()]];
            return;
        }
        if (translation.x >= -1 || fabs(translation.y) > fabs(translation.x) * 2.0) {
            self.travel = 0;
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
            // 这次手势在 Changed 里已经进了后台，抬手只收尾。
            // 以前这里会掉进下面的分支：背景页已经可见，于是把整段位移当成
            // "后台右滑回桌面"，刚打开的后台被同一根手指关掉。
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: edge gesture consumed (background presented mid-gesture)", self.name]];
            [self resetTransition];
            return;
        }
        if (self.coldLaunchSwipePending) {
            // 冷启动未揭盖时起手的手势单独收尾（v1.0.199）：
            //  - 仍冷未揭盖且判回桌面 → returnHome（内部 abort 不露任务、不播 shrink）；
            //  - 已揭盖/落地/兜底露出且判回桌面 → returnHome（无 taskState 也隐藏任务）；
            //  - 其余只 resetTransition，启动按原路径继续。
            // 绝不走 finishTransitionHome:NO：那会把 alpha=0 的任务弹成全屏或写坏几何。
            BOOL stillPending = self.appearanceActive && self.appearanceCold && !self.appearanceCurtainRevealed;
            BOOL revealed = self.appearanceCurtainRevealed;
            BOOL active = self.appearanceActive;
            BOOL ended = gesture.state == UIGestureRecognizerStateEnded;
            CGFloat velocity = [gesture velocityInView:self.overlay].x;
            CGFloat distance = MAX(48.0, self.overlay.bounds.size.width * 0.24);
            CGFloat progress = self.travel / distance;
            CGFloat cardScale = LCOSSwitcherCardScale;
            CGFloat appliedScale = LCOSGestureScaleForProgress(progress, cardScale);
            CGFloat band = (1.0 - cardScale) * 0.5;
            BOOL fast = self.travel > 24 && velocity < -120;
            BOOL home = ended && !self.launchingBackground && (fast || appliedScale < cardScale - band);
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"%@: cold launch swipe ended state=%ld stillPending=%d revealed=%d active=%d travel=%.0f home=%d velocity=%.0f t=%.3f",
                self.name, (long)gesture.state, stillPending ? 1 : 0, revealed ? 1 : 0,
                active ? 1 : 0, self.travel, home ? 1 : 0, velocity, CACurrentMediaTime()]];
            if (home) {
                [self returnHome];
            } else {
                [self resetTransition];
            }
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
        CGFloat velocity = [gesture velocityInView:self.overlay].x;
        BOOL ended = gesture.state == UIGestureRecognizerStateEnded;
        // 松手结果只看缩放到哪一档（p＝0 全屏，1＝卡片位，1.5＝最小卡）：
        // 卡片位上下各半个档 → 进后台；缩过卡片位再半个档 → 回桌面。
        // v1.0.199：进度从手势基线（热出场接管为 p0，正常起手为 0）续算，appliedScale
        // 与 updateInteractiveProgress 用同一条曲线，并且不超过接管瞬间的 S0。
        CGFloat progress = self.gestureBaseProgress + [self interactiveProgress];
        CGFloat cardScale = LCOSSwitcherCardScale;
        CGFloat appliedScale = LCOSGestureScaleForProgress(progress, cardScale);
        if (appliedScale > self.gestureBaseScale) appliedScale = self.gestureBaseScale;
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
    // 跟手缩放：进度 = 手势基线 + 位移。热出场中途接管时基线为反解出来的 p0，
    // 正常起手为 0；p=1 正好缩到卡片位，继续往下拖到 p=1.5 缩到最小卡片（0.25）。
    CGFloat progress = self.gestureBaseProgress + [self interactiveProgress];
    CGFloat cardScale = LCOSSwitcherCardScale;
    CGFloat scale = LCOSGestureScaleForProgress(progress, cardScale);
    // 热出场中途接管：拖动只许继续缩小，不能比接管那一帧的 S0 更大。
    if (scale > self.gestureBaseScale) scale = self.gestureBaseScale;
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
        CGPoint originalCenter = self.taskState ? [self.taskState[@"center"] CGPointValue] : self.activeTask.center;
        CGFloat originalAlpha = self.taskState ? [self.taskState[@"alpha"] doubleValue] : 1;
        CGFloat originalRadius = self.taskState ? [self.taskState[@"radius"] doubleValue] : 0;
        // v1.0.199：取消回应用同时写 transform/center/alpha/圆角；center 回 taskState 里
        // 记录的规范全屏中心（prepareTaskStage 不再记接管瞬间的 S0/C0/A0）。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: edge cancel return to app center={%.1f,%.1f} transform=%.3f alpha=%.2f t=%.3f",
            self.name, originalCenter.x, originalCenter.y, original.a, originalAlpha, CACurrentMediaTime()]];
        [self.activeTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
        [UIView animateWithDuration:0.20 animations:^{
            self.activeTask.transform = original;
            self.activeTask.center = originalCenter;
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
    // 应用直接回桌面：桌面从 0.93 长回 100%，和卡片、背景模糊同一条 0.28 秒曲线。
    // 桌面先显示出来（仍在任务层之下），淡出过程中才看得到它在放大。
    // 原生界面（fromLCOS=NO）回的是 LiveContainer，不属于桌面页这一套。
    // 桌面页此刻的比例：fromLCOS 分支下面先无动画归到 0.93、再动画到 1.0；必须在起播
    // 动画之前读，updatePageScale: 会把模型值立刻写成 1.0（presentation 仍在起点）。
    CGFloat pageScale = 1.0;
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] showDesktopBehindBackground];
        [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:NO duration:0];
        pageScale = LCOSCore.sharedInstance.launcherView.pageScale;
        if (pageScale < 0.5) pageScale = 1.0;
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:kLCOSHomeTotalDuration];
        // 模糊必须和收缩同一条曲线退掉。以前它只在收尾的 -resetTransition 里才归 0，
        // 也就是卡片已经落到图标之后才「解模糊」——真机上看到的就是
        // 「卡到图标还在 缩放模糊3，然后桌面才出来」。
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:kLCOSHomeTotalDuration];
    }
    // 结构式层级：桌面就在任务层下面，任务缩小、淡出时露出的是桌面页本身。
    // 从当前缩放继续缩，不能先弹回 1.0 再缩（那会先放大一下）。
    CGFloat currentScale = self.activeTask.transform.a;
    // 应用回桌面：它在当前页有图标就缩回图标位置，没有就维持原来的中心收缩。
    LCOSLauncherView *launcher = LCOSCore.sharedInstance.launcherView;
    // 先复位上一轮可能还在播的图标收缩/回弹，保证下面取到的图标本体矩形是静止几何。
    [launcher resetHomeIconAnimations];
    CGRect homeIcon = CGRectZero;
    LCOSAppModel *homeModel = nil;
    if (self.fromLCOS && self.activeTask) {
        homeModel = [self.tasks appModelForTask:self.activeTask];
        UIView *taskWindow = self.activeTask.window;
        if (homeModel.bundleIdentifier.length && taskWindow && launcher) {
            CGRect iconInWindow = [launcher iconFrameForAppModel:homeModel onCurrentPageInView:taskWindow];
            if (!CGRectIsEmpty(iconInWindow)) {
                homeIcon = [self.activeTask.superview convertRect:iconInWindow fromView:taskWindow];
            }
        }
    }
    // 桌面随后会从 0.93 长回 100%：图标最终的位置要按 100% 反算，卡片才落在
    // 桌面图标真正会停的地方，而不是 0.93 那一帧的位置。
    CGPoint pageCenter = CGPointMake(CGRectGetMidX(self.overlay.bounds), CGRectGetMidY(self.overlay.bounds));
    CGRect finalIcon = LCOSRectMappedToFullPage(homeIcon, pageCenter, pageScale);
    CGFloat homeIconScale = (CGRectIsEmpty(finalIcon) || self.activeTask.bounds.size.width < 1)
        ? 0.0 : finalIcon.size.width / self.activeTask.bounds.size.width;
    BOOL iconShrink = homeIconScale >= 0.05 && homeIconScale <= 0.6;
    if (iconShrink) {
        CGPoint iconCenter = CGPointMake(CGRectGetMidX(finalIcon), CGRectGetMidY(finalIcon));
        // 任务落点 = 0.94 倍图标；图标本体的落点是它自己的 0.94（不是任务/图标尺寸比）。
        CGFloat taskLandingScale = homeIconScale * kLCOSHomeLandingScale;
        CGFloat iconLandingScale = kLCOSHomeLandingScale;
        CGFloat shrinkStartFraction = LCOSHomeFadeStartFraction(currentScale, taskLandingScale);
        // 开头 0–0.04 秒的远边放大只能在卡片完全盖住放大后的图标时做，不能让人看见：
        // 1) 淡出起点不早于 0.04 秒（卡片还不透明）；2) 这 0.04 秒内卡片始终完整包住放大后的图标。
        BOOL allowPop = shrinkStartFraction * kLCOSHomeTotalDuration >= LCOSHomeIconPopDuration;
        if (allowPop) {
            allowPop = LCOSHomeIconPopHiddenByCard(finalIcon, pageScale, pageCenter,
                                                   self.activeTask.bounds.size,
                                                   currentScale, self.activeTask.center, iconCenter,
                                                   taskLandingScale, kLCOSHomeTotalDuration,
                                                   LCOSHomeIconPopDuration);
        }
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOSShell: home shrink icon=%@ scale=%.3f landing=%.3f from=%.3f pageScale=%.3f pop=%d model=%d t=%.3f",
            NSStringFromCGRect(finalIcon), homeIconScale, taskLandingScale, currentScale, pageScale,
            allowPop ? 1 : 0, homeModel ? 1 : 0, CACurrentMediaTime()]];
        // v1.0.182 的"图标副本卡"和 v1.0.185 的两段拆法都已删掉：一份图标、
        // 一张任务、一条曲线，落地那一帧卡和图标重合。
        [self.activeTask.layer removeAllAnimations];
        // v1.0.201：任务视图底色由结构式全屏唯一清空，这里不再临时清
        //（以前只有走到本分支才透明，没进过后台时四角仍露宿主黑方角）。
        // 这段是我们自己在缩任务视图：原生回弹看门狗必须让路，收尾时再放开。
        [[LCOSVirtualWindowCoordinator shared] beginHostTransformHold];
        // 图标本体只挂一条 settle 关键帧：淡出中段开始缩、0.10 秒到 0.94、0.13 秒回弹到 1.0；
        // 收尾跨过 t=0.28 的任务落地继续播，新一次打开/隐藏桌面由复位入口撤掉。
        [launcher playHomeSettleForAppModel:homeModel
                               landingScale:iconLandingScale
                          fadeStartFraction:shrinkStartFraction
                               cardDuration:kLCOSHomeTotalDuration
                                   allowPop:allowPop];
        UIView *fadingTask = self.activeTask;
        [UIView animateWithDuration:kLCOSHomeTotalDuration delay:0
                            options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            fadingTask.transform = CGAffineTransformMakeScale(taskLandingScale, taskLandingScale);
            fadingTask.center = iconCenter;
            self.navigationBar.alpha = 0;
        } completion:^(BOOL finished) {
            // 先把模型层归零、再撤关键帧：反过来的话会露出一帧 alpha 1。
            [UIView performWithoutAnimation:^{ fadingTask.alpha = 0.0; }];
            [fadingTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
            [[LCOSVirtualWindowCoordinator shared] endHostTransformHold];
            [self returnHome];
            // 图标的上一条 settle 收尾仍挂在图标层上继续播到 1.0，不在这里另起回弹。
        }];
        // alpha 单独一条关键帧：实心缩到最小卡片那一档才开始淡，落地那一帧正好 0。
        LCOSInstallHomeAlphaFade(fadingTask, shrinkStartFraction, kLCOSHomeTotalDuration);
        return;
    }
    // 没有图标可落（当前页没有这个应用）：落点仍是屏幕中心，但缩放曲线、时长、
    // 透明度与有图标路径完全一致（v1.0.200）；只是没有图标回弹。
    CGFloat iconSide = [LCOSLayout value:@"iconSize"];
    CGFloat taskWidth = self.activeTask.bounds.size.width;
    CGFloat endScale = taskWidth > 1.0
        ? MAX(0.05, iconSide / taskWidth * kLCOSHomeLandingScale)
        : currentScale * 0.86;
    if (currentScale > 0.0) endScale = MIN(endScale, currentScale);
    CGPoint center = CGPointMake(CGRectGetMidX(self.overlay.bounds), CGRectGetMidY(self.overlay.bounds));
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOSShell: home shrink center scale=%.3f from=%.3f iconSide=%.1f center={%.1f,%.1f} t=%.3f",
        endScale, currentScale, iconSide, center.x, center.y, CACurrentMediaTime()]];
    [self.activeTask.layer removeAllAnimations];
    [[LCOSVirtualWindowCoordinator shared] beginHostTransformHold];
    UIView *fadingTask = self.activeTask;
    [UIView animateWithDuration:kLCOSHomeTotalDuration delay:0
                        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        fadingTask.transform = CGAffineTransformMakeScale(endScale, endScale);
        fadingTask.center = center;
        self.navigationBar.alpha = 0;
    } completion:^(BOOL finished) {
        // 先把模型层归零、再撤关键帧：反过来的话会露出一帧 alpha 1。
        [UIView performWithoutAnimation:^{ fadingTask.alpha = 0.0; }];
        [fadingTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
        [[LCOSVirtualWindowCoordinator shared] endHostTransformHold];
        [self returnHome];
    }];
    // alpha 单独一条关键帧：与有图标路径同一条起点规则，落地那一帧正好 0。
    LCOSInstallHomeAlphaFade(fadingTask, LCOSHomeFadeStartFraction(currentScale, endScale), kLCOSHomeTotalDuration);
}

@end
