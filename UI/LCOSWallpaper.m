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

- (BOOL)setWallpaper:(UIImage *)image error:(NSError **)error {
    if (!image) return NO;
    NSError *writeError = nil;
    NSString *path = [self wallpaperPath];
    NSData *data = UIImageJPEGRepresentation(image, 0.85);
    BOOL ok = path.length && data.length && [data writeToFile:path options:NSDataWritingAtomic error:&writeError];
    if (ok) ok = [NSFileManager.defaultManager fileExistsAtPath:path] && [UIImage imageWithContentsOfFile:path] != nil;
    if (!ok) {
        if (!writeError) writeError = [NSError errorWithDomain:@"LCOSWallpaper" code:1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"壁纸未写入：%@。%@", path ?: @"路径不可用", LCOSDataRootErrorDescription() ?: @"请检查设置页的数据目录诊断。"]}];
        [[LCOSLogManager sharedManager] logError:writeError];
        if (error) *error = writeError;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Wallpaper: saved=%d bytes=%lu path=%@", ok, (unsigned long)data.length, path ?: @"invalid"]];
    if (ok) [[NSNotificationCenter defaultCenter] postNotificationName:@"LCOSWallpaperDidChange" object:nil];
    return ok;
}

- (void)clearWallpaper {
    [NSFileManager.defaultManager removeItemAtPath:[self wallpaperPath] error:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"LCOSWallpaperDidChange" object:nil];
}

@end
