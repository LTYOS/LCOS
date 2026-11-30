//
//  LCOSWallpaper.m
//  LCOS.dylib
//

#import "LCOSWallpaper.h"
#import "LCOSLogManager.h"
#import "LCOSDataStore.h"

@implementation LCOSWallpaper

+ (instancetype)shared {
    static LCOSWallpaper *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[LCOSWallpaper alloc] init]; });
    return s;
}

- (NSString *)wallpaperPath {
    return LCOSDataFile(@"Wallpaper/wallpaper.jpg");
}

- (NSString *)legacyWallpaperPath {
    return LCOSDataFile(@"wallpaper.jpg");
}

- (void)migrateLegacyWallpaperIfNeeded {
    NSString *path = [self wallpaperPath];
    NSString *legacy = [self legacyWallpaperPath];
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:path] && [fm fileExistsAtPath:legacy]) {
        [fm moveItemAtPath:legacy toPath:path error:nil];
    }
}

- (UIImage *)currentWallpaper {
    [self migrateLegacyWallpaperIfNeeded];
    return [UIImage imageWithContentsOfFile:[self wallpaperPath]];
}

- (void)setWallpaper:(UIImage *)image {
    if (!image) return;
    NSData *data = UIImageJPEGRepresentation(image, 0.85);
    BOOL ok = [data writeToFile:[self wallpaperPath] options:NSDataWritingAtomic error:nil];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Wallpaper: saved=%d bytes=%lu", ok, (unsigned long)data.length]];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LCOSWallpaperDidChange" object:nil];
}

- (void)clearWallpaper {
    [NSFileManager.defaultManager removeItemAtPath:[self wallpaperPath] error:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LCOSWallpaperDidChange" object:nil];
}

@end
