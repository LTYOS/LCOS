//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定圆角 62、只做等比缩放。
//  这里只有三组东西：
//   1. 起播用的 CA 关键帧（transform.scale + position），主线程被宿主建窗占住
//      时也照走；
//   2. 图标怎么铺满卡片：先分析图标（裁掉透明四角、白描边、取主色），再用三段
//      把中间原样、上下拉伸地拉满，卡底垫图标主色；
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
// 白描边检测：只在图标最外 35% 里找"细的亮带"，太长太宽的亮带（白底图标）不算描边。
static const CGFloat kLCOSCurtainRingScanLimit = 0.35;
static const CGFloat kLCOSCurtainRingMaxThickness = 0.15;

#pragma mark - 图标分析（透明四角 / 白描边 / 主色）

// 图标是 iOS 那种圆角方块：四个角是透明的，不少还带一圈白描边。
// 直接铺满卡片会得到两个结果：四角被纵向放大成黑色楔子、白描边被拉成一个大方框。
// 这里一次性分析出铺满能用的三样东西：
//   1. core  —— 裁到白描边以内；没有描边就是原图。裁完不再有会放大的贴边透明角；
//   2. color —— 图标最外圈不透明像素的平均色，垫在卡底，保证四角一定有颜色；
//   3. inset —— 裁掉了多少（判据日志用）。
//
// v1.0.177：这段逐像素代码**不在起播路径上**。
//   · 结果按 UIImage 缓存（弱键；LCAppModel 持有的图标指针稳定）；
//   · 缓存由 -LCOSCurtainPrewarmIcon() 在后台串行队列里填（桌面建网格时预热）；
//   · 起播时只读缓存，没算好就用原图——最多"没铺满"，绝不在点击那一刻跑像素代码。
typedef struct {
    UIImage *__unsafe_unretained core;
    UIColor *__unsafe_unretained edgeColor;
    CGFloat inset;
} LCOSCurtainIconInfo;

static LCOSCurtainIconInfo LCOSCurtainIconInfoMake(UIImage *icon) {
    LCOSCurtainIconInfo info;
    info.core = icon;
    info.edgeColor = nil;
    info.inset = 0;
    return info;
}

static NSMapTable *LCOSCurtainIconCache(void) {
    static NSMapTable *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSMapTable mapTableWithKeyOptions:(NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality)
                                      valueOptions:NSPointerFunctionsStrongMemory];
    });
    return cache;
}

// 只读缓存。主线程起播路径上唯一允许做的事：一次字典查找。
static LCOSCurtainIconInfo LCOSCurtainIconInfoForIcon(UIImage *icon) {
    LCOSCurtainIconInfo info = LCOSCurtainIconInfoMake(icon);
    if (!icon || !icon.CGImage) return info;
    @synchronized(LCOSCurtainIconCache()) {
        NSArray *cached = [LCOSCurtainIconCache() objectForKey:icon];
        if (cached.count != 3) return info;
        id core = cached[0];
        id color = cached[1];
        info.core = [core isKindOfClass:UIImage.class] ? core : icon;
        info.edgeColor = [color isKindOfClass:UIColor.class] ? color : nil;
        info.inset = [cached[2] doubleValue];
    }
    return info;
}

static BOOL LCOSCurtainPixelIsWhitish(const uint8_t *px) {
    // 8bpc + 32Big：每像素 R,G,B,A。亮且接近中性色才算"白描边"。
    NSInteger r = px[0], g = px[1], b = px[2];
    NSInteger maxC = MAX(r, MAX(g, b));
    NSInteger minC = MIN(r, MIN(g, b));
    return maxC >= 180 && (maxC - minC) <= 60;
}

// 真正的分析。只在后台队列里跑；进来之前所有尺寸/指针都校验过，出去之前所有
// CF 对象都有对应的释放。任何一步拿不到东西就返回"原图"。
static LCOSCurtainIconInfo LCOSCurtainAnalyzeIconUnsafe(UIImage *icon, CGImageRef source,
                                                        size_t width, size_t height) {
    LCOSCurtainIconInfo info = LCOSCurtainIconInfoMake(icon);
    size_t bytesPerRow = width * 4;
    uint8_t *buffer = calloc(height, bytesPerRow);
    if (!buffer) return info;
    // 色彩空间可能创建失败：不判空就 CGColorSpaceRelease(NULL) 会当场 abort。
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    if (!space) {
        free(buffer);
        return info;
    }
    CGContextRef context = CGBitmapContextCreate(buffer, width, height, 8, bytesPerRow, space,
                                                 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) {
        free(buffer);
        return info;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), source);
    // 拷成 CGImage 自己的数据，再释放上下文和临时 buffer：读到的行序就是图的行序
    //（第 0 行 = 图上边），和 -CGImageCreateWithImageInRect: 的坐标一致。
    CGImageRef flattened = CGBitmapContextCreateImage(context);
    CFDataRef data = NULL;
    size_t rowBytes = 0;
    if (flattened) {
        CGDataProviderRef provider = CGImageGetDataProvider(flattened);
        if (provider) {
            data = CGDataProviderCopyData(provider);
            rowBytes = CGImageGetBytesPerRow(flattened);
        }
        CGImageRelease(flattened);
    }
    CGContextRelease(context);
    free(buffer);
    if (!data) return info;
    const uint8_t *bytes = CFDataGetBytePtr(data);
    CFIndex length = CFDataGetLength(data);
    // 越界读就是 EXC_BAD_ACCESS：读之前必须确认"这一整块数据真的够高度 × 行距"，
    // 而且行距至少放得下一行像素。
    if (!bytes || rowBytes < width * 4 || length < 0 ||
        (size_t)length < rowBytes * (size_t)height) {
        CFRelease(data);
        return info;
    }

    size_t minX = width, minY = height, maxX = 0, maxY = 0;
    BOOL any = NO;
    for (size_t y = 0; y < height; y++) {
        const uint8_t *row = bytes + y * rowBytes;
        for (size_t x = 0; x < width; x++) {
            if (row[x * 4 + 3] < 8) continue;
            any = YES;
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
        }
    }
    if (!any) {
        CFRelease(data);
        return info;
    }
    const size_t boxW = maxX - minX + 1;
    const size_t boxH = maxY - minY + 1;
    const size_t minSide = MIN(boxW, boxH);
    if (minSide < 4) {
        CFRelease(data);
        return info;
    }

    // 主色：最外一圈不透明像素的平均色（透明角跳过）。这圈就是图标自己的底色。
    CGFloat sumR = 0, sumG = 0, sumB = 0;
    NSInteger count = 0;
    const size_t ringWidth = MAX((size_t)1, minSide / 50);
    for (size_t y = minY; y <= maxY; y++) {
        for (size_t x = minX; x <= maxX; x++) {
            BOOL onBorder = (x < minX + ringWidth) || (x + ringWidth > maxX) ||
                            (y < minY + ringWidth) || (y + ringWidth > maxY);
            if (!onBorder) continue;
            const uint8_t *px = bytes + y * rowBytes + x * 4;
            if (px[3] < 200) continue;
            sumR += px[0]; sumG += px[1]; sumB += px[2];
            count += 1;
        }
    }
    if (count > 0) {
        info.edgeColor = [UIColor colorWithRed:(sumR / count) / 255.0
                                         green:(sumG / count) / 255.0
                                          blue:(sumB / count) / 255.0
                                         alpha:1.0];
    }

    // 白描边：从四条边中线往里扫，找"细亮带"。取四个方向最深的那一条，裁到它内侧；
    // 整片都亮的图标（白底）不算描边，inset 保持 0。
    size_t insetPx = 0;
    const size_t scanLimit = (size_t)(minSide * kLCOSCurtainRingScanLimit);
    const size_t maxThickness = MAX((size_t)2, (size_t)(minSide * kLCOSCurtainRingMaxThickness));
    for (NSInteger d = 0; d < 4; d++) {
        BOOL horizontal = (d < 2);
        BOOL fromFar = ((d % 2) == 1);
        size_t travel = horizontal ? boxW : boxH;
        size_t runStart = 0, runLength = 0;
        for (size_t i = 0; i < scanLimit && i < travel; i++) {
            size_t step = fromFar ? (travel - 1 - i) : i;
            size_t x = horizontal ? (minX + step) : (minX + boxW / 2);
            size_t y = horizontal ? (minY + boxH / 2) : (minY + step);
            const uint8_t *px = bytes + y * rowBytes + x * 4;
            BOOL whitish = (px[3] >= 180) && LCOSCurtainPixelIsWhitish(px);
            if (whitish) {
                if (runLength == 0) runStart = i;
                runLength += 1;
            } else if (runLength > 0) {
                if (runLength <= maxThickness && runStart + runLength > insetPx) {
                    insetPx = runStart + runLength;
                }
                runLength = 0;
            }
        }
        if (runLength > 0 && runLength <= maxThickness && runStart + runLength > insetPx) {
            insetPx = runStart + runLength;
        }
    }
    CFRelease(data);

    if (insetPx > 0) insetPx += MAX((size_t)1, minSide / 100);
    // 裁太多会把图形本身裁掉：最多每边裁到 34%（剩下 32%）。
    size_t maxInset = (size_t)(minSide * 0.34);
    if (insetPx > maxInset) insetPx = maxInset;
    if (insetPx * 2 + 2 >= boxW || insetPx * 2 + 2 >= boxH) insetPx = 0;
    info.inset = minSide > 0 ? (CGFloat)insetPx / (CGFloat)minSide : 0;

    if (insetPx > 0 || minX > 0 || minY > 0 || boxW != width || boxH != height) {
        CGRect crop = CGRectMake((CGFloat)(minX + insetPx), (CGFloat)(minY + insetPx),
                                 (CGFloat)(boxW - insetPx * 2), (CGFloat)(boxH - insetPx * 2));
        if (!CGRectIsEmpty(crop)) {
            CGImageRef cropped = CGImageCreateWithImageInRect(source, crop);
            if (cropped) {
                UIImage *core = [UIImage imageWithCGImage:cropped scale:icon.scale orientation:icon.imageOrientation];
                CGImageRelease(cropped);
                if (core) info.core = core;
            }
        }
    }
    return info;
}

// 分析入口：所有"可能崩"的部分都在 @try 里，失败就当没分析过（用原图）。
// 调用方必须是后台队列（见 -LCOSCurtainPrewarmIcon）。
static LCOSCurtainIconInfo LCOSCurtainAnalyzeIcon(UIImage *icon) {
    LCOSCurtainIconInfo info = LCOSCurtainIconInfoMake(icon);
    if (!icon || !icon.CGImage) return info;
    if (icon.imageOrientation != UIImageOrientationUp) return info;
    CGImageRef source = icon.CGImage;
    size_t width = CGImageGetWidth(source);
    size_t height = CGImageGetHeight(source);
    if (width < 8 || height < 8 || width > 2048 || height > 2048) return info;
    @try {
        return LCOSCurtainAnalyzeIconUnsafe(icon, source, width, height);
    } @catch (NSException *exception) {
        return info;
    }
}

static dispatch_queue_t LCOSCurtainIconQueue(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create("com.ltyos.lcos.curtain.icon", DISPATCH_QUEUE_SERIAL);
        dispatch_set_target_queue(queue, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    });
    return queue;
}

void LCOSCurtainPrewarmIcon(UIImage *icon) {
    if (!icon || !icon.CGImage) return;
    if (icon.imageOrientation != UIImageOrientationUp) return;
    @synchronized(LCOSCurtainIconCache()) {
        if ([LCOSCurtainIconCache() objectForKey:icon]) return;
        // 先占位：同一个图标被预热两次时，第二次直接返回，不会算两遍。
        [LCOSCurtainIconCache() setObject:@[icon, NSNull.null, @0.0] forKey:icon];
    }
    dispatch_async(LCOSCurtainIconQueue(), ^{
        LCOSCurtainIconInfo info = LCOSCurtainAnalyzeIcon(icon);
        NSArray *value = @[info.core ?: icon, info.edgeColor ?: NSNull.null, @(info.inset)];
        @synchronized(LCOSCurtainIconCache()) {
            [LCOSCurtainIconCache() setObject:value forKey:icon];
        }
    });
}

@interface LCOSLaunchCurtain ()
@property (nonatomic, strong, nullable) UIImageView *baseView;
/// 三段铺满的图标：三个 layer 切同一张图的 contentsRect，中间那段不变形。
@property (nonatomic, strong, nullable) UIView *iconStretchView;
/// 收尾用的方形图标：回桌面最后交棒给桌面图标时用原图、原尺寸。
@property (nonatomic, strong, nullable) UIImageView *iconSquareView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 铺满用图标（裁过描边）的高宽比：中间段的高度按它算，才不会把图形本身拉变形。
@property (nonatomic, assign) CGFloat iconContentAspect;
/// 判据日志用：core=… fill=#RRGGBB inset=… src=WxH。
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
        // 只读缓存：预热没算好（或算失败）就是原图，起播那一刻不跑像素代码。
        LCOSCurtainIconInfo info = LCOSCurtainIconInfoForIcon(icon);
        UIImage *core = info.core ?: icon;
        // 卡底改成图标主色：图标自己的四个角是透明的，垫在图下面的这一层必须是
        // 它的底色，不能是黑色（那就是真机截图里卡四角那圈黑楔子）。
        if (opaqueBase && info.edgeColor) curtain.backgroundColor = info.edgeColor;
        UIView *stretch = [[UIView alloc] initWithFrame:CGRectZero];
        stretch.userInteractionEnabled = NO;
        CGImageRef contentImage = core.CGImage;
        CGFloat contentsScale = core.scale > 0 ? core.scale : UIScreen.mainScreen.scale;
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
        CGSize contentSize = core.size;
        CGSize sourceSize = icon.size;
        curtain.iconContentAspect = (contentSize.width > 0.5) ? contentSize.height / contentSize.width : 1.0;
        CGFloat red = 0, green = 0, blue = 0, alpha = 0;
        if (info.edgeColor && [info.edgeColor getRed:&red green:&green blue:&blue alpha:&alpha]) {
            curtain.iconDiagnostics = [NSString stringWithFormat:
                @"core=%.2f fill=#%02X%02X%02X src=%.0fx%.0f content=%.0fx%.0f",
                info.inset, (unsigned)(red * 255.0), (unsigned)(green * 255.0), (unsigned)(blue * 255.0),
                sourceSize.width, sourceSize.height, contentSize.width, contentSize.height];
        } else {
            curtain.iconDiagnostics = [NSString stringWithFormat:
                @"core=%.2f fill=none src=%.0fx%.0f content=%.0fx%.0f",
                info.inset, sourceSize.width, sourceSize.height,
                contentSize.width, contentSize.height];
        }
    }
    // 没有图标的卡（理论上只可能是兜底）也留一条能分辨的判据，别让日志打出 (null)。
    if (curtain.iconDiagnostics.length == 0) curtain.iconDiagnostics = @"core=0 fill=none";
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
    if (self.iconStretchView) {
        self.iconStretchView.frame = self.bounds;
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
