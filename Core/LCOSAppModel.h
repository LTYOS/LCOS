#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 单个已安装应用的模型，对应 LiveContainer 内的一个 .app
@interface LCOSAppModel : NSObject

@property (nonatomic, copy, readonly) NSString *bundleIdentifier;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, copy, readonly) NSString *bundlePath;
@property (nonatomic, copy, readonly, nullable) NSString *containerFolderName;
@property (nonatomic, strong, readonly) UIImage *icon;
@property (nonatomic, assign) BOOL isLaunching;
@property (nonatomic, assign) BOOL launchFromLCOSDesktop;

- (instancetype)initWithBundlePath:(NSString *)bundlePath NS_DESIGNATED_INITIALIZER;

/// 应用自己的启动图（Info.plist 的 LaunchScreen storyboard / UILaunchImage）。
/// 冷启动占位卡用它——iOS 打开应用时先看到的就是这一屏，不是我们画的图标卡。
/// 主线程调用；渲染一次后缓存在模型里，读不到返回 nil（调用方退回图标卡）。
- (nullable UIImage *)launchImage;
/// 已经渲染好的启动图；没渲染过返回 nil（**不会**触发渲染）。点击那一刻只能用这个，
/// 现场渲染的 10–40ms 会直接压掉开场第一帧。
- (nullable UIImage *)cachedLaunchImage;
- (BOOL)prepareLaunch;
- (void)finishLaunch;
- (nullable NSURL *)launchURL;
- (void)launch;

/** 枚举 LiveContainer 已安装的所有应用 */
+ (NSArray<LCOSAppModel *> *)allInstalledApps;

@end

NS_ASSUME_NONNULL_END
