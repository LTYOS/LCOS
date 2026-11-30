#pragma once

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Shared wallpaper storage under the common LCOS data directory.
@interface LCOSWallpaper : NSObject

+ (instancetype)shared;
- (nullable UIImage *)currentWallpaper;
- (BOOL)setWallpaper:(UIImage *)image error:(NSError **)error;
- (void)clearWallpaper;

@end

NS_ASSUME_NONNULL_END