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

@end

NS_ASSUME_NONNULL_END
