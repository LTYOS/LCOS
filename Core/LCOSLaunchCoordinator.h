#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCoordinator : NSObject
+ (void)launchApp:(LCOSAppModel *)app;
+ (void)completeLaunchIfTaskReady:(UIView *)task;
+ (void)cancelPendingVirtualLaunch;

@end

NS_ASSUME_NONNULL_END
