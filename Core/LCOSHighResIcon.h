#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// 回桌面跟飞用的高分辨率桌面图标（v1.0.204）。
/// LCAppInfo 返回的 HomeScreen 图标只有 60pt × UIScreen.scale（3x 为 180px），
/// 图标跟着卡片放大到一整屏宽时会被放大约 6 倍，肉眼可见发糊。
/// 这里在应用启动后（非起播路径）用 LiveContainer 同款的 IconServices 请求
/// 一张约 5× 屏宽度的图标，按 bundleIdentifier 缓存，最多留 2 张；任何一步失败
/// 都退回 LCAppInfo 原图，不影响打开应用与回桌面动画。
@interface LCOSHighResIcon : NSObject

/// 应用启动后调用（主线程，只做 O(1) 判据后异步生成，不阻塞起播）。
+ (void)prepareForAppModel:(LCOSAppModel *)appModel;

/// 取已生成好的高分辨率图标；未就绪或失败返回 nil。
+ (nullable UIImage *)cachedIconForBundleIdentifier:(nullable NSString *)bundleIdentifier;

/// 桌面空闲时在主线程预热 IconServices swizzle（只装一次；已有 bundlePath 路径触发）。
+ (void)warmUpWithBundlePath:(nullable NSString *)bundlePath;

@end

NS_ASSUME_NONNULL_END
