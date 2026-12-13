//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  为什么是"拉伸"而不是等比：参考 iOS 26 录像逐帧看下来，卡片里的画面从头到尾
//  就是**一个图标被非等比拉伸**成卡片的形状（37% 时卡 163×354，图标也被拉成
//  163×354），长大过程中图标跟着卡一起变形，2–3 帧后淡成黑底。
//  等比 aspectFill 的观感完全不同（卡片越大图标越"正常"，像一张缩略图）。
//
//  为什么用 contents 而不用子视图：见头文件。子视图在 CA 动画期间不重排，
//  小卡里只会露出图标的一块裁切；contents + kCAGravityResize 是渲染服务器直接拉伸。
//

#import "LCOSLaunchCurtain.h"

static NSString *const LCOSCurtainBoundsKey = @"lcos.curtain.bounds";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainRadiusKey = @"lcos.curtain.radius";
static NSString *const LCOSCurtainIconBoundsKey = @"lcos.curtain.icon.bounds";
static NSString *const LCOSCurtainIconPositionKey = @"lcos.curtain.icon.position";
static NSString *const LCOSCurtainIconFadeKey = @"lcos.curtain.icon.fade";

@interface LCOSLaunchCurtain ()
/// 图标层：contents = 图标，gravity = resize（非等比铺满）。
@property (nonatomic, strong, nullable) CALayer *iconLayer;
@end

@implementation LCOSLaunchCurtain

+ (instancetype)curtainWithIcon:(UIImage *)icon {
    LCOSLaunchCurtain *curtain = [[LCOSLaunchCurtain alloc] initWithFrame:CGRectZero];
    // 占位卡永远不碰触摸：它盖在应用上，任何一次漏过去的手指都会打断开场手势。
    curtain.userInteractionEnabled = NO;
    curtain.clipsToBounds = YES;
    curtain.layer.cornerCurve = kCACornerCurveContinuous;
    // 黑底是 iOS 的行为：图标淡掉之后、真画面接上之前，屏上就是一块黑卡。
    curtain.backgroundColor = UIColor.blackColor;
    if (icon.CGImage) {
        CALayer *iconLayer = [CALayer layer];
        iconLayer.contents = (__bridge id)icon.CGImage;
        iconLayer.contentsGravity = kCAGravityResize;      // 非等比：跟着卡片变形
        iconLayer.contentsScale = UIScreen.mainScreen.scale;
        iconLayer.masksToBounds = NO;
        [curtain.layer addSublayer:iconLayer];
        curtain.iconLayer = iconLayer;
    }
    return curtain;
}

#pragma mark - 逐帧

// 卡片层与图标层永远同一个矩形：圆的角只由卡片层裁，图标层铺满它。
- (void)applyRect:(CGRect)rect radius:(CGFloat)radius {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.bounds = CGRectMake(0, 0, rect.size.width, rect.size.height);
    self.layer.position = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    self.layer.cornerRadius = MAX(0.0, radius);
    self.iconLayer.bounds = CGRectMake(0, 0, rect.size.width, rect.size.height);
    self.iconLayer.position = CGPointMake(rect.size.width / 2.0, rect.size.height / 2.0);
    [CATransaction commit];
}

- (void)setIconAlpha:(CGFloat)alpha {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.iconLayer.opacity = MAX(0.0f, MIN(1.0f, (float)alpha));
    [CATransaction commit];
}

#pragma mark - 起播（CA 关键帧）

- (void)startGeometryAnimationFromRect:(CGRect)fromRect
                                toRect:(CGRect)toRect
                            fromRadius:(CGFloat)fromRadius
                              toRadius:(CGFloat)toRadius
                              duration:(CFTimeInterval)duration
                                 steps:(NSInteger)steps
                          iconFadeTime:(CFTimeInterval)iconFadeTime {
    if (steps < 2 || duration <= 0) return;
    NSMutableArray *bounds = [NSMutableArray arrayWithCapacity:steps + 1];
    NSMutableArray *positions = [NSMutableArray arrayWithCapacity:steps + 1];
    NSMutableArray *radii = [NSMutableArray arrayWithCapacity:steps + 1];
    NSMutableArray *times = [NSMutableArray arrayWithCapacity:steps + 1];
    CGPoint fromCenter = CGPointMake(CGRectGetMidX(fromRect), CGRectGetMidY(fromRect));
    CGPoint toCenter = CGPointMake(CGRectGetMidX(toRect), CGRectGetMidY(toRect));
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        // ease-out 三次方：和显示链接那条曲线同一条，交接时进度才对得上。
        CGFloat e = 1.0 - pow(1.0 - t, 3.0);
        [times addObject:@(t)];
        // 宽高各自插值：正方形图标 → 全屏矩形，中间就是"变形拉伸"。
        [bounds addObject:[NSValue valueWithCGRect:CGRectMake(0, 0,
            fromRect.size.width + (toRect.size.width - fromRect.size.width) * e,
            fromRect.size.height + (toRect.size.height - fromRect.size.height) * e)]];
        // （上面这行是多行写法：CGRectMake 的 ")"、NSValue 的 "]"、addObject 的 "]"。
        [positions addObject:[NSValue valueWithCGPoint:
            CGPointMake(fromCenter.x + (toCenter.x - fromCenter.x) * e,
                        fromCenter.y + (toCenter.y - fromCenter.y) * e)]];
        [radii addObject:@(fromRadius + (toRadius - fromRadius) * e)];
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
    // 图标层的 bounds/position 与卡片层完全相同（只是相对卡片自己），
    // 这样动画里每一帧图标都正好铺满卡片，不会露出裁切。
    NSMutableArray *iconPositions = [NSMutableArray arrayWithCapacity:steps + 1];
    for (NSValue *value in bounds) {
        CGSize size = value.CGRectValue.size;
        [iconPositions addObject:[NSValue valueWithCGPoint:CGPointMake(size.width / 2.0, size.height / 2.0)]];
    }
    // 必须在同一个事务里提交并立刻 flush：宿主开窗那段同步代码就在下一行开始，
    // 晚一帧提交，动画的起点就晚一帧（卡片会先定住一下再走）。
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.bounds = CGRectMake(0, 0, toRect.size.width, toRect.size.height);
    self.layer.position = toCenter;
    self.layer.cornerRadius = toRadius;
    [self.layer addAnimation:keyframe(@"bounds", bounds) forKey:LCOSCurtainBoundsKey];
    [self.layer addAnimation:keyframe(@"position", positions) forKey:LCOSCurtainPositionKey];
    [self.layer addAnimation:keyframe(@"cornerRadius", radii) forKey:LCOSCurtainRadiusKey];
    if (self.iconLayer) {
        CGSize toSize = toRect.size;
        self.iconLayer.bounds = CGRectMake(0, 0, toSize.width, toSize.height);
        self.iconLayer.position = CGPointMake(toSize.width / 2.0, toSize.height / 2.0);
        [self.iconLayer addAnimation:keyframe(@"bounds", bounds) forKey:LCOSCurtainIconBoundsKey];
        [self.iconLayer addAnimation:keyframe(@"position", iconPositions) forKey:LCOSCurtainIconPositionKey];
        // 图标 2–3 帧就淡掉（参考录像 33ms 还亮、67ms 全黑），后面整段是黑卡。
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @(1.0);
        fade.toValue = @(0.0);
        fade.duration = MAX(0.01, iconFadeTime);
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn];
        fade.fillMode = kCAFillModeForwards;
        fade.removedOnCompletion = NO;
        self.iconLayer.opacity = 0.0f;
        [self.iconLayer addAnimation:fade forKey:LCOSCurtainIconFadeKey];
    }
    [CATransaction commit];
}

- (CGRect)stopGeometryAnimationFreezingRect:(CGRect)fromRect
                                     toRect:(CGRect)toRect
                                     radius:(CGFloat *)outRadius
                                   progress:(CGFloat *)outProgress {
    CALayer *cardPresentation = self.layer.presentationLayer ?: self.layer;
    CALayer *iconPresentation = self.iconLayer.presentationLayer ?: self.iconLayer;
    CGRect visualBounds = cardPresentation.bounds;
    CGPoint visualCenter = cardPresentation.position;
    CGFloat visualRadius = cardPresentation.cornerRadius;
    CGFloat visualIconOpacity = iconPresentation ? iconPresentation.opacity : 1.0f;
    CGFloat span = toRect.size.width - fromRect.size.width;
    CGFloat progress = span > 1.0
        ? (visualBounds.size.width - fromRect.size.width) / span
        : 1.0;
    progress = MAX(0.0, MIN(0.999, progress));
    [self.layer removeAnimationForKey:LCOSCurtainBoundsKey];
    [self.layer removeAnimationForKey:LCOSCurtainPositionKey];
    [self.layer removeAnimationForKey:LCOSCurtainRadiusKey];
    [self.iconLayer removeAnimationForKey:LCOSCurtainIconBoundsKey];
    [self.iconLayer removeAnimationForKey:LCOSCurtainIconPositionKey];
    [self.iconLayer removeAnimationForKey:LCOSCurtainIconFadeKey];
    // 停动画后模型层会立刻回到终态，所以同一个 runloop 里马上写回眼前这一帧：
    // 交接那一帧既不会闪一张全屏黑卡，也不会闪一下"图标已经没了"。
    [self applyRect:CGRectMake(CGRectGetMidX(visualCenter) - visualBounds.size.width / 2.0,
                               CGRectGetMidY(visualCenter) - visualBounds.size.height / 2.0,
                               visualBounds.size.width, visualBounds.size.height)
             radius:visualRadius];
    [self setIconAlpha:visualIconOpacity];
    if (outRadius) *outRadius = visualRadius;
    if (outProgress) *outProgress = progress;
    return CGRectMake(visualCenter.x - visualBounds.size.width / 2.0,
                      visualCenter.y - visualBounds.size.height / 2.0,
                      visualBounds.size.width, visualBounds.size.height);
}

@end
