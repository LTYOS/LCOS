#import "LCOSAppearanceBridge.h"
#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import "LCOSVirtualWindowCoordinator.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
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
// App Group 的共享文件，写完即撤显示链接（单行，不再追写 settled 第二行）；宿主揭卡前
// 轮询这个文件，首帧行到了才揭，从而不会把一张白色空窗口放大给用户看。
//
// 为什么不用 Darwin 通知：这里只需要短轮询，读这个共享文件比跨进程回调更简单，
// 也不用关心通知丢失或重复投递。

NSString *LCOSAppearanceFirstFramePath(void) {
    return LCOSSharedStateFile(@"appearance.firstframe");
}

/// 几何漂移探针的代次：一次出场只允许一条探针，新的一次武装作废上一次的采样。
static NSInteger LCOSGeometryProbeGeneration = 0;
/// 客进程 tweak 装载时刻：上一轮启动留下的圆角文件戳早于它，不能拿来武装本次探针。
static CFTimeInterval LCOSGuestProcessStartedAt = 0;

#pragma mark - 客进程：首帧上报

@interface LCOSGuestFirstFrameReporter : NSObject
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, assign) NSInteger frames;
@property (nonatomic, assign) CFTimeInterval armedAt;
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
    self.frames = 0;
    self.armedAt = CACurrentMediaTime();
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.link = link;
}

- (void)tick:(CADisplayLink *)link {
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
    // 首帧报完即撤显示链接：只写这一行，不再观察第二行内容 settled。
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

// 客进程应用圆角后的回执（v1.0.204）：格式 <target> <radius> <stamp> <now>。
// 宿主按请求戳判等，确认半径真的落到客进程窗口上之后才继续手势/收尾。
static NSString *LCOSAppearanceCornerAckPath(void) {
    return LCOSSharedStateFile(@"appearance.cornerack");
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
    // v1.0.207：统一再减 2pt 安全余量（本机 62→60，回退 44→42）；宿主卡片、
    // 启动遮罩和客窗口都用这一个安全半径，不在各处散写。
    if (radius <= 1.0) radius = 44.0;
    radius = MAX(0.0, radius - 2.0);
    return radius;
}

static NSString *LCOSCornerCurveName(LCOSCornerAnimationCurve curve) {
    if (curve == LCOSCornerAnimationCurveEaseInOut) return @"easeInOut";
    if (curve == LCOSCornerAnimationCurveEaseOut) return @"easeOut";
    return @"linear";
}

static LCOSCornerAnimationCurve LCOSCornerCurveFromName(NSString *name) {
    if ([name isEqualToString:@"easeInOut"]) return LCOSCornerAnimationCurveEaseInOut;
    if ([name isEqualToString:@"easeOut"]) return LCOSCornerAnimationCurveEaseOut;
    return LCOSCornerAnimationCurveLinear;
}

static CAMediaTimingFunctionName LCOSCornerTimingFunctionName(LCOSCornerAnimationCurve curve) {
    if (curve == LCOSCornerAnimationCurveEaseInOut) return kCAMediaTimingFunctionEaseInEaseOut;
    if (curve == LCOSCornerAnimationCurveEaseOut) return kCAMediaTimingFunctionEaseOut;
    return kCAMediaTimingFunctionLinear;
}

CFTimeInterval LCOSHostSetGuestCornerRadius(CGFloat radius, NSString * _Nullable guestIdentifier,
                                            CFTimeInterval duration, CFTimeInterval delay,
                                            LCOSCornerAnimationCurve curve) {
    NSString *path = LCOSAppearanceCornerPath();
    if (!path.length) return 0;
    NSString *target = guestIdentifier.length ? guestIdentifier : @"-";
    CFTimeInterval stamp = CACurrentMediaTime();
    if (duration <= 0.001) { duration = 0.0; delay = 0.0; }
    if (delay < 0.0) delay = 0.0;
    [LCOSVirtualWindowCoordinator shared].expectedSceneCornerRadius = MAX(0.0, radius);
    NSString *curveName = LCOSCornerCurveName(curve);
    NSString *line = [NSString stringWithFormat:@"%@ %.2f %.6f %.3f %.3f %@\n",
                      target, radius, stamp, duration, delay, curveName];
    BOOL written = [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    if (!written) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Appearance: host set guest corner FAILED radius=%.1f guest=%@ stamp=%.3f duration=%.3f delay=%.3f curve=%@ t=%.3f",
            radius, target, stamp, duration, delay, curveName, CACurrentMediaTime()]];
        return 0;
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: host set guest corner radius=%.1f guest=%@ stamp=%.3f duration=%.3f delay=%.3f curve=%@ t=%.3f",
        radius, target, stamp, duration, delay, curveName, CACurrentMediaTime()]];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        (__bridge CFStringRef)LCOSAppearanceCornerNotification, NULL, NULL, true);
    return stamp;
}

BOOL LCOSHostWaitForGuestCornerAck(CFTimeInterval stamp, NSString * _Nullable guestIdentifier,
                                   CGFloat radius, CFTimeInterval timeout, NSString * _Nullable reason) {
    if (stamp <= 0) return NO;
    NSString *path = LCOSAppearanceCornerAckPath();
    if (!path.length) return NO;
    NSString *target = guestIdentifier.length ? guestIdentifier : @"-";
    NSString *trace = reason.length ? reason : @"-";
    CFTimeInterval started = CACurrentMediaTime();
    CFTimeInterval deadline = started + MAX(0.0, timeout);
    BOOL reposted = NO;
    NSUInteger polls = 0;
    for (;;) {
        polls += 1;
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
        if (text.length) {
            NSMutableArray<NSString *> *values = [NSMutableArray array];
            for (NSString *part in [text componentsSeparatedByCharactersInSet:
                                    [NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
                if (part.length) [values addObject:part];
            }
            if (values.count >= 3) {
                NSString *ackTarget = values[0];
                CGFloat ackRadius = values[1].doubleValue;
                CFTimeInterval ackStamp = values[2].doubleValue;
                if ([ackTarget isEqualToString:target] &&
                    fabs(ackRadius - radius) <= 0.51 &&
                    fabs(ackStamp - stamp) <= 0.0006) {
                    CFTimeInterval now = CACurrentMediaTime();
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"LCOS Appearance: host corner ack reason=%@ radius=%.1f guest=%@ wait=%.2fms polls=%lu stamp=%.3f t=%.3f",
                        trace, radius, target, (now - started) * 1000.0, (unsigned long)polls,
                        stamp, now]];
                    return YES;
                }
            }
        }
        CFTimeInterval now = CACurrentMediaTime();
        if (now >= deadline) break;
        // 通知丢了一次也不能让手势干等：走到超时一半时重发一次广播（客进程按戳判等，
        // 已应用过的不会重复写回执）。
        if (!reposted && now - started >= timeout * 0.5) {
            reposted = YES;
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                (__bridge CFStringRef)LCOSAppearanceCornerNotification, NULL, NULL, true);
        }
        usleep(2000);
    }
    CFTimeInterval end = CACurrentMediaTime();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: host corner ack timeout reason=%@ radius=%.1f guest=%@ timeout=%.0fms polls=%lu stamp=%.3f t=%.3f",
        trace, radius, target, timeout * 1000.0, (unsigned long)polls, stamp, end]];
    return NO;
}

@interface LCOSGuestCornerApplier : NSObject
@property (nonatomic, assign) CGFloat targetRadius;
@property (nonatomic, assign) BOOL hasTargetRadius;
@property (nonatomic, assign) CFTimeInterval cornerStamp;
/// v1.0.204：最近一次匹配到的共享文件目标（回执里原样写回）与已经回执过的请求戳。
@property (nonatomic, copy) NSString *requestTarget;
@property (nonatomic, assign) CFTimeInterval ackedStamp;
/// v1.0.200：至少有一次把半径落到现有窗口上（无论 layer 有没有变化）；只用来停止启动重试。
@property (nonatomic, assign) BOOL appliedToWindows;
@property (nonatomic, assign) BOOL retriesArmed;
+ (instancetype)sharedApplier;
- (NSArray<UIWindow *> *)appWindows;
- (void)applyFromDisk;
- (void)applyRadius:(CGFloat)radius;
- (void)applyRadius:(CGFloat)radius duration:(CFTimeInterval)duration delay:(CFTimeInterval)delay
              curve:(LCOSCornerAnimationCurve)curve animated:(BOOL)animated;
- (void)writeCornerAckIfNeededForRadius:(CGFloat)radius windows:(NSUInteger)windowsCount;
- (void)applyEarlyIfPossible;
- (void)armGeometryProbe;
- (void)armApplyRetries;
- (void)handleCornerEnvironmentNotification:(NSNotification *)notification;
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
    [self applyRadius:radius duration:0 delay:0 curve:LCOSCornerAnimationCurveLinear animated:NO];
}

- (void)applyRadius:(CGFloat)radius duration:(CFTimeInterval)duration delay:(CFTimeInterval)delay
              curve:(LCOSCornerAnimationCurve)curve animated:(BOOL)animated {
    CFTimeInterval start = CACurrentMediaTime();
    CGFloat value = MAX(0.0, radius);
    self.targetRadius = value;
    self.hasTargetRadius = YES;
    NSArray<UIWindow *> *windows = [self appWindows];
    // 窗口还没创建时只记住目标值，绝不把它标成"已应用"：否则第一个 window 出现后
    // 会因为值相同而永远跳过，首帧就按未圆角的全屏窗口渲染。
    if (!windows.count) return;
    BOOL animate = animated && duration > 0.001;
    if (!animate) { duration = 0.0; delay = 0.0; }
    BOOL rounded = value > 0.5;
    NSUInteger count = 0;
    for (UIWindow *window in windows) {
        CALayer *layers[2] = { window.layer, window.rootViewController.view.layer };
        BOOL changed = NO;
        for (NSUInteger i = 0; i < 2; i++) {
            CALayer *layer = layers[i];
            if (!layer) continue;
            if (animate) {
                CALayer *presentation = layer.presentationLayer;
                CGFloat from = presentation ? presentation.cornerRadius : layer.cornerRadius;
                [layer removeAnimationForKey:@"lcos.cornerRadius"];
                layer.cornerRadius = value;
                layer.cornerCurve = kCACornerCurveContinuous;
                // 动画收缩期间必须保持裁剪，否则圆角动画第一帧就会露出方形内容。
                layer.masksToBounds = YES;
                CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"cornerRadius"];
                animation.fromValue = @(from);
                animation.toValue = @(value);
                animation.duration = duration;
                animation.beginTime = CACurrentMediaTime() + delay;
                animation.timingFunction = [CAMediaTimingFunction functionWithName:
                    LCOSCornerTimingFunctionName(curve)];
                animation.fillMode = kCAFillModeBoth;
                animation.removedOnCompletion = YES;
                [layer addAnimation:animation forKey:@"lcos.cornerRadius"];
                changed = YES;
            } else {
                [layer removeAnimationForKey:@"lcos.cornerRadius"];
                BOOL layerRound = fabs(layer.cornerRadius - value) < 0.5 &&
                    layer.masksToBounds == rounded &&
                    [layer.cornerCurve isEqualToString:kCACornerCurveContinuous];
                if (!layerRound) {
                    layer.cornerRadius = value;
                    layer.cornerCurve = kCACornerCurveContinuous;
                    layer.masksToBounds = rounded;
                    changed = YES;
                }
            }
        }
        if (changed) count += 1;
    }
    // 只要窗口存在并走过一遍（哪怕值已相同、无需改 layer），就算"已经落到窗口"。
    self.appliedToWindows = YES;
    // v1.0.204：值落到窗口之后立刻写回执（即便这次没有 layer 变化）；宿主在等它。
    [self writeCornerAckIfNeededForRadius:value windows:windows.count];
    if (!count) return;
    // 判据：这条日志同时记下窗口尺寸与安全区。起播时记一次，之后 0.1/0.2/0.4/0.8 秒
    // 各看一次——尺寸或安全区变了就说明宿主在缩放中途改过 scene settings
    // （应用上下边被重新调整、内容跟着重排的来源）。窗口一律取场景自己的 key window。
    UIWindow *key = LCOSGuestSceneKeyWindow();
    if (!key) key = windows.firstObject;
    CGRect bounds = key ? key.bounds : CGRectZero;
    UIEdgeInsets insets = key ? key.safeAreaInsets : UIEdgeInsetsZero;
    CFTimeInterval end = CACurrentMediaTime();
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: guest window corner radius=%.1f windows=%lu bounds=%@ insets=%@ duration=%.3f delay=%.3f curve=%@ animated=%d start=%.3f elapsed=%.2fms t=%.3f",
        value, (unsigned long)count, NSStringFromCGRect(bounds), NSStringFromUIEdgeInsets(insets),
        duration, delay, LCOSCornerCurveName(curve), animate ? 1 : 0,
        start, (end - start) * 1000.0, end]];
}

// 客进程：半径已经落到窗口上之后，按当前请求戳写回执文件，宿主轮询它确认。
// 同一个戳只回执一次；写失败不记 ackedStamp，等下一次通知/重试再写。
- (void)writeCornerAckIfNeededForRadius:(CGFloat)radius windows:(NSUInteger)windowsCount {
    if (self.cornerStamp <= 0 || self.cornerStamp <= self.ackedStamp) return;
    NSString *path = LCOSAppearanceCornerAckPath();
    if (!path.length) return;
    NSString *target = self.requestTarget.length ? self.requestTarget : @"-";
    CFTimeInterval now = CACurrentMediaTime();
    NSString *line = [NSString stringWithFormat:@"%@ %.2f %.6f %.3f\n",
                      target, radius, self.cornerStamp, now];
    BOOL written = [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    if (!written) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Appearance: guest corner ack write FAILED radius=%.1f target=%@ stamp=%.3f windows=%lu t=%.3f",
            radius, target, self.cornerStamp, (unsigned long)windowsCount, now]];
        return;
    }
    self.ackedStamp = self.cornerStamp;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: guest corner ack radius=%.1f target=%@ stamp=%.3f windows=%lu t=%.3f",
        radius, target, self.cornerStamp, (unsigned long)windowsCount, now]];
}

// 窗口准备显示的当拍同步应用缓存的目标半径；文件还没读过才去读盘。
// 不等 UIApplicationDidBecomeActive，也不等主队列异步块：那样首帧已经按未圆角提交了。
- (void)applyEarlyIfPossible {
    if (!self.hasTargetRadius) {
        [self applyFromDisk];
        return;
    }
    [self applyRadius:self.targetRadius];
    [self armGeometryProbe];
}

// v1.0.200：客进程冷启动时，宿主写圆角的那一刻窗口往往还没建出来；只在安装时读
// 一次盘会落空。主队列按 0.05~1.6 秒短重试，直到至少一次真正落到现有窗口；
// 之后只由 hook（新窗口出现）与窗口/活跃通知继续 applyFromDisk，不长期轮询。
- (void)armApplyRetries {
    if (self.appliedToWindows || self.retriesArmed) return;
    self.retriesArmed = YES;
    for (NSNumber *delay in @[@0.05, @0.10, @0.20, @0.40, @0.80, @1.20, @1.60]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (self.appliedToWindows) return;
            [self applyFromDisk];
        });
    }
}

- (void)handleCornerEnvironmentNotification:(NSNotification *)notification {
    if ([NSThread isMainThread]) {
        [self applyFromDisk];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ [self applyFromDisk]; });
    }
}

// 几何漂移探针：每次收到宿主通知都跑一次（不管半径值变没变），
// 记下此刻客进程 key window 的尺寸与安全区，之后 5 个采样点上任何一次变化都记一条。
// v1.0.171 起宿主侧几何是锁死的，这条判据一旦出现就说明有别的路径在改客进程——
// 也就是真机"画面重新排一下"的直接证据。
- (void)armGeometryProbe {
    // 圆角戳必须来自本进程启动之后（新一次宿主通知）；否则只是读到上一轮留下的文件，
    // 拿旧首帧戳当基准会在正常安全区重排时误报 drift。
    if (self.cornerStamp <= 0 || self.cornerStamp < LCOSGuestProcessStartedAt - 0.25) return;
    UIWindow *key = LCOSGuestSceneKeyWindow();
    if (!key) key = [self appWindows].firstObject;
    if (!key) return;
    // 一次出场只允许一条探针：宿主每条圆角通知都会重挂一次，两条探针各报一遍就是
    // 同一条 drift 重复。新的一次武装作废上一次的等待与采样。
    LCOSGeometryProbeGeneration += 1;
    NSInteger generation = LCOSGeometryProbeGeneration;
    CFTimeInterval cornerStamp = self.cornerStamp;
    // 基准必须取在客进程首帧戳写入之后：首帧前安全区还停在 {31,0,3}，随后按全屏
    // 重排到 {62,0,34}，若从这里就取基准，0.05s 那次采样会把正常重排报成 drift。
    // 先等新的首帧戳（晚于本次圆角写入）出现，再取基准并跑 5 个采样点。
    __weak typeof(self) weakSelf = self;
    __block void (^poll)(NSUInteger) = nil;
    poll = ^(NSUInteger attempts) {
        if (generation != LCOSGeometryProbeGeneration) return;
        LCOSGuestCornerApplier *strongSelf = weakSelf;
        if (!strongSelf) return;
        CFTimeInterval firstFrame = LCOSHostAppearanceFirstFrameStampFresh();
        BOOL ready = firstFrame > 0 && (cornerStamp <= 0 || firstFrame > cornerStamp);
        if (!ready) {
            if (attempts >= 180) return; // 3 秒仍没有新首帧戳：不挂探针，免得基准落在旧安全区上
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.016 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ poll(attempts + 1); });
            return;
        }
        UIWindow *current = LCOSGuestSceneKeyWindow();
        if (!current) current = [strongSelf appWindows].firstObject;
        if (!current) return;
        __block CGRect lastBounds = current.bounds;
        __block UIEdgeInsets lastInsets = current.safeAreaInsets;
        for (NSNumber *delay in @[@0.05, @0.20, @0.40, @0.80, @1.50]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (generation != LCOSGeometryProbeGeneration) return;
                LCOSGuestCornerApplier *innerSelf = weakSelf;
                if (!innerSelf) return;
                UIWindow *later = LCOSGuestSceneKeyWindow();
                if (!later) later = [innerSelf appWindows].firstObject;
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
    };
    poll(0);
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
    // 格式：<guest 标识 或 -（通配）> <radius> <stamp> [duration delay curve]
    // 旧 3 字段文件按立即落值处理；同一请求戳已经落到窗口时不重放（避免窗口 hook
    // 或重复通知把动画目标瞬间写死）。新格式的 4/5/6 字段都是可选的向后扩展。
    if (values.count < 3) return;
    NSString *target = values[0];
    CGFloat radius = values[1].doubleValue;
    CFTimeInterval stamp = values[2].doubleValue;
    CFTimeInterval duration = values.count >= 5 ? values[3].doubleValue : 0.0;
    CFTimeInterval delay = values.count >= 5 ? values[4].doubleValue : 0.0;
    LCOSCornerAnimationCurve curve = values.count >= 6 ?
        LCOSCornerCurveFromName(values[5]) : LCOSCornerAnimationCurveLinear;
    if (duration < 0.001) { duration = 0.0; delay = 0.0; }
    if (delay < 0.0) delay = 0.0;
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
    if (self.hasTargetRadius && fabs(stamp - self.cornerStamp) < 1e-6 && self.appliedToWindows) {
        return;
    }
    // 先落圆角再挂探针：通知到达当拍就把窗口圆角设好，探针负责记之后有没有几何漂移。
    // v1.0.204：requestTarget 必须早于 applyRadius 写入，回执要用它原样写回。
    self.requestTarget = target;
    self.cornerStamp = stamp;
    [self applyRadius:radius duration:duration delay:delay curve:curve animated:(duration > 0.001)];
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

static void (*orig_guestWindowDidMoveToWindow)(id, SEL);
static void (*orig_guestWindowMakeKeyAndVisible)(id, SEL);

static void LCOSGuestWindowDidMoveToWindow(id self, SEL _cmd) {
    if (orig_guestWindowDidMoveToWindow) orig_guestWindowDidMoveToWindow(self, _cmd);
    if ([self isKindOfClass:UIWindow.class]) {
        [[LCOSGuestCornerApplier sharedApplier] applyEarlyIfPossible];
    }
}

static void LCOSGuestWindowMakeKeyAndVisible(id self, SEL _cmd) {
    // 先设圆角再让窗口上屏：首帧提交时窗口 layer 已经是显示安全半径 / masksToBounds。
    if ([self isKindOfClass:UIWindow.class]) {
        [[LCOSGuestCornerApplier sharedApplier] applyEarlyIfPossible];
    }
    if (orig_guestWindowMakeKeyAndVisible) orig_guestWindowMakeKeyAndVisible(self, _cmd);
}

static void LCOSGuestHookWindowMethod(Class cls, NSString *selectorName, IMP replacement, void **original) {
    SEL selector = NSSelectorFromString(selectorName);
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    if (original && !*original) *original = (void *)method_getImplementation(method);
    // -didMoveToWindow 继承自 UIView：先试 class_addMethod 只给 UIWindow 加一层，
    // 不把 UIView 的全局实现换掉；-makeKeyAndVisible 是 UIWindow 自己的方法，直接替换。
    if (!class_addMethod(cls, selector, replacement, method_getTypeEncoding(method))) {
        Method own = class_getInstanceMethod(cls, selector);
        if (own) method_setImplementation(own, replacement);
    }
}

void LCOSGuestInstallCornerRadiusObserver(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        LCOSGuestProcessStartedAt = CACurrentMediaTime();
        // 窗口出现/上屏的第一时间就应用半径，不再依赖通知或 didBecomeActive 的时机。
        Class windowClass = [UIWindow class];
        LCOSGuestHookWindowMethod(windowClass, @"didMoveToWindow",
                                  (IMP)LCOSGuestWindowDidMoveToWindow,
                                  (void **)&orig_guestWindowDidMoveToWindow);
        LCOSGuestHookWindowMethod(windowClass, @"makeKeyAndVisible",
                                  (IMP)LCOSGuestWindowMakeKeyAndVisible,
                                  (void **)&orig_guestWindowMakeKeyAndVisible);
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            NULL, LCOSGuestCornerNotificationCallback,
            (__bridge CFStringRef)LCOSAppearanceCornerNotification, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // v1.0.200：窗口/应用进入前台时再读一次盘，覆盖"首帧前窗口还没出现"的时机。
        LCOSGuestCornerApplier *applier = [LCOSGuestCornerApplier sharedApplier];
        [NSNotificationCenter.defaultCenter addObserver:applier
                                               selector:@selector(handleCornerEnvironmentNotification:)
                                                   name:UIWindowDidBecomeVisibleNotification
                                                 object:nil];
        [NSNotificationCenter.defaultCenter addObserver:applier
                                               selector:@selector(handleCornerEnvironmentNotification:)
                                                   name:UIWindowDidBecomeKeyNotification
                                                 object:nil];
        [NSNotificationCenter.defaultCenter addObserver:applier
                                               selector:@selector(handleCornerEnvironmentNotification:)
                                                   name:UIApplicationDidBecomeActiveNotification
                                                 object:nil];
        // tweak 可能在宿主已经写完半径之后才加载：在主线程同步读一次当前值；此时窗口
        // 还没创建也会记住目标半径，等 didMoveToWindow / makeKeyAndVisible 进入即应用。
        // 同时挂主队列短重试，直到真正有窗口可落；并记一条观察者安装判据。
        void (^install)(void) = ^{
            LCOSGuestCornerApplier *inner = [LCOSGuestCornerApplier sharedApplier];
            [inner applyFromDisk];
            [inner armApplyRetries];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Appearance: corner observer installed windows=%lu applied=%d t=%.3f",
                (unsigned long)[inner appWindows].count, inner.appliedToWindows ? 1 : 0,
                CACurrentMediaTime()]];
        };
        if ([NSThread isMainThread]) {
            install();
        } else {
            dispatch_async(dispatch_get_main_queue(), install);
        }
    });
}
