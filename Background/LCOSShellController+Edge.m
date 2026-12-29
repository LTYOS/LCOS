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
#import "LCOSGrid.h"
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

// 回桌面 = 起播反向，**一条**曲线，总 0.28 秒（任务缩放/桌面页/模糊/alpha 曲线不变）：
//
//   t=0     卡片全屏（或手势当前缩放）、桌面页 0.93、模糊 1；真实桌面图标本体同时缩放到
//           卡片当前几何（中心=卡片中心、宽度=卡片宽度），被不透明卡片完全盖住
//   0–0.28s 图标本体按采样关键帧逐帧跟随卡片缩放/位移，同时补偿桌面页 0.93→1.0 的 easeOut：
//           每帧视觉中心=卡片中心、视觉宽度=卡片宽度；名称标签不缩放并压在图标本体层下
//   t≈0.08s 图标方块完整落在桌面页可见矩形内的时刻，卡片 alpha 从 1 线性淡出（不再等缩到最小卡片）
//   t=0.28s 卡片落到 0.94 倍图标位、alpha 0，桌面页 1.0、模糊 0；图标在目标位置 0.94
//   t=0.28–0.41s 图标 0.13 秒 easeOut 从 0.94 回弹到 1.0；名称标签/阴影在 0.28s 恢复，
//           图标临时抬升的 z-order 在 0.41s 恢复
//
// v1.0.185 的两段 UIView 与 v1.0.203 的 settle 关键帧（预放大/远边锚定/allowPop）都已删掉：
// v1.0.204 起图标始终跟随卡片，卡片淡出起点由图标不再被桌面页裁切决定；找不到当前页图标
// 仍走无图标路径（中心收敛、不回弹）。
static NSString *const kLCOSHomeFadeKey = @"lcos.home.fade";
static const CGFloat kLCOSHomeLandingScale = 0.94;

// 回桌面总时长：桌面页缩放、背景模糊、卡片落地与图标跟飞都用这同一个时长；
// 图标回弹跨过落地再走 0.13 秒。
static const CFTimeInterval kLCOSHomeTotalDuration = 0.28;
static const CFTimeInterval kLCOSHomeIconBounceDuration = 0.13;

// 图标跟飞关键帧采样数：0.28 秒切成 96 段（约 2.9ms/段），
// 自检时用段中点核对卡片解析轨迹与采样插值重建后的图标视觉中心/宽度误差。
static const NSInteger kLCOSHomeFollowSampleCount = 96;
// 图标方块完整落在桌面页可见矩形内的判定容差（pt）。
static const CGFloat kLCOSHomeContainTolerance = 0.25;

typedef struct {
    CGFloat x1;
    CGFloat y1;
    CGFloat x2;
    CGFloat y2;
} LCOSBezierEase;

// 从 CAMediaTimingFunction 取 cubic-bezier 控制点（UIView 的 easeInOut / easeOut 实际走的曲线）。
static LCOSBezierEase LCOSBezierEaseFromTimingFunction(CAMediaTimingFunction *function) {
    LCOSBezierEase ease = { 0.0, 0.0, 1.0, 1.0 };
    if (!function) return ease;
    float p1[2] = { 0.0f, 0.0f };
    float p2[2] = { 1.0f, 1.0f };
    [function getControlPointAtIndex:1 values:p1];
    [function getControlPointAtIndex:2 values:p2];
    ease.x1 = p1[0];
    ease.y1 = p1[1];
    ease.x2 = p2[0];
    ease.y2 = p2[1];
    return ease;
}

// 给定归一化时间 t，按 cubic-bezier(x1,y1,x2,y2) 求进度：先二分 x(s)=t，再算 y(s)。
static CGFloat LCOSBezierValue(LCOSBezierEase ease, CGFloat t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    CGFloat lo = 0.0;
    CGFloat hi = 1.0;
    for (NSInteger i = 0; i < 40; i++) {
        CGFloat mid = (lo + hi) * 0.5;
        CGFloat u = 1.0 - mid;
        CGFloat x = 3.0 * u * u * mid * ease.x1 + 3.0 * u * mid * mid * ease.x2 + mid * mid * mid;
        if (x < t) lo = mid; else hi = mid;
    }
    CGFloat s = (lo + hi) * 0.5;
    CGFloat u = 1.0 - s;
    return 3.0 * u * u * s * ease.y1 + 3.0 * u * s * s * ease.y2 + s * s * s;
}

// 回桌面某一帧的图标视觉状态：卡片解析轨迹 + 桌面页缩放 p 下图标本体需要的 CA transform
// （tile.layer.transform = [a, 0, 0, a, tx, ty]，挂在图标本体的中心上）。
typedef struct {
    CGFloat cardScale;
    CGPoint cardCenter;
    CGFloat cardWidth;
    CGFloat pageScale;
    CGFloat iconScale;
    CGFloat tx;
    CGFloat ty;
} LCOSHomeFollowVisual;

static CATransform3D LCOSHomeFollowTransform(LCOSHomeFollowVisual visual) {
    CATransform3D t = CATransform3DIdentity;
    t.m11 = visual.iconScale;
    t.m22 = visual.iconScale;
    t.m41 = visual.tx;
    t.m42 = visual.ty;
    return t;
}

// u∈[0,1] 是 0.28 秒落地段的归一化时间：
// - 卡片走 UIView easeInOut：scale 从 startScale 到 taskLandingScale，center 从 startCenter 到图标中心；
// - 桌面页走 easeOut：p 从 pageScale 到 1.0；
// - 图标本体在 pageContainer 坐标里用 transform 缩放 a、平移 tx/ty，
//   使页缩放 p 之后的视觉中心=cardCenter、视觉宽度=cardWidth。
static LCOSHomeFollowVisual LCOSHomeFollowVisualAt(CGFloat u,
                                                    CGRect finalIcon,
                                                    CGPoint startCenter,
                                                    CGFloat startScale,
                                                    CGFloat pageScale,
                                                    CGPoint pageCenter,
                                                    CGSize taskBoundsSize,
                                                    CGFloat taskLandingScale,
                                                    LCOSBezierEase cardEase,
                                                    LCOSBezierEase pageEase) {
    CGFloat clamped = MAX(0.0, MIN(1.0, u));
    CGFloat cardProgress = LCOSBezierValue(cardEase, clamped);
    CGFloat pageProgress = LCOSBezierValue(pageEase, clamped);
    CGPoint iconCenter = CGPointMake(CGRectGetMidX(finalIcon), CGRectGetMidY(finalIcon));
    CGFloat iconSide = MAX(1.0, finalIcon.size.width);
    LCOSHomeFollowVisual visual;
    visual.cardScale = startScale + (taskLandingScale - startScale) * cardProgress;
    visual.cardCenter = CGPointMake(startCenter.x + (iconCenter.x - startCenter.x) * cardProgress,
                                    startCenter.y + (iconCenter.y - startCenter.y) * cardProgress);
    visual.cardWidth = taskBoundsSize.width * visual.cardScale;
    visual.pageScale = MAX(0.01, pageScale + (1.0 - pageScale) * pageProgress);
    visual.iconScale = visual.cardWidth / (visual.pageScale * iconSide);
    visual.tx = (visual.cardCenter.x - pageCenter.x) / visual.pageScale - (iconCenter.x - pageCenter.x);
    visual.ty = (visual.cardCenter.y - pageCenter.y) / visual.pageScale - (iconCenter.y - pageCenter.y);
    return visual;
}

// 生成图标跟飞的 CA 关键帧：
// - 0.28 秒内 96 段跟飞采样（每段 linear）+ 终点 identity（0.13 秒 easeOut 回弹 0.94→1.0）；
// - 同时算出卡片淡出起点（图标方块首次完整落在桌面页可见矩形内的 u，未满足取 0.98）；
// - 同时用段中点核对解析轨迹与采样插值重建的图标视觉中心/宽度，输出最大误差（判据日志用）。
static CAKeyframeAnimation *LCOSBuildHomeFollowAnimation(CGRect finalIcon,
                                                         CGPoint startCenter,
                                                         CGFloat startScale,
                                                         CGFloat pageScale,
                                                         CGPoint pageCenter,
                                                         CGSize taskBoundsSize,
                                                         CGFloat taskLandingScale,
                                                         CGRect clipFull,
                                                         CFTimeInterval *outFadeStartFraction,
                                                         CGFloat *outMaxCenterError,
                                                         CGFloat *outMaxWidthError) {
    if (CGRectIsEmpty(finalIcon) || taskBoundsSize.width < 1.0 || taskBoundsSize.height < 1.0) return nil;
    if (outFadeStartFraction) *outFadeStartFraction = 0.98;
    if (outMaxCenterError) *outMaxCenterError = 0.0;
    if (outMaxWidthError) *outMaxWidthError = 0.0;

    CAMediaTimingFunction *inOutFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    CAMediaTimingFunction *outFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    LCOSBezierEase cardEase = LCOSBezierEaseFromTimingFunction(inOutFunction);
    LCOSBezierEase pageEase = LCOSBezierEaseFromTimingFunction(outFunction);
    NSInteger sampleCount = MAX(2, kLCOSHomeFollowSampleCount);
    CFTimeInterval totalDuration = kLCOSHomeTotalDuration + kLCOSHomeIconBounceDuration;

    NSMutableArray *values = [NSMutableArray arrayWithCapacity:(NSUInteger)sampleCount + 2];
    NSMutableArray *keyTimes = [NSMutableArray arrayWithCapacity:(NSUInteger)sampleCount + 2];
    NSMutableArray *timingFunctions = [NSMutableArray arrayWithCapacity:(NSUInteger)sampleCount + 1];
    CAMediaTimingFunction *linear = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    for (NSInteger i = 0; i <= sampleCount; i++) {
        CGFloat u = (CGFloat)i / (CGFloat)sampleCount;
        LCOSHomeFollowVisual visual = LCOSHomeFollowVisualAt(u, finalIcon, startCenter, startScale,
                                                              pageScale, pageCenter, taskBoundsSize,
                                                              taskLandingScale, cardEase, pageEase);
        [values addObject:[NSValue valueWithCATransform3D:LCOSHomeFollowTransform(visual)]];
        [keyTimes addObject:@((u * kLCOSHomeTotalDuration) / totalDuration)];
    }
    // 落地后回弹：从 0.94（u=1 的采样值）easeOut 到 identity。
    [values addObject:[NSValue valueWithCATransform3D:CATransform3DIdentity]];
    [keyTimes addObject:@1.0];
    for (NSInteger i = 0; i < sampleCount; i++) [timingFunctions addObject:linear];
    [timingFunctions addObject:outFunction];

    // 淡出起点：卡片不透明期间，图标视觉方块首次完整落在桌面页可见矩形内（含容差）的时刻。
    // 未满足时取 0.98（安装 alpha 关键帧时会再 clamp 到 0.98，卡片最后 2% 才淡）。
    CGFloat fadeStart = 0.98;
    if (!CGRectIsEmpty(clipFull)) {
        const NSInteger steps = 2000;
        for (NSInteger i = 0; i <= steps; i++) {
            CGFloat u = (CGFloat)i / (CGFloat)steps;
            LCOSHomeFollowVisual visual = LCOSHomeFollowVisualAt(u, finalIcon, startCenter, startScale,
                                                                  pageScale, pageCenter, taskBoundsSize,
                                                                  taskLandingScale, cardEase, pageEase);
            CGRect iconSquare = CGRectMake(visual.cardCenter.x - visual.cardWidth / 2.0,
                                           visual.cardCenter.y - visual.cardWidth / 2.0,
                                           visual.cardWidth, visual.cardWidth);
            CGRect clip = LCOSRectScaledAboutCenter(clipFull, pageCenter, visual.pageScale);
            if (CGRectGetMinX(iconSquare) >= CGRectGetMinX(clip) - kLCOSHomeContainTolerance &&
                CGRectGetMaxX(iconSquare) <= CGRectGetMaxX(clip) + kLCOSHomeContainTolerance &&
                CGRectGetMinY(iconSquare) >= CGRectGetMinY(clip) - kLCOSHomeContainTolerance &&
                CGRectGetMaxY(iconSquare) <= CGRectGetMaxY(clip) + kLCOSHomeContainTolerance) {
                fadeStart = u;
                break;
            }
        }
    }
    if (outFadeStartFraction) *outFadeStartFraction = fadeStart;

    // 采样自检：每段中点用相邻两个 transform 线性插值（CA 对 scale+translation 的插值等价于此）
    // 重建图标视觉中心/宽度，与解析卡片轨迹比较。
    CGPoint iconCenter = CGPointMake(CGRectGetMidX(finalIcon), CGRectGetMidY(finalIcon));
    CGFloat iconSide = MAX(1.0, finalIcon.size.width);
    CGFloat maxCenterError = 0.0;
    CGFloat maxWidthError = 0.0;
    for (NSInteger i = 0; i < sampleCount; i++) {
        CGFloat u0 = (CGFloat)i / (CGFloat)sampleCount;
        CGFloat u1 = (CGFloat)(i + 1) / (CGFloat)sampleCount;
        CGFloat um = (u0 + u1) * 0.5;
        LCOSHomeFollowVisual v0 = LCOSHomeFollowVisualAt(u0, finalIcon, startCenter, startScale,
                                                          pageScale, pageCenter, taskBoundsSize,
                                                          taskLandingScale, cardEase, pageEase);
        LCOSHomeFollowVisual v1 = LCOSHomeFollowVisualAt(u1, finalIcon, startCenter, startScale,
                                                          pageScale, pageCenter, taskBoundsSize,
                                                          taskLandingScale, cardEase, pageEase);
        LCOSHomeFollowVisual vm = LCOSHomeFollowVisualAt(um, finalIcon, startCenter, startScale,
                                                          pageScale, pageCenter, taskBoundsSize,
                                                          taskLandingScale, cardEase, pageEase);
        CGFloat a = (v0.iconScale + v1.iconScale) * 0.5;
        CGFloat tx = (v0.tx + v1.tx) * 0.5;
        CGFloat ty = (v0.ty + v1.ty) * 0.5;
        CGPoint visualCenter = CGPointMake(pageCenter.x + vm.pageScale * ((iconCenter.x + tx) - pageCenter.x),
                                           pageCenter.y + vm.pageScale * ((iconCenter.y + ty) - pageCenter.y));
        CGFloat visualWidth = vm.pageScale * a * iconSide;
        CGFloat centerError = hypot(visualCenter.x - vm.cardCenter.x, visualCenter.y - vm.cardCenter.y);
        CGFloat widthError = fabs(visualWidth - vm.cardWidth);
        if (centerError > maxCenterError) maxCenterError = centerError;
        if (widthError > maxWidthError) maxWidthError = widthError;
    }
    if (outMaxCenterError) *outMaxCenterError = maxCenterError;
    if (outMaxWidthError) *outMaxWidthError = maxWidthError;

    CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    animation.values = values;
    animation.keyTimes = keyTimes;
    animation.timingFunctions = timingFunctions;
    animation.duration = totalDuration;
    animation.fillMode = kCAFillModeBoth;
    animation.removedOnCompletion = YES;
    return animation;
}

// 无图标路径的淡出起点：按 easeInOutCubic（LCOSLaunchTimelineEased）扫行程找"缩到最小卡片"的瞬间。
// 注意 UIView 实际走的是 bezier easeInOut（kCAMediaTimingFunctionEaseInEaseOut），两者并不同曲线：
// 真实淡出起点时卡片 scale≈0.279–0.307，不是 0.25。本版不改算法，这个近似值只用于无图标路径的
// alpha 淡出起点（不参与卡片/图标几何）；有图标路径的淡出起点由图标不再被桌面页裁切的时刻算出。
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
            // v1.0.204：离开全屏、几何要被手势缩成卡片之前，先确认客窗口圆角是显示安全半径（系统回报值 − 2，本机 60）
            // （有上限地等回执；normal 路径在起播时就是安全半径，这里兜底重写一次）。
            [self requestGuestCornerRadius:LCOSDisplayCornerRadius() forTask:self.activeTask
                                    reason:@"edge-begin-revealed" timeout:0.06 duration:0.0 delay:0.0
                                      curve:LCOSCornerAnimationCurveLinear];
            [LCOSLaunchCoordinator invalidateLaunchAnimationWithReason:@"gesture-handoff"];
            [self stopAppearanceFinishProbe];
            [LCOSVirtualWindowCoordinator shared].appearanceZoomActive = NO;
            LCOSLaunchProbeEnd(@"gesture-handoff");
            [self resetAppearanceState];
        } else {
            // v1.0.204：热出场中途接管：先把圆角确认在显示安全半径（本机 60；等回执，有上限），再采样移交。
            [self requestGuestCornerRadius:LCOSDisplayCornerRadius() forTask:self.activeTask
                                    reason:@"edge-begin-hot" timeout:0.06 duration:0.0 delay:0.0
                                      curve:LCOSCornerAnimationCurveLinear];
            [self handoffHotAppearanceForGesture];
        }
    } else if (taskOnStage) {
        // v1.0.204：全屏落定后客窗口圆角是 0；任何边缘手势把应用缩成卡片之前，
        // 必须在几何变化前写回显示安全半径（系统回报值 − 2，本机 60）并等客进程回执（有上限，超时记录后继续）。
        [self requestGuestCornerRadius:LCOSDisplayCornerRadius() forTask:self.activeTask
                                reason:@"edge-begin" timeout:0.06 duration:0.0 delay:0.0
                                  curve:LCOSCornerAnimationCurveLinear];
    }
    [self prepareTaskStage];
    if (self.hasActiveTask && !self.taskState) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"%@: edge begin rejected (no verified task stage)", self.name]];
        // 起手前为过渡预写的安全半径不能留在还在全屏的应用上：撤销回全屏契约的 0。
        [self requestGuestCornerRadius:0.0 forTask:self.activeTask
                                reason:@"edge-rejected" timeout:0.04 duration:0.0 delay:0.0
                                  curve:LCOSCornerAnimationCurveLinear];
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
    // 圆角由 LCOS 单一期望值统一决定（卡片/过渡/手势期为显示安全半径，系统回报值 − 2，
    // 本机 60；全屏终态为 0，见 requestGuestCornerRadius:），客窗口 layer 与 scene settings
    // 两处同步写；屏幕上看到的是 60 × 当前缩放。宿主任务层不裁切（masksToBounds=NO）。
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
        // v1.0.208：手势取消＝弹回全屏 0.20s，最后 0.12s（delay 0.08s）客窗口圆角
        // 从显示安全半径连续收到 0，落地立即归零回执并复核 scene settings，不再等 0.5s。
        // v1.0.199：取消回应用同时写 transform/center/alpha；center 回 taskState 里
        // 记录的规范全屏中心（prepareTaskStage 不再记接管瞬间的 S0/C0/A0）。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"%@: edge cancel return to app center={%.1f,%.1f} transform=%.3f alpha=%.2f t=%.3f",
            self.name, originalCenter.x, originalCenter.y, original.a, originalAlpha, CACurrentMediaTime()]];
        [self.activeTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
        UIView *returningTask = self.activeTask;
        [self requestGuestCornerRadius:0.0 forTask:returningTask reason:@"edge-cancel"
                               timeout:0.0 duration:0.12 delay:0.08 curve:LCOSCornerAnimationCurveEaseInOut];
        [UIView animateWithDuration:0.20 animations:^{
            self.activeTask.transform = original;
            self.activeTask.center = originalCenter;
            self.activeTask.alpha = originalAlpha;
            self.activeTask.layer.cornerRadius = 0;
            self.navigationBar.transform = CGAffineTransformIdentity;
        } completion:^(BOOL finished) {
            [self cancelTransition];
            // v1.0.208：回弹完成（全屏落定）立即发归零请求，等回执并复核 scene settings。
            [self requestGuestCornerRadius:0.0 forTask:returningTask reason:@"edge-cancel"
                                   timeout:0.04 duration:0.0 delay:0.0 curve:LCOSCornerAnimationCurveLinear];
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
    LCOSLauncherView *launcher = LCOSCore.sharedInstance.launcherView;
    UIView *activeTask = self.activeTask;
    // 先复位上一轮可能还在播的启动图标跟飞（v1.0.205）+ 回桌面跟飞/回弹，
    // 保证下面取到的图标本体矩形是静止几何；无回桌面跟飞分支也不会留残影。
    [LCOSLaunchCoordinator resetLaunchIconFollowWithReason:@"home-follow"];
    [launcher resetHomeIconAnimations];

    // 桌面页此刻的比例：先无动画归到 0.93；图标与桌面裁切矩形都在页面动画起播前读，
    // 不能等 updatePageScale: 把模型值写成 1.0 之后再取。页面随后在同一轮提交里长回 1.0。
    CGFloat pageScale = 1.0;
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] showDesktopBehindBackground];
        [[LCOSCore sharedInstance] setDesktopPageScale:LCOSDesktopPageScale animated:NO duration:0];
        pageScale = LCOSCore.sharedInstance.launcherView.pageScale;
        if (pageScale < 0.5) pageScale = 1.0;
    }
    // 结构式层级：桌面就在任务层下面，任务缩小、淡出时露出的是桌面页本身。
    // 从当前缩放继续缩，不能先弹回 1.0 再缩（那会先放大一下）。
    CGFloat currentScale = activeTask ? activeTask.transform.a : 1.0;
    CGPoint pageCenter = CGPointMake(CGRectGetMidX(self.overlay.bounds), CGRectGetMidY(self.overlay.bounds));

    // 应用回桌面：它在当前页有图标就由真实桌面图标跟飞回图标位，没有就维持原来的中心收缩。
    CGRect homeIcon = CGRectZero;
    LCOSAppModel *homeModel = nil;
    if (self.fromLCOS && activeTask) {
        homeModel = [self.tasks appModelForTask:activeTask];
        UIView *taskWindow = activeTask.window;
        if (homeModel.bundleIdentifier.length && taskWindow && launcher) {
            CGRect iconInWindow = [launcher iconFrameForAppModel:homeModel onCurrentPageInView:taskWindow];
            if (!CGRectIsEmpty(iconInWindow)) {
                homeIcon = [activeTask.superview convertRect:iconInWindow fromView:taskWindow];
            }
        }
    }
    // 桌面随后会从 0.93 长回 100%：图标最终的位置要按 100% 反算，卡片才落在
    // 桌面图标真正会停的地方，而不是 0.93 那一帧的位置。
    CGRect finalIcon = LCOSRectMappedToFullPage(homeIcon, pageCenter, pageScale);
    CGFloat homeIconScale = (CGRectIsEmpty(finalIcon) || !activeTask || activeTask.bounds.size.width < 1)
        ? 0.0 : finalIcon.size.width / activeTask.bounds.size.width;
    BOOL iconShrink = homeIconScale >= 0.05 && homeIconScale <= 0.6;

    // 有图标可落：先按卡片/页面真实轨迹生成图标跟飞关键帧（含淡出起点与采样误差自检）。
    // 构造只读几何、不启动任何动画，必须在页面动画起播前完成。
    CAKeyframeAnimation *followAnimation = nil;
    CGFloat followFadeStart = 0.0;
    CGFloat followMaxCenterError = 0.0;
    CGFloat followMaxWidthError = 0.0;
    CGFloat taskLandingScale = 0.0;
    CGPoint followIconCenter = CGPointZero;
    if (iconShrink && activeTask) {
        followIconCenter = CGPointMake(CGRectGetMidX(finalIcon), CGRectGetMidY(finalIcon));
        // 任务落点 = 0.94 倍图标；图标本体的落点是它自己的 0.94（与卡片同宽同中心）。
        taskLandingScale = homeIconScale * kLCOSHomeLandingScale;
        // 桌面可见区（桌面网格裁切矩形）反算回 100% 满页：网格在页面容器里，此刻模型比例
        // 仍是起手 pageScale，读出来的矩形就是 0.93 视觉坐标，用同一个映射反算。
        CGRect clipFull = self.overlay.bounds;
        UIView *taskWindow = activeTask.window;
        if (launcher.grid && taskWindow) {
            CGRect clipInWindow = [activeTask.superview convertRect:[launcher.grid convertRect:launcher.grid.bounds toView:taskWindow]
                                                           fromView:taskWindow];
            CGRect mappedClip = LCOSRectMappedToFullPage(clipInWindow, pageCenter, pageScale);
            if (!CGRectIsEmpty(mappedClip)) clipFull = mappedClip;
        }
        followAnimation = LCOSBuildHomeFollowAnimation(finalIcon, activeTask.center, currentScale,
                                                       pageScale, pageCenter, activeTask.bounds.size,
                                                       taskLandingScale, clipFull,
                                                       &followFadeStart, &followMaxCenterError, &followMaxWidthError);
    }

    // 页面缩放与模糊必须和卡片收缩同一条曲线退掉（同一轮提交，动画起点一致）。
    if (self.fromLCOS) {
        [[LCOSCore sharedInstance] setDesktopPageScale:1.0 animated:YES duration:kLCOSHomeTotalDuration];
        [[LCOSCore sharedInstance] setDesktopBackdropBlurProgress:0 animated:YES duration:kLCOSHomeTotalDuration];
    }

    if (followAnimation && activeTask && launcher) {
        BOOL followStarted = [launcher playHomeFollowForAppModel:homeModel
                                                        animation:followAnimation
                                                      landingTime:kLCOSHomeTotalDuration
                                                    totalDuration:kLCOSHomeTotalDuration + kLCOSHomeIconBounceDuration];
        if (followStarted) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOSShell: home follow icon=%@ from=%.3f landing=%.3f fadeStart=%.3f pageScale=%.3f duration=%.0fms bounce=%.0fms samples=%ld maxCenterErr=%.2f maxWidthErr=%.2f model=%d t=%.3f",
                NSStringFromCGRect(finalIcon), currentScale, taskLandingScale, followFadeStart,
                pageScale, kLCOSHomeTotalDuration * 1000.0, kLCOSHomeIconBounceDuration * 1000.0,
                (long)kLCOSHomeFollowSampleCount, followMaxCenterError, followMaxWidthError,
                homeModel ? 1 : 0, CACurrentMediaTime()]];
            // v1.0.204：图标跟飞期间由桌面图标自己跟卡片（关键帧挂在图标本体层上），这里撤掉
            // 任务上旧动画后只动卡片自己的 transform/center，与图标关键帧同一轮提交。
            // 这段是我们自己在缩任务视图：原生回弹看门狗必须让路，收尾时再放开。
            [activeTask.layer removeAllAnimations];
            [[LCOSVirtualWindowCoordinator shared] beginHostTransformHold];
            UIView *fadingTask = activeTask;
            [UIView animateWithDuration:kLCOSHomeTotalDuration delay:0
                                options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                             animations:^{
                fadingTask.transform = CGAffineTransformMakeScale(taskLandingScale, taskLandingScale);
                fadingTask.center = followIconCenter;
                self.navigationBar.alpha = 0;
            } completion:^(BOOL finished) {
                // 先把模型层归零、再撤关键帧：反过来的话会露出一帧 alpha 1。
                [UIView performWithoutAnimation:^{ fadingTask.alpha = 0.0; }];
                [fadingTask.layer removeAnimationForKey:kLCOSHomeFadeKey];
                [[LCOSVirtualWindowCoordinator shared] endHostTransformHold];
                [self returnHome];
                // 图标跟飞关键帧继续播到 0.41s 回弹结束，z-order 由 LCOSGrid 按代次恢复。
            }];
            // 卡片 alpha 从图标完整落入桌面可见区的时刻线性淡出，落地那一帧正好 0。
            LCOSInstallHomeAlphaFade(fadingTask, followFadeStart, kLCOSHomeTotalDuration);
            return;
        }
    }
    // 没有图标可落（当前页没有这个应用，或当前页找不到图标本体）：落点仍是屏幕中心，
    // 但缩放曲线、时长、透明度与有图标路径完全一致（v1.0.200）；只是没有图标回弹。
    CGFloat iconSide = [LCOSLayout value:@"iconSize"];
    CGFloat taskWidth = activeTask.bounds.size.width;
    CGFloat endScale = taskWidth > 1.0
        ? MAX(0.05, iconSide / taskWidth * kLCOSHomeLandingScale)
        : currentScale * 0.86;
    if (currentScale > 0.0) endScale = MIN(endScale, currentScale);
    CGPoint center = pageCenter;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOSShell: home shrink center scale=%.3f from=%.3f iconSide=%.1f center={%.1f,%.1f} t=%.3f",
        endScale, currentScale, iconSide, center.x, center.y, CACurrentMediaTime()]];
    [activeTask.layer removeAllAnimations];
    [[LCOSVirtualWindowCoordinator shared] beginHostTransformHold];
    UIView *fadingTask = activeTask;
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
