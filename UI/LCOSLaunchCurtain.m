//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有两组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 图标的进出：点击两帧淡出；回桌面淡入、最后收成正方形。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSAppearanceBridge.h"

static NSString *const LCOSCurtainTransformKey = @"lcos.curtain.transform";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainIconFadeKey = @"lcos.curtain.icon.fade";
static NSString *const LCOSCurtainIconBoundsKey = @"lcos.curtain.icon.bounds";
static NSString *const LCOSCurtainIconPositionKey = @"lcos.curtain.icon.position";

@interface LCOSLaunchCurtain ()
@property (nonatomic, strong, nullable) UIImageView *baseView;
@property (nonatomic, strong, nullable) UIImageView *iconView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 回桌面收尾时图标要停在卡内正方形上，之后的布局不能再按"铺满"排。
@property (nonatomic, assign) BOOL iconSettledToSquare;
/// 图标淡出只允许开始一次：启动图补进来时会再调一次，重加动画会把图标点亮再淡一遍。
@property (nonatomic, assign) BOOL iconFadeStarted;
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
    // 冷启动没有启动图时就是一块黑卡（和实时后台卡片的深色底同一观感）；
    // 热启动是透明卡，底下露出来的就是应用的活画面。
    curtain.backgroundColor = opaqueBase ? UIColor.blackColor : UIColor.clearColor;
    if (baseImage) {
        UIImageView *base = [[UIImageView alloc] initWithImage:baseImage];
        base.contentMode = UIViewContentModeScaleAspectFill;
        base.clipsToBounds = YES;
        base.userInteractionEnabled = NO;
        [curtain addSubview:base];
        curtain.baseView = base;
    }
    if (icon) {
        UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
        // 非等比：图标跟着卡片一起变形，永远正好铺满整张卡。
        iconView.contentMode = UIViewContentModeScaleToFill;
        iconView.userInteractionEnabled = NO;
        [curtain addSubview:iconView];
        curtain.iconView = iconView;
    }
    return curtain;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseView.frame = self.bounds;
    if (!self.iconView) return;
    if (self.iconSettledToSquare) {
        self.iconView.frame = [self iconSquareFrame];
    } else {
        self.iconView.frame = self.bounds;
    }
}

// 卡内居中的正方形，边长 = 卡宽。卡片是 440×956，所以它和桌面图标
// 是同一个大小（68.5 × scale = 桌面图标宽）。
- (CGRect)iconSquareFrame {
    CGSize size = self.bounds.size;
    CGFloat side = MIN(size.width, size.height);
    return CGRectMake((size.width - side) / 2.0, (size.height - side) / 2.0, side, side);
}

#pragma mark - 底层内容

- (void)setBaseImage:(nullable UIImage *)image {
    if (!self.opaqueBase) return;
    if (!image) return;
    if (!self.baseView) {
        UIImageView *base = [[UIImageView alloc] initWithImage:image];
        base.contentMode = UIViewContentModeScaleAspectFill;
        base.clipsToBounds = YES;
        base.userInteractionEnabled = NO;
        // 补进来的启动图必须在图标下面。
        if (self.iconView) [self insertSubview:base belowSubview:self.iconView];
        else [self addSubview:base];
        self.baseView = base;
    } else {
        self.baseView.image = image;
    }
    self.baseView.frame = self.bounds;
    // 启动图到了才开始淡出图标：这样"有启动图的冷启动"从头到尾看不到一个黑帧。
    [self fadeIconOutIn:1.0 / 30.0];
}

#pragma mark - 逐帧

- (void)applyScale:(CGFloat)scale center:(CGPoint)center {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = CATransform3DMakeScale(MAX(0.01, scale), MAX(0.01, scale), 1.0);
    self.center = center;
    [CATransaction commit];
}

- (void)setIconAlpha:(CGFloat)alpha {
    if (!self.iconView) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.iconView.alpha = MAX(0.0f, MIN(1.0f, (float)alpha));
    [CATransaction commit];
}

- (void)revealIconIn:(CFTimeInterval)duration {
    if (!self.iconView) return;
    [UIView animateWithDuration:MAX(0.01, duration) delay:0
                        options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
        self.iconView.alpha = 1.0;
    } completion:nil];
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
        CGFloat e = 1.0 - pow(1.0 - t, 3.0);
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
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = CATransform3DMakeScale(1.0, 1.0, 1.0);
    self.center = toCenter;
    [self.layer addAnimation:keyframe(@"transform", scales) forKey:LCOSCurtainTransformKey];
    [self.layer addAnimation:keyframe(@"position", positions) forKey:LCOSCurtainPositionKey];
    [CATransaction commit];
}

- (void)fadeIconOutIn:(CFTimeInterval)duration {
    if (!self.iconView) return;
    if (self.iconFadeStarted) return;
    self.iconFadeStarted = YES;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(1.0);
    fade.toValue = @(0.0);
    fade.duration = MAX(0.01, duration);
    // 线性：第一帧就走、第二帧正好一半。EaseIn 会让图标在大半个屏幕时还亮着，
    // 真机上就是"图标都放到半屏了才看到卡"。
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    self.iconView.layer.opacity = 0.0f;
    [self.iconView.layer addAnimation:fade forKey:LCOSCurtainIconFadeKey];
}

- (void)stopScaleAnimationFreezingCenter:(CGPoint *)outCenter scale:(CGFloat *)outScale {
    CALayer *presentation = self.layer.presentationLayer ?: self.layer;
    CATransform3D transform = presentation.transform;
    // 等比缩放：m11 / m22 都是同一个 scale（没有旋转）。
    CGFloat scale = sqrt(transform.m11 * transform.m11 + transform.m12 * transform.m12);
    CGPoint center = presentation.position;
    [self.layer removeAnimationForKey:LCOSCurtainTransformKey];
    [self.layer removeAnimationForKey:LCOSCurtainPositionKey];
    // 停动画后模型层会立刻回到终态，所以同一个 runloop 里马上写回眼前这一帧。
    [self applyScale:scale center:center];
    if (outCenter) *outCenter = center;
    if (outScale) *outScale = scale;
}

#pragma mark - 回桌面收尾

- (void)animateIconToSquareWithDuration:(CFTimeInterval)duration {
    if (!self.iconView) return;
    CGRect square = [self iconSquareFrame];
    CGRect current = self.iconView.frame;
    if (CGRectEqualToRect(current, square)) return;
    self.iconSettledToSquare = YES;
    CABasicAnimation *bounds = [CABasicAnimation animationWithKeyPath:@"bounds"];
    bounds.fromValue = [NSValue valueWithCGRect:self.iconView.layer.bounds];
    bounds.toValue = [NSValue valueWithCGRect:CGRectMake(0, 0, square.size.width, square.size.height)];
    CABasicAnimation *position = [CABasicAnimation animationWithKeyPath:@"position"];
    position.fromValue = [NSValue valueWithCGPoint:self.iconView.layer.position];
    position.toValue = [NSValue valueWithCGPoint:CGPointMake(CGRectGetMidX(square), CGRectGetMidY(square))];
    for (CABasicAnimation *animation in @[bounds, position]) {
        animation.duration = MAX(0.01, duration);
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        animation.fillMode = kCAFillModeForwards;
        animation.removedOnCompletion = NO;
    }
    self.iconView.layer.bounds = CGRectMake(0, 0, square.size.width, square.size.height);
    self.iconView.layer.position = CGPointMake(CGRectGetMidX(square), CGRectGetMidY(square));
    [self.iconView.layer addAnimation:bounds forKey:LCOSCurtainIconBoundsKey];
    [self.iconView.layer addAnimation:position forKey:LCOSCurtainIconPositionKey];
}

@end
