#pragma once

#import <Foundation/Foundation.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCoordinator : NSObject

+ (void)launchApp:(LCOSAppModel *)app;

@end

NS_ASSUME_NONNULL_END
