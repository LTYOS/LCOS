//
//  LCOSLocalTextShadow.m
//  LCOS.dylib
//
//  v1.0.205 局部文字阴影：壁纸缩成 64×64 网格后按标签所在屏幕区域取平均线性亮度。
//  只做采样与阈值判断；文字属性由 LCOSAppIconView 按开关写入。

#import "LCOSLocalTextShadow.h"
#import <math.h>
#import <stdlib.h>

const CGFloat kLCOSLocalTextShadowLumaThreshold = 0.30;

static const NSInteger kLCOSLumaGridSide = 64;
static UIImage *sCachedWallpaperImage = nil;
static float sLumaGrid[kLCOSLumaGridSide * kLCOSLumaGridSide];
static BOOL sHasLumaGrid = NO;

static inline CGFloat LCOSSrgbChannelToLinear(CGFloat c) {
    if (c <= 0.04045) return c / 12.92;
    return pow((c + 0.055) / 1.055, 2.4);
}

@implementation LCOSLocalTextShadow

+ (void)invalidateCachedWallpaper {
    sCachedWallpaperImage = nil;
    sHasLumaGrid = NO;
}

// 把壁纸按 ScaleAspectFill 画进 64×64（自动裁切超出部分），再读回 sRGB 像素算线性亮度。
+ (void)buildLumaGridIfNeededForImage:(UIImage *)image {
    if (sHasLumaGrid && sCachedWallpaperImage == image) return;
    sCachedWallpaperImage = image;
    sHasLumaGrid = NO;
    if (!image || image.size.width <= 0 || image.size.height <= 0) return;

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    if (@available(iOS 12.0, *)) {
        format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    }
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(64.0, 64.0) format:format];
    UIImage *small = [renderer imageWithActions:^(UIGraphicsImageRendererContext *rendererContext) {
        (void)rendererContext;
        CGSize size = image.size;
        CGFloat scale = MAX(64.0 / size.width, 64.0 / size.height);
        CGFloat w = size.width * scale;
        CGFloat h = size.height * scale;
        [image drawInRect:CGRectMake((64.0 - w) / 2.0, (64.0 - h) / 2.0, w, h)];
    }];
    CGImageRef cgImage = small.CGImage;
    if (!cgImage) return;

    uint8_t *pixels = calloc((size_t)(kLCOSLumaGridSide * kLCOSLumaGridSide * 4), 1);
    if (!pixels) return;
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels,
                                                  (size_t)kLCOSLumaGridSide,
                                                  (size_t)kLCOSLumaGridSide,
                                                  8,
                                                  (size_t)(kLCOSLumaGridSide * 4),
                                                  colorSpace,
                                                  kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!context) {
        if (colorSpace) CGColorSpaceRelease(colorSpace);
        free(pixels);
        return;
    }
    // CGImage 第 0 行是视觉顶部；翻转让缓冲区第 0 行也对应顶部，标签 y 直接映射。
    CGContextTranslateCTM(context, 0, kLCOSLumaGridSide);
    CGContextScaleCTM(context, 1.0, -1.0);
    CGContextSetBlendMode(context, kCGBlendModeCopy);
    CGContextDrawImage(context, CGRectMake(0, 0, kLCOSLumaGridSide, kLCOSLumaGridSide), cgImage);
    CGContextRelease(context);
    if (colorSpace) CGColorSpaceRelease(colorSpace);

    for (NSInteger y = 0; y < kLCOSLumaGridSide; y++) {
        for (NSInteger x = 0; x < kLCOSLumaGridSide; x++) {
            const uint8_t *px = pixels + ((size_t)y * (size_t)kLCOSLumaGridSide + (size_t)x) * 4;
            CGFloat r = LCOSSrgbChannelToLinear((CGFloat)px[0] / 255.0);
            CGFloat g = LCOSSrgbChannelToLinear((CGFloat)px[1] / 255.0);
            CGFloat b = LCOSSrgbChannelToLinear((CGFloat)px[2] / 255.0);
            sLumaGrid[y * kLCOSLumaGridSide + x] = (float)(0.2126 * r + 0.7152 * g + 0.0722 * b);
        }
    }
    free(pixels);
    sHasLumaGrid = YES;
}

+ (CGFloat)averageLumaForScreenRect:(CGRect)screenRect
                             window:(UIWindow *)window
                      wallpaperView:(UIImageView *)wallpaperView {
    if (!window || !wallpaperView || !wallpaperView.image || CGRectIsEmpty(screenRect)) return 0.0;
    [self buildLumaGridIfNeededForImage:wallpaperView.image];
    if (!sHasLumaGrid) return 0.0;
    CGRect wallpaperRect = [wallpaperView convertRect:wallpaperView.bounds toView:window];
    if (CGRectIsEmpty(wallpaperRect) || wallpaperRect.size.width <= 0 || wallpaperRect.size.height <= 0) return 0.0;
    // 标签矩形外扩 2pt，覆盖字边与阴影采样余量。
    CGRect sampleRect = CGRectInset(screenRect, -2.0, -2.0);
    CGFloat u0 = (CGRectGetMinX(sampleRect) - CGRectGetMinX(wallpaperRect)) / wallpaperRect.size.width;
    CGFloat u1 = (CGRectGetMaxX(sampleRect) - CGRectGetMinX(wallpaperRect)) / wallpaperRect.size.width;
    CGFloat v0 = (CGRectGetMinY(sampleRect) - CGRectGetMinY(wallpaperRect)) / wallpaperRect.size.height;
    CGFloat v1 = (CGRectGetMaxY(sampleRect) - CGRectGetMinY(wallpaperRect)) / wallpaperRect.size.height;
    u0 = MAX(0.0, MIN(1.0, u0));
    u1 = MAX(0.0, MIN(1.0, u1));
    v0 = MAX(0.0, MIN(1.0, v0));
    v1 = MAX(0.0, MIN(1.0, v1));
    if (u1 <= u0 || v1 <= v0) return 0.0;
    NSInteger x0 = MAX(0, MIN(kLCOSLumaGridSide - 1, (NSInteger)floor(u0 * kLCOSLumaGridSide)));
    NSInteger x1 = MAX(0, MIN(kLCOSLumaGridSide - 1, (NSInteger)ceil(u1 * kLCOSLumaGridSide) - 1));
    NSInteger y0 = MAX(0, MIN(kLCOSLumaGridSide - 1, (NSInteger)floor(v0 * kLCOSLumaGridSide)));
    NSInteger y1 = MAX(0, MIN(kLCOSLumaGridSide - 1, (NSInteger)ceil(v1 * kLCOSLumaGridSide) - 1));
    if (x1 < x0 || y1 < y0) return 0.0;
    double sum = 0.0;
    NSInteger count = 0;
    for (NSInteger y = y0; y <= y1; y++) {
        for (NSInteger x = x0; x <= x1; x++) {
            sum += sLumaGrid[y * kLCOSLumaGridSide + x];
            count += 1;
        }
    }
    if (count <= 0) return 0.0;
    return (CGFloat)(sum / (double)count);
}

+ (BOOL)needsShadowForLuma:(CGFloat)luma {
    return isfinite(luma) && luma >= kLCOSLocalTextShadowLumaThreshold;
}

@end
