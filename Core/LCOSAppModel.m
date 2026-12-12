//
//  LCOSAppModel.m
//  LCOS.dylib
//

#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSLaunchCoordinator.h"
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kLCOSAppsDirectory = @"Applications";

@interface LCOSAppModel ()
- (NSDictionary *)bundleInfo;
- (nullable UIImage *)renderLaunchStoryboard;
- (nullable UIImage *)loadLaunchImageFile;
@end

@implementation LCOSAppModel {
    NSString *_displayName;
    NSString *_bundleIdentifier;
    NSString *_bundlePath;
    NSString *_containerFolderName;
    UIImage *_icon;
    UIImage *_launchImage;
    BOOL _launchImageResolved;
}

- (instancetype)initWithBundlePath:(NSString *)bundlePath {
    self = [super init];
    if (self) {
        _bundlePath = bundlePath;
        _isLaunching = NO;
        _icon = [UIImage systemImageNamed:@"app.fill"]; // fallback
        
        // 优先通过 runtime 获取 LCAppInfo 类（LCOS 插件运行在 LiveContainer 进程内，类已加载）
        Class lcAppInfoClass = NSClassFromString(@"LCAppInfo");
        if (lcAppInfoClass) {
            id appInfo = ((id (*)(id, SEL))objc_msgSend)(lcAppInfoClass, @selector(alloc));
            appInfo = ((id (*)(id, SEL, NSString *))objc_msgSend)(appInfo, @selector(initWithBundlePath:), bundlePath);
            if (appInfo) {
                SEL displayNameSel = @selector(displayName);
                SEL bundleIdSel = @selector(bundleIdentifier);
                SEL iconSel = @selector(iconIsDarkIcon:);
                if ([appInfo respondsToSelector:displayNameSel]) {
                    _displayName = ((NSString *(*)(id, SEL))objc_msgSend)(appInfo, displayNameSel) ?: @"Unknown";
                }
                if ([appInfo respondsToSelector:bundleIdSel]) {
                    _bundleIdentifier = ((NSString *(*)(id, SEL))objc_msgSend)(appInfo, bundleIdSel) ?: @"Unknown";
                }
                if ([appInfo respondsToSelector:iconSel]) {
                    _icon = ((UIImage *(*)(id, SEL, BOOL))objc_msgSend)(appInfo, iconSel, NO) ?: [UIImage systemImageNamed:@"app.fill"];
                }
                SEL containerSel = @selector(dataUUID);
                if ([appInfo respondsToSelector:containerSel]) {
                    _containerFolderName = ((NSString *(*)(id, SEL))objc_msgSend)(appInfo, containerSel);
                }
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSAppModel: loaded %@ via LCAppInfo", _displayName]];
            }
        }
        
        // Fallback：自己读取 Info.plist
        if (!_displayName || [_displayName isEqualToString:@"Unknown"]) {
            NSString *plistPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
            NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:plistPath];
            if (plist) {
                if (!_displayName || [_displayName isEqualToString:@"Unknown"]) {
                    _displayName = plist[@"CFBundleDisplayName"] ?: plist[@"CFBundleName"] ?: @"Unknown";
                }
                if (!_bundleIdentifier || [_bundleIdentifier isEqualToString:@"Unknown"]) {
                    _bundleIdentifier = plist[@"CFBundleIdentifier"] ?: @"Unknown";
                }
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSAppModel: loaded %@ via Info.plist fallback", _displayName]];
            }
        }
        
        if (!_containerFolderName) {
            NSDictionary *lcInfo = [NSDictionary dictionaryWithContentsOfFile:
                [bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
            _containerFolderName = lcInfo[@"LCDataUUID"];
        }
        if (!_bundleIdentifier) {
            _bundleIdentifier = @"Unknown";
        }
    }
    return self;
}

#pragma mark - 启动图

// 应用自己的启动屏。三种来源，按 iOS 的优先级：
//   1. UILaunchStoryboardName（默认 LaunchScreen）→ <bundle>/LaunchScreen.storyboardc，宿主编译不了它，
//      但可以按"读 bundle"的方式实例化并渲染成一张图；
//   2. UILaunchImageFile 指定的旧式启动图（bundle 根目录的 png）；
//   3. 都没有 → nil，调用方退回图标卡。
// 渲染必须在主线程（UIKit），一次约 10–40ms；模型里缓存，同一进程只做一次。
- (nullable UIImage *)launchImage {
    if (_launchImageResolved) return _launchImage;
    _launchImageResolved = YES;
    UIImage *image = nil;
    @try {
        image = [self renderLaunchStoryboard];
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS LaunchScreen: %@ storyboard threw %@", _displayName ?: @"?", exception.name ?: @"?"]];
    }
    if (!image) {
        @try {
            image = [self loadLaunchImageFile];
        } @catch (NSException *exception) {}
    }
    _launchImage = image;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS LaunchScreen: %@ %@", _displayName ?: @"?",
        image ? [NSString stringWithFormat:@"rendered %.0fx%.0f", image.size.width, image.size.height] : @"none (icon fallback)"]];
    return image;
}

- (nullable UIImage *)cachedLaunchImage {
    return _launchImageResolved ? _launchImage : nil;
}

- (NSDictionary *)bundleInfo {
    static NSMutableDictionary<NSString *, NSDictionary *> *cache = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ cache = [NSMutableDictionary dictionary]; });
    NSString *key = _bundlePath ?: @"";
    if (!key.length) return @{};
    NSDictionary *cached = cache[key];
    if (cached) return cached;
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:
        [_bundlePath stringByAppendingPathComponent:@"Info.plist"]] ?: @{};
    cache[key] = plist;
    return plist;
}

- (UIImage *)renderLaunchStoryboard {
    NSDictionary *info = [self bundleInfo];
    NSString *name = info[@"UILaunchStoryboardName"];
    if (![name isKindOfClass:NSString.class] || !name.length) name = @"LaunchScreen";
    NSString *storyboardPath = [_bundlePath stringByAppendingPathComponent:
        [name stringByAppendingPathExtension:@"storyboardc"]];
    if (![[NSFileManager defaultManager] fileExistsAtPath:storyboardPath]) return nil;
    NSBundle *bundle = [NSBundle bundleWithPath:_bundlePath];
    if (!bundle) return nil;
    UIStoryboard *storyboard = [UIStoryboard storyboardWithName:name bundle:bundle];
    if (!storyboard) return nil;
    UIViewController *controller = [storyboard instantiateInitialViewController];
    UIView *view = controller.view;
    if (!view) return nil;
    // 启动屏是按屏幕尺寸排的：按当前屏幕给一次 frame，再强制排一次。
    CGSize size = UIScreen.mainScreen.bounds.size;
    if (size.width < 1 || size.height < 1) return nil;
    view.frame = CGRectMake(0, 0, size.width, size.height);
    [view setNeedsLayout];
    [view layoutIfNeeded];
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [view.layer renderInContext:context.CGContext];
    }];
}

- (UIImage *)loadLaunchImageFile {
    NSDictionary *info = [self bundleInfo];
    NSString *base = info[@"UILaunchImageFile"];
    if (![base isKindOfClass:NSString.class] || !base.length) base = @"LaunchImage";
    for (NSString *suffix in @[@"@3x.png", @"@2x.png", @".png"]) {
        NSString *path = [_bundlePath stringByAppendingPathComponent:[base stringByAppendingString:suffix]];
        UIImage *image = [UIImage imageWithContentsOfFile:path];
        if (image) return image;
    }
    return nil;
}

- (NSURL *)launchURL {
    NSString *bundleName = _bundlePath.lastPathComponent;
    if (bundleName.length == 0) return nil;
    NSURLComponents *components = [[NSURLComponents alloc] init];
    components.host = @"livecontainer-launch";
    NSMutableArray<NSURLQueryItem *> *items = [NSMutableArray arrayWithObject:
        [NSURLQueryItem queryItemWithName:@"bundle-name" value:bundleName]];
    if (_containerFolderName.length > 0) {
        [items addObject:[NSURLQueryItem queryItemWithName:@"container-folder-name"
                                                      value:_containerFolderName]];
    }
    components.queryItems = items;
    return components.URL;
}

- (BOOL)prepareLaunch {
    if (_isLaunching) return NO;
    _isLaunching = YES;
    self.launchFromLCOSDesktop = [NSUserDefaults.standardUserDefaults boolForKey:@"LCOSLaunchFromDesktop"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LCOSLaunchFromDesktop"];
    // The host's LCAppModel.runApp owns first-time container creation. Do not
    // require a pre-existing UUID or assemble a second LCContainer here.
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: request bundle=%@ UUID=%@", self.bundlePath.lastPathComponent, self.containerFolderName ?: @"host-will-create"]];
    return self.bundlePath.length > 0;
}

- (void)finishLaunch {
    _isLaunching = NO;
}

- (void)launch {
    [LCOSLaunchCoordinator launchApp:self];
}

+ (NSArray<LCOSAppModel *> *)allInstalledApps {
    NSMutableArray<LCOSAppModel *> *apps = [NSMutableArray array];
    
    // LiveContainer 应用安装在 Documents/Applications/
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    if (paths.count == 0) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOSAppModel: no Documents directory"];
        return [apps copy];
    }
    
    NSString *appsDir = [paths.firstObject stringByAppendingPathComponent:kLCOSAppsDirectory];
    NSFileManager *fm = [NSFileManager defaultManager];
    
    if (![fm fileExistsAtPath:appsDir]) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSAppModel: Applications dir not found: %@", appsDir]];
        return [apps copy];
    }
    
    NSArray *appDirs = [fm contentsOfDirectoryAtPath:appsDir error:nil];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSAppModel: found %lu app dirs", (unsigned long)appDirs.count]];
    
    for (NSString *appDir in appDirs) {
        if ([appDir hasSuffix:@".app"]) {
            NSString *bundlePath = [appsDir stringByAppendingPathComponent:appDir];
            LCOSAppModel *model = [[LCOSAppModel alloc] initWithBundlePath:bundlePath];
            [apps addObject:model];
        }
    }
    
    // 按显示名称排序
    [apps sortUsingComparator:^NSComparisonResult(LCOSAppModel *a, LCOSAppModel *b) {
        return [a.displayName compare:b.displayName options:NSCaseInsensitiveSearch];
    }];
    
    return [apps copy];
}

@end
