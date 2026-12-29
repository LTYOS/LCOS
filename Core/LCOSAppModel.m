//
//  LCOSAppModel.m
//  LCOS.dylib
//

#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSLaunchCoordinator.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const kLCOSAppsDirectory = @"Applications";

@interface LCOSAppModel ()
// 启动图的三种来源（实现都在本文件的"启动图"一节）。显式声明，避免
// "先在 launchImage 里调用、定义在后面"时被当成未知选择器。
- (nullable UIImage *)renderLaunchStoryboard;
- (nullable UIImage *)renderLaunchScreenDictionary;
- (nullable UIImage *)loadLaunchImageFile;
- (NSDictionary *)bundleInfoDictionary;
@end

@implementation LCOSAppModel {
    UIImage *_launchImage;
    BOOL _launchImageResolved;
    NSString *_displayName;
    NSString *_bundleIdentifier;
    NSString *_bundlePath;
    NSString *_containerFolderName;
    UIImage *_icon;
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

- (void)refreshContainerFolderNameFromHostInfo {
    NSString *oldValue = _containerFolderName;
    NSString *runtimeValue = nil;
    Class lcAppInfoClass = NSClassFromString(@"LCAppInfo");
    if (lcAppInfoClass) {
        @try {
            id appInfo = ((id (*)(id, SEL))objc_msgSend)(lcAppInfoClass, @selector(alloc));
            appInfo = ((id (*)(id, SEL, NSString *))objc_msgSend)(appInfo, @selector(initWithBundlePath:), _bundlePath);
            SEL containerSel = @selector(dataUUID);
            if (appInfo && [appInfo respondsToSelector:containerSel]) {
                id value = ((id (*)(id, SEL))objc_msgSend)(appInfo, containerSel);
                if ([value isKindOfClass:NSString.class] && [value length]) runtimeValue = value;
            }
        } @catch (NSException *exception) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOSAppModel: container refresh runtime failed bundle=%@ error=%@ t=%.3f",
                _bundlePath.lastPathComponent, exception.name ?: @"unknown", CACurrentMediaTime()]];
        }
    }
    NSString *plistValue = nil;
    NSDictionary *lcInfo = [NSDictionary dictionaryWithContentsOfFile:
        [_bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
    id plistUUID = lcInfo[@"LCDataUUID"];
    if ([plistUUID isKindOfClass:NSString.class] && [plistUUID length]) plistValue = plistUUID;
    NSString *resolved = runtimeValue.length ? runtimeValue : plistValue;
    BOOL changed = !((oldValue == resolved) || (oldValue && resolved && [oldValue isEqualToString:resolved]));
    _containerFolderName = [resolved copy];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOSAppModel: container refresh bundle=%@ old=%@ runtime=%@ plist=%@ resolved=%@ changed=%d t=%.3f",
        _bundlePath.lastPathComponent, oldValue ?: @"none", runtimeValue ?: @"none",
        plistValue ?: @"none", resolved ?: @"none", changed, CACurrentMediaTime()]];
}

- (void)noteResolvedContainerFolderName:(NSString *)folderName {
    if (![folderName isKindOfClass:NSString.class] || !folderName.length) return;
    NSString *oldValue = _containerFolderName;
    BOOL changed = !(oldValue && [oldValue isEqualToString:folderName]);
    _containerFolderName = [folderName copy];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOSAppModel: container resolved bundle=%@ old=%@ resolved=%@ changed=%d t=%.3f",
        _bundlePath.lastPathComponent, oldValue ?: @"none", _containerFolderName, changed, CACurrentMediaTime()]];
}

- (BOOL)prepareLaunch {
    if (_isLaunching) return NO;
    _isLaunching = YES;
    self.launchFromLCOSDesktop = [NSUserDefaults.standardUserDefaults boolForKey:@"LCOSLaunchFromDesktop"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"LCOSLaunchFromDesktop"];
    // The host's LCAppModel.runApp owns first-time container creation. Do not
    // require a pre-existing UUID or assemble a second LCContainer here.
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: request bundle=%@ UUID=%@ t=%.3f", self.bundlePath.lastPathComponent,
        self.containerFolderName ?: @"host-will-create", CACurrentMediaTime()]];
    return self.bundlePath.length > 0;
}

- (void)finishLaunch {
    _isLaunching = NO;
}

- (void)launch {
    [LCOSLaunchCoordinator launchApp:self];
}

#pragma mark - 启动图

// 应用自己的启动屏。四种来源，按 iOS 的优先级：
//   1. UILaunchStoryboardName（默认 LaunchScreen）→ <bundle>/LaunchScreen.storyboardc。宿主
//      编译不了它，但可以按"读 bundle"的方式实例化并渲染成一张图；
//   2. UILaunchScreen 字典（iOS 14 起 Xcode 模板的默认写法：UIColorName / UIImageName）；
//   3. UILaunchImageFile 指定的旧式启动图（bundle 根目录的 png）；
//   4. 都没有 → nil，调用方退回黑卡。
// 渲染必须在主线程（UIKit），一次约 10–40ms；模型里缓存，同一进程只做一次。
// 日志里写原因，"只有 8 个应用有启动图"这类问题才能一眼看出是哪一类。
- (nullable UIImage *)launchImage {
    if (_launchImageResolved) return _launchImage;
    _launchImageResolved = YES;
    UIImage *image = nil;
    NSString *reason = @"no-key";
    @try {
        image = [self renderLaunchStoryboard];
        if (image) reason = @"storyboard";
    } @catch (NSException *exception) {
        reason = @"storyboard-threw";
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS LaunchScreen: %@ storyboard threw %@", _displayName ?: @"?", exception.name ?: @"?"]];
    }
    if (!image) {
        @try {
            image = [self renderLaunchScreenDictionary];
            if (image) reason = @"launch-screen-dict";
        } @catch (NSException *exception) {
            reason = @"launch-screen-threw";
        }
    }
    if (!image) {
        @try {
            image = [self loadLaunchImageFile];
            if (image) reason = @"launch-image-file";
        } @catch (NSException *exception) {}
    }
    if (!image) reason = @"none";
    _launchImage = image;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS LaunchScreen: %@ %@", _displayName ?: @"?",
        image ? [NSString stringWithFormat:@"rendered %.0fx%.0f via %@", image.size.width, image.size.height, reason]
              : [NSString stringWithFormat:@"none (%@ -> black card)", reason]]];
    return image;
}

- (nullable UIImage *)cachedLaunchImage {
    return _launchImageResolved ? _launchImage : nil;
}

- (NSDictionary *)bundleInfoDictionary {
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

- (nullable UIImage *)renderLaunchStoryboard {
    NSDictionary *info = [self bundleInfoDictionary];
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

// iOS 14 起 Xcode 模板默认写的是 UILaunchScreen 字典（不是一个 storyboard）。
// 只认真正配置过颜色或图片的那些：空字典等于"一张纯背景色"，那还是黑卡。
- (nullable UIImage *)renderLaunchScreenDictionary {
    NSDictionary *info = [self bundleInfoDictionary];
    id screen = info[@"UILaunchScreen"];
    if (![screen isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *dict = (NSDictionary *)screen;
    NSString *colorName = [dict[@"UIColorName"] isKindOfClass:NSString.class] ? dict[@"UIColorName"] : nil;
    NSString *imageName = [dict[@"UIImageName"] isKindOfClass:NSString.class] ? dict[@"UIImageName"] : nil;
    if (!colorName.length && !imageName.length) return nil;
    NSBundle *bundle = [NSBundle bundleWithPath:_bundlePath];
    if (!bundle) return nil;
    CGSize size = UIScreen.mainScreen.bounds.size;
    if (size.width < 1 || size.height < 1) return nil;
    UIColor *background = UIColor.systemBackgroundColor;
    if (colorName.length) {
        UIColor *named = [UIColor colorNamed:colorName inBundle:bundle compatibleWithTraitCollection:nil];
        if (named) background = named;
    }
    UIImage *mark = imageName.length
        ? [UIImage imageNamed:imageName inBundle:bundle compatibleWithTraitCollection:nil]
        : nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef cg = context.CGContext;
        CGContextSetFillColorWithColor(cg, background.CGColor);
        CGContextFillRect(cg, CGRectMake(0, 0, size.width, size.height));
        if (mark) {
            // iOS 按图片原始尺寸居中放；只有在超过屏宽 80% 时才按比例缩。
            CGSize natural = mark.size;
            if (natural.width > 0 && natural.height > 0) {
                CGFloat scale = MIN(1.0, (size.width * 0.8) / natural.width);
                CGSize drawSize = CGSizeMake(natural.width * scale, natural.height * scale);
                [mark drawInRect:CGRectMake((size.width - drawSize.width) / 2.0,
                                            (size.height - drawSize.height) / 2.0,
                                            drawSize.width, drawSize.height)];
            }
        }
    }];
}

- (nullable UIImage *)loadLaunchImageFile {
    NSDictionary *info = [self bundleInfoDictionary];
    NSString *base = info[@"UILaunchImageFile"];
    if (![base isKindOfClass:NSString.class] || !base.length) base = @"LaunchImage";
    for (NSString *suffix in @[@"@3x.png", @"@2x.png", @".png"]) {
        NSString *path = [_bundlePath stringByAppendingPathComponent:[base stringByAppendingString:suffix]];
        UIImage *image = [UIImage imageWithContentsOfFile:path];
        if (image) return image;
    }
    return nil;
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
