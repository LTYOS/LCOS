//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有三组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 图标怎么铺满卡：先按 alpha 包围盒裁掉透明边，再用三段（中间不变、上下
//      拉伸）拉满，最后整体放大 5%——图标自带的描边被推到卡外裁掉；
//   3. 图标的进出：点击两帧淡出；回桌面淡入、最后收成正方形交棒。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSAppearanceBridge.h"

static NSString *const LCOSCurtainTransformKey = @"lcos.curtain.transform";
static NSString *const LCOSCurtainPositionKey = @"lcos.curtain.position";
static NSString *const LCOSCurtainIconFadeKey = @"lcos.curtain.icon.fade";

// 铺满卡片时中间那一段的占比：中间 60% 按原比例，上下各 20% 朝外拉伸。
// 用户要的是"中间不变、上下部分拉伸"——整张非等比拉伸会把图标自己的白描边
// 一起拉成两倍粗，看起来就是"没铺满 / 有黑边"。
static const CGFloat kLCOSCurtainIconMiddleFraction = 0.6;
// 图标在卡里再放大 5%（卡 clipsToBounds 裁掉多出来的边）：图标外围那圈白描边
// 被推到卡边之外，卡边上看不到白线。
static const CGFloat kLCOSCurtainIconOverscan = 1.05;

#pragma mark - 图标的 alpha 包围盒

// 图标图里常带一圈透明内边距（桌面图标外面那圈其实是壁纸透出来的）。直接铺满
// 卡片时，这圈透明边会被一起放大，看起来就是"没铺满、有黑边"。
// 这里按图标缓存一次裁边后的图：同一个 UIImage 只算一次（LCAppInfo 的图标在
// LCOSAppModel 里是缓存的，指针稳定）。
static UIImage *LCOSCurtainIconCroppedToContent(UIImage *icon) {
    if (!icon || !icon.CGImage) return icon;
    if (icon.imageOrientation != UIImageOrientationUp) return icon;
    static NSMapTable *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSMapTable mapTableWithKeyOptions:(NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality)
                                      valueOptions:NSPointerFunctionsStrongMemory];
    });
    UIImage *cached = [cache objectForKey:icon];
    if (cached) return cached;

    CGImageRef source = icon.CGImage;
    size_t width = CGImageGetWidth(source);
    size_t height = CGImageGetHeight(source);
    if (width < 4 || height < 4 || width > 2048 || height > 2048) return icon;

    size_t bytesPerRow = width * 4;
    uint8_t *buffer = calloc(height, bytesPerRow);
    if (!buffer) return icon;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(buffer, width, height, 8, bytesPerRow, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) {
        free(buffer);
        return icon;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), source);
    // 先把像素拷成 CGImage 自己的数据，再释放上下文和那份临时 buffer：
    // 这样读到的行序就是图的行序（第 0 行 = 图上边），不会把 bbox 上下判断反。
    CGImageRef flattened = CGBitmapContextCreateImage(context);
    CFDataRef data = flattened ? CGDataProviderCopyData(CGImageGetDataProvider(flattened)) : NULL;
    size_t rowBytes = flattened ? CGImageGetBytesPerRow(flattened) : 0;
    CGImageRelease(flattened);
    CGContextRelease(context);
    free(buffer);
    if (!data) return icon;

    const UInt8 *bytes = CFDataGetBytePtr(data);
    size_t minX = width, minY = height, maxX = 0, maxY = 0;
    BOOL any = NO;
    for (size_t y = 0; y < height; y++) {
        const UInt8 *row = bytes + y * rowBytes;
        for (size_t x = 0; x < width; x++) {
            // 8bpc + 32Big：每像素 R,G,B,A。
            if (row[x * 4 + 3] < 8) continue;
            any = YES;
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
        }
    }
    CFRelease(data);
    // 整张都不透明、或者整张都透明：没有可裁的边，直接用原图。
    if (!any) return icon;
    if (minX == 0 && minY == 0 && maxX == width - 1 && maxY == height - 1) return icon;

    CGRect crop = CGRectMake((CGFloat)minX, (CGFloat)minY,
                             (CGFloat)(maxX - minX + 1), (CGFloat)(maxY - minY + 1));
    CGImageRef cropped = CGImageCreateWithImageInRect(source, crop);
    if (!cropped) return icon;
    UIImage *result = [UIImage imageWithCGImage:cropped scale:icon.scale orientation:icon.imageOrientation];
    CGImageRelease(cropped);
    if (result) [cache setObject:result forKey:icon];
    return result ?: icon;
}

@interface LCOSLaunchCurtain ()
@property (nonatomic, strong, nullable) UIImageView *baseView;
/// 三段铺满的图标：三个 layer 切同一张图的 contentsRect，中间那段不变形。
@property (nonatomic, strong, nullable) UIView *iconStretchView;
/// 收尾用的方形图标：回桌面最后交棒给桌面图标时用原图、原尺寸。
@property (nonatomic, strong, nullable) UIImageView *iconSquareView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 裁边后图标的高宽比：铺满时中间段的高度按它算，才不会把图形本身拉变形。
@property (nonatomic, assign) CGFloat iconContentAspect;
/// 判据日志用：bands=3 overscan=1.05 src=WxH content=WxH。
@property (nonatomic, copy) NSString *iconDiagnostics;
/// 图标淡出只允许开始一次：启动图补进来时会再调一次，重加动画会把图标点亮再淡一遍。
@property (nonatomic, assign) BOOL iconFadeStarted;
/// 回桌面收尾只允许切一次：切过之后就不能再切回拉伸图标。
@property (nonatomic, assign) BOOL iconSettledToSquare;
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
        UIImage *content = LCOSCurtainIconCroppedToContent(icon);
        UIView *stretch = [[UIView alloc] initWithFrame:CGRectZero];
        stretch.userInteractionEnabled = NO;
        CGImageRef contentImage = content.CGImage;
        CGFloat contentsScale = content.scale > 0 ? content.scale : UIScreen.mainScreen.scale;
        // 上 / 中 / 下三段：中间 60% 保持原比例，上下各 20% 只做纵向拉伸。
        NSArray<NSValue *> *rects = @[
            [NSValue valueWithCGRect:CGRectMake(0.0, 0.0, 1.0, (1.0 - kLCOSCurtainIconMiddleFraction) / 2.0)],
            [NSValue valueWithCGRect:CGRectMake(0.0, (1.0 - kLCOSCurtainIconMiddleFraction) / 2.0,
                                                1.0, kLCOSCurtainIconMiddleFraction)],
            [NSValue valueWithCGRect:CGRectMake(0.0, 1.0 - (1.0 - kLCOSCurtainIconMiddleFraction) / 2.0,
                                                1.0, (1.0 - kLCOSCurtainIconMiddleFraction) / 2.0)],
        ];
        for (NSValue *rect in rects) {
            CALayer *band = [CALayer layer];
            band.contents = (__bridge id)contentImage;
            band.contentsScale = contentsScale;
            band.contentsGravity = kCAGravityResize;
            band.contentsRect = rect.CGRectValue;
            [stretch.layer addSublayer:band];
        }
        [curtain addSubview:stretch];
        curtain.iconStretchView = stretch;
        // 收尾的方形图标用原图：桌面图标就是这个方框里的样子，交棒时才不会跳。
        UIImageView *square = [[UIImageView alloc] initWithImage:icon];
        square.contentMode = UIViewContentModeScaleToFill;
        square.alpha = 0.0;
        square.userInteractionEnabled = NO;
        [curtain addSubview:square];
        curtain.iconSquareView = square;
        CGSize contentSize = content.size;
        CGSize sourceSize = icon.size;
        curtain.iconContentAspect = (contentSize.width > 0.5) ? contentSize.height / contentSize.width : 1.0;
        curtain.iconDiagnostics = [NSString stringWithFormat:
            @"bands=3 overscan=%.2f src=%.0fx%.0f content=%.0fx%.0f",
            kLCOSCurtainIconOverscan, sourceSize.width, sourceSize.height,
            contentSize.width, contentSize.height];
    }
    // 没有图标的卡（理论上只可能是兜底）也留一条能分辨的判据，别让日志打出 (null)。
    if (curtain.iconDiagnostics.length == 0) curtain.iconDiagnostics = @"bands=0";
    return curtain;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseView.frame = self.bounds;
    CGSize size = self.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return;
    if (self.iconStretchView) {
        // 5% overscan：多出来的那一圈由卡的圆角矩形裁掉。
        CGFloat width = size.width * kLCOSCurtainIconOverscan;
        CGFloat height = size.height * kLCOSCurtainIconOverscan;
        self.iconStretchView.frame = CGRectMake((size.width - width) / 2.0,
                                                (size.height - height) / 2.0,
                                                width, height);
        [self layoutIconBands];
    }
    if (self.iconSquareView) self.iconSquareView.frame = [self iconSquareFrame];
}

- (void)layoutIconBands {
    UIView *stretch = self.iconStretchView;
    NSArray<CALayer *> *bands = stretch.layer.sublayers;
    if (bands.count < 3) return;
    CGSize size = stretch.bounds.size;
    if (size.width < 1.0 || size.height < 1.0) return;
    CGFloat aspect = self.iconContentAspect > 0.01 ? self.iconContentAspect : 1.0;
    CGFloat middle = size.width * kLCOSCurtainIconMiddleFraction * aspect;
    if (middle > size.height) middle = size.height;
    CGFloat outer = (size.height - middle) / 2.0;
    bands[0].frame = CGRectMake(0.0, 0.0, size.width, outer);
    bands[1].frame = CGRectMake(0.0, outer, size.width, middle);
    bands[2].frame = CGRectMake(0.0, outer + middle, size.width, outer);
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
        if (self.iconStretchView) [self insertSubview:base belowSubview:self.iconStretchView];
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
    if (!self.iconStretchView) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.iconStretchView.alpha = MAX(0.0f, MIN(1.0f, (float)alpha));
    [CATransaction commit];
}

- (void)revealIconIn:(CFTimeInterval)duration delay:(CFTimeInterval)delay {
    if (!self.iconStretchView) return;
    UIViewAnimationOptions options = UIViewAnimationOptionCurveEaseIn;
    if (delay > 0.001) options |= UIViewAnimationOptionBeginFromCurrentState;
    [UIView animateWithDuration:MAX(0.01, duration) delay:MAX(0.0, delay) options:options
                     animations:^{
        self.iconStretchView.alpha = 1.0;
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
    if (!self.iconStretchView) return;
    if (self.iconFadeStarted) return;
    self.iconFadeStarted = YES;
    CALayer *layer = self.iconStretchView.layer;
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

#pragma mark - 回桌面收尾

// 收尾这一下不缩放、只换图：卡已经缩到图标位附近，拉伸图标淡出、方形图标淡入。
// 两边都是同一张图、同一个中心，交棒给桌面图标时不会跳。
- (void)animateIconToSquareWithDuration:(CFTimeInterval)duration {
    if (!self.iconStretchView || !self.iconSquareView) return;
    if (self.iconSettledToSquare) return;
    self.iconSettledToSquare = YES;
    [UIView animateWithDuration:MAX(0.01, duration) delay:0
                        options:UIViewAnimationOptionCurveEaseIn | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.iconStretchView.alpha = 0.0;
        self.iconSquareView.alpha = 1.0;
    } completion:nil];
}

@end
