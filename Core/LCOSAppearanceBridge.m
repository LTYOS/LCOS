#import "LCOSAppearanceBridge.h"
#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <unistd.h>

// 客进程里 `UIApplication.keyWindow` 不可靠：应用启动、键盘弹出、系统弹窗期间它
// 可能是另一个窗口（真机日志里量到过 29.33 / 1.33 这种不可能的安全区）。统一从
// 前台活跃的 UIWindowScene 取它自己的 key window；没有活跃场景时退回第一个场景。
static UIWindow *LCOSGuestSceneKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        UIWindow *key = nil;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) { key = window; break; }
        }
        if (!key) key = windowScene.windows.firstObject;
        if (!key) continue;
        if (scene.activationState == UISceneActivationStateForegroundActive) return key;
        if (!fallback) fallback = key;
    }
    return fallback;
}

// 出场缩放的"首帧"信号。
//
// 客应用跑在独立进程里，宿主拿到的是跨进程托管图层：宿主截不到它的画面
// （drawViewHierarchy / snapshotViewAfterScreenUpdates 只会得到黑图），
// 也无法从宿主侧知道它第一帧什么时候上屏。可验证的信号只有一个：客进程自己知道。
// 客进程在应用变为活跃后挂一条显示链接，满足帧数/时长/根视图门禁后把首帧时刻写进
// App Group 的共享文件，继续观察到根视图稳定后再追加一行内容 settled 戳（v1.0.194 起
// 第二行只作观察，宿主揭卡只看首帧行）；宿主揭卡前轮询这个文件，首帧行到了才揭，
// 从而不会把一张白色空窗口放大给用户看。
//
// 为什么不用 Darwin 通知：这里只需要短轮询，读这个共享文件比跨进程回调更简单，
// 也不用关心通知丢失或重复投递。

NSString *LCOSAppearanceFirstFramePath(void) {
    return LCOSSharedStateFile(@"appearance.firstframe");
}

/// 几何漂移探针的代次：一次出场只允许一条探针，新的一次武装作废上一次的采样。
static NSInteger LCOSGeometryProbeGeneration = 0;

#pragma mark - 客进程：首帧上报

@interface LCOSGuestFirstFrameReporter : NSObject
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, assign) NSInteger frames;
@property (nonatomic, assign) CFTimeInterval armedAt;
@property (nonatomic, assign) BOOL reported;
@property (nonatomic, assign) CFTimeInterval settleStartedAt;
@property (nonatomic, assign) NSInteger settleFrames;
@property (nonatomic, assign) NSInteger stableFrames;
@property (nonatomic, weak) UIWindow *lastKeyWindow;
@property (nonatomic, assign) NSUInteger lastRootSubviewCount;
- (BOOL)rootViewIsReady;
@end

@implementation LCOSGuestFirstFrameReporter

- (void)arm {
    // 每次应用活跃都重新计时：同一个进程里第二次打开应用也必须重新报一次，
    // 否则宿主会拿上一次的戳当成"这一次已经把画面画出来了"。
    if (self.link) {
        [self.link invalidate];
        self.link = nil;
    }
    self.reported = NO;
    self.frames = 0;
    self.armedAt = CACurrentMediaTime();
    self.settleStartedAt = 0;
    self.settleFrames = 0;
    self.stableFrames = 0;
    self.lastKeyWindow = nil;
    self.lastRootSubviewCount = 0;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.link = link;
}

- (void)tick:(CADisplayLink *)link {
    if (self.reported) {
        [self tickSettle];
        return;
    }
    self.frames += 1;
    // 第 2 帧只代表"第一帧提交了"：冷启动的 UIKit / Flutter 应用那时还是白屏或
    // launch screen，宿主照着这个戳起播就是整屏闪白。要求至少 2 帧、活跃后 0.18 秒，
    // 并且应用自己的根视图已经挂上子视图，再报；1.5 秒还没满足就无论怎样都报，
    // 绝不让宿主一直等一个永远不会来的戳。
    CFTimeInterval elapsed = CACurrentMediaTime() - self.armedAt;
    // v1.0.172：0.08 秒的"2 帧"只证明窗口上屏了，不证明应用画了东西。
    // 冷启动日志里四个应用全是 frames=2 / 0.082–0.128s，正好是白纸那一帧——
    // 宿主拿着这个戳在半空中揭开占位卡，屏幕上就是"换一下、又变一下"。
    // v1.0.175 把门禁收到 0.18 秒 + 2 帧，实测报戳时客进程只画了 6–11 帧，宿主
    // 4–13ms 后就把卡淡掉——露出来的是它正在重排的那一帧，这就是冷启动那下闪。
    // v1.0.176 把门禁改成"真的画了 10 帧 + 活跃 0.22 秒"；v1.0.194 起宿主只看首帧戳
    // 与安全区/几何，不再额外等两帧或等第二行内容 settled。
    if (self.frames < 10 || elapsed < 0.22) {
        // 0.60 秒还没凑够 10 帧（主线程被别的东西整段占住）：不再等，按现有帧报。
        // 上限是防止重应用拖住首帧戳，让宿主一路等到 5 秒无首帧兜底。
        if (elapsed < 0.60) return;
    }
    if (elapsed < 1.5 && ![self rootViewIsReady]) return;
    [self finish];
}

// 应用的根控制器建出来、根视图有尺寸、而且真的挂了子视图，才算"这个应用开始画
// 自己的东西"。在那之前窗口里画的是系统白底或启动图，正是白卡/闪白的来源。
- (BOOL)rootViewIsReady {
    UIWindow *key = LCOSGuestSceneKeyWindow();
    UIViewController *root = key.rootViewController;
    if (!root || !root.isViewLoaded) return NO;
    UIView *view = root.view;
    if (!view || view.bounds.size.width <= 1 || view.bounds.size.height <= 1) return NO;
    // 只建了根视图、还没挂内容：这一帧仍然是白的（v1.0.172 新增）。
    return view.subviews.count > 0;
}

- (void)finish {
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) {
        [self.link invalidate];
        self.link = nil;
        return;
    }
    // 判据：报戳这一帧客进程自己排成什么样。insets 从 {31,0,3} 跳到 {62,0,34}
    // 说明它刚被按全屏重排过——宿主揭卡时看到的那一下就有可能来自这次重排。
    UIWindow *key = LCOSGuestSceneKeyWindow();
    UIViewController *root = key.rootViewController;
    UIView *rootView = (root && root.isViewLoaded) ? root.view : nil;
    UIEdgeInsets insets = rootView ? rootView.safeAreaInsets : UIEdgeInsetsZero;
    CFTimeInterval now = CACurrentMediaTime();
    // 第一行：首帧时刻 + 这一帧的安全区。宿主用第一段判"画面到了"，用后四段判
    // "它已经按全屏安全区排好"——同一行，宿主一次读全，不会出现"时刻对得上、安全区是旧的"。
    NSString *line = [NSString stringWithFormat:@"%.6f %.1f %.1f %.1f %.1f\n",
        now, insets.top, insets.left, insets.bottom, insets.right];
    NSError *error = nil;
    BOOL written = [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: guest first frame %@ frames=%ld elapsed=%.3fs rootSubviews=%lu insets={%.0f,%.0f,%.0f,%.0f} t=%.3f",
        written ? @"reported" : @"write failed", (long)self.frames,
        now - self.armedAt,
        (unsigned long)(rootView ? rootView.subviews.count : 0),
        insets.top, insets.left, insets.bottom, insets.right, now]];
    if (!written) {
        [self.link invalidate];
        self.link = nil;
        return;
    }
    // 首帧报完不撤显示链接：再画 6–8 帧（≥0.08s），等 key window / 根视图子视图
    // 数量稳定后写下第二行"内容 settled"戳。v1.0.194 起只作观察，宿主揭卡不再等它。
    self.reported = YES;
    self.settleStartedAt = CACurrentMediaTime();
    self.settleFrames = 0;
    self.stableFrames = 0;
    self.lastKeyWindow = key;
    self.lastRootSubviewCount = rootView ? rootView.subviews.count : 0;
}

- (void)tickSettle {
    self.settleFrames += 1;
    CFTimeInterval now = CACurrentMediaTime();
    UIWindow *key = LCOSGuestSceneKeyWindow();
    UIViewController *root = key.rootViewController;
    UIView *rootView = (root && root.isViewLoaded) ? root.view : nil;
    NSUInteger subviewCount = rootView ? rootView.subviews.count : 0;
    BOOL stable = (key != nil && key == self.lastKeyWindow && subviewCount == self.lastRootSubviewCount);
    if (stable) {
        self.stableFrames += 1;
    } else {
        self.stableFrames = 0;
        self.lastKeyWindow = key;
        self.lastRootSubviewCount = subviewCount;
    }
    CFTimeInterval elapsed = now - self.settleStartedAt;
    if (elapsed >= 2.5) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Appearance: guest content settle timeout frames=%ld stable=%ld rootSubviews=%lu elapsed=%.3fs",
            (long)self.settleFrames, (long)self.stableFrames,
            (unsigned long)subviewCount, elapsed]];
        [self.link invalidate];
        self.link = nil;
        return;
    }
    if (self.settleFrames < 6 || elapsed < 0.08 || self.stableFrames < 4) return;
    NSString *path = LCOSAppearanceFirstFramePath();
    NSString *existing = path.length
        ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL]
        : nil;
    if (!existing.length) {
        [self.link invalidate];
        self.link = nil;
        return;
    }
    if (![existing hasSuffix:@"\n"]) existing = [existing stringByAppendingString:@"\n"];
    NSString *settledLine = [NSString stringWithFormat:@"%.6f %lu\n", now, (unsigned long)subviewCount];
    NSString *text = [existing stringByAppendingString:settledLine];
    NSError *error = nil;
    BOOL written = [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: guest content settled %@ frames=%ld stable=%ld rootSubviews=%lu elapsed=%.3fs t=%.3f",
        written ? @"reported" : @"write failed",
        (long)self.settleFrames, (long)self.stableFrames,
        (unsigned long)subviewCount, elapsed, now]];
    [self.link invalidate];
    self.link = nil;
}

@end

void LCOSGuestInstallFirstFrameReporter(void) {
    static LCOSGuestFirstFrameReporter *reporter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reporter = [[LCOSGuestFirstFrameReporter alloc] init];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            [reporter arm];
        }];
        // 冷启动时 tweak 可能晚于 didBecomeActive 加载，那就现在挂上。
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            dispatch_async(dispatch_get_main_queue(), ^{ [reporter arm]; });
        }
    });
}

#pragma mark - 宿主：读取

CFTimeInterval LCOSHostAppearanceFirstFrameStampFresh(void) {
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) return 0;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return 0;
    CFTimeInterval stamp = text.doubleValue;
    CFTimeInterval now = CACurrentMediaTime();
    if (stamp <= 0 || stamp > now + 1.0) return 0;
    return stamp;
}

CFTimeInterval LCOSHostAppearanceContentSettledStampFresh(void) {
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) return 0;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return 0;
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
    if (lines.count < 2) return 0;
    NSString *settledLine = lines[1];
    if (!settledLine.length) return 0;
    CFTimeInterval stamp = settledLine.doubleValue;
    CFTimeInterval now = CACurrentMediaTime();
    if (stamp <= 0 || stamp > now + 1.0) return 0;
    return stamp;
}

UIEdgeInsets LCOSHostAppearanceFirstFrameInsets(void) {
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) return UIEdgeInsetsMake(-1, -1, -1, -1);
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return UIEdgeInsetsMake(-1, -1, -1, -1);
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (NSString *part in [text componentsSeparatedByCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        if (part.length) [values addObject:part];
    }
    // 旧格式只有一个时刻：返回 -1 表示"这一版没有安全区可判"，调用方退回原门禁。
    if (values.count < 5) return UIEdgeInsetsMake(-1, -1, -1, -1);
    return UIEdgeInsetsMake(values[1].doubleValue, values[2].doubleValue,
                            values[3].doubleValue, values[4].doubleValue);
}

CFTimeInterval LCOSHostAppearanceFirstFrameStamp(void) {
    static CFTimeInterval cachedStamp = 0;
    static CFTimeInterval cachedAt = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (cachedAt > 0 && now - cachedAt < 0.05) return cachedStamp;
    cachedAt = now;
    cachedStamp = 0;
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) return 0;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return 0;
    CFTimeInterval stamp = text.doubleValue;
    // 没写成功、或被别的进程写坏：当作没有。
    if (stamp <= 0 || stamp > now + 1.0) return 0;
    cachedStamp = stamp;
    return stamp;
}

#pragma mark - 圆角通道（宿主 → 客进程）

// 为什么圆角必须由客进程来设：
// v1.0.159–1.0.163 四个版本都在宿主侧写 cornerRadius + masksToBounds（1.0.163 还
// 逐帧把 scene 的 cornerRadiusConfiguration 推进去），日志里 mask 一直 = 1、
// 半径一直 = 98.4，真机画面却始终是方角——宿主拿到的是跨进程托管图层，
// 祖先遮罩裁不到它。应用自己的 UIWindow 在客进程里，那里的遮罩能裁住整个应用。
static NSString *const LCOSAppearanceCornerNotification = @"com.ltyos.lcos.appearance.corner";

NSString *LCOSAppearanceCornerPath(void) {
    return LCOSSharedStateFile(@"appearance.corner");
}

CGFloat LCOSDisplayCornerRadius(void) {
    CGFloat radius = 0.0;
    UIScreen *screen = UIScreen.mainScreen;
    if (screen) {
        @try {
            id value = [screen valueForKey:@"_displayCornerRadius"];
            if ([value isKindOfClass:NSNumber.class]) radius = [(NSNumber *)value doubleValue];
        } @catch (NSException *exception) {}
    }
    // 回退值故意取小：半径比屏幕圆角小时，应用只是把四个角填得更满，多出来的部分
    // 被屏幕自己的圆角裁掉，肉眼看不到；反过来则会在四角露出一条底色的细缝。
    if (radius <= 1.0) radius = 44.0;
    return radius;
}

void LCOSHostSetGuestCornerRadius(CGFloat radius, NSString * _Nullable guestIdentifier) {
    NSString *path = LCOSAppearanceCornerPath();
    if (!path.length) return;
    NSString *target = guestIdentifier.length ? guestIdentifier : @"-";
    NSString *line = [NSString stringWithFormat:@"%@ %.2f %.6f\n", target, radius, CACurrentMediaTime()];
    [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: host set guest corner radius=%.1f guest=%@ t=%.3f",
        radius, target, CACurrentMediaTime()]];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)LCOSAppearanceCornerNotification, NULL, NULL, true);
}

@interface LCOSGuestCornerApplier : NSObject
@property (nonatomic, assign) CGFloat currentRadius;
+ (instancetype)sharedApplier;
- (void)applyFromDisk;
- (void)applyRadius:(CGFloat)radius;
@end

@implementation LCOSGuestCornerApplier

+ (instancetype)sharedApplier {
    static LCOSGuestCornerApplier *applier = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        applier = [[LCOSGuestCornerApplier alloc] init];
    });
    return applier;
}

- (NSArray<UIWindow *> *)appWindows {
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if ([window isKindOfClass:UIWindow.class] && ![windows containsObject:window]) {
                [windows addObject:window];
            }
        }
    }
    return windows;
}

- (void)applyRadius:(CGFloat)radius {
    CFTimeInterval start = CACurrentMediaTime();
    CGFloat value = MAX(0.0, radius);
    // 同一个值不重复写：改 UIWindow 的 masksToBounds / cornerRadius 会让那个应用
    // 把整窗重新渲染一遍，重复写等于白白多一次全窗渲染。
    if (fabs(self.currentRadius - value) < 0.5) return;
    self.currentRadius = value;
    BOOL rounded = value > 0.5;
    // 圆角从 v1.0.171 起是"常驻"的：LCOS 管着这个应用期间一直是 62，不会再自己清回 0。
    // 以前这里挂 1.5 秒自愈，每次出场 1.5 秒后必清一次——那是第二次整窗重渲染，
    // 而且正好发生在用户已经看着应用的时候（真机的"画面会跳一下"）。
    // 现在只有宿主明确写 0 才清（任务真退出 / 退回 LiveContainer 原生界面两条路）。
    NSUInteger count = 0;
    for (UIWindow *window in [self appWindows]) {
        window.layer.cornerRadius = value;
        window.layer.cornerCurve = kCACornerCurveContinuous;
        window.layer.masksToBounds = rounded;
        UIView *root = window.rootViewController.view;
        if (root) {
            root.layer.cornerRadius = value;
            root.layer.cornerCurve = kCACornerCurveContinuous;
            root.layer.masksToBounds = rounded;
        }
        count += 1;
    }
    // 判据：这条日志同时记下窗口尺寸与安全区。起播时记一次，之后 0.1/0.2/0.4/0.8 秒
    // 各看一次——尺寸或安全区变了就说明宿主在缩放中途改过 scene settings
    // （应用上下边被重新调整、内容跟着重排的来源）。窗口一律取场景自己的 key window。
    UIWindow *key = LCOSGuestSceneKeyWindow();
    if (!key) key = [self appWindows].firstObject;
    CGRect bounds = key ? key.bounds : CGRectZero;
    UIEdgeInsets insets = key ? key.safeAreaInsets : UIEdgeInsetsZero;
    CFTimeInterval end = CACurrentMediaTime();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: guest window corner radius=%.1f windows=%lu bounds=%@ insets=%@ start=%.3f elapsed=%.2fms t=%.3f",
        value, (unsigned long)count, NSStringFromCGRect(bounds), NSStringFromUIEdgeInsets(insets),
        start, (end - start) * 1000.0, end]];
    // 值没变时 applyRadius: 会在上面提前返回，探针由 -armGeometryProbe 单独负责。
}

// 几何漂移探针：每次收到宿主通知都跑一次（不管半径值变没变），
// 记下此刻客进程 key window 的尺寸与安全区，之后 5 个采样点上任何一次变化都记一条。
// v1.0.171 起宿主侧几何是锁死的，这条判据一旦出现就说明有别的路径在改客进程——
// 也就是真机"画面重新排一下"的直接证据。
- (void)armGeometryProbe {
    UIWindow *key = LCOSGuestSceneKeyWindow();
    if (!key) key = [self appWindows].firstObject;
    if (!key) return;
    // 一次出场只允许一条探针：宿主每条圆角通知都会重挂一次，以前两条探针各报一遍，
    // 日志里就是同一条 drift 在同一秒出现两次。新的一次武装会作废上一次的采样。
    LCOSGeometryProbeGeneration += 1;
    NSInteger generation = LCOSGeometryProbeGeneration;
    // 基准必须跟着上次报过的值走：以前五个采样点都比"初始值"，一次真变化会被
    // 后面四个采样点重复报，日志里就是每次出场 4–8 条同一条 drift。
    __block CGRect lastBounds = key.bounds;
    __block UIEdgeInsets lastInsets = key.safeAreaInsets;
    __weak typeof(self) weakSelf = self;
    for (NSNumber *delay in @[@0.05, @0.20, @0.40, @0.80, @1.50]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (generation != LCOSGeometryProbeGeneration) return;
            LCOSGuestCornerApplier *strongSelf = weakSelf;
            if (!strongSelf) return;
            UIWindow *later = LCOSGuestSceneKeyWindow();
            if (!later) later = [strongSelf appWindows].firstObject;
            if (!later) return;
            if (CGSizeEqualToSize(later.bounds.size, lastBounds.size) &&
                UIEdgeInsetsEqualToEdgeInsets(later.safeAreaInsets, lastInsets)) return;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Appearance: guest geometry drift at %.2fs bounds=%@ insets=%@ (was %@ %@) t=%.3f",
                delay.doubleValue, NSStringFromCGRect(later.bounds),
                NSStringFromUIEdgeInsets(later.safeAreaInsets),
                NSStringFromCGRect(lastBounds), NSStringFromUIEdgeInsets(lastInsets),
                CACurrentMediaTime()]];
            lastBounds = later.bounds;
            lastInsets = later.safeAreaInsets;
        });
    }
}

- (void)applyFromDisk {
    NSString *path = LCOSAppearanceCornerPath();
    if (!path.length) return;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return;
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (NSString *part in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        if (part.length) [values addObject:part];
    }
    // 格式：<guest 标识 或 -（通配）> <radius> <stamp>
    if (values.count < 3) return;
    NSString *target = values[0];
    CGFloat radius = values[1].doubleValue;
    CFTimeInterval stamp = values[2].doubleValue;
    // 只认 3 秒内写下的值：上一次出场没收尾就崩了的话，别把旧半径带到下一次启动。
    if (stamp <= 0 || fabs(CACurrentMediaTime() - stamp) > 3.0) return;
    // 只给"这次要打开的应用"应用。这里不能用 bundleIdentifier：LiveContainer 的
    // 8 个客进程跑的是同一份宿主可执行文件，bundleIdentifier 全都是宿主自己的 id，
    // 那条判据从来没挡住过（1.0.166 日志里每次出场 8 个进程各记两条半径）。
    // 现在按宿主写下的标识认人：
    //   · 36 位 UUID（LCDataUUID）：客进程的 HOME 最后一段就是它；
    //   · 纯数字：客进程 pid，用 getpid() 比。
    NSString *mineHome = NSHomeDirectory().lastPathComponent;
    BOOL wildcard = [target isEqualToString:@"-"];
    BOOL targetIsDigits = target.length > 0 &&
        [target rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
    BOOL match = wildcard;
    if (!match && targetIsDigits) {
        match = (pid_t)target.intValue == getpid();
    } else if (!match) {
        match = [target isEqualToString:mineHome];
    }
    // 不是本进程：静默返回。这里以前每个客进程都会写一条 "guest corner skipped"，
    // 一次出场 6–7 条，纯噪音（v1.0.173 的删除清单写了、代码里漏删）。
    if (!match) return;
    // 先落圆角再挂探针：通知到达当拍就把窗口圆角设好，探针负责记之后有没有几何漂移。
    [self applyRadius:radius];
    [self armGeometryProbe];
}

@end

static void LCOSGuestCornerNotificationCallback(CFNotificationCenterRef center, void *observer,
                                                CFStringRef name, const void *object,
                                                CFDictionaryRef userInfo) {
    // Darwin 通知可能就在主线程回调：此时同步执行，省掉一次 dispatch 排队，圆角更早
    // 落到窗口上；只有在后台线程收到时才切回主线程。
    if ([NSThread isMainThread]) {
        [[LCOSGuestCornerApplier sharedApplier] applyFromDisk];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[LCOSGuestCornerApplier sharedApplier] applyFromDisk];
        });
    }
}

void LCOSGuestInstallCornerRadiusObserver(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, LCOSGuestCornerNotificationCallback,
            (__bridge CFStringRef)LCOSAppearanceCornerNotification, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // tweak 可能在宿主已经写完半径之后才加载：先读一次当前值。
        dispatch_async(dispatch_get_main_queue(), ^{
            [[LCOSGuestCornerApplier sharedApplier] applyFromDisk];
        });
        // 冷启动：宿主写半径时本进程通常还没变成活跃，通知会被"目标是本应用 / 正在前台"
        // 这条判据挡掉。活跃之后再补读一次（文件里有 3 秒时间戳，过期的值不会应用）。
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            [[LCOSGuestCornerApplier sharedApplier] applyFromDisk];
        }];
    });
}
