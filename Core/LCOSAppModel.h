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

/// 应用自己的启动屏（冷启动卡里铺的那张图）。四种来源，按 iOS 的优先级取：
/// UILaunchStoryboardName 的 storyboardc、UILaunchScreen 字典、UILaunchImageFile。
/// 必须在主线程调用（会实例化 storyboard / 建视图），一次约 10–40ms，结果在本进程内缓存。
- (nullable UIImage *)launchImage;
/// 只取"已经渲染过"的那一份，不触发渲染。点卡片时先用它，能省掉起播前的那一下。
- (nullable UIImage *)cachedLaunchImage;

- (BOOL)prepareLaunch;
- (void)finishLaunch;
- (nullable NSURL *)launchURL;
- (void)launch;
/// 从宿主 LCAppInfo / LCAppInfo.plist 重读容器目录（dataUUID）。宿主首次创建或重建容器后，
/// 模型缓存可能仍是 nil 或旧值，点击和超时核对前必须刷新。
- (void)refreshContainerFolderNameFromHostInfo;
/// 宿主回调/任务场景确认了真实任务 UUID 后回填模型，避免再次把运行中的任务当冷启动。
- (void)noteResolvedContainerFolderName:(nullable NSString *)folderName;

/** 枚举 LiveContainer 已安装的所有应用 */
+ (NSArray<LCOSAppModel *> *)allInstalledApps;

@end

NS_ASSUME_NONNULL_END
