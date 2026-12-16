//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有三组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 卡底：**纯黑**（v1.0.180 起不再用图标主色）；应用有启动图时，启动图晚到就
//      补进黑底把它换掉。v1.0.183 起卡底的透明度**跟着卡的缩放进度**走（CA 关键帧，
//      和 transform 同一组 keyTimes）：从 e=0 透明到 e=0.62 正好不透明，之前是
//      "e=0.15 才开始、图标先走"，卡内那套图标与按压层整组删除；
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
/// 起播后前 ~100ms 的逐帧判据（只在起播那一次挂）。
- (void)probeLaunchFrames;
- (void)logFrameProbeAtIndex:(NSInteger)index;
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
    // 卡底第一帧不可见：屏幕上这一刻只有桌面（和它那颗变暗的图标）。
    self.baseView.alpha = 0.0;
}

// 卡底和卡片同一条 CA 曲线：透明度只由进度决定，从最小卡片（e=0）的 0 淡到
// e=0.62 的 1.0，之后到全屏只剩纯缩放。以前卡里还有正方形图标，卡底要等
// e=0.15 才敢开始，否则图标周围会先露出两条黑边；图标删掉后这两个起点合一。
- (void)fadeBaseInAlongScaleCurve {
    UIView *base = self.baseView;
    if (!base) return;
    NSInteger steps = MAX(2, self.scaleSteps);
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        [times addObject:@(t)];
        [values addObject:@(LCOSLaunchTimelineCardAlpha(LCOSLaunchTimelineEased(t)))];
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

// 判据：起播前 ~100ms 里每一帧实际渲染成什么样。scale 走到多少、卡底已经多实、
// 卡整体还剩多少不透明度——冷启动首帧"有没有先露桌面"只能靠这几帧分辨。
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
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: frame i=%ld scale=%.3f base=%.2f",
        (long)index, presented ? presented.transform.m11 : -1.0,
        baseLayer ? baseLayer.opacity : -1.0f]];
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

@end
