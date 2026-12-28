#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 局部文字阴影亮度判据（v1.0.206）：标签区域壁纸线性平均亮度 ≥ 0.30 判为偏亮。
FOUNDATION_EXPORT const CGFloat kLCOSLocalTextShadowLumaThreshold;

/// 壁纸局部亮度采样（v1.0.206）：按壁纸视图同宽高比生成约 1/4 点尺寸的 sRGB 网格，
/// 单次 CGBitmapContext 按 ScaleAspectFill 绘制，逐格转一次线性亮度后缓存；
/// 缓存键是壁纸 image 与壁纸视图尺寸，第 0 行对应视觉顶部。
@interface LCOSLocalTextShadow : NSObject

/// 壁纸更换/清除后调用；释放亮度网格并打日志，下次采样按新壁纸与当前视图尺寸重建。
+ (void)invalidateCachedWallpaper;

/// 取标签屏幕矩形（自动向外扩 2pt）内壁纸的平均线性亮度（0..1）。
/// 无壁纸、无窗口、矩形无效或清除壁纸时返回 0。
+ (CGFloat)averageLumaForScreenRect:(CGRect)screenRect
                             window:(nullable UIWindow *)window
                      wallpaperView:(nullable UIImageView *)wallpaperView;

/// 局部平均亮度是否达到需要黑色柔边阴影的阈值。
+ (BOOL)needsShadowForLuma:(CGFloat)luma;

@end

NS_ASSUME_NONNULL_END
