//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有三组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走。v1.0.186 起 beginTime 推到提交后 FirstFrameDelay（0.05 秒）：
//      点击那一刻主线程马上被建窗占住，第一个可见帧要到 +40~+70ms 才上屏，不留
//      这一段，卡一露面就已经走到 0.24（v1.0.185 的实际判据），看不到"从图标
//      长出来"，只看到闪一下；
//   2. 卡底：**纯黑**（v1.0.180 起不再用图标主色）；应用有启动图时，启动图晚到就
//      补进黑底把它换掉（晚到补图这条路保留）。卡底透明度挂在**行程**上
//      （LCOSLaunchTimelineCardAlphaForElapsed），和 transform 同一组 keyTimes、同一个
//      beginTime：起点 alpha 0，到最小卡片那一档正好 1，之后一路上屏实心；
//   3. 逐帧接管与交棒：撤关键帧、按显示链接算出的进度写几何。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"

static NSString *const LCOSCurtainTransformKey = @"lcos.curtain.transform";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainBaseFadeKey = @"lcos.curtain.base.fade";
static NSString *const LCOSCurtainHostWindowKey = @"lcos_curtain_host_window";
// 当前正在展示的卡（弱引用）：reassert 只需要把这一张重新 raise / 重挂。
static __weak LCOSLaunchCurtain *LCOSMountedCurtain = nil;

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
/// 关键帧真正的 beginTime（= 提交时刻 + FirstFrameDelay）。卡底淡入用同一个，
/// 两条曲线才是同一格起跑。
@property (nonatomic, assign) CFTimeInterval animationBeginTime;
/// 这一趟的起点比例：alpha 的"最小卡片"换算要用它（-fadeBaseInAlongScaleCurve）。
@property (nonatomic, assign) CGFloat animationFromScale;
@property (nonatomic, readwrite) CGPoint handedOverCenter;
@property (nonatomic, readwrite) BOOL handedOverFromPresentation;
/// 卡的大小与位置只在这里写（事务由调用方开）：逐帧和交接两条入口共用同一句。
- (void)writeScale:(CGFloat)scale center:(CGPoint)center;
/// 只撤 CA 关键帧、不碰模型：只有交接（-handOverFromAnimationWithScale:center:）会调。
- (void)stopScaleAnimation;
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

#pragma mark - 挂载层（宿主主窗口 / overlay）

+ (BOOL)hostWindowMountEnabled {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:LCOSCurtainHostWindowKey] == nil) return YES;
    return [defaults boolForKey:LCOSCurtainHostWindowKey];
}

+ (UIView *)preferredContainerForOverlay:(UIWindow *)overlay {
    if ([self hostWindowMountEnabled]) {
        UIWindow *host = [LCOSCore capturedHostMainWindow];
        UIView *root = host.rootViewController.view;
        if (root) return root;
    }
    UIView *overlayRoot = overlay.rootViewController.view;
    return overlayRoot ?: overlay;
}

- (void)mountInContainer:(UIView *)container {
    if (!container) return;
    if (self.superview != container) {
        [self removeFromSuperview];
        self.frame = container.bounds;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [container addSubview:self];
    } else if (container.subviews.lastObject != self) {
        [container bringSubviewToFront:self];
    }
    LCOSMountedCurtain = self;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain mounted container=%@ bounds=%@ hostWindow=%d t=%.3f",
        NSStringFromClass(container.class), NSStringFromCGRect(container.bounds),
        [[self class] hostWindowMountEnabled] ? 1 : 0, CACurrentMediaTime()]];
}

- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    // 摘下去就注销挂载指针：否则后续 layout 的 reassertLayerOrder 会把已经
    // 淡出/撤掉的卡重新挂回宿主 root（僵尸卡）。重挂时 -mountInContainer:
    // 会重新登记。
    if (!self.superview && LCOSMountedCurtain == self) LCOSMountedCurtain = nil;
}

+ (void)reassertLayerOrder {
    LCOSLaunchCurtain *curtain = LCOSMountedCurtain;
    if (!curtain) return;
    if (!curtain.superview) {
        LCOSMountedCurtain = nil;
        return;
    }
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    UIView *preferred = [self preferredContainerForOverlay:overlay];
    if (!preferred) return;
    if (curtain.superview != preferred) {
        // 宿主窗口重建（或首次捕获到宿主窗口）后旧 root 已经不可见：重挂到新容器最上层。
        // 重挂前把模型中心换算过去，避免动画中途换容器时卡片跳位。
        UIView *oldSuperview = curtain.superview;
        CGPoint oldCenter = curtain.center;
        CGPoint newCenter = [oldSuperview convertPoint:oldCenter toView:preferred];
        [curtain removeFromSuperview];
        curtain.frame = preferred.bounds;
        curtain.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [preferred addSubview:curtain];
        curtain.center = newCenter;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: curtain remounted container=%@ bounds=%@ t=%.3f",
            NSStringFromClass(preferred.class), NSStringFromCGRect(preferred.bounds), CACurrentMediaTime()]];
    } else if (preferred.subviews.lastObject != curtain) {
        [preferred bringSubviewToFront:curtain];
    }
    LCOSMountedCurtain = curtain;
}

#pragma mark - 点击反馈与卡底

- (void)prepareForTapReveal {
    // 卡底模型层先归零：这一刻屏幕上只有桌面（和它那颗变暗的图标）。
    // 起播关键帧从 alpha 0（LCOSLaunchTimelineStartAlpha）起跑，第一个可见帧是
    // "和图标同大小、全透明"，到最小卡片那一档正好实心。
    self.baseView.alpha = 0.0;
}

// 卡底和卡片同一条 CA 曲线：透明度挂在**行程**上（图标大小 alpha 0 → 最小卡片正好 1
// → 全屏恒 1），采样点和 transform 完全一致。geometry 与 alpha 用同一个 beginTime，
// 主线程被宿主建窗占住时渲染服务器自己往前走，两条曲线不会错开。
- (void)fadeBaseInAlongScaleCurve {
    UIView *base = self.baseView;
    if (!base) return;
    NSInteger steps = MAX(2, self.scaleSteps);
    CFTimeInterval total = LCOSLaunchTimelineTotalDuration;
    CGFloat fromScale = self.animationFromScale;
    NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:(NSUInteger)steps + 1];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        [times addObject:@(t)];
        [values addObject:@(LCOSLaunchTimelineCardAlphaForElapsed(t * total, fromScale))];
    }
    CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
    fade.values = values;
    fade.keyTimes = times;
    fade.duration = total;
    // beginTime 在 0.05 秒后：这段空档里 fillMode=both 顶着第 0 帧（alpha 0），
    // 卡不会先黑一下再淡入。
    fade.fillMode = kCAFillModeBoth;
    fade.removedOnCompletion = NO;
    fade.beginTime = self.animationBeginTime > 0
        ? self.animationBeginTime
        : CACurrentMediaTime() + LCOSLaunchTimelineFirstFrameDelay;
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
    [self writeScale:scale center:center];
    [CATransaction commit];
}

- (CGFloat)handOverFromAnimationWithScale:(CGFloat)scale center:(CGPoint)center {
    // CA 还在跑关键帧，呈现层就是用户此刻正看着的那一格。v1.0.191 起把呈现的
    // transform.m11 与 position 一起写回模型：撤帧后模型必须就是屏幕上那一格，
    // 不能再沿用"交接时刻的旧值"（旧模型落后于呈现，撤帧瞬间就回退一次）。
    CALayer *presentation = (CALayer *)self.layer.presentationLayer;
    CGFloat presentedScale = presentation && presentation.transform.m11 > 0.001
        ? presentation.transform.m11 : scale;
    CGPoint presentedCenter = presentation ? presentation.position : center;
    self.handedOverFromPresentation = presentation != nil;
    self.handedOverCenter = presentedCenter;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // 撤帧和写值必须在同一事务里完成并在本帧内提交：中间只要插一帧，屏幕上就是
    // "卡片已经放大到全屏、又缩回去、再放大"。
    [self stopScaleAnimation];
    [self writeScale:presentedScale center:presentedCenter];
    [CATransaction commit];
    [CATransaction flush];
    return presentedScale;
}

- (void)writeScale:(CGFloat)scale center:(CGPoint)center {
    self.layer.transform = CATransform3DMakeScale(MAX(0.01, scale), MAX(0.01, scale), 1.0);
    self.center = center;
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
        // fillMode=both：beginTime 之前的空档顶着第 0 帧（图标大小），
        // 走完之后顶着最后一帧（全屏），接管方随时读到的都是正确几何。
        animation.fillMode = kCAFillModeBoth;
        animation.removedOnCompletion = NO;
        return animation;
    };
    // 必须同一个事务提交：宿主开窗那段同步代码就在下一行开始，晚一帧卡片就定住一下。
    CFTimeInterval beginTime = CACurrentMediaTime() + LCOSLaunchTimelineFirstFrameDelay;
    self.scaleStartTime = CACurrentMediaTime();
    self.animationBeginTime = beginTime;
    self.animationFromScale = fromScale;
    self.scaleSteps = steps;
    CAKeyframeAnimation *transformAnimation = keyframe(@"transform", scales);
    transformAnimation.beginTime = beginTime;
    transformAnimation.delegate = self;
    CAKeyframeAnimation *positionAnimation = keyframe(@"position", positions);
    positionAnimation.beginTime = beginTime;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = CATransform3DMakeScale(1.0, 1.0, 1.0);
    self.center = toCenter;
    [self.layer addAnimation:transformAnimation forKey:LCOSCurtainTransformKey];
    [self.layer addAnimation:positionAnimation forKey:LCOSCurtainPositionKey];
    [CATransaction commit];
}

// 判据：动画真正开始（= 这一帧真的上屏了）距离提交多少毫秒。
// 有 beginTime 以后这个回调在"空档走完、真正开始动"的那一帧才来，所以 delay 里
// 包含 FirstFrameDelay；fill 单独打出来（应该 ≈50ms），presented scale 应该 ≈起点
// 0.156、base ≈0.00——这一行就能判断"第一个可见帧到底是不是从图标大小起跑"。
- (void)animationDidStart:(CAAnimation *)anim {
    if (self.firstFrameLogged) return;
    self.firstFrameLogged = YES;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval delay = self.scaleStartTime > 0
        ? (now - self.scaleStartTime) * 1000.0 : -1.0;
    CFTimeInterval fill = self.animationBeginTime > 0
        ? (self.animationBeginTime - self.scaleStartTime) * 1000.0 : -1.0;
    // 起播那一刻**真正提交出去的呈现值**：这一行替代 v1.0.183 的 6 个定时探针
    // （定时器在主线程被占住时全部堆到解卡后，5 个 tick 读的是同一帧，等于没测）。
    CALayer *presented = self.layer.presentationLayer;
    CALayer *baseLayer = self.baseView.layer.presentationLayer ?: self.baseView.layer;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: card animation started at +%.0fms fill=%.0fms presented scale=%.3f base=%.2f",
        delay, fill, presented ? presented.transform.m11 : -1.0,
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
