//
//  LCOSLocalTextShadow.m
//  LCOS.dylib
//
//  v1.0.206 局部文字阴影：壁纸按视图宽高比生成约 1/4 点尺寸的 sRGB 网格，
//  按标签所在壁纸本地坐标取平均线性亮度。只做采样与阈值判断；
//  文字阴影由 LCOSAppIconView 按开关写到 nameLabel.layer（v1.0.207）。
//
//  v1.0.205 的实现先 UIGraphicsImageRenderer 渲成 64×64 再 CGBitmapContext 二次绘制，
//  二次绘制前又翻了一次 CTM（读回时第 0 行对应壁纸底部，疑似上下镜像），且网格与视图
//  宽高比不一致、只按 image 缓存。v1.0.206 改为单次 CGBitmapContext 直接画、按 image+
//  视图尺寸缓存，并输出自检日志，在真机上核对网格与标签采样值。
//

#import "LCOSLocalTextShadow.h"
#import "LCOSLogManager.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdlib.h>

const CGFloat kLCOSLocalTextShadowLumaThreshold = 0.30;

// 网格密度：每 1 点壁纸约 0.25 格（440×956 → 110×239），与视图保持同宽高比。
static const CGFloat kLCOSLumaGridPointsPerCell = 4.0;
static const NSInteger kLCOSLumaSampleLogLimit = 8;

static UIImage *sCachedWallpaperImage = nil;
static CGSize sCachedWallpaperViewSize = {0.0, 0.0};
static float *sLumaGrid = NULL;
static NSInteger sLumaGridWidth = 0;
static NSInteger sLumaGridHeight = 0;
static BOOL sHasLumaGrid = NO;
static NSInteger sSampleLogCount = 0;
static float sSrgbToLinear[256];
static dispatch_once_t sSrgbToLinearOnce;

static void LCOSInitSrgbToLinearTable(void) {
    dispatch_once(&sSrgbToLinearOnce, ^{
        for (NSUInteger i = 0; i < 256; i++) {
            CGFloat c = (CGFloat)i / 255.0;
            CGFloat linear = (c <= 0.04045) ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
            sSrgbToLinear[i] = (float)linear;
        }
    });
}

@interface LCOSLocalTextShadow ()
+ (void)buildLumaGridIfNeededForImage:(UIImage *)image viewSize:(CGSize)viewSize;
@end

@implementation LCOSLocalTextShadow

+ (void)invalidateCachedWallpaper {
    BOOL hadGrid = sHasLumaGrid;
    NSInteger oldW = sLumaGridWidth;
    NSInteger oldH = sLumaGridHeight;
    sCachedWallpaperImage = nil;
    sCachedWallpaperViewSize = CGSizeZero;
    if (sLumaGrid) {
        free(sLumaGrid);
        sLumaGrid = NULL;
    }
    sLumaGridWidth = 0;
    sLumaGridHeight = 0;
    sHasLumaGrid = NO;
    sSampleLogCount = 0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS TextShadow: cache invalidated hadGrid=%d grid=%ldx%ld t=%.3f",
        hadGrid ? 1 : 0, (long)oldW, (long)oldH, CACurrentMediaTime()]];
}

// 单次 CGBitmapContext：按 ScaleAspectFill 把壁纸铺满网格，sRGB 字节转线性亮度。
// 绘制用 UIKit 坐标（先翻 CTM 成 y 向下）；缓冲第 0 行即视觉顶部，不再二次翻转。
+ (void)buildLumaGridIfNeededForImage:(UIImage *)image viewSize:(CGSize)viewSize {
    if (sHasLumaGrid && sLumaGrid && sCachedWallpaperImage == image &&
        CGSizeEqualToSize(sCachedWallpaperViewSize, viewSize)) {
        return;
    }
    if (sHasLumaGrid || sCachedWallpaperImage) {
        // image 指针或视图尺寸变了：旧网格立即作废，不等 invalidate。
        if (sLumaGrid) {
            free(sLumaGrid);
            sLumaGrid = NULL;
        }
        sLumaGridWidth = 0;
        sLumaGridHeight = 0;
        sHasLumaGrid = NO;
        sSampleLogCount = 0;
    }
    sCachedWallpaperImage = image;
    sCachedWallpaperViewSize = viewSize;
    if (!image || !image.CGImage || viewSize.width <= 0.0 || viewSize.height <= 0.0) return;

    CFTimeInterval start = CACurrentMediaTime();
    NSInteger gridW = MAX(1, (NSInteger)lround(viewSize.width / kLCOSLumaGridPointsPerCell));
    NSInteger gridH = MAX(1, (NSInteger)lround(viewSize.height / kLCOSLumaGridPointsPerCell));
    size_t bytesPerRow = (size_t)gridW * 4;
    uint8_t *pixels = calloc((size_t)gridH * bytesPerRow, 1);
    float *grid = malloc(sizeof(float) * (size_t)gridW * (size_t)gridH);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = pixels && grid && colorSpace
        ? CGBitmapContextCreate(pixels, (size_t)gridW, (size_t)gridH, 8, bytesPerRow, colorSpace,
                                kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big)
        : NULL;
    if (colorSpace) CGColorSpaceRelease(colorSpace);
    if (!context) {
        free(pixels);
        free(grid);
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS TextShadow: grid build failed image=%@ view=%.1fx%.1f grid=%ldx%ld t=%.3f",
            image, viewSize.width, viewSize.height, (long)gridW, (long)gridH, CACurrentMediaTime()]];
        return;
    }

    CGSize imageSize = image.size;
    CGFloat scale = MAX((CGFloat)gridW / imageSize.width, (CGFloat)gridH / imageSize.height);
    CGFloat drawW = imageSize.width * scale;
    CGFloat drawH = imageSize.height * scale;
    CGRect drawRect = CGRectMake(((CGFloat)gridW - drawW) / 2.0, ((CGFloat)gridH - drawH) / 2.0,
                                 drawW, drawH);
    // 先铺黑：透明壁纸按黑底合成，和旧版 opaque 渲染口径一致。
    CGContextSetRGBFillColor(context, 0.0, 0.0, 0.0, 1.0);
    CGContextFillRect(context, CGRectMake(0.0, 0.0, gridW, gridH));
    CGContextTranslateCTM(context, 0.0, (CGFloat)gridH);
    CGContextScaleCTM(context, 1.0, -1.0);
    UIGraphicsPushContext(context);
    [image drawInRect:drawRect];
    UIGraphicsPopContext();
    CGContextRelease(context);

    LCOSInitSrgbToLinearTable();
    double sum = 0.0;
    double topSum = 0.0;
    double bottomSum = 0.0;
    float minLuma = 1.0f;
    float maxLuma = 0.0f;
    for (NSInteger y = 0; y < gridH; y++) {
        const uint8_t *row = pixels + (size_t)y * bytesPerRow;
        for (NSInteger x = 0; x < gridW; x++) {
            const uint8_t *px = row + (size_t)x * 4;
            float r = sSrgbToLinear[px[0]];
            float g = sSrgbToLinear[px[1]];
            float b = sSrgbToLinear[px[2]];
            float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
            grid[(size_t)y * (size_t)gridW + (size_t)x] = luma;
            sum += luma;
            if (luma < minLuma) minLuma = luma;
            if (luma > maxLuma) maxLuma = luma;
            if (y == 0) topSum += luma;
            if (y == gridH - 1) bottomSum += luma;
        }
    }
    free(pixels);

    sLumaGrid = grid;
    sLumaGridWidth = gridW;
    sLumaGridHeight = gridH;
    sHasLumaGrid = YES;
    sSampleLogCount = 0;
    double cellCount = (double)gridW * (double)gridH;
    CFTimeInterval costMs = (CACurrentMediaTime() - start) * 1000.0;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS TextShadow: grid built image=%lux%lu orient=%ld view=%.1fx%.1f grid=%ldx%ld "
        @"mean=%.3f min=%.3f max=%.3f top=%.3f bottom=%.3f cost=%.1fms t=%.3f",
        (unsigned long)CGImageGetWidth(image.CGImage), (unsigned long)CGImageGetHeight(image.CGImage),
        (long)image.imageOrientation, viewSize.width, viewSize.height,
        (long)gridW, (long)gridH,
        sum / cellCount, minLuma, maxLuma, topSum / (double)gridW, bottomSum / (double)gridW,
        costMs, CACurrentMediaTime()]];
}

+ (CGFloat)averageLumaForScreenRect:(CGRect)screenRect
                             window:(UIWindow *)window
                      wallpaperView:(UIImageView *)wallpaperView {
    if (!window || !wallpaperView || !wallpaperView.image || CGRectIsEmpty(screenRect)) return 0.0;
    CGSize viewSize = wallpaperView.bounds.size;
    if (viewSize.width <= 0.0 || viewSize.height <= 0.0) return 0.0;
    [self buildLumaGridIfNeededForImage:wallpaperView.image viewSize:viewSize];
    if (!sHasLumaGrid || !sLumaGrid || sLumaGridWidth <= 0 || sLumaGridHeight <= 0) return 0.0;

    // 壁纸本地坐标：避免窗口/wallpaperView 原点差异，也便于直接归一化到网格。
    CGRect localRect = [wallpaperView convertRect:screenRect fromView:window];
    // 标签矩形外扩 2pt，覆盖字边与阴影采样余量，再裁到壁纸可视范围。
    CGRect sampleRect = CGRectInset(localRect, -2.0, -2.0);
    CGRect bounds = wallpaperView.bounds;
    sampleRect = CGRectIntersection(sampleRect, bounds);
    if (CGRectIsNull(sampleRect) || CGRectIsEmpty(sampleRect)) return 0.0;
    CGFloat u0 = (CGRectGetMinX(sampleRect) - CGRectGetMinX(bounds)) / CGRectGetWidth(bounds);
    CGFloat u1 = (CGRectGetMaxX(sampleRect) - CGRectGetMinX(bounds)) / CGRectGetWidth(bounds);
    CGFloat v0 = (CGRectGetMinY(sampleRect) - CGRectGetMinY(bounds)) / CGRectGetHeight(bounds);
    CGFloat v1 = (CGRectGetMaxY(sampleRect) - CGRectGetMinY(bounds)) / CGRectGetHeight(bounds);
    u0 = MAX(0.0, MIN(1.0, u0));
    u1 = MAX(0.0, MIN(1.0, u1));
    v0 = MAX(0.0, MIN(1.0, v0));
    v1 = MAX(0.0, MIN(1.0, v1));
    if (u1 <= u0 || v1 <= v0) return 0.0;
    NSInteger x0 = MAX(0, MIN(sLumaGridWidth - 1, (NSInteger)floor(u0 * (CGFloat)sLumaGridWidth)));
    NSInteger x1 = MAX(0, MIN(sLumaGridWidth - 1, (NSInteger)ceil(u1 * (CGFloat)sLumaGridWidth) - 1));
    NSInteger y0 = MAX(0, MIN(sLumaGridHeight - 1, (NSInteger)floor(v0 * (CGFloat)sLumaGridHeight)));
    NSInteger y1 = MAX(0, MIN(sLumaGridHeight - 1, (NSInteger)ceil(v1 * (CGFloat)sLumaGridHeight) - 1));
    if (x1 < x0 || y1 < y0) return 0.0;
    double sum = 0.0;
    NSInteger count = 0;
    for (NSInteger y = y0; y <= y1; y++) {
        for (NSInteger x = x0; x <= x1; x++) {
            sum += sLumaGrid[(size_t)y * (size_t)sLumaGridWidth + (size_t)x];
            count += 1;
        }
    }
    if (count <= 0) return 0.0;
    CGFloat luma = (CGFloat)(sum / (double)count);
    if (sSampleLogCount < kLCOSLumaSampleLogLimit) {
        sSampleLogCount += 1;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS TextShadow: sample #%ld rect=%@ local=%@ luma=%.3f cells=x[%ld..%ld] y[%ld..%ld] count=%ld t=%.3f",
            (long)sSampleLogCount, NSStringFromCGRect(screenRect), NSStringFromCGRect(localRect),
            luma, (long)x0, (long)x1, (long)y0, (long)y1, (long)count, CACurrentMediaTime()]];
    }
    return luma;
}

+ (BOOL)needsShadowForLuma:(CGFloat)luma {
    return isfinite(luma) && luma >= kLCOSLocalTextShadowLumaThreshold;
}

@end
