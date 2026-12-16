//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有三组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 卡底：**纯黑**（v1.0.180 起不再用图标主色）；应用有启动图时，启动图晚到就
//      补进黑底把它换掉。v1.0.185 起卡底的透明度只跟**时间**走（CA 关键帧，和
//      transform 同一组 keyTimes）：前 0.10 秒卡从图标大小缩到最小卡片、alpha
//      0.25→1，之后只剩缩放、alpha 恒 1。以前透明度挂在缩放进度上，0.24 秒里
//      从 0 淡到实心，热启动接管时早已过半，屏幕上就是"画面突然半透明地出现"；
//   3. 逐帧接管与交棒：撤关键帧、按显示链接算出的进度写几何。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLogManager.h"

static NSString *const LCOSCurtainTransformKey = @"lcos.curtain.transform";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainBaseFadeKey = @"lcos.curtain.base.fade";

@interface LCOSLaunchCurtain () <CAAnimationDelegate>
/// 起播时刻（CA 关键帧挂上去的那一刻），用来量"第一帧真的提交了"有多晚。
@property (nonatomic, assign) CFTimeInterval scaleStartTime;
/// 第一帧只记一次。
@property (nonatomic, assign) BOOL firstFrameLogged;
/// 卡底：冷启动的黑卡 / 启动图容器；热启动没有。起播时整层淡入。
@property (nonatomic, strong, nullable) UIView *baseView;
/// 卡底里的启动图（晚到时补进来，跟着 baseView 的 alpha 走）。
@property (nonatomic, strong, nullable) UIImageView *baseImageView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 起播关键帧的采样段数：卡底淡入必须用同一组 keyTimes，两条曲线才对得上。
@property (nonatomic, assign) NSInteger scaleSteps;
@end

@implementation LCOSLaunchCurtain

+ (instancetype)curtainWithBaseImage:(nullable UIImage *)baseImage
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
    return curtain;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseView.frame = self.bounds;
    self.baseImageView.frame = self.baseView.bounds;
}

#pragma mark - 点击反馈与卡底

- (void)prepareForTapReveal {
    // 卡底模型层先归零：这一刻屏幕上只有桌面（和它那颗变暗的图标）。
    // 起播时 CA 关键帧从 StartAlpha（0.25）起跑，第一帧就是"和图标同大小、四分之一透明"。
    self.baseView.alpha = 0.0;
}

// 卡底和卡片同一条 CA 曲线：透明度只由时间决定——前 0.10 秒（图标大小 → 最小卡片）
// 从 0.25 线性到 1，之后到全屏恒定 1。geometry 与 alpha 都从同一个 beginTime 起算，
// 主线程被宿主建窗占住时渲染服务器自己往前走，两条曲线不会错开。
- (void)fadeBaseInAlongScaleCurve {
    UIView *base = self.baseView;
    if (!base) return;
    NSInteger steps = MAX(2, self.scaleSteps);
    CFTimeInterval total = LCOSLaunchTimelineTotalDuration;
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        [times addObject:@(t)];
        [values addObject:@(LCOSLaunchTimelineCardAlpha(t * total))];
    }
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = values;
    fade.keyTimes = times;
    fade.duration = total;
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    base.layer.opacity = 1.0f;
    [base.layer addAnimation:fade forKey:LCOSCurtainBaseFadeKey];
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
    // 卡里没有图标，图晚到只换卡底这一层，不需要和任何东西对时间。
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
        // 和显示链接接管后算的是同一组函数（图标大小 → 最小卡片 → 全屏），
        // 交接时 scale 与 center 才对得上。
        CFTimeInterval elapsed = t * duration;
        CGFloat scale = LCOSLaunchTimelineScaleForElapsed(elapsed, fromScale);
        CGFloat progress = LCOSLaunchTimelineProgressForElapsed(elapsed, fromScale);
        [times addObject:@(t)];
        [scales addObject:[NSValue valueWithCATransform3D:
            CATransform3DMakeScale(scale, scale, 1.0)]];
        [positions addObject:[NSValue valueWithCGPoint:
            CGPointMake(fromCenter.x + (toCenter.x - fromCenter.x) * progress,
                        fromCenter.y + (toCenter.y - fromCenter.y) * progress)]];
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
}

// 判据：动画真正开始（= 这一帧真的提交出去了）距离点击多少毫秒。
// v1.0.180 上这个值会是 140–170ms——那说明卡片在 `[appModel launch]` 阻塞之后才提交，
// 第一个可见帧已经是 93–97%；v1.0.181 在起播末尾 flush 过，这里应该是个位数。
- (void)animationDidStart:(CAAnimation *)anim {
    if (self.firstFrameLogged) return;
    self.firstFrameLogged = YES;
    CFTimeInterval delay = self.scaleStartTime > 0
        ? (CACurrentMediaTime() - self.scaleStartTime) * 1000.0 : -1.0;
    // 起播那一刻**真正提交出去的呈现值**：这一行替代 v1.0.183 的 6 个定时探针
    // （定时器在主线程被占住时全部堆到解卡后，5 个 tick 读的是同一帧，等于没测）。
    CALayer *presented = self.layer.presentationLayer;
    CALayer *baseLayer = self.baseView.layer.presentationLayer ?: self.baseView.layer;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: card animation started at +%.0fms presented scale=%.3f base=%.2f",
        delay, presented ? presented.transform.m11 : -1.0,
        baseLayer ? baseLayer.opacity : -1.0f]];
}

- (void)stopScaleAnimation {
    // 只撤动画、不碰几何：接管方按 elapsed 自己算出的进度会把同一帧的值写回来，
    // 中间不提交任何帧。以前这里还会"按呈现层定格 / 摆回图标位"，那两条都是
    // 第二套时间轴，热启动那下"跳一下"就是它们。
    [self.layer removeAnimationForKey:LCOSCurtainTransformKey];
    [self.layer removeAnimationForKey:LCOSCurtainPositionKey];
}

@end
