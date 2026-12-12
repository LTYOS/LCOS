#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCoordinator : NSObject
+ (void)launchApp:(LCOSAppModel *)app;
+ (void)completeLaunchIfTaskReady:(UIView *)task;
+ (void)cancelPendingVirtualLaunch;
/// 桌面发起的启动仍在进行中：宿主正在创建应用窗口，它首帧之前是空窗口。
+ (BOOL)pendingVirtualLaunchActive;
/// 这次桌面启动对应的应用模型（还没被 clearPendingVirtualApp 清掉时有效）。
/// 第一次启动时任务注册表里的应用索引可能还没建好，出场动画靠它拿图标与 bundle。
+ (nullable LCOSAppModel *)pendingVirtualApp;
/// 从"手指点了应用"到现在的毫秒数（判据用；没有进行中的启动时返回 -1）。
/// 冷启动要等客进程起来，这段时间必须可量：点→dispatch→宿主回调→首帧→起播。
+ (double)millisecondsSinceLaunchRequest;

@end

NS_ASSUME_NONNULL_END
