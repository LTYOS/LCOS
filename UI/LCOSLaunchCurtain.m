//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有四组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 卡底：**纯黑**（v1.0.180 起不再用图标主色）；应用有启动图时，启动图晚到就
//      补进黑底把它换掉。v1.0.182 起卡底的透明度**跟着卡的缩放进度**走（CA 关键帧，
//      和 transform 同一组 keyTimes）：e=0.15 才开始、e=0.62 正好不透明，之后不再变；
//   3. 卡内正中 = 正方形图标（宽 = 卡宽、圆角按桌面图标比例遮罩、全程不拉伸），
//      图标里带一层按压反馈（30% 黑），把桌面上正在变暗的图标接过来；
//   4. 图标的进出：起播第一帧就开始淡出、0.03 秒走完——必须比卡底先消失，否则
//      卡变黑时图标还亮着，真机上就是"卡片边缘闪一下"。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLayout.h"
#import "LCOSLogManager.h"

static NSString *const LCOSCurtainTransformKey = @"lcos.curtain.transform";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainIconFadeKey = @"lcos.curtain.icon.fade";
static NSString *const LCOSCurtainBaseFadeKey = @"lcos.curtain.base.fade";

#pragma mark - 图标：正方形 + 桌面弧度（不拉伸）

// v1.0.178：卡片不再是"把图标拉伸铺满"，而是
//   · 卡内 = 正方形图标，宽 = 卡宽、上下居中、圆角按桌面图标的比例遮罩，绝不拉伸。
// 起播第一帧它是 68.5×68.5 + 圆角 20（就是桌面图标本人），落地那一帧还是同一个
// 形状——白描边不会被拉成方框、四角不会冒出黑楔子，因为根本没有拉伸。
//
// v1.0.180：卡底改回**纯黑**。上一版那块 16×16 主色降采样是为了给"不拉伸的图标"
// 垫一块同色底；用户要的是黑卡（有启动图就换成启动图），这个颜色没有存在理由，
// 整段删除——顺带把最后一次"读图标像素"从起播路径上拿掉。
//
// 桌面图标 68.5 宽、圆角 20 → 0.292。拿不到布局值时用它兜底。
static const CGFloat kLCOSCurtainIconCornerFallback = 0.292;
// 按压反馈：和 UI/LCOSAppIconView.m 的 kLCOSIconPressAlpha 是同一个值——
// 起播第一帧卡里的图标必须和桌面上那颗正在变暗的图标**完全一致**，
// 差一点就是"卡一出现图标变亮了一下"。
static const CGFloat kLCOSCurtainIconPressAlpha = 0.30;

// 卡内图标圆角 = 桌面图标的同一个比例（圆角 ÷ 图标宽），整段缩放里形状不变。
static CGFloat LCOSCurtainIconCornerRatio(void) {
    static CGFloat ratio = -1.0;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CGFloat side = [LCOSLayout value:@"iconSize"];
        CGFloat radius = [LCOSLayout value:@"cornerRadius"];
        ratio = (side > 1.0 && radius > 0.0) ? MIN(0.5, radius / side) : kLCOSCurtainIconCornerFallback;
    });
    return ratio;
}

@interface LCOSLaunchCurtain () <CAAnimationDelegate>
/// 起播时刻（CA 关键帧挂上去的那一刻），用来量"第一帧真的提交了"有多晚。
@property (nonatomic, assign) CFTimeInterval scaleStartTime;
/// 第一帧只记一次。
@property (nonatomic, assign) BOOL firstFrameLogged;
/// 卡底：冷启动的黑卡 / 启动图容器；热启动没有。起播时整层淡入。
@property (nonatomic, strong, nullable) UIView *baseView;
/// 卡底里的启动图（晚到时补进来，跟着 baseView 的 alpha 走）。
@property (nonatomic, strong, nullable) UIImageView *baseImageView;
/// 卡内的正方形图标：宽 = 卡宽、上下居中、圆角按桌面比例遮罩，全程不拉伸。
@property (nonatomic, strong, nullable) UIImageView *iconView;
/// 图标里的按压反馈层（30% 黑）。点击那一刻它在；起播就回亮（0.06 秒），
/// 和桌面那颗图标同步，不留停顿。
@property (nonatomic, strong, nullable) UIView *pressView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 图标淡出只允许开始一次：兜底卡和点击卡可能在同一次启动里都调到这里，
/// 重加动画会把已经淡掉的图标又点亮再淡一遍。
@property (nonatomic, assign) BOOL iconFadeStarted;
/// 起播关键帧的采样段数：卡底淡入必须用同一组 keyTimes，两条曲线才对得上。
@property (nonatomic, assign) NSInteger scaleSteps;
/// 起播后前 ~100ms 的逐帧判据（只在起播那一次挂）。
- (void)probeLaunchFrames;
- (void)logFrameProbeAtIndex:(NSInteger)index;
@end

@implementation LCOSLaunchCurtain

+ (instancetype)curtainWithBaseImage:(nullable UIImage *)baseImage
                                icon:(nullable UIImage *)icon
                          opaqueBase:(BOOL)opaqueBase {
    LCOSLaunchCurtain *curtain = [[LCOSLaunchCurtain alloc] initWithFrame:CGRectZero];
    // 卡永远不碰触摸：它盖在应用上，漏过去一根手指就会打断开场手势。
    curtain.userInteractionEnabled = NO;
    curtain.clipsToBounds = YES;
    curtain.layer.cornerCurve = kCACornerCurveContinuous;
    // 常驻圆角：整段缩放一个像素都不改它，屏幕上看到的是 62 × scale。
    curtain.layer.cornerRadius = LCOSDisplayCornerRadius();
    curtain.opaqueBase = opaqueBase;
    // 卡自己永远透明：底是 baseView 一层，只有它能被淡入淡出。
    // 以前底色写在这张卡上（backgroundColor = 黑），"淡入"就无从做起——
    // 第一帧就是一块实心色块。
    curtain.backgroundColor = UIColor.clearColor;
    if (opaqueBase) {
        UIView *base = [[UIView alloc] initWithFrame:CGRectZero];
        base.userInteractionEnabled = NO;
        // 冷启动的卡底就是纯黑（和实时后台卡片的深色底同一观感）；应用有启动图时，
        // 启动图晚到会补进这一层把它换掉（见 -setBaseImage:），换的是图不是颜色。
        // 热启动没有这一层，露出来的就是应用的活画面。
        base.backgroundColor = UIColor.blackColor;
        [curtain addSubview:base];
        curtain.baseView = base;
        if (baseImage) {
            UIImageView *image = [[UIImageView alloc] initWithImage:baseImage];
            image.contentMode = UIViewContentModeScaleAspectFill;
            image.clipsToBounds = YES;
            image.userInteractionEnabled = NO;
            image.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [base addSubview:image];
            curtain.baseImageView = image;
        }
    }
    if (icon) {
        // 卡内图标：正方形、宽度 = 卡宽、上下居中、圆角按桌面比例遮罩。全程不拉伸。
        UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
        // 正方形框 + aspectFill：方图正好铺满，万一不是方图也只裁不拉。
        iconView.contentMode = UIViewContentModeScaleAspectFill;
        iconView.clipsToBounds = YES;
        iconView.userInteractionEnabled = NO;
        iconView.layer.cornerCurve = kCACornerCurveContinuous;
        [curtain addSubview:iconView];
        curtain.iconView = iconView;
        // 按压反馈放在图标里面：它跟着图标一起淡出、一起被圆角裁。
        UIView *press = [[UIView alloc] initWithFrame:CGRectZero];
        press.backgroundColor = UIColor.blackColor;
        press.alpha = 0.0;
        press.userInteractionEnabled = NO;
        [iconView addSubview:press];
        curtain.pressView = press;
    }
    return curtain;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseView.frame = self.bounds;
    self.baseImageView.frame = self.baseView.bounds;
    CGSize size = self.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return;
    UIImageView *iconView = self.iconView;
    if (iconView) {
        // 正方形、宽度 = 卡宽、上下居中：卡缩到图标位那一帧，它就是桌面图标本身
        //（68.5×68.5、圆角 20），交棒和落地都不需要再改一次形状。
        CGFloat side = size.width;
        iconView.frame = CGRectMake(0.0, (size.height - side) / 2.0, side, side);
        iconView.layer.cornerRadius = side * LCOSCurtainIconCornerRatio();
        // 按压层铺满图标：它被图标的圆角裁，和桌面上那颗图标的 highlightView 一样。
        self.pressView.frame = iconView.bounds;
    }
}

#pragma mark - 点击反馈与卡底

- (void)prepareForTapReveal {
    // 卡底第一帧不可见：屏幕上这一刻只有图标，和桌面一模一样。
    self.baseView.alpha = 0.0;
    // 桌面那颗图标正在变暗，卡里的图标从同一个暗度接过来。
    self.pressView.alpha = kLCOSCurtainIconPressAlpha;
}

// 卡底和卡片同一条 CA 曲线：以前是一个 0.066 秒的 UIView ease-out 定时器，
// 第 2 帧就 56% 不透明、第 4 帧 88%，而那几帧卡片才 138×300、图标还满亮——
// 卡的两条上下边是在图标周围"啪"地出现的（真机的"卡片边缘闪一下"）。
// 现在用和 transform 完全相同的 keyTimes，透明度只由进度决定：
// e=0.15 才开始，e=0.62（后台焦点卡大小）正好 1.0，之后到全屏只剩纯缩放。
- (void)fadeBaseInAlongScaleCurve {
    UIView *base = self.baseView;
    if (!base) return;
    NSInteger steps = MAX(2, self.scaleSteps);
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        [times addObject:@(t)];
        [values addObject:@(LCOSLaunchTimelineBaseAlpha(LCOSLaunchTimelineEased(t)))];
    }
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = values;
    fade.keyTimes = times;
    fade.duration = LCOSLaunchTimelineDuration;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    base.layer.opacity = 1.0f;
    [base.layer addAnimation:fade forKey:LCOSCurtainBaseFadeKey];
}

- (void)recoverIconPressAfter:(CFTimeInterval)delay duration:(CFTimeInterval)duration {
    UIView *press = self.pressView;
    if (!press) return;
    [UIView animateWithDuration:MAX(0.01, duration) delay:MAX(0.0, delay)
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ press.alpha = 0.0; }
                     completion:nil];
}

- (void)setBaseImage:(nullable UIImage *)image {
    if (!self.opaqueBase) return;   // 热启动没有卡底：启动图不在这条路上
    if (!image) return;
    UIView *base = self.baseView;
    if (!base) return;
    UIImageView *existing = self.baseImageView;
    if (existing) {
        existing.image = image;
        return;
    }
    // 启动图晚到：补进卡底里，alpha 跟着容器走（容器可能正在淡入），不掉一帧。
    // 图标不在这里淡——起播那一刻已经按同一条时间轴淡掉了（见 -kickoffLaunchVisuals…）。
    UIImageView *view = [[UIImageView alloc] initWithImage:image];
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.clipsToBounds = YES;
    view.userInteractionEnabled = NO;
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    view.frame = base.bounds;
    [base addSubview:view];
    self.baseImageView = view;
}

#pragma mark - 逐帧

- (void)applyScale:(CGFloat)scale center:(CGPoint)center {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = CATransform3DMakeScale(MAX(0.01, scale), MAX(0.01, scale), 1.0);
    self.center = center;
    [CATransaction commit];
}

#pragma mark - 起播（CA 关键帧）

- (void)startScaleAnimationFromCenter:(CGPoint)fromCenter
                            fromScale:(CGFloat)fromScale
                             toCenter:(CGPoint)toCenter
                             duration:(CFTimeInterval)duration
                                steps:(NSInteger)steps {
    if (steps < 2 || duration <= 0) return;
    NSMutableArray *scales = [NSMutableArray arrayWithCapacity:steps + 1];
    NSMutableArray *positions = [NSMutableArray arrayWithCapacity:steps + 1];
    NSMutableArray *times = [NSMutableArray arrayWithCapacity:steps + 1];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        // ease-out 三次方：和显示链接接管后的曲线是同一条，交接时进度才对得上。
        CGFloat e = LCOSLaunchTimelineEased(t);
        [times addObject:@(t)];
        [scales addObject:[NSValue valueWithCATransform3D:
            CATransform3DMakeScale(fromScale + (1.0 - fromScale) * e,
                                   fromScale + (1.0 - fromScale) * e, 1.0)]];
        [positions addObject:[NSValue valueWithCGPoint:
            CGPointMake(fromCenter.x + (toCenter.x - fromCenter.x) * e,
                        fromCenter.y + (toCenter.y - fromCenter.y) * e)]];
    }
    CAKeyframeAnimation *(^keyframe)(NSString *, NSArray *) = ^CAKeyframeAnimation *(NSString *key, NSArray *values) {
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:key];
        animation.values = values;
        animation.keyTimes = times;
        animation.duration = duration;
        animation.fillMode = kCAFillModeForwards;
        animation.removedOnCompletion = NO;
        return animation;
    };
    // 必须同一个事务提交：宿主开窗那段同步代码就在下一行开始，晚一帧卡片就定住一下。
    self.scaleStartTime = CACurrentMediaTime();
    self.scaleSteps = steps;
    CAKeyframeAnimation *transformAnimation = keyframe(@"transform", scales);
    transformAnimation.delegate = self;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = CATransform3DMakeScale(1.0, 1.0, 1.0);
    self.center = toCenter;
    [self.layer addAnimation:transformAnimation forKey:LCOSCurtainTransformKey];
    [self.layer addAnimation:keyframe(@"position", positions) forKey:LCOSCurtainPositionKey];
    [CATransaction commit];
    [self probeLaunchFrames];
}

// 判据：起播前 ~100ms 里每一帧实际渲染成什么样。v1.0.182 的"卡片边缘闪一下"
// 只能靠这几帧分辨：scale 走到多少、卡底已经多黑、图标还剩多少。
// scale=-1 表示这一帧还没提交（presentationLayer 为空）。
- (void)probeLaunchFrames {
    NSArray<NSNumber *> *stepsMs = @[@0, @8, @16, @32, @56, @96];
    __weak typeof(self) weakSelf = self;
    for (NSUInteger i = 0; i < stepsMs.count; i++) {
        CFTimeInterval delay = stepsMs[i].doubleValue / 1000.0;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LCOSLaunchCurtain *live = weakSelf;
            if (!live) return;
            [live logFrameProbeAtIndex:(NSInteger)i];
        });
    }
}

- (void)logFrameProbeAtIndex:(NSInteger)index {
    CALayer *presented = self.layer.presentationLayer;
    CALayer *baseLayer = self.baseView.layer.presentationLayer ?: self.baseView.layer;
    CALayer *iconLayer = self.iconView.layer.presentationLayer ?: self.iconView.layer;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: frame i=%ld scale=%.3f base=%.2f icon=%.2f",
        (long)index, presented ? presented.transform.m11 : -1.0,
        baseLayer ? baseLayer.opacity : -1.0f, iconLayer ? iconLayer.opacity : -1.0f]];
}

// 判据：动画真正开始（= 这一帧真的提交出去了）距离点击多少毫秒。
// v1.0.180 上这个值会是 140–170ms——那说明卡片在 `[appModel launch]` 阻塞之后才提交，
// 第一个可见帧已经是 93–97%；v1.0.181 在起播末尾 flush 过，这里应该是个位数。
- (void)animationDidStart:(CAAnimation *)anim {
    if (self.firstFrameLogged) return;
    self.firstFrameLogged = YES;
    CFTimeInterval delay = self.scaleStartTime > 0
        ? (CACurrentMediaTime() - self.scaleStartTime) * 1000.0 : -1.0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: card animation started at +%.0fms", delay]];
}

- (void)stopScaleAnimation {
    // 只撤动画、不碰几何：接管方按 elapsed 自己算出的进度会把同一帧的值写回来，
    // 中间不提交任何帧。以前这里还会"按呈现层定格 / 摆回图标位"，那两条都是
    // 第二套时间轴，热启动那下"跳一下"就是它们。
    [self.layer removeAnimationForKey:LCOSCurtainTransformKey];
    [self.layer removeAnimationForKey:LCOSCurtainPositionKey];
}

- (void)fadeIconOutIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay {
    if (!self.iconView) return;
    if (self.iconFadeStarted) return;
    self.iconFadeStarted = YES;
    CALayer *layer = self.iconView.layer;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(1.0);
    fade.toValue = @(0.0);
    fade.duration = MAX(0.01, duration);
    // 线性：第一帧就走、第二帧正好一半。EaseIn 会让图标在大半个屏幕时还亮着，
    // 真机上就是"图标都放到半屏了才看到卡"。
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    // 有 delay 时必须 Both：不然 delay 那几帧会按模型值（0）显示，图标先灭再淡。
    fade.fillMode = kCAFillModeBoth;
    fade.removedOnCompletion = NO;
    if (delay > 0.001) fade.beginTime = CACurrentMediaTime() + delay;
    layer.opacity = 0.0f;
    [layer addAnimation:fade forKey:LCOSCurtainIconFadeKey];
}

@end
