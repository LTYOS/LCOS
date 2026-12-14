//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有三组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 卡内两样东西：卡底 = 图标主色（16×16 降采样取一次），卡内正中 = 正方形
//      图标（宽 = 卡宽、圆角按桌面图标比例遮罩、全程不拉伸）；
//   3. 图标的进出：整段留着，客应用首帧到了跟卡一起淡掉；回桌面淡入、缩到图标位
//      时正好叠在桌面图标上。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLayout.h"
#import <string.h>

static NSString *const LCOSCurtainTransformKey = @"lcos.curtain.transform";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainIconFadeKey = @"lcos.curtain.icon.fade";

#pragma mark - 图标：主色 + 桌面弧度（不拉伸）

// v1.0.178：卡片不再是"把图标拉伸铺满"，而是
//   · 卡底 = 图标主色（一次 16×16 降采样，主线程、单张、1KB 栈缓冲）；
//   · 卡内 = 正方形图标，宽 = 卡宽、上下居中、圆角按桌面图标的比例遮罩，绝不拉伸。
// 起播第一帧它是 68.5×68.5 + 圆角 20（就是桌面图标本人），落地那一帧还是同一个
// 形状——白描边不会被拉成方框、四角不会冒出黑楔子，因为根本没有拉伸。
//
// 上一版那套"逐像素扫描整张原图 + 重绘 + 拷 CFData 再按行距读"的实现在真机上两次
// 把宿主带走（v1.0.176 打开应用时、v1.0.177 建桌面时，53 张批量跑更是必崩），
// 已经整段删除。这里只留一个固定 16×16 的小降采样：缓冲大小是编译期常量，
// 不存在行距/长度推算，也不在后台队列上批量跑。

static const size_t kLCOSCurtainTintSide = 16;
// 桌面图标 68.5 宽、圆角 20 → 0.292。拿不到布局值时用它兜底。
static const CGFloat kLCOSCurtainIconCornerFallback = 0.292;

static NSMapTable *LCOSCurtainTintCache(void) {
    static NSMapTable *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSMapTable mapTableWithKeyOptions:(NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality)
                                      valueOptions:NSPointerFunctionsStrongMemory];
    });
    return cache;
}

// 图标主色：把图标画进 16×16 的 RGBA 缓冲（栈上 1KB），取不透明像素的平均色。
// 只在主线程、只对点击的那一个图标算一次，结果按 UIImage 缓存。
// 任何一步拿不到东西就返回 nil —— 卡底退回黑/深色，卡片照常工作，绝不在这里赌。
static UIColor *LCOSCurtainTintColor(UIImage *icon) {
    if (!icon || !icon.CGImage) return nil;
    @synchronized(LCOSCurtainTintCache()) {
        id cached = [LCOSCurtainTintCache() objectForKey:icon];
        if ([cached isKindOfClass:UIColor.class]) return cached;
        if (cached) return nil;   // NSNull：算过一次但没算出来
    }
    UIColor *color = nil;
    @try {
        uint8_t pixels[kLCOSCurtainTintSide * kLCOSCurtainTintSide * 4];
        memset(pixels, 0, sizeof(pixels));
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        if (space) {
            CGContextRef context = CGBitmapContextCreate(pixels, kLCOSCurtainTintSide, kLCOSCurtainTintSide,
                                                         8, kLCOSCurtainTintSide * 4, space,
                                                         kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
            CGColorSpaceRelease(space);
            if (context) {
                CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
                CGContextDrawImage(context, CGRectMake(0, 0, kLCOSCurtainTintSide, kLCOSCurtainTintSide), icon.CGImage);
                CGContextRelease(context);
                CGFloat sumR = 0, sumG = 0, sumB = 0;
                NSUInteger count = 0;
                for (size_t i = 0; i < kLCOSCurtainTintSide * kLCOSCurtainTintSide; i++) {
                    const uint8_t *px = pixels + i * 4;
                    if (px[3] < 128) continue;   // 图标的透明圆角不算
                    sumR += px[0];
                    sumG += px[1];
                    sumB += px[2];
                    count += 1;
                }
                if (count > 0) {
                    color = [UIColor colorWithRed:(sumR / count) / 255.0
                                            green:(sumG / count) / 255.0
                                             blue:(sumB / count) / 255.0
                                            alpha:1.0];
                }
            }
        }
    } @catch (NSException *exception) {
        color = nil;
    }
    @synchronized(LCOSCurtainTintCache()) {
        [LCOSCurtainTintCache() setObject:(color ?: NSNull.null) forKey:icon];
    }
    return color;
}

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

@interface LCOSLaunchCurtain ()
@property (nonatomic, strong, nullable) UIImageView *baseView;
/// 卡内的正方形图标：宽 = 卡宽、上下居中、圆角按桌面比例遮罩，全程不拉伸。
@property (nonatomic, strong, nullable) UIImageView *iconView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 判据日志用：fill=#RRGGBB src=WxH（取不到主色时 fill=none）。
@property (nonatomic, copy) NSString *iconDiagnostics;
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
        // 卡底 = 图标主色（冷启动）。热启动保持透明：底下就是应用活画面。
        UIColor *tint = LCOSCurtainTintColor(icon);
        if (opaqueBase && tint) curtain.backgroundColor = tint;
        // 卡内图标：正方形、宽度 = 卡宽、上下居中、圆角按桌面比例遮罩。全程不拉伸。
        UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
        // 正方形框 + aspectFill：方图正好铺满，万一不是方图也只裁不拉。
        iconView.contentMode = UIViewContentModeScaleAspectFill;
        iconView.clipsToBounds = YES;
        iconView.userInteractionEnabled = NO;
        iconView.layer.cornerCurve = kCACornerCurveContinuous;
        [curtain addSubview:iconView];
        curtain.iconView = iconView;
        CGFloat red = 0, green = 0, blue = 0, alpha = 0;
        CGSize sourceSize = icon.size;
        if (tint && [tint getRed:&red green:&green blue:&blue alpha:&alpha]) {
            curtain.iconDiagnostics = [NSString stringWithFormat:
                @"fill=#%02X%02X%02X src=%.0fx%.0f",
                (unsigned)(red * 255.0), (unsigned)(green * 255.0), (unsigned)(blue * 255.0),
                sourceSize.width, sourceSize.height];
        } else {
            curtain.iconDiagnostics = [NSString stringWithFormat:
                @"fill=none src=%.0fx%.0f", sourceSize.width, sourceSize.height];
        }
    }

    // 没有图标的卡（理论上只可能是兜底）也留一条能分辨的判据，别让日志打出 (null)。
    if (curtain.iconDiagnostics.length == 0) curtain.iconDiagnostics = @"fill=none";
    return curtain;
}

- (BOOL)hasBaseImage {
    return self.baseView != nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseView.frame = self.bounds;
    CGSize size = self.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return;
    UIImageView *iconView = self.iconView;
    if (iconView) {
        // 正方形、宽度 = 卡宽、上下居中：卡缩到图标位那一帧，它就是桌面图标本身
        //（68.5×68.5、圆角 20），交棒和落地都不需要再改一次形状。
        CGFloat side = size.width;
        iconView.frame = CGRectMake(0.0, (size.height - side) / 2.0, side, side);
        iconView.layer.cornerRadius = side * LCOSCurtainIconCornerRatio();
    }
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

- (void)resetScaleAnimationToCenter:(CGPoint)center scale:(CGFloat)scale {
    [self.layer removeAnimationForKey:LCOSCurtainTransformKey];
    [self.layer removeAnimationForKey:LCOSCurtainPositionKey];
    [self applyScale:scale center:center];
}

- (void)setIconAlpha:(CGFloat)alpha {
    if (!self.iconView) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.iconView.alpha = MAX(0.0f, MIN(1.0f, (float)alpha));
    [CATransaction commit];
}

- (void)revealIconIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay {
    if (!self.iconView) return;
    UIViewAnimationOptions options = UIViewAnimationOptionCurveEaseIn;
    if (delay > 0.001) options |= UIViewAnimationOptionBeginFromCurrentState;
    [UIView animateWithDuration:MAX(0.01, duration) delay:MAX(0.0, delay) options:options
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
    CALayer *layer = self.iconView.layer;
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @(1.0);
    fade.toValue = @(0.0);
    fade.duration = MAX(0.01, duration);
    // 线性：第一帧就走、第二帧正好一半。EaseIn 会让图标在大半个屏幕时还亮着，
    // 真机上就是"图标都放到半屏了才看到卡"。
    fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    fade.fillMode = kCAFillModeForwards;
    fade.removedOnCompletion = NO;
    layer.opacity = 0.0f;
    [layer addAnimation:fade forKey:LCOSCurtainIconFadeKey];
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

@end
