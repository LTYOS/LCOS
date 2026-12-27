//
//  LCOSHighResIcon.m
//  LCOS.dylib
//
//  v1.0.204：给"真实桌面图标跟随卡片回桌面"提供高清图标来源。
//  参考 LiveContainer 的 Utilities/IconServices.m：调用它已装好的 swizzle 入口
//  （+[UIImage generateIconForBundleURL:style:hasBorder:] 内的 dispatch_once）
//  打开 IconServices，再按 5× 屏宽度重新生成一张 HomeScreen 图标。
//  不重复安装 swizzle，只调用 LiveContainer 的入口，避免二次交换。
//

#import "LCOSHighResIcon.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import <math.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

/// IconServices 私有对象的编译期形状（只用于发消息，类本身按名字从 runtime 取）。
@interface LCOSHighResIconImage : NSObject
- (CGImageRef)CGImage;
@end

@interface LCOSHighResIconDescriptor : NSObject
@property (nonatomic, assign) NSInteger appearance;
@property (nonatomic, assign) NSInteger appearanceVariant;
@property (nonatomic, assign) NSUInteger specialIconOptions;
@property (nonatomic, assign) BOOL drawBorder;
@property (nonatomic, assign) BOOL shouldApplyMask;
@property (atomic, assign) BOOL ignoreCache;
@property (nonatomic, assign) CGFloat scale;
@property (nonatomic, assign) NSUInteger variantOptions;
@end

@interface LCOSHighResIconRequest : NSObject
@property (nonatomic, retain) id icon;
@property (nonatomic, retain) LCOSHighResIconDescriptor *imageDescriptor;
- (id)generateImageReturningRecordIdentifiers:(id *)arg1;
- (id)generateImage;
@end

@interface LCOSHighResIconBundleIconShape : NSObject
- (instancetype)initWithBundleURL:(NSURL *)url;
@end

@interface LCOSHighResIcon ()
+ (BOOL)installSwizzlesOnMainWithBundlePath:(NSString *)bundlePath;
+ (nullable UIImage *)generateHighResForBundlePath:(NSString *)bundlePath
                                             scale:(CGFloat)iconScale;
@end

NS_ASSUME_NONNULL_END

static const CGFloat kLCOSHighResIconScaleFactor = 5.0;
static const CGFloat kLCOSHighResIconBasePoints = 60.0;
static const CGFloat kLCOSHighResIconMinPixels = 480.0;

static NSCache<NSString *, UIImage *> *LCOSHighResIconCache(void) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 2;
    });
    return cache;
}

static NSMutableSet<NSString *> *LCOSHighResIconInFlight(void) {
    static NSMutableSet<NSString *> *set;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        set = [NSMutableSet set];
    });
    return set;
}

static dispatch_queue_t LCOSHighResIconQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        queue = dispatch_queue_create("com.ltyos.lcos.highresicon", attr);
    });
    return queue;
}

static BOOL LCOSHighResIconSwizzled(void) {
    Class bundleIconClass = objc_lookUpClass("ISBundleIcon");
    if (!bundleIconClass) return NO;
    return class_getInstanceMethod(bundleIconClass,
        NSSelectorFromString(@"makeResourceProviderOrignal")) != NULL;
}

/// 图标服务是否已由 LiveContainer 安装好 swizzle；不可用时记一次，后续不再尝试。
/// 只在主线程读写。
static BOOL gLCOSHighResIconUnavailable = NO;

@implementation LCOSHighResIcon

+ (BOOL)installSwizzlesOnMainWithBundlePath:(NSString *)bundlePath {
    if (LCOSHighResIconSwizzled()) return YES;
    if (gLCOSHighResIconUnavailable) return NO;
    SEL generateSelector = NSSelectorFromString(@"generateIconForBundleURL:style:hasBorder:");
    if (![UIImage respondsToSelector:generateSelector]) {
        gLCOSHighResIconUnavailable = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Icon: services swizzle installed=0 bundle=%@ reason=no-entry t=%.3f",
            bundlePath.lastPathComponent, CACurrentMediaTime()]];
        return NO;
    }
    id (*generate)(id, SEL, NSURL *, NSInteger, BOOL) =
        (id (*)(id, SEL, NSURL *, NSInteger, BOOL))(void *)objc_msgSend;
    generate([UIImage class], generateSelector,
        [NSURL fileURLWithPath:bundlePath], (NSInteger)0, YES);
    BOOL installed = LCOSHighResIconSwizzled();
    if (!installed) gLCOSHighResIconUnavailable = YES;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Icon: services swizzle installed=%d bundle=%@ t=%.3f",
        installed, bundlePath.lastPathComponent, CACurrentMediaTime()]];
    return installed;
}

+ (nullable UIImage *)generateHighResForBundlePath:(NSString *)bundlePath
                                             scale:(CGFloat)iconScale {
    if (!LCOSHighResIconSwizzled()) return nil;
    Class bundleIconClass = objc_lookUpClass("ISBundleIcon");
    Class descriptorClass = objc_lookUpClass("ISImageDescriptor");
    Class requestClass = objc_lookUpClass("ISGenerationRequest");
    if (!bundleIconClass || !descriptorClass || !requestClass) return nil;

    LCOSHighResIconBundleIconShape *icon =
        [(LCOSHighResIconBundleIconShape *)[(id)bundleIconClass alloc]
            initWithBundleURL:[NSURL fileURLWithPath:bundlePath]];
    if (!icon) return nil;

    SEL descriptorSelector = NSSelectorFromString(@"imageDescriptorNamed:");
    if (![(id)descriptorClass respondsToSelector:descriptorSelector]) return nil;
    id descriptor = ((id (*)(id, SEL, id))objc_msgSend)(
        (id)descriptorClass, descriptorSelector,
        @"com.apple.IconServices.ImageDescriptor.HomeScreen");
    if (!descriptor) return nil;

    LCOSHighResIconDescriptor *settings = (LCOSHighResIconDescriptor *)descriptor;
    settings.ignoreCache = YES;
    settings.scale = iconScale;
    settings.variantOptions = 0;
    if (@available(iOS 16.0, *)) {
        settings.appearance = 0;
    }
    if (@available(iOS 18.0, *)) {
        if (@available(iOS 18.2, *)) {
            settings.appearanceVariant = 0;
        }
        settings.specialIconOptions = 2;
    }
    settings.drawBorder = YES;
    settings.shouldApplyMask = YES;

    LCOSHighResIconRequest *request =
        (LCOSHighResIconRequest *)[(id)requestClass new];
    if (!request) return nil;
    request.icon = (id)icon;
    request.imageDescriptor = settings;

    id output = nil;
    if ([request respondsToSelector:@selector(generateImageReturningRecordIdentifiers:)]) {
        output = [request generateImageReturningRecordIdentifiers:NULL];
    } else if ([request respondsToSelector:@selector(generateImage)]) {
        output = [request generateImage];
    }
    if (!output) return nil;
    if (![output respondsToSelector:@selector(CGImage)]) return nil;
    CGImageRef imageRef = [(LCOSHighResIconImage *)output CGImage];
    if (!imageRef) return nil;
    return [UIImage imageWithCGImage:imageRef];
}

+ (void)prepareForAppModel:(LCOSAppModel *)appModel {
    NSString *bundleIdentifier = appModel.bundleIdentifier;
    NSString *bundlePath = appModel.bundlePath;
    if (bundleIdentifier.length == 0 || bundlePath.length == 0) return;
    if ([self cachedIconForBundleIdentifier:bundleIdentifier]) return;
    NSMutableSet<NSString *> *inFlight = LCOSHighResIconInFlight();
    @synchronized (inFlight) {
        if ([inFlight containsObject:bundleIdentifier]) return;
        [inFlight addObject:bundleIdentifier];
    }

    CGFloat sourcePixels = appModel.icon.size.width * appModel.icon.scale;
    if (!isfinite(sourcePixels) || sourcePixels < 1.0) sourcePixels = kLCOSHighResIconBasePoints;
    CGFloat iconScale = UIScreen.mainScreen.scale * kLCOSHighResIconScaleFactor;
    if (!isfinite(iconScale) || iconScale < 1.0) iconScale = 3.0 * kLCOSHighResIconScaleFactor;

    void (^generate)(void) = ^{
        @autoreleasepool {
            UIImage *highRes = nil;
            @try {
                highRes = [self generateHighResForBundlePath:bundlePath scale:iconScale];
            } @catch (NSException *exception) {
                highRes = nil;
            }
            CGFloat resultPixels = highRes ? (highRes.size.width * highRes.scale) : 0.0;
            CGFloat minimumPixels = MAX(kLCOSHighResIconMinPixels, sourcePixels * 1.5);
            BOOL accepted = highRes != nil && resultPixels >= minimumPixels;
            if (accepted) {
                [LCOSHighResIconCache() setObject:highRes forKey:bundleIdentifier];
            }
            NSString *message;
            if (accepted) {
                message = [NSString stringWithFormat:
                    @"LCOS Icon: high-res bundle=%@ source=%.0fpx target=%.0fpx result=%.0fpx ready=1 t=%.3f",
                    bundleIdentifier, sourcePixels, kLCOSHighResIconBasePoints * iconScale,
                    resultPixels, CACurrentMediaTime()];
            } else if (highRes != nil) {
                message = [NSString stringWithFormat:
                    @"LCOS Icon: high-res rejected bundle=%@ source=%.0fpx result=%.0fpx min=%.0fpx ready=0 t=%.3f",
                    bundleIdentifier, sourcePixels, resultPixels, minimumPixels, CACurrentMediaTime()];
            } else {
                message = [NSString stringWithFormat:
                    @"LCOS Icon: high-res FAILED bundle=%@ source=%.0fpx ready=0 t=%.3f",
                    bundleIdentifier, sourcePixels, CACurrentMediaTime()];
            }
            [[LCOSLogManager sharedManager] forceLog:message];
            @synchronized (inFlight) {
                [inFlight removeObject:bundleIdentifier];
            }
        }
    };

    if (LCOSHighResIconSwizzled()) {
        dispatch_async(LCOSHighResIconQueue(), generate);
    } else {
        // swizzle 还没装：主线程装好（可能与图标服务初始化重叠），再转后台生成。
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![self installSwizzlesOnMainWithBundlePath:bundlePath]) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS Icon: high-res FAILED bundle=%@ source=%.0fpx ready=0 reason=services t=%.3f",
                    bundleIdentifier, sourcePixels, CACurrentMediaTime()]];
                @synchronized (inFlight) {
                    [inFlight removeObject:bundleIdentifier];
                }
                return;
            }
            dispatch_async(LCOSHighResIconQueue(), generate);
        });
    }
}

+ (nullable UIImage *)cachedIconForBundleIdentifier:(nullable NSString *)bundleIdentifier {
    if (bundleIdentifier.length == 0) return nil;
    return [LCOSHighResIconCache() objectForKey:bundleIdentifier];
}

+ (void)warmUpWithBundlePath:(nullable NSString *)bundlePath {
    if (bundlePath.length == 0) return;
    if (LCOSHighResIconSwizzled() || gLCOSHighResIconUnavailable) return;
    [self installSwizzlesOnMainWithBundlePath:bundlePath];
}

@end
