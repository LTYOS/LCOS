#import "LCOSVirtualWindowCoordinator.h"
#import "LCOSHostingViewLift.h"
#import "LCOSLaunchCoordinator.h"
#import "LCOSTaskRegistry.h"
#import "LCOSCore+Private.h"
#import "LCOSLogManager.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLaunchProbe.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

/// 宿主悬浮 Dock 的可见性三态。不能再用 respondsToSelector(@"isVisible"/@"isDockHidden")：
/// LiveContainer 里它们是 @Published 的 Swift 属性，没有 @objc，selector 根本不存在；
/// 旧实现恒返回 NO，把"不知道"当成了"没有显示"。
typedef NS_ENUM(NSInteger, LCOSHostDockVisibility) {
    LCOSHostDockVisibilityUnknown = 0,
    LCOSHostDockVisibilityHidden = 1,
    LCOSHostDockVisibilityVisible = 2,
};

/// 任务视图底色 alpha（v1.0.201 判据）：LiveContainer 的任务视图是
/// DecoratedAppSceneViewController 的 view（UIStackView），初始化时自带
/// systemBackgroundColor（深色=黑）。结构式全屏把它清成透明；日志用来确认
/// 这层底色没有在之后被宿主重写回来。
static CGFloat LCOSViewBackgroundAlpha(UIView *view) {
    UIColor *background = view.backgroundColor;
    if (!background) return 0.0;
    CGColorRef color = background.CGColor;
    return color ? CGColorGetAlpha(color) : 0.0;
}

@interface LCOSVirtualWindowCoordinator ()
@property (nonatomic, assign) BOOL hooksInstalled;
@property (nonatomic, assign) BOOL windowHooksInstalled;
@property (nonatomic, assign) NSUInteger windowHookAttempts;
@property (nonatomic, assign) BOOL applyingFullscreen;
@property (nonatomic, strong) NSHashTable<UIViewController *> *configuredWindows;
@property (nonatomic, strong) NSHashTable<UIViewController *> *layoutSettledWindows;
@property (nonatomic, strong) NSHashTable<UIViewController *> *loggedWindows;
@property (nonatomic, strong) NSHashTable<UIView *> *configuredTasks;
/// 后台卡片在动：卡片就是活任务视图，它们的 transform 由舞台自己写，看门狗必须让路。
@property (nonatomic, assign) BOOL switcherActive;
/// v1.0.195：新桌面虚拟启动的预置位。prepareHostForFullscreenCreation 时 shell 还没
/// 走到 presentTask，appearanceZoomActive 仍是 NO；置位后宿主首拍 LCOSSetUpAppPresenter
/// 也按"出场缩放中"处理，避免重建窗口化约束/窗口条。任何一次 appearanceZoomActive
/// 显式写入或 2 秒超时后失效。
@property (nonatomic, assign) BOOL appearanceLaunchPending;
@property (nonatomic, assign) CFTimeInterval appearanceLaunchPendingAt;
- (BOOL)appearanceLaunchPendingActive;
/// 我们自己的收尾动画（回桌面缩进图标）期间 +1：看门狗也要让路。
@property (nonatomic, assign) NSInteger hostTransformHold;
/// 我们自己的跟手转场（边缘拖动）到期时刻：看门狗在这之前一律让路。
/// 用时间窗而不是计数——手势被系统打断时 reset 可能不跑，计数会把看门狗永久关掉；
/// 时间窗最多挡 0.35 秒，自己会过期。
@property (nonatomic, assign) CFTimeInterval interactiveTransitionUntil;
/// 原生回弹看门狗。宿主 bringMultitaskViewToFront 对"已经在跑的应用"会先缩到
/// bringToFrontScale 再弹回（Swift private func，swizzle 不到），这里只做善后：
/// 发现登记过的任务视图被缩放就直接归位。
@property (nonatomic, strong) NSTimer *hostTransformTimer;
/// 首帧前被整层藏起来的、由桌面启动的任务视图（等任务登记后由 shell 淡入）。
@property (nonatomic, strong) NSHashTable<UIView *> *deferredAppearanceTasks;
/// 宿主 chrome（Dock/窗口条）抑制旗标：从启动请求或 DecoratedAppScene 的
/// setupDecoratedView 之前立起，直到回到原生界面且没有前台 LCOS 任务才放开。
@property (nonatomic, assign) BOOL chromeSuppressed;
@property (nonatomic, assign) BOOL LCOSForeground;
@property (nonatomic, assign) NSUInteger transitionGeneration;
/// 前台期间被锁定的任务（装饰控制器）。宿主每次写 settings / 约束之后，
/// 同一个 runloop 内按 lockedFrames / lockedInsets 校正回来。
@property (nonatomic, strong) NSHashTable<UIViewController *> *geometryLockedWindows;
@property (nonatomic, strong) NSMapTable<UIViewController *, NSValue *> *lockedFrames;
@property (nonatomic, strong) NSMapTable<UIViewController *, NSValue *> *lockedInsets;
/// 出场缩放期间写到客进程 scene 的安全区（= 起播前定下的全屏值）。
@property (nonatomic, assign) BOOL pinnedSafeAreaValid;
@property (nonatomic, assign) UIEdgeInsets pinnedSafeAreaInsets;
/// 已经钉过安全区的客进程场景（弱表）。覆盖只作用于这里登记过的 FBScene：
/// 其它正在后台的客进程仍按宿主自己的窗口化规则写，不会被误钉成全屏安全区。
@property (nonatomic, strong) NSHashTable *pinnedGuestScenes;
/// v1.0.192 Dock 视图级抑制：不再反射 MultitaskDockManager 的 Swift hostingController
/// ivar（实机上取不到，导致长期 nil 假成功）。改为在已连接场景窗口的直接子视图里
/// 按几何/类名识别宿主 Dock（紧凑、贴左右边缘的 SwiftUI UIHostingView），缓存并
/// hook didMoveToSuperview；由 hideDock 与全量显示入口的 swizzle 共同挡住显示。
@property (nonatomic, weak) UIView *cachedHostDockView;
@property (nonatomic, assign) BOOL weHidHostDockView;
- (UIViewController *)controllerForTaskView:(UIView *)view;
- (id)guestSceneForController:(UIViewController *)controller;
/// 取锁定值（几何锁定期间有效）。调用方用它把宿主这一次 settings 写入就地合并回去。
- (BOOL)lockedGeometryForController:(UIViewController *)controller
                              frame:(CGRect *)outFrame
                             insets:(UIEdgeInsets *)outInsets;
/// 客进程真的退出后销毁它的多任务窗口场景：只移掉视图的话，宿主 SwiftUI 的
/// openWindow(value: 同一个 UUID) 会以为窗口还在，之后这个应用就再也打不开。
- (void)destroyGuestWindowSceneForController:(UIViewController *)controller view:(UIView *)view;
- (BOOL)isGeometryLockedForController:(UIViewController *)controller;
/// 全屏安全区的唯一来源：-settleSceneSettingsForTaskView:、-lockGeometryForTaskView:
/// 与客进程 pin 三处必须读同一份，否则落地那一帧合并通道会写第二次。
- (UIEdgeInsets)fullscreenSafeAreaInsetsForTaskView:(UIView *)view
                                         controller:(UIViewController *)controller;
- (void)lockGeometryForTaskView:(UIView *)view;
- (void)reassertLockedGeometryForController:(UIViewController *)controller;
- (void)beginHostTransformHold;
- (void)endHostTransformHold;
- (void)setSwitcherActive:(BOOL)active;
- (void)refreshHostTransformWatchdog;
- (void)hostTransformWatchdogTick:(NSTimer *)timer;
- (void)reapplyLockedSettingsForSceneController:(UIViewController *)scene;
- (BOOL)registerGuestSceneForController:(UIViewController *)controller;
- (void)verifyFullscreenSceneCornerForTaskView:(UIView *)view reason:(NSString *)reason attempt:(NSInteger)attempt;
- (void)installSceneSafeAreaHooksIfPossible;
- (void)installSceneConfigureHookIfPossible;
- (CGRect)expectedFullscreenFrame;
- (UIEdgeInsets)expectedFullscreenInsets;
- (CGRect)fullscreenFrameForTaskView:(UIView *)view controller:(UIViewController *)controller;
- (BOOL)isTaskViewFullscreenForWindow:(UIViewController *)window;
- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller;
- (BOOL)isHostDockVisible;
- (BOOL)isHostDockViewOffscreen;
- (LCOSHostDockVisibility)hostDockVisibilityState;
- (NSString *)hostDockVisibilityName;
- (BOOL)isDockSuppressionActive;
- (UIView *)hostDockView;
- (void)captureHostDockViewIfNeeded;
- (BOOL)isHostDockViewCandidate:(UIView *)view inWindow:(UIWindow *)window;
- (NSArray<UIWindow *> *)hostDockWindows;
- (NSSet<UIView *> *)hostDockWindowSubviews;
- (void)scheduleHostDockViewCaptureAfterShowWithBefore:(NSSet<UIView *> *)before tag:(NSString *)tag;
- (void)forceHideHostDockViewWithTag:(NSString *)tag;
- (void)suppressHostDockViewIfNeededWithTag:(NSString *)tag;
- (void)restoreHostDockViewIfNeededWithTag:(NSString *)tag;
- (void)installDockViewSuperviewHookIfPossible;
- (NSString *)dockManagerStateString;
- (void)logKeyWindowGesturesWithTag:(NSString *)tag;
- (BOOL)protectLCOSGesturesWithTag:(NSString *)tag;
- (void)scheduleHostDockViewCheckAttempt:(NSUInteger)attempt;
- (BOOL)hideHostDockImmediately;
- (void)waitForHostDockHideAttempt:(NSUInteger)attempt completion:(void (^)(BOOL hidden))completion;
- (void)installWindowHooksIfPossible;
+ (UIView *)hostViewForKey:(NSString *)key onController:(UIViewController *)controller;
- (BOOL)applyStructuralFullscreenToWindow:(id)window allowLayout:(BOOL)allowLayout;
- (BOOL)reallyApplyStructuralFullscreen:(UIViewController *)controller allowLayout:(BOOL)allowLayout;
- (void)assertSystemChromeForWindowIfNeeded:(id)window;
- (void)installFullscreenConstraintsForWindow:(UIViewController *)controller;
/// 出场放大期间用：只重装全屏约束并同步 layout，绝不碰任务几何与圆角。
/// 宿主自己的 setUpAppPresenter 会把 44pt 窗口条装回去，必须同一个 runloop 里覆盖掉。
- (void)installFullscreenConstraintsDuringAppearanceForWindow:(id)window;
- (void)revealDeferredAppearanceForView:(UIView *)view animated:(BOOL)animated;
@end

static void (*orig_showDock)(id, SEL);
static void (*orig_hideDock)(id, SEL);
static void (*orig_showDockFromHidden)(id, SEL);
static void (*orig_toggleDockVisibility)(id, SEL);
static void (*orig_toggleDockCollapse)(id, SEL);
static void (*orig_hideDockToSide)(id, SEL);
static void (*orig_setupDecoratedView)(id, SEL);
static void (*orig_updateVerticalConstraints)(id, SEL);
static void (*orig_windowDidLayoutSubviews)(id, SEL);
static void (*orig_setUpAppPresenter)(id, SEL);
static void (*orig_appSceneVCAppDidExit)(id, SEL, id);
static void (*orig_appSceneUpdateSettings)(id, SEL, id);
static void (*orig_updateMaximizedFrame)(id, SEL, id);
static void (*orig_updateWindowedFrame)(id, SEL, id);
// LiveContainer 的 UIKitFixesInit 把 FBScene 的 -_performUpdateWithoutActivation: 换成了
// 它自己的 -hook__performUpdateWithoutActivation:：后者会用
// "superview.safeAreaInsets ÷ 场景视图的 transform" 去写客进程安全区。
// 出场放大期间我们正在缩放那个 superview，任何一次场景更新都会把 62/34 算成
// 62/scale（0.164 时 ≈ 378），应用当场按错的安全区重排一次——真机上的
// "上下边被重新调整、应用内容跟着重新适应布局"就是它。这里在出厂动画期间直接
// 调 UIKit 原始实现，并写死起播前定下的安全区。
static void (*orig_fbscenePerformUpdate)(id, SEL, id);
// LiveContainer 换下去之后，-hook__performUpdateWithoutActivation: 才指向 UIKit 原始实现。
// 安装时把那个 IMP 直接存起来，调用时不再按 selector 取——万一它晚一步 swizzle，
// 按 selector 取会取到我们自己，变成无限递归。
static IMP orig_fbsceneRawUpdate = NULL;
static SEL LCOSFBSceneRawSelector = NULL;
static BOOL LCOSSceneSafeAreaHooksInstalled = NO;
static NSMutableDictionary<NSString *, NSValue *> *LCOSDockViewOriginalDidMove = nil;
static void LCOSDockViewDidMoveToSuperview(id self, SEL _cmd);
static void LCOSHideDock(id self, SEL _cmd);
static void LCOSShowDock(id self, SEL _cmd);
static void LCOSShowDockFromHidden(id self, SEL _cmd);
static void LCOSToggleDockVisibility(id self, SEL _cmd);
static void LCOSToggleDockCollapse(id self, SEL _cmd);
static void LCOSHideDockToSide(id self, SEL _cmd);
static void LCOSSetupDecoratedView(id self, SEL _cmd);
static void LCOSUpdateVerticalConstraints(id self, SEL _cmd);
static void LCOSWindowDidLayoutSubviews(id self, SEL _cmd);
static void LCOSSetUpAppPresenter(id self, SEL _cmd);
static void LCOSAppSceneVCAppDidExit(id self, SEL _cmd, id scene);
static void LCOSAppSceneUpdateSettings(id self, SEL _cmd, id block);
static void LCOSFBSceneUpdate(id self, SEL _cmd, id block);
static void LCOSFBSceneConfigureParameters(id self, SEL _cmd, id block);
static void (*orig_fbsceneConfigureParameters)(id, SEL, id);
static BOOL LCOSSceneConfigureHookInstalled = NO;
static BOOL LCOSSetUpAppPresenterInProgress = NO;
// 宿主把装饰视图在"最大化 956"和"窗口化 894"之间搬的那两条路。几何锁定期间整段跳过：
// 只挡 scene settings 是不够的——容器自己缩成 894，客进程按 956 画出来的内容会被裁掉 62pt，
// 卡片下面就是空的（"卡片有时变短"）。
static void LCOSUpdateMaximizedFrame(id self, SEL _cmd, id settings);
static void LCOSUpdateWindowedFrame(id self, SEL _cmd, id settings);


// 宿主的 hideDock / toggleDockCollapse 都把真正的动画丢到下一个主队列 tick 才执行，
// performWithoutAnimation 包不住它。这里临时关闭全局动画，等它的 tick 过去再恢复；
// 用计数保证同一轮里的多次调用不会互相提前解除。
static NSInteger LCOSHostAnimationSuppressionDepth = 0;
static BOOL LCOSHostAnimationsWereEnabled = YES;

static void LCOSRunHostAnimationFree(dispatch_block_t block) {
    if (!block) return;
    if (LCOSHostAnimationSuppressionDepth == 0) {
        LCOSHostAnimationsWereEnabled = UIView.areAnimationsEnabled;
        [UIView setAnimationsEnabled:NO];
    }
    LCOSHostAnimationSuppressionDepth += 1;
    block();
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOSHostAnimationSuppressionDepth -= 1;
        if (LCOSHostAnimationSuppressionDepth == 0 && LCOSHostAnimationsWereEnabled) {
            [UIView setAnimationsEnabled:YES];
        }
    });
}

static const void *LCOSFullscreenConstraintsKey = &LCOSFullscreenConstraintsKey;

static BOOL LCOSReplaceInstanceMethod(Class cls, SEL selector, IMP replacement, void **original) {
    if (!cls) return NO;
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    if (original && !*original) *original = (void *)method_getImplementation(method);
    method_setImplementation(method, replacement);
    return YES;
}

/// 只替换无参数、返回 void 的 @objc 方法；present 用来区分"类上没有这个 selector"
/// 与"有但签名不对"。类上没有的入口记为 absent，不写假成功日志。
static BOOL LCOSHookVoidSelector(Class cls, NSString *selectorName, IMP replacement,
                                 void **original, BOOL *present) {
    if (present) *present = NO;
    if (!cls || selectorName.length == 0) return NO;
    SEL selector = NSSelectorFromString(selectorName);
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return NO;
    if (present) *present = YES;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (!signature || signature.numberOfArguments != 2 || signature.methodReturnType[0] != 'v') return NO;
    if (original) *original = (void *)method_getImplementation(method);
    method_setImplementation(method, replacement);
    return YES;
}

@interface NSObject (LCOSBSCornerRadiusConfiguration)
- (instancetype)initWithTopLeft:(CGFloat)topLeft
                      bottomLeft:(CGFloat)bottomLeft
                     bottomRight:(CGFloat)bottomRight
                        topRight:(CGFloat)topRight;
@end

static id LCOSGuestCornerRadiusConfiguration(CGFloat radius) {
    Class cls = NSClassFromString(@"BSCornerRadiusConfiguration");
    if (!cls) cls = objc_lookUpClass("BSCornerRadiusConfiguration");
    if (!cls) return nil;
    SEL selector = NSSelectorFromString(@"initWithTopLeft:bottomLeft:bottomRight:topRight:");
    if (![cls instancesRespondToSelector:selector]) return nil;
    return [[cls alloc] initWithTopLeft:radius bottomLeft:radius bottomRight:radius topRight:radius];
}

// 读回现有 settings 字段的辅助函数：缺 getter 时返回不会与目标值相等的哨兵，
// 由调用方决定是否写 setter，避免把同一组值反复推给客进程。
static CGRect LCOSGuestSettingsFrameValue(id settings) {
    SEL getter = NSSelectorFromString(@"frame");
    if (![settings respondsToSelector:getter]) return CGRectNull;
    return ((CGRect (*)(id, SEL))objc_msgSend)(settings, getter);
}

static UIEdgeInsets LCOSGuestSettingsInsetsValue(id settings, NSString *getterName) {
    SEL getter = NSSelectorFromString(getterName);
    if (![settings respondsToSelector:getter]) {
        return UIEdgeInsetsMake(CGFLOAT_MAX, CGFLOAT_MAX, CGFLOAT_MAX, CGFLOAT_MAX);
    }
    return ((UIEdgeInsets (*)(id, SEL))objc_msgSend)(settings, getter);
}

static BOOL LCOSGuestSettingsCornerMatches(id settings, CGFloat radius) {
    SEL getter = NSSelectorFromString(@"cornerRadiusConfiguration");
    if (![settings respondsToSelector:getter]) return NO;
    id config = ((id (*)(id, SEL))objc_msgSend)(settings, getter);
    if (!config) return NO;
    SEL methods[4] = {
        NSSelectorFromString(@"topLeft"), NSSelectorFromString(@"bottomLeft"),
        NSSelectorFromString(@"bottomRight"), NSSelectorFromString(@"topRight")
    };
    for (NSUInteger i = 0; i < 4; i++) {
        if (![config respondsToSelector:methods[i]]) return NO;
        double value = ((double (*)(id, SEL))objc_msgSend)(config, methods[i]);
        if (fabs(value - radius) > 0.01) return NO;
    }
    return YES;
}

// 复核日志用：读回 scene settings 当前的圆角左上值；读不到返回 "?"。
static NSString *LCOSGuestSettingsCornerValueString(id settings) {
    if (!settings) return @"?";
    SEL getter = NSSelectorFromString(@"cornerRadiusConfiguration");
    if (![settings respondsToSelector:getter]) return @"?";
    id config = ((id (*)(id, SEL))objc_msgSend)(settings, getter);
    if (!config) return @"?";
    SEL topLeft = NSSelectorFromString(@"topLeft");
    if (![config respondsToSelector:topLeft]) return @"?";
    double value = ((double (*)(id, SEL))objc_msgSend)(config, topLeft);
    return [NSString stringWithFormat:@"%.1f", value];
}

static BOOL LCOSGuestSettingsStatusBarMatches(id settings) {
    SEL getter = NSSelectorFromString(@"statusBarDisabled");
    if (![settings respondsToSelector:getter]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(settings, getter) ? YES : NO;
}

// 四个入口写进客进程 scene settings 的最终值必须完全一致：frame 440×956、
// insets {62,0,34,0}、圆角取 LCOS 当前期望状态（全屏终态 0；卡片/过渡/手势为显示安全半径，
// 系统默认圆角本机 62、回退 44）、状态栏关闭。每个字段都先读回当前值，只有真的不同才写，
// 返回实际写进去的字段清单——启动期间 FBScene 的 update 会被高频调用，
// 值没变就既不写也不记日志，避免把同一次设置重复推给客进程。
static NSString *LCOSApplyFinalGuestSettings(id settings, CGRect frame, UIEdgeInsets insets, CGFloat radius) {
    if (!settings) return @"none";
    NSMutableArray<NSString *> *applied = [NSMutableArray array];
    @try {
        SEL setFrame = NSSelectorFromString(@"setFrame:");
        if ([settings respondsToSelector:setFrame] &&
            !CGRectEqualToRect(LCOSGuestSettingsFrameValue(settings), frame)) {
            ((void (*)(id, SEL, CGRect))objc_msgSend)(settings, setFrame, frame);
            [applied addObject:@"frame"];
        }
        SEL setPeriphery = NSSelectorFromString(@"setPeripheryInsets:");
        if ([settings respondsToSelector:setPeriphery] &&
            !UIEdgeInsetsEqualToEdgeInsets(LCOSGuestSettingsInsetsValue(settings, @"peripheryInsets"), insets)) {
            ((void (*)(id, SEL, UIEdgeInsets))objc_msgSend)(settings, setPeriphery, insets);
            [applied addObject:@"periphery"];
        }
        SEL setSafeArea = NSSelectorFromString(@"setSafeAreaInsetsPortrait:");
        if ([settings respondsToSelector:setSafeArea] &&
            !UIEdgeInsetsEqualToEdgeInsets(LCOSGuestSettingsInsetsValue(settings, @"safeAreaInsetsPortrait"), insets)) {
            ((void (*)(id, SEL, UIEdgeInsets))objc_msgSend)(settings, setSafeArea, insets);
            [applied addObject:@"safeAreaPortrait"];
        }
        SEL setEdge = NSSelectorFromString(@"setSafeAreaEdgeInsets:");
        if ([settings respondsToSelector:setEdge] &&
            !UIEdgeInsetsEqualToEdgeInsets(LCOSGuestSettingsInsetsValue(settings, @"safeAreaEdgeInsets"), insets)) {
            ((void (*)(id, SEL, UIEdgeInsets))objc_msgSend)(settings, setEdge, insets);
            [applied addObject:@"safeAreaEdge"];
        }
        SEL setCorner = NSSelectorFromString(@"setCornerRadiusConfiguration:");
        if ([settings respondsToSelector:setCorner] &&
            !LCOSGuestSettingsCornerMatches(settings, radius)) {
            id config = LCOSGuestCornerRadiusConfiguration(radius);
            if (config) {
                ((void (*)(id, SEL, id))objc_msgSend)(settings, setCorner, config);
                [applied addObject:@"cornerRadius"];
            }
        }
        SEL setStatusBar = NSSelectorFromString(@"setStatusBarDisabled:");
        if ([settings respondsToSelector:setStatusBar] &&
            !LCOSGuestSettingsStatusBarMatches(settings)) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(settings, setStatusBar, YES);
            [applied addObject:@"statusBar"];
        }
    } @catch (NSException *exception) {
        [applied addObject:@"exception"];
    }
    return applied.count ? [applied componentsJoinedByString:@","] : @"none";
}

static void LCOSLogGuestSettingsBeat(NSString *source, CGRect frame, UIEdgeInsets insets,
                                     CGFloat radius, NSString *applied) {
    // 只有字段真的被改写才记；同一 applied 掩码 0.5 秒内重复出现只留一条（v1.0.213）。
    // 旧实现每次 FBScene update 都记一条，后台卡片每帧移动会打出 62–265 条/秒，
    // 而 LCOSLogManager 每写一条都要全量重写 256KB JSON，主线程被拖慢并把触摸事件堆成跳变。
    if (!applied.length || [applied isEqualToString:@"none"]) return;
    static NSString *lastMask = nil;
    static CFTimeInterval lastLog = 0;
    CFTimeInterval beatNow = CACurrentMediaTime();
    BOOL sameMask = (lastMask && [lastMask isEqualToString:applied]);
    if (sameMask && beatNow - lastLog < 0.5) return;
    lastMask = [applied copy];
    lastLog = beatNow;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: guest settings beat source=%@ frame=%@ insets=%@ radius=%.1f applied=%@ t=%.3f",
        source ?: @"-", NSStringFromCGRect(frame), NSStringFromUIEdgeInsets(insets),
        radius, applied ?: @"none", beatNow]];
}

static void LCOSDockViewDidMoveToSuperview(id self, SEL _cmd) {
    NSValue *value = nil;
    for (Class cls = object_getClass(self); cls && !value; cls = class_getSuperclass(cls)) {
        value = LCOSDockViewOriginalDidMove[NSStringFromClass(cls)];
    }
    IMP original = (IMP)value.pointerValue;
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    if (![coordinator isDockSuppressionActive]) return;
    UIView *dockView = [coordinator hostDockView];
    if (self == dockView) [coordinator suppressHostDockViewIfNeededWithTag:@"superview-change"];
}

// configureParameters: 的 block 由宿主填写，内部通常先调
// [parameters updateSettingsWithBlock:updateSceneSettings]，再调
// updateClientSettingsWithBlock:。若直接让宿主先写进真实 parameters，再追加一次
// updateSettingsWithBlock: 覆盖，参数对象会吃两次 settings 更新（第一次是宿主中间值）。
// 用一个只接收两个 update 入口的 capture 对象接住宿主 block：把宿主 settings block
// 与最终值合并进同一个 updateSettingsWithBlock:，第一次写进 parameters 的就是最终值；
// client settings 原样转发。其它 selector 转发给真实 parameters，不改变宿主语义。
@interface LCOSSceneParametersCapture : NSObject
@property (nonatomic, strong) id target;
@property (nonatomic, strong) NSMutableArray *settingsBlocks;
@property (nonatomic, strong) NSMutableArray *clientBlocks;
@end

@implementation LCOSSceneParametersCapture
- (instancetype)init {
    self = [super init];
    if (self) {
        _settingsBlocks = [NSMutableArray array];
        _clientBlocks = [NSMutableArray array];
    }
    return self;
}
// 宿主一个 configure block 内可能多次调用 update；按序全部收下，稍后原样回放，
// 不能只留最后一个（前面 block 改的字段会丢）。
- (void)updateSettingsWithBlock:(void (^)(id))block {
    if (block) [self.settingsBlocks addObject:[block copy]];
}
- (void)updateClientSettingsWithBlock:(void (^)(id))block {
    if (block) [self.clientBlocks addObject:[block copy]];
}
- (BOOL)respondsToSelector:(SEL)selector {
    if (selector == @selector(updateSettingsWithBlock:) ||
        selector == @selector(updateClientSettingsWithBlock:)) return YES;
    return [super respondsToSelector:selector] || [self.target respondsToSelector:selector];
}
- (id)forwardingTargetForSelector:(SEL)selector {
    return self.target;
}
@end

@implementation LCOSVirtualWindowCoordinator

+ (instancetype)shared {
    static LCOSVirtualWindowCoordinator *coordinator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ coordinator = [[self alloc] init]; });
    return coordinator;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _configuredWindows = [NSHashTable weakObjectsHashTable];
        _layoutSettledWindows = [NSHashTable weakObjectsHashTable];
        _loggedWindows = [NSHashTable weakObjectsHashTable];
        _configuredTasks = [NSHashTable weakObjectsHashTable];
        _deferredAppearanceTasks = [NSHashTable weakObjectsHashTable];
        _geometryLockedWindows = [NSHashTable weakObjectsHashTable];
        _lockedFrames = [NSMapTable weakToStrongObjectsMapTable];
        _lockedInsets = [NSMapTable weakToStrongObjectsMapTable];
        _pinnedGuestScenes = [NSHashTable weakObjectsHashTable];
        _expectedSceneCornerRadius = LCOSDisplayCornerRadius();
        [self installDockHooksIfPossible];
        [self installWindowHooksIfPossible];
    }
    return self;
}

- (Class)dockClass {
    return NSClassFromString(@"MultitaskDockManager") ?: NSClassFromString(@"LiveContainerSwiftUI.MultitaskDockManager");
}

- (Class)windowClass {
    return NSClassFromString(@"DecoratedAppSceneViewController");
}

- (Class)sceneClass {
    return NSClassFromString(@"AppSceneViewController");
}

- (id)dockManager {
    Class dock = [self dockClass];
    SEL shared = NSSelectorFromString(@"shared");
    return [dock respondsToSelector:shared] ? ((id (*)(id, SEL))objc_msgSend)(dock, shared) : nil;
}

- (void)installDockHooksIfPossible {
    if (self.hooksInstalled) return;
    Class dock = [self dockClass];
    if (!dock) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installDockHooksIfPossible];
        });
        return;
    }
    BOOL showPresent = NO;
    BOOL hidePresent = NO;
    BOOL showHooked = LCOSHookVoidSelector(dock, @"showDock", (IMP)LCOSShowDock,
                                           (void **)&orig_showDock, &showPresent);
    BOOL hideHooked = LCOSHookVoidSelector(dock, @"hideDock", (IMP)LCOSHideDock,
                                           (void **)&orig_hideDock, &hidePresent);
    if (!showHooked || !hideHooked) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: host Dock hooks unavailable show.present=%d show.ok=%d hide.present=%d hide.ok=%d",
            showPresent ? 1 : 0, showHooked ? 1 : 0, hidePresent ? 1 : 0, hideHooked ? 1 : 0]];
        return;
    }
    NSMutableArray<NSString *> *installed = [NSMutableArray arrayWithObjects:@"showDock", @"hideDock", nil];
    NSMutableArray<NSString *> *absent = [NSMutableArray array];
    NSMutableArray<NSString *> *invalid = [NSMutableArray array];
    void (^hookOptional)(NSString *, IMP, void **) = ^(NSString *name, IMP imp, void **original) {
        BOOL present = NO;
        if (LCOSHookVoidSelector(dock, name, imp, original, &present)) {
            [installed addObject:name];
        } else if (present) {
            [invalid addObject:name];
        } else {
            [absent addObject:name];
        }
    };
    hookOptional(@"showDockFromHidden", (IMP)LCOSShowDockFromHidden, (void **)&orig_showDockFromHidden);
    hookOptional(@"toggleDockVisibility", (IMP)LCOSToggleDockVisibility, (void **)&orig_toggleDockVisibility);
    hookOptional(@"toggleDockCollapse", (IMP)LCOSToggleDockCollapse, (void **)&orig_toggleDockCollapse);
    hookOptional(@"hideDockToSide", (IMP)LCOSHideDockToSide, (void **)&orig_hideDockToSide);
    self.hooksInstalled = YES;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: host Dock hooks installed=%@ absent=%@ invalid=%@",
        [installed componentsJoinedByString:@","],
        absent.count ? [absent componentsJoinedByString:@","] : @"-",
        invalid.count ? [invalid componentsJoinedByString:@","] : @"-"]];
}

// The proven fullscreen multitasking implementation takes the window over at the
// presentation boundary instead of after it: setUpAppPresenter runs before the
// guest view is shown, and setupDecoratedView is the last stop before the host's
// own first layout. Hooking both means the first frame a user can see already
// has no window bar, no resize handle and no Dock strip - from the desktop and
// from LiveContainer's own app list alike.
- (void)installWindowHooksIfPossible {
    if (self.windowHooksInstalled) return;
    Class windowClass = [self windowClass];
    Class sceneClass = [self sceneClass];
    if (!windowClass || !sceneClass) {
        if (self.windowHookAttempts >= 40) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host multitask window class unavailable; fullscreen takeover disabled"];
            return;
        }
        self.windowHookAttempts += 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installWindowHooksIfPossible];
        });
        return;
    }
    // These two carry the takeover: setupDecoratedView is the host's last stop
    // before its first layout, setUpAppPresenter is where the guest view is
    // handed to the presenter. Without both, fullscreen would again be applied
    // after the first visible frame.
    BOOL required = LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"setupDecoratedView"),
        (IMP)LCOSSetupDecoratedView, (void **)&orig_setupDecoratedView);
    required = LCOSReplaceInstanceMethod(sceneClass, NSSelectorFromString(@"setUpAppPresenter"),
        (IMP)LCOSSetUpAppPresenter, (void **)&orig_setUpAppPresenter) && required;
    if (required) {
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"updateVerticalConstraints"),
            (IMP)LCOSUpdateVerticalConstraints, (void **)&orig_updateVerticalConstraints);
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"viewDidLayoutSubviews"),
            (IMP)LCOSWindowDidLayoutSubviews, (void **)&orig_windowDidLayoutSubviews);
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"appSceneVCAppDidExit:"),
            (IMP)LCOSAppSceneVCAppDidExit, (void **)&orig_appSceneVCAppDidExit);
        // 客进程的布局尺寸与安全区都走 scene settings：出场期间必须挡住宿主的改写。
        LCOSReplaceInstanceMethod(sceneClass, NSSelectorFromString(@"updateSettingsWithBlock:"),
            (IMP)LCOSAppSceneUpdateSettings, (void **)&orig_appSceneUpdateSettings);
        // 几何锁定期间宿主的"最大化 / 窗口化"两条路整段跳过：它们会用 0.3 秒动画把
        // 容器搬到 894，客进程按 956 画的画面就被裁掉底下 62pt（卡片"变短"）。
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"updateMaximizedFrameWithSettings:"),
            (IMP)LCOSUpdateMaximizedFrame, (void **)&orig_updateMaximizedFrame);
        LCOSReplaceInstanceMethod(windowClass, NSSelectorFromString(@"updateWindowedFrameWithSettings:"),
            (IMP)LCOSUpdateWindowedFrame, (void **)&orig_updateWindowedFrame);
    }
    if (!required) {
        if (self.windowHookAttempts >= 40) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host presentation hooks unavailable; fullscreen takeover disabled"];
            return;
        }
        self.windowHookAttempts += 1;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self installWindowHooksIfPossible];
        });
        return;
    }
    self.windowHooksInstalled = YES;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host presentation hooks installed (fullscreen takeover)"];
}

- (BOOL)isHostMultitaskWindow:(id)window {
    Class windowClass = [self windowClass];
    return [window isKindOfClass:UIViewController.class] && windowClass && [window isKindOfClass:windowClass];
}

+ (UIView *)hostViewForKey:(NSString *)key onController:(UIViewController *)controller {
    @try {
        id value = [controller valueForKey:key];
        return [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

// MARK: - Structural fullscreen

- (BOOL)applyStructuralFullscreenToWindow:(id)window allowLayout:(BOOL)allowLayout {
    if (![self isHostMultitaskWindow:window]) return NO;
    UIViewController *controller = (UIViewController *)window;
    if (!controller.isViewLoaded) return NO;
    if (self.applyingFullscreen) return [self.configuredWindows containsObject:controller];
    // 出场放大期间整段返回：这一路会 [UIView setAnimationsEnabled:NO]、重装约束并
    // 强制布局。1.0.160 改成"只跳过几何、照样重装约束"，真机上就是内容在 0.26 秒里
    // 被"窗口条那套 / 全屏那套"来回重排——上下边拉伸、全屏后再调一次、像做了两次缩放。
    // 44pt 窗口条的修正改在起播前一次做完（见 LCOSShellController -presentTask:），
    // 动画期间屏幕上只允许看到缩放。
    if (self.appearanceZoomActive) return [self.configuredWindows containsObject:controller];
    self.applyingFullscreen = YES;
    BOOL animationsWereEnabled = UIView.areAnimationsEnabled;
    if (animationsWereEnabled) [UIView setAnimationsEnabled:NO];
    BOOL applied = NO;
    @try {
        applied = [self reallyApplyStructuralFullscreen:controller allowLayout:allowLayout];
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: structural fullscreen failed %@", exception.name]];
    } @finally {
        if (animationsWereEnabled) [UIView setAnimationsEnabled:YES];
        self.applyingFullscreen = NO;
    }
    return applied;
}

- (BOOL)reallyApplyStructuralFullscreen:(UIViewController *)controller allowLayout:(BOOL)allowLayout {
    UIView *view = controller.view;
    if (!view) return NO;
    BOOL first = ![self.configuredWindows containsObject:controller];
    if (first) [self.configuredWindows addObject:controller];

    // 1. Lift the host's window container over the whole window. This is what
    //    removes LiveContainer's floating Dock strip: the container normally
    //    lives inside the first SwiftUI subview, inset by the tab/Dock area.
    [LCOSHostingViewLift liftForWindow:controller];

    UIView *hosting = view.superview;
    if (hosting) {
        CGRect bounds = hosting.bounds;
        // 宿主自己正在做"从图标放大到全屏"的弹簧动画时不要写几何：把动画中途
        // 掰到全屏，看起来就是整屏闪一下。尺寸交给宿主的最大化布局与约束。
        BOOL animating = view.layer.animationKeys.count > 0;
        if (!self.appearanceZoomActive && !animating && bounds.size.width > 0 && bounds.size.height > 0 &&
            !CGRectEqualToRect(view.frame, bounds)) {
            // 这里以前直接写 frame。视图上只要还有一个非 identity 的 transform
            // （v1.0.172 及以前桌面启动时会有 0.92 的 deferred 缩放，v1.0.173 已删），
            // UIKit 就会按缩放反算 bounds：440 宽的窗口写一次变成 476.8，出场缩放的
            // 起点随之偏掉（1.0.157 日志 iconScale=0.151，正确值 68.5/440）。先归零再落几何。
            [self normalizeFullscreenGeometryForTaskView:view];
        }
    }
    view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // 圆角由 LCOS 单一期望值同步写到客进程窗口 layer 与 scene settings（全屏终态 0；
    // 卡片/过渡/手势期为显示安全半径，本机 62、回退 44）。宿主这一层绝不能留 masksToBounds：
    // 它裁的是另一个进程的图层，留着就是每帧一次离屏合成，而且遮罩半径和画面半径
    // 差一点，客进程 62 圆角外侧就露出宿主底色——v1.0.173 真机的"四角黑边"。
    view.layer.masksToBounds = NO;
    if (!self.appearanceZoomActive) {
        view.layer.cornerRadius = 0;
    }
    view.layer.borderWidth = 0;
    // v1.0.201：任务视图底色唯一在这里清空。圆角由 LCOS 单一期望值同步写客进程两处，宿主层不裁切，
    // 宿主底色留着，客进程圆角切掉的外侧就露出黑方角——冷启回桌面、左划跟手、
    // 切后台再回都一样；以前只在 finishTransitionHome 里临时清，没走回桌面就露馅。
    // LCOS 下任务恒全屏，底色透明没有可见副作用。
    view.backgroundColor = UIColor.clearColor;

    // 2. Declare the window maximized in the host's own terms, so its layout,
    //    safe-area and settings paths all agree with what is on screen.
    @try { [controller setValue:@YES forKey:@"isMaximized"]; } @catch (NSException *exception) {}
    SEL scaleSelector = NSSelectorFromString(@"setScaleRatio:");
    if ([controller respondsToSelector:scaleSelector]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(controller, scaleSelector, 1.0);
    }

    // 3. Remove both pieces of host chrome. The host only ever animates
    //    navigationBar to alpha 0 when its Dock is collapsed; a one-shot frame
    //    write loses that race, so the chrome is hidden here every pass.
    UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
    UIView *handle = [LCOSVirtualWindowCoordinator hostViewForKey:@"resizeHandle" onController:controller];
    if (bar) { bar.hidden = YES; bar.alpha = 0; }
    if (handle) { handle.hidden = YES; handle.alpha = 0; }

    // 4. Reset the guest content transform so no windowed scale survives.
    @try {
        id scene = [controller valueForKey:@"appSceneVC"];
        if ([scene isKindOfClass:UIViewController.class]) {
            UIView *content = nil;
            SEL contentSelector = NSSelectorFromString(@"contentView");
            if ([scene respondsToSelector:contentSelector]) {
                id value = ((id (*)(id, SEL))objc_msgSend)(scene, contentSelector);
                if ([value isKindOfClass:UIView.class]) content = value;
            }
            if (content) {
                content.transform = CGAffineTransformIdentity;
                content.layer.sublayerTransform = CATransform3DIdentity;
            }
        }
    } @catch (NSException *exception) {}

    // 5. Replace the host's vertical constraints instead of editing the bar's
    //    frame: content top/bottom pinned to the window and a zero-height bar.
    [self installFullscreenConstraintsForWindow:controller];

    // 6. 桌面启动：宿主的应用窗口在首帧之前是一张空窗口，而桌面就在它下面。
    //    先把这一层整体藏起来，等任务登记、shell 接手时再淡入——冷启动时用户
    //    看到的是桌面而不是黑屏；这也是将来"从图标放大"动画的落点。原生路径
    //    不动：宿主自己已经用 animateViewAppearance 包了出场。
    if (first && !self.appearanceZoomActive && [LCOSLaunchCoordinator pendingVirtualLaunchActive]) {
        [self.deferredAppearanceTasks addObject:view];
        // 只藏起来。以前这里还写了 transform 0.92 / cornerRadius 26 / masksToBounds=YES，
        // 而出场动画结束时没人撤这一组（只有 shell 拿不到客进程标识时才清遮罩），
        // 真机日志里每条收尾都是 mask=1——落地那一刻渲染服务器还在做离屏遮罩合成。
        // 起播态由 shell 的出场状态机一次性摆好，这里不要再写几何。
        view.alpha = 0;
        __weak UIView *weakView = view;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self revealDeferredAppearanceForView:weakView animated:YES];
        });
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: task appearance deferred until ready"];
    }

    if (allowLayout) {
        [view setNeedsLayout];
        [view layoutIfNeeded];
    }
    if (first) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: fullscreen structural applied frame=%@ bounds=%@ bar=%d handle=%d bg=%.2f",
            NSStringFromCGRect(view.frame), NSStringFromCGRect(hosting ? hosting.bounds : CGRectZero),
            bar ? 1 : 0, handle ? 1 : 0, LCOSViewBackgroundAlpha(view)]];
    }
    return YES;
}

- (BOOL)isAppearanceDeferredForView:(UIView *)view {
    return view && [self.deferredAppearanceTasks containsObject:view];
}

- (void)clearDeferredAppearanceForView:(UIView *)view {
    if (view) [self.deferredAppearanceTasks removeObject:view];
}

// 保底：任务若没有走到 shell 的出场动画（登记失败、被别的路径直接显示），
// 0.8 秒后自行露出，绝不让一个应用永久停留在不可见状态。
- (void)revealDeferredAppearanceForView:(UIView *)view animated:(BOOL)animated {
    if (!view || ![self.deferredAppearanceTasks containsObject:view]) return;
    // shell 正在播图标放大：兜底也不许把 transform 提前掰回 identity。
    if (self.appearanceZoomActive) return;
    [self.deferredAppearanceTasks removeObject:view];
    // 兜底只负责"别让它永远藏着"：几何与圆角归 shell 的出场动画管，这里不碰。
    void (^apply)(void) = ^{ view.alpha = 1; };
    if (animated) {
        [UIView animateWithDuration:0.2 delay:0
             options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                          animations:apply completion:nil];
    } else {
        apply();
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: task appearance auto-revealed"];
}

- (void)installFullscreenConstraintsForWindow:(UIViewController *)controller {
    UIView *view = controller.view;
    if (!view) return;
    id scene = nil;
    @try { scene = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { return; }
    if (![scene isKindOfClass:UIViewController.class]) return;
    UIView *sceneView = ((UIViewController *)scene).view;
    if (!sceneView || sceneView == view) return;
    NSArray *current = nil;
    @try {
        id value = [controller valueForKey:@"activatedVerticalConstraints"];
        if ([value isKindOfClass:NSArray.class]) current = value;
    } @catch (NSException *exception) {}
    NSArray *ours = objc_getAssociatedObject(controller, LCOSFullscreenConstraintsKey);
    if (!ours) {
        UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
        NSMutableArray *constraints = [NSMutableArray array];
        [constraints addObject:[sceneView.topAnchor constraintEqualToAnchor:view.topAnchor]];
        [constraints addObject:[sceneView.bottomAnchor constraintEqualToAnchor:view.bottomAnchor]];
        if (bar) [constraints addObject:[bar.heightAnchor constraintEqualToConstant:0]];
        ours = constraints;
        objc_setAssociatedObject(controller, LCOSFullscreenConstraintsKey, ours, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (current && [current isEqualToArray:ours]) return;
    if (current.count) [NSLayoutConstraint deactivateConstraints:current];
    @try { [controller setValue:ours forKey:@"activatedVerticalConstraints"]; } @catch (NSException *exception) {}
    [NSLayoutConstraint activateConstraints:ours];
}

// 出场放大期间专用：宿主刚把"带 44pt 窗口条"的约束装回去，这里在同一个 runloop
// 里换回全屏那套并同步 layout。只碰约束和 layout——任务的 transform、center、
// 圆角一律不碰（那是显示链接每帧在写的东西，碰一下就跳到全屏）。
- (void)installFullscreenConstraintsDuringAppearanceForWindow:(id)window {
    if (![self isHostMultitaskWindow:window]) return;
    UIViewController *controller = (UIViewController *)window;
    if (!controller.isViewLoaded) return;
    if (self.applyingFullscreen) return;
    self.applyingFullscreen = YES;
    BOOL animationsWereEnabled = UIView.areAnimationsEnabled;
    if (animationsWereEnabled) [UIView setAnimationsEnabled:NO];
    @try {
        UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
        UIView *handle = [LCOSVirtualWindowCoordinator hostViewForKey:@"resizeHandle" onController:controller];
        if (bar) { bar.hidden = YES; bar.alpha = 0; }
        if (handle) { handle.hidden = YES; handle.alpha = 0; }
        [self installFullscreenConstraintsForWindow:controller];
        UIView *view = controller.view;
        [view setNeedsLayout];
        [view layoutIfNeeded];
    } @finally {
        if (animationsWereEnabled) [UIView setAnimationsEnabled:YES];
        self.applyingFullscreen = NO;
    }
}

- (void)assertSystemChromeForWindowIfNeeded:(id)window {
    if (![self isHostMultitaskWindow:window]) return;
    UIViewController *controller = (UIViewController *)window;
    if (![self.configuredWindows containsObject:controller]) return;
    if (self.applyingFullscreen) return;
    // 出场放大期间不碰约束与 chrome：这一路会 installFullscreenConstraints 并触发布局，
    // 在 0.26 秒的缩放里改一次内容几何，看到的就是"上下边被拉伸"。窗口条在起播前
    // 已经压好，动画期间不需要再压。
    if (self.appearanceZoomActive) return;
    // 几何锁定期间同样跳过：约束在锁定时已经落好，这里每跑一遍都会迫使内容重排一次，
    // 正是"落地之后上下边又调一下"的来源。真要换约束的路径（setUpAppPresenter /
    // updateVerticalConstraints）各自在自己的 swizzle 里处理。
    if ([self isGeometryLockedForController:controller]) return;
    self.applyingFullscreen = YES;
    @try {
        UIView *bar = [LCOSVirtualWindowCoordinator hostViewForKey:@"navigationBar" onController:controller];
        UIView *handle = [LCOSVirtualWindowCoordinator hostViewForKey:@"resizeHandle" onController:controller];
        if (bar) { bar.hidden = YES; bar.alpha = 0; }
        if (handle) { handle.hidden = YES; handle.alpha = 0; }
        [self installFullscreenConstraintsForWindow:controller];
        if (![self.layoutSettledWindows containsObject:controller]) {
            [self.layoutSettledWindows addObject:controller];
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: fullscreen layout settled"];
        }
    } @finally {
        self.applyingFullscreen = NO;
    }
}

// 全屏安全区只能有一个来源。
//
// 出场起播前那一刻，任务自己的窗口还在宿主的"窗口条"尺寸里：-safeAreaInsets 读到
// 的是 {31,0,3,0} 这种中间值，等宿主把窗口抬到全屏之后同一个窗口才变成 {62,0,34,0}。
// 以前 -settleSceneSettingsForTaskView: 读一次（31/3，写进客进程 scene settings，
// 也存成 pinnedSafeAreaInsets），-lockGeometryForTaskView: 又读一次（62/34，存成
// lockedInsets）——两个值从一开始就不相等。出场期间客进程被钉在 31/3；落地那一帧
// appearanceZoomActive 一撤，-LCOSAppSceneUpdateSettings 的合并通道立刻把 locked 的
// 62/34 写进去，客进程按新安全区重排一次，屏幕上就是"卡片全屏后又缩一下、再全屏"。
// v1.0.187 真机日志：geometry merged insets={62,0,34,0} 紧接 guest geometry drift
// at 0.05s (was {31,0,3,0})。
//
// overlay 永远铺满整屏，它的安全区与任务窗口此刻是否已放大无关，是这份几何唯一的
// 稳定来源。已经钉住时一律沿用钉住值，保证 settle / 几何锁 / 客进程 pin 三处永远
// 是同一份数。
- (CGRect)expectedFullscreenFrame {
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    CGSize size = overlay ? overlay.bounds.size : CGSizeZero;
    if (size.width < 1 || size.height < 1) {
        size = UIScreen.mainScreen.bounds.size;
    }
    if (size.width < 1 || size.height < 1) size = CGSizeMake(440, 956);
    return CGRectMake(0, 0, size.width, size.height);
}

- (UIEdgeInsets)expectedFullscreenInsets {
    if (self.pinnedSafeAreaValid) return self.pinnedSafeAreaInsets;
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    if (overlay) {
        UIEdgeInsets insets = overlay.safeAreaInsets;
        if (insets.top + insets.bottom + insets.left + insets.right > 0.5) return insets;
    }
    UIWindow *host = [LCOSCore capturedHostMainWindow];
    if (host) {
        UIEdgeInsets insets = host.safeAreaInsets;
        if (insets.top + insets.bottom + insets.left + insets.right > 0.5) return insets;
    }
    // 这台设备全屏客窗口的固定安全区。overlay 还没上屏时不能退回任务窗口的
    // 中间值（31/3），否则首拍和落地后的值会不一样，客进程必然再排一次版。
    CGSize screen = UIScreen.mainScreen.bounds.size;
    if (fabs(screen.width - 440.0) < 1.0 && fabs(screen.height - 956.0) < 1.0) {
        return UIEdgeInsetsMake(62, 0, 34, 0);
    }
    return UIEdgeInsetsZero;
}

- (CGRect)fullscreenFrameForTaskView:(UIView *)view controller:(UIViewController *)controller {
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    if (overlay && overlay.bounds.size.width >= 1 && overlay.bounds.size.height >= 1) {
        return CGRectMake(0, 0, overlay.bounds.size.width, overlay.bounds.size.height);
    }
    UIView *hosting = view.superview;
    if (hosting && hosting.bounds.size.width >= 1 && hosting.bounds.size.height >= 1) {
        return CGRectMake(0, 0, hosting.bounds.size.width, hosting.bounds.size.height);
    }
    if (view && view.bounds.size.width >= 1 && view.bounds.size.height >= 1) {
        return CGRectMake(0, 0, view.bounds.size.width, view.bounds.size.height);
    }
    return [self expectedFullscreenFrame];
}

- (BOOL)isTaskViewFullscreenForWindow:(UIViewController *)window {
    if (![window isKindOfClass:UIViewController.class]) return NO;
    UIView *taskView = window.view;
    UIView *hosting = taskView.superview;
    if (!taskView || !hosting) return NO;
    CGSize expected = hosting.bounds.size;
    if (expected.width < 1 || expected.height < 1) return NO;
    return fabs(taskView.bounds.size.width - expected.width) < 1.0 &&
           fabs(taskView.bounds.size.height - expected.height) < 1.0;
}

- (UIEdgeInsets)fullscreenSafeAreaInsetsForTaskView:(UIView *)view
                                         controller:(UIViewController *)controller {
    if (self.pinnedSafeAreaValid) return self.pinnedSafeAreaInsets;
    UIEdgeInsets expected = [self expectedFullscreenInsets];
    if (expected.top + expected.bottom + expected.left + expected.right > 0.5) return expected;
    UIView *window = view.window ?: controller.view.window;
    return window ? window.safeAreaInsets : UIEdgeInsetsZero;
}

// 出场放大前把客进程的"布局尺寸 + 安全区"一次写死：应用按 scene settings 排版，
// 这里写成最终全屏值（frame = 任务视图尺寸，peripheryInsets / safeAreaInsetsPortrait
// = 全屏安全区）。之后 0.26 秒里 -LCOSAppSceneUpdateSettings 会把宿主的改写全部挡掉，
// 应用就不会在放大中途重排——真机上"上下边被重新调整"就是那次重排。
- (void)settleSceneSettingsForTaskView:(UIView *)view {
    if (![view isKindOfClass:UIView.class]) return;
    UIViewController *controller = [self controllerForTaskView:view];
    if (!controller) return;
    id scene = nil;
    @try { scene = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { return; }
    if (![scene isKindOfClass:UIViewController.class]) return;
    SEL update = NSSelectorFromString(@"updateSettingsWithBlock:");
    if (![scene respondsToSelector:update]) return;
    CGRect frame = [self fullscreenFrameForTaskView:view controller:controller];
    if (frame.size.width < 1 || frame.size.height < 1) return;
    UIEdgeInsets insets = [self fullscreenSafeAreaInsetsForTaskView:view controller:controller];
    CGFloat radius = self.expectedSceneCornerRadius;
    void (^apply)(id) = ^(id settings) {
        NSString *applied = LCOSApplyFinalGuestSettings(settings, frame, insets, radius);
        LCOSLogGuestSettingsBeat(@"settle", frame, insets, radius, applied);
    };
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(scene, update, apply);
    } @catch (NSException *exception) { return; }
    // 起播前定下的值同时也成为"前台期间的常驻几何"：宿主之后任何一次
    // settings / 约束写入都按它校正，不会再在 956 和 894 之间来回重排。
    self.pinnedSafeAreaInsets = insets;
    self.pinnedSafeAreaValid = YES;
    [self lockGeometryForTaskView:view];
    // 登记这个客进程的 FBScene：此后只要任务还在台上（前台或出场动画），它的安全区
    // 一律钉成上面那份，不再走宿主 "62 ÷ transform" 的算法。
    if (![self registerGuestSceneForController:controller]) {
        [[LCOSLogManager sharedManager] forceLog:
            @"LCOS Window: guest scene pin registration failed (appearance-only cover)"];
    }
    [self installSceneSafeAreaHooksIfPossible];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: appearance scene settings settled frame=%@ insets=%@ lock=%d t=%.3f",
        NSStringFromCGRect(frame), NSStringFromUIEdgeInsets(insets),
        [self isGeometryLockedForController:controller] ? 1 : 0, CACurrentMediaTime()]];
}

#pragma mark - Geometry lock

- (UIViewController *)controllerForTaskView:(UIView *)view {
    if (![view isKindOfClass:UIView.class]) return nil;
    for (UIViewController *candidate in self.configuredWindows) {
        if (candidate.view == view) return candidate;
    }
    return nil;
}

- (BOOL)isGeometryLockedForController:(UIViewController *)controller {
    return controller && [self.geometryLockedWindows containsObject:controller];
}

- (BOOL)lockedGeometryForController:(UIViewController *)controller
                              frame:(CGRect *)outFrame
                             insets:(UIEdgeInsets *)outInsets {
    if (![self isGeometryLockedForController:controller]) return NO;
    NSValue *frameValue = [self.lockedFrames objectForKey:controller];
    NSValue *insetsValue = [self.lockedInsets objectForKey:controller];
    if (!frameValue || !insetsValue) return NO;
    if (outFrame) *outFrame = frameValue.CGRectValue;
    if (outInsets) *outInsets = insetsValue.UIEdgeInsetsValue;
    return YES;
}

- (void)lockGeometryForTaskView:(UIView *)view {
    UIViewController *controller = [self controllerForTaskView:view];
    if (!controller) return;
    // 与 -settleSceneSettingsForTaskView: 和客进程 pin 用同一个来源：锁里存的必须
    // 就是起播前写进客进程的那份安全区，否则落地那一帧合并通道会写第二次。
    UIEdgeInsets insets = [self fullscreenSafeAreaInsetsForTaskView:view controller:controller];
    CGRect frame = [self fullscreenFrameForTaskView:view controller:controller];
    if (frame.size.width < 1 || frame.size.height < 1) return;
    [self.geometryLockedWindows addObject:controller];
    [self.lockedFrames setObject:[NSValue valueWithCGRect:frame]
                          forKey:controller];
    [self.lockedInsets setObject:[NSValue valueWithUIEdgeInsets:insets] forKey:controller];
}

- (void)unlockGeometryForTaskView:(UIView *)view {
    UIViewController *controller = [self controllerForTaskView:view];
    if (!controller) return;
    id guestScene = [self guestSceneForController:controller];
    if (guestScene) [self.pinnedGuestScenes removeObject:guestScene];
    if (![self.geometryLockedWindows containsObject:controller]) return;
    [self.geometryLockedWindows removeObject:controller];
    [self.lockedFrames removeObjectForKey:controller];
    [self.lockedInsets removeObjectForKey:controller];
}

- (void)unlockAllGeometry {
    if (self.geometryLockedWindows.count == 0) return;
    [self.geometryLockedWindows removeAllObjects];
    [self.lockedFrames removeAllObjects];
    [self.lockedInsets removeAllObjects];
    [self.pinnedGuestScenes removeAllObjects];
    self.pinnedSafeAreaValid = NO;
}

/// 任务对应的客进程 FBScene（拿到才登记，拿不到就退化成"只挡动画期间"）。
- (id)guestSceneForController:(UIViewController *)controller {
    if (![controller isKindOfClass:UIViewController.class]) return nil;
    id sceneVC = nil;
    @try { sceneVC = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { sceneVC = nil; }
    if (![sceneVC isKindOfClass:UIViewController.class]) sceneVC = controller;
    id presenter = nil;
    @try { presenter = [sceneVC valueForKey:@"presenter"]; } @catch (NSException *exception) { return nil; }
    id guestScene = nil;
    @try { guestScene = [presenter valueForKey:@"scene"]; } @catch (NSException *exception) { return nil; }
    return guestScene ?: nil;
}

// v1.0.210：宿主在 setUpAppPresenter 里可能重建 presenter/scene；原来的 settle 只登记过一次，
// 新建任务的 scene 重建后不在 pinnedGuestScenes 里，后续 settings 写入就不会被钉成期望半径。
// 统一在 settle 与 presenter 重建后调用，保证当前客 scene 在表内。
- (BOOL)registerGuestSceneForController:(UIViewController *)controller {
    id guestScene = [self guestSceneForController:controller];
    if (!guestScene) return NO;
    if (![self.pinnedGuestScenes containsObject:guestScene]) {
        [self.pinnedGuestScenes addObject:guestScene];
    }
    return YES;
}

- (void)destroyGuestWindowSceneForController:(UIViewController *)controller view:(UIView *)view {
    UIWindow *window = view.window ?: controller.view.window;
    UIWindowScene *scene = window.windowScene;
    if (!scene) return;
    if (![scene.session.role isEqualToString:UIWindowSceneSessionRoleApplication]) return;
    // 绝不销毁 LCOS 自己所在的场景：overlay 与桌面都在宿主主场景里。
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    if (overlay && overlay.windowScene == scene) return;
    LCOSLauncherView *launcher = [LCOSCore sharedInstance].launcherView;
    if (launcher && launcher.isViewLoaded && launcher.view.window.windowScene == scene) return;
    // 宿主的退出流程还在收尾，等一拍再请求销毁，避免和它自己的 dismiss 抢同一件事。
    __weak UIWindowScene *weakScene = scene;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIWindowScene *liveScene = weakScene;
        if (!liveScene) return;
        UISceneSession *session = liveScene.session;
        if (!session) return;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: destroying guest window scene %@", session.persistentIdentifier ?: @"-"]];
        UISceneDestructionRequestOptions *options = [[UISceneDestructionRequestOptions alloc] init];
        @try {
            [[UIApplication sharedApplication] requestSceneSessionDestruction:session options:options
                                                                errorHandler:^(NSError *error) {
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS Window: guest window scene destruction failed %@",
                    error.localizedDescription ?: @"-"]];
            }];
        } @catch (NSException *exception) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: guest window scene destruction threw %@", exception.name]];
        }
    });
}

- (NSInteger)guestPIDForTaskView:(UIView *)view {
    UIViewController *controller = [self controllerForTaskView:view];
    if (!controller) return 0;
    NSInteger pid = 0;
    @try {
        id value = [controller valueForKey:@"pid"];
        if ([value respondsToSelector:@selector(integerValue)]) pid = [value integerValue];
    } @catch (NSException *exception) { pid = 0; }
    if (pid <= 0) {
        @try {
            id scene = [controller valueForKey:@"appSceneVC"];
            id value = [scene valueForKey:@"pid"];
            if ([value respondsToSelector:@selector(integerValue)]) pid = [value integerValue];
        } @catch (NSException *exception) { pid = 0; }
    }
    return pid;
}

// 宿主的写入已经落完（foreground / 方向 / 风格都保留），这里只把"尺寸 + 安全区"
// 拉回锁定值。装饰视图被宿主改成窗口化尺寸时也一并拉回整窗——否则画面会先缩一下
// 再被下一轮 reassert 拉回来，用户看到的就是"落地后又调了一次"。
- (void)reassertLockedGeometryForController:(UIViewController *)controller {
    if (![self isGeometryLockedForController:controller]) return;
    UIView *windowView = controller.view;
    UIView *hosting = windowView.superview;
    // 旋转/窗口尺寸真的变了：按新的满屏矩形更新锁定值，而不是把旧尺寸硬推回去。
    NSValue *lockedFrame = [self.lockedFrames objectForKey:controller];
    if (lockedFrame && hosting &&
        !CGSizeEqualToSize(lockedFrame.CGRectValue.size, hosting.bounds.size)) {
        [self.lockedFrames setObject:[NSValue valueWithCGRect:CGRectMake(0, 0, hosting.bounds.size.width, hosting.bounds.size.height)]
                              forKey:controller];
        UIView *window = windowView.window;
        UIEdgeInsets insets = window ? window.safeAreaInsets : UIEdgeInsetsZero;
        [self.lockedInsets setObject:[NSValue valueWithUIEdgeInsets:insets] forKey:controller];
    }
    if (windowView && hosting && !CGRectEqualToRect(windowView.frame, hosting.bounds)) {
        BOOL animationsWereEnabled = UIView.areAnimationsEnabled;
        if (animationsWereEnabled) [UIView setAnimationsEnabled:NO];
        [UIView performWithoutAnimation:^{
            [windowView.layer removeAllAnimations];
            windowView.frame = hosting.bounds;
        }];
        if (animationsWereEnabled) [UIView setAnimationsEnabled:YES];
    }
    id scene = nil;
    @try { scene = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) { return; }
    if ([scene isKindOfClass:UIViewController.class]) [self reapplyLockedSettingsForSceneController:scene];
}

// MARK: - Geometry

- (void)normalizeFullscreenGeometryForTaskView:(UIView *)view {
    if (![view isKindOfClass:UIView.class]) return;
    UIView *hosting = view.superview;
    if (!hosting) return;
    CGSize size = hosting.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    // 顺序不能反：transform 还是非 identity 时写 frame/bounds，UIKit 会按缩放反算，
    // 结果是 bounds 和 center 都变成"缩放前的另一个尺寸"。
    if (!CGAffineTransformIsIdentity(view.transform)) {
        view.transform = CGAffineTransformIdentity;
    }
    view.bounds = CGRectMake(0, 0, size.width, size.height);
    view.center = CGPointMake(size.width / 2.0, size.height / 2.0);
    view.layer.cornerRadius = 0;
    // 只清半径、留着 masksToBounds 就等于把应用裁成方角：客进程的 62 圆角外侧
    // 全是宿主底色，四个角发黑。两件事必须一起清。
    view.layer.masksToBounds = NO;
}

- (BOOL)reassertFullscreenForTaskView:(UIView *)view {
    if (![view isKindOfClass:UIView.class]) return NO;
    UIViewController *controller = nil;
    for (UIViewController *candidate in self.configuredWindows) {
        if (candidate.view == view) { controller = candidate; break; }
    }
    if (!controller) return NO;
    return [self applyStructuralFullscreenToWindow:controller allowLayout:YES];
}

// MARK: - Reveal gate

- (BOOL)isFullscreenSettledForView:(UIView *)view {
    // 纯诊断信号：窗口已在屏上、guest 内容有尺寸。它不再参与任何交接判定——
    // 宿主从不为这个控制器跑 viewDidLayoutSubviews，等它只会等到超时。
    if (![view isKindOfClass:UIView.class]) return NO;
    if (!view.window) return NO;
    UIViewController *controller = nil;
    for (UIViewController *candidate in self.configuredWindows) {
        if (candidate.view == view) { controller = candidate; break; }
    }
    if (!controller) return NO;
    UIView *sceneView = nil;
    @try {
        id scene = [controller valueForKey:@"appSceneVC"];
        if ([scene isKindOfClass:UIViewController.class]) sceneView = ((UIViewController *)scene).view;
    } @catch (NSException *exception) {}
    if (!sceneView) return NO;
    return sceneView.bounds.size.width > 0 && sceneView.bounds.size.height > 0;
}

// MARK: - Dock / chrome

- (BOOL)isHostDockViewCandidate:(UIView *)view inWindow:(UIWindow *)window {
    if (!view || !window) return NO;
    if (view == window.rootViewController.view) return NO;
    CGRect frame = view.frame;
    CGSize windowSize = window.bounds.size;
    if (windowSize.width <= 0 || windowSize.height <= 0) return NO;
    if (CGRectIsEmpty(frame) || frame.size.width < 24.0 || frame.size.height < 40.0) return NO;
    if (frame.size.width > windowSize.width * 0.5 || frame.size.height > windowSize.height * 0.95) return NO;
    BOOL touchesLeft = CGRectGetMinX(frame) <= 90.0;
    BOOL touchesRight = CGRectGetMaxX(frame) >= windowSize.width - 90.0;
    if (!touchesLeft && !touchesRight) return NO;
    // 宿主的 Dock 是 MultitaskDockManager.setupDockView 里建出来的
    // UIHostingController<AnyView>.view，直接 addSubview 到 keyWindow。
    // Swift 的 hostingController 是 internal，不反射；按 SwiftUI 宿主视图类名
    // 或它指向的 UIHostingController responder 识别。
    NSString *className = NSStringFromClass(view.class);
    BOOL hostingLike = [className rangeOfString:@"HostingView"].location != NSNotFound
                    || [className rangeOfString:@"Dock"].location != NSNotFound;
    if (!hostingLike) {
        UIResponder *responder = view.nextResponder;
        for (NSUInteger depth = 0; responder && depth < 3; depth++, responder = responder.nextResponder) {
            if ([responder isKindOfClass:UIViewController.class]) {
                NSString *controllerClass = NSStringFromClass(responder.class);
                if ([controllerClass rangeOfString:@"HostingController"].location != NSNotFound
                    || [controllerClass rangeOfString:@"Dock"].location != NSNotFound) {
                    hostingLike = YES;
                }
                break;
            }
            if ([responder isKindOfClass:UIWindow.class]) break;
        }
    }
    return hostingLike;
}

- (NSArray<UIWindow *> *)hostDockWindows {
    // MultitaskDockView.keyWindow 取的是
    // (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first，
    // 不一定是 isKeyWindow；LCOS 桌面活跃时 overlay 也可能拿到 key。
    // 所以 Dock 视图捕获必须遍历所有已连接场景的 window，不能只查当前 keyWindow。
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window && ![windows containsObject:window]) [windows addObject:window];
        }
    }
    return windows;
}

- (UIView *)hostDockView {
    // 缓存只在对象释放时失效（weak）。宿主换 hostingController 时旧视图会被释放，
    // 下次调用自然重新扫描；不再每次穿过 ivar 反射。
    if (self.cachedHostDockView) return self.cachedHostDockView;
    UIView *candidate = nil;
    UIView *fallback = nil;
    for (UIWindow *window in [self hostDockWindows]) {
        for (UIView *view in window.subviews) {
            if (![self isHostDockViewCandidate:view inWindow:window]) continue;
            if (!view.hidden && view.alpha > 0.001) {
                candidate = view;
                break;
            }
            if (!fallback) fallback = view;
        }
        if (candidate) break;
    }
    if (!candidate) candidate = fallback;
    if (!candidate) return nil;
    self.cachedHostDockView = candidate;
    [self installDockViewSuperviewHookIfPossible];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: dock view captured class=%@ frame=%@ hidden=%d alpha=%.2f t=%.3f",
        NSStringFromClass(candidate.class), NSStringFromCGRect(candidate.frame),
        candidate.hidden ? 1 : 0, candidate.alpha, CACurrentMediaTime()]];
    return candidate;
}

- (void)captureHostDockViewIfNeeded {
    (void)[self hostDockView];
}

- (NSSet<UIView *> *)hostDockWindowSubviews {
    NSMutableSet<UIView *> *subviews = [NSMutableSet set];
    for (UIWindow *window in [self hostDockWindows]) {
        [subviews addObjectsFromArray:window.subviews];
    }
    return subviews;
}

- (void)scheduleHostDockViewCaptureAfterShowWithBefore:(NSSet<UIView *> *)before tag:(NSString *)tag {
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOSVirtualWindowCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        UIView *candidate = nil;
        for (UIWindow *window in [strongSelf hostDockWindows]) {
            for (UIView *view in window.subviews) {
                if ([before containsObject:view]) continue;
                if (![strongSelf isHostDockViewCandidate:view inWindow:window]) continue;
                candidate = view;
                break;
            }
            if (candidate) break;
        }
        if (candidate) {
            strongSelf.cachedHostDockView = candidate;
            [strongSelf installDockViewSuperviewHookIfPossible];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: dock view captured tag=%@ class=%@ frame=%@ t=%.3f",
                tag ?: @"-", NSStringFromClass(candidate.class), NSStringFromCGRect(candidate.frame),
                CACurrentMediaTime()]];
        } else {
            [strongSelf captureHostDockViewIfNeeded];
        }
        if ([strongSelf isDockSuppressionActive]) {
            [strongSelf suppressHostDockViewIfNeededWithTag:tag];
        }
    });
}

- (BOOL)isDockSuppressionActive {
    return self.LCOSForeground || self.chromeSuppressed;
}

- (LCOSHostDockVisibility)hostDockVisibilityState {
    id manager = [self dockManager];
    if (!manager) return LCOSHostDockVisibilityUnknown;
    UIView *view = [self hostDockView];
    if (!view) return LCOSHostDockVisibilityUnknown;
    if (view.hidden || !view.window) return LCOSHostDockVisibilityHidden;
    CALayer *presentation = view.layer.presentationLayer ?: view.layer;
    if (!presentation || presentation.opacity <= 0.001) return LCOSHostDockVisibilityHidden;
    CGRect frameInWindow = [view convertRect:view.bounds toView:view.window];
    if (CGRectIsEmpty(CGRectIntersection(frameInWindow, view.window.bounds))) {
        return LCOSHostDockVisibilityHidden;
    }
    return LCOSHostDockVisibilityVisible;
}

- (NSString *)hostDockVisibilityName {
    switch ([self hostDockVisibilityState]) {
        case LCOSHostDockVisibilityHidden: return @"hidden";
        case LCOSHostDockVisibilityVisible: return @"visible";
        default: return @"unknown";
    }
}

- (BOOL)isHostDockViewOffscreen {
    if (![self hostDockView]) return NO; // nil 不等于已隐藏：不能把取不到视图当作成功。
    return [self hostDockVisibilityState] == LCOSHostDockVisibilityHidden;
}

- (void)installDockViewSuperviewHookIfPossible {
    UIView *view = [self hostDockView];
    if (!view) return;
    Class cls = object_getClass(view);
    if (!cls || cls == UIView.class) return;
    NSString *key = NSStringFromClass(cls);
    if (!LCOSDockViewOriginalDidMove) {
        LCOSDockViewOriginalDidMove = [NSMutableDictionary dictionary];
    }
    if (LCOSDockViewOriginalDidMove[key]) return;
    // 同一继承链只挂最上层那一次：子类 override 里的 [super didMoveToSuperview]
    // 会落回这里，再按 self 的类查原 IMP 就会递归。
    for (NSString *existing in LCOSDockViewOriginalDidMove) {
        Class hooked = NSClassFromString(existing);
        for (Class walk = cls; walk && hooked; walk = class_getSuperclass(walk)) {
            if (walk == hooked) return;
        }
        for (Class walk = hooked; walk && cls; walk = class_getSuperclass(walk)) {
            if (walk == cls) return;
        }
    }
    SEL selector = NSSelectorFromString(@"didMoveToSuperview");
    Method method = class_getInstanceMethod(cls, selector);
    if (!method) return;
    IMP original = method_getImplementation(method);
    if (original == (IMP)LCOSDockViewDidMoveToSuperview) return;
    LCOSDockViewOriginalDidMove[key] = [NSValue valueWithPointer:original];
    const char *types = method_getTypeEncoding(method);
    if (!class_addMethod(cls, selector, (IMP)LCOSDockViewDidMoveToSuperview, types)) {
        Method own = class_getInstanceMethod(cls, selector);
        if (own) method_setImplementation(own, (IMP)LCOSDockViewDidMoveToSuperview);
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: dock view superview hook installed class=%@ t=%.3f",
        key, CACurrentMediaTime()]];
}

- (void)forceHideHostDockViewWithTag:(NSString *)tag {
    [self installDockViewSuperviewHookIfPossible];
    UIView *view = self.cachedHostDockView ?: [self hostDockView];
    if (!view) return;
    BOOL wasHidden = view.hidden;
    CALayer *presentation = view.layer.presentationLayer ?: view.layer;
    BOOL wasOffscreen = wasHidden || !view.window || presentation.opacity <= 0.001;
    BOOL hadAnimations = view.layer.animationKeys.count > 0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [view.layer removeAllAnimations];
    view.hidden = YES;
    [CATransaction commit];
    // 只有本来没隐藏、被我们改成隐藏的视图才记成"我们藏过"；宿主自己藏的不要在
    // 恢复时误放出来。
    if (!wasHidden) self.weHidHostDockView = YES;
    if (!wasOffscreen || hadAnimations) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: dock view force hidden tag=%@ hidden=%d alpha=%.2f anims=%lu view=%@ t=%.3f %@",
            tag ?: @"-", view.hidden ? 1 : 0, view.alpha, (unsigned long)hadAnimations,
            NSStringFromClass(view.class), CACurrentMediaTime(), [self dockManagerStateString]]];
    }
}

- (void)suppressHostDockViewIfNeededWithTag:(NSString *)tag {
    if (![self isDockSuppressionActive]) return;
    [self installDockViewSuperviewHookIfPossible];
    UIView *view = self.cachedHostDockView ?: [self hostDockView];
    if (!view) return;
    BOOL wasHidden = view.hidden;
    NSUInteger animations = view.layer.animationKeys.count;
    BOOL changed = !wasHidden || animations > 0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [view.layer removeAllAnimations];
    view.hidden = YES;
    [CATransaction commit];
    if (!wasHidden) self.weHidHostDockView = YES;
    if (changed) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: dock view suppressed tag=%@ hidden=%d alpha=%.2f anims=%lu view=%@ t=%.3f %@",
            tag ?: @"-", view.hidden ? 1 : 0, view.alpha, (unsigned long)animations,
            NSStringFromClass(view.class), CACurrentMediaTime(), [self dockManagerStateString]]];
    }
}

- (void)restoreHostDockViewIfNeededWithTag:(NSString *)tag {
    if (!self.weHidHostDockView) return;
    // 抑制仍生效（LCOS 桌面/应用前台）时不得恢复，否则下一次 showDock 之前
    // Dock 会先露一帧；等真正放开后再恢复。
    if ([self isDockSuppressionActive]) return;
    UIView *view = self.cachedHostDockView ?: [self hostDockView];
    if (!view) {
        self.weHidHostDockView = NO;
        return;
    }
    if (!view.hidden) {
        self.weHidHostDockView = NO;
        return;
    }
    self.weHidHostDockView = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    view.hidden = NO;
    [CATransaction commit];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: dock view restored tag=%@ hidden=%d alpha=%.2f view=%@ t=%.3f %@",
        tag ?: @"-", view.hidden ? 1 : 0, view.alpha, NSStringFromClass(view.class),
        CACurrentMediaTime(), [self dockManagerStateString]]];
}

- (NSString *)dockManagerStateString {
    id manager = [self dockManager];
    UIView *view = self.cachedHostDockView ?: [self hostDockView];
    LCOSHostDockVisibility visibility = [self hostDockVisibilityState];
    NSString *state = visibility == LCOSHostDockVisibilityVisible ? @"visible"
                    : visibility == LCOSHostDockVisibilityHidden ? @"hidden" : @"unknown";
    // isCollapsed 是 LiveContainer 里唯一带 @objc 的 Dock 状态属性（展开/折叠形状），
    // 它不是可见性；旧日志里的 isVisible/dockHidden 两个 selector 在本体恒为 0，已删。
    SEL collapsedSel = NSSelectorFromString(@"isCollapsed");
    BOOL hasCollapsed = manager && [manager respondsToSelector:collapsedSel];
    BOOL collapsed = hasCollapsed ? ((BOOL (*)(id, SEL))objc_msgSend)(manager, collapsedSel) : NO;
    CALayer *presentation = view ? (view.layer.presentationLayer ?: view.layer) : nil;
    return [NSString stringWithFormat:
        @"dock.manager=%d dock.state=%@ dock.v=%@ isCollapsed.sel=%d isCollapsed=%d "
        @"dock.v.h=%d dock.v.a=%.2f dock.v.pa=%.2f dock.v.win=%d dock.v.anims=%lu",
        manager ? 1 : 0, state,
        view ? NSStringFromClass(view.class) : @"nil",
        hasCollapsed ? 1 : 0, collapsed ? 1 : 0,
        view ? (view.hidden ? 1 : 0) : -1, view ? view.alpha : -1.0,
        presentation ? presentation.opacity : -1.0,
        view ? (view.window ? 1 : 0) : -1,
        (unsigned long)(view.layer.animationKeys.count)];
}

- (NSString *)dockProbeStateString {
    // 状态串本身已含 dock.v 类名与三态可见性，不再重复追加第二个 dock.v。
    return [self dockManagerStateString];
}

- (UIWindow *)keyWindowForGestureCheck {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    return nil;
}

- (BOOL)protectLCOSGesturesWithTag:(NSString *)tag {
    UIWindow *keyWindow = [self keyWindowForGestureCheck];
    LCOSCore *core = [LCOSCore sharedInstance];
    UILongPressGestureRecognizer *gesture = core.overlayLongPressGesture;
    if (!keyWindow || keyWindow != core.overlayWindow || !gesture) return NO;
    if (gesture.view == keyWindow) return NO;
    [keyWindow addGestureRecognizer:gesture];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: keyWindow gesture reattached tag=%@ gesture=%@ count=%lu t=%.3f",
        tag ?: @"-", NSStringFromClass(gesture.class),
        (unsigned long)keyWindow.gestureRecognizers.count, CACurrentMediaTime()]];
    return YES;
}

- (void)logKeyWindowGesturesWithTag:(NSString *)tag {
    UIWindow *keyWindow = [self keyWindowForGestureCheck];
    NSUInteger before = keyWindow.gestureRecognizers.count;
    BOOL reattached = [self protectLCOSGesturesWithTag:tag];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: keyWindow gestures tag=%@ window=%@ count=%lu reattached=%d t=%.3f",
        tag ?: @"-", keyWindow ? NSStringFromClass(keyWindow.class) : @"nil",
        (unsigned long)before, reattached ? 1 : 0, CACurrentMediaTime()]];
}

- (void)scheduleHostDockViewCheckAttempt:(NSUInteger)attempt {
    if (attempt >= 3) return;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCOSVirtualWindowCoordinator *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf installDockViewSuperviewHookIfPossible];
        [strongSelf suppressHostDockViewIfNeededWithTag:
            [NSString stringWithFormat:@"guest-init-%lu", (unsigned long)attempt]];
        [strongSelf scheduleHostDockViewCheckAttempt:attempt + 1];
    });
}

- (void)handleGuestInitializationCallback {
    [self installDockViewSuperviewHookIfPossible];
    [self logKeyWindowGesturesWithTag:@"guest-init"];
    [self scheduleHostDockViewCheckAttempt:0];
}

- (BOOL)isHostDockVisible {
    return [self hostDockVisibilityState] == LCOSHostDockVisibilityVisible;
}

// 立刻把宿主 Dock 收起来（不等动画、不等它自己收）：返回是否已经确认视图不可见。
// 先扫宿主窗口再调 hideDock：hideDock 的异步动画会先改 alpha/位置，若调用后
// 才扫可能拿不到还挂在宿主窗口上的 Dock 视图。没有捕获到视图时如实返回 NO，
// 由调用方按 absent（屏幕上没有 Dock 视图）处理，不再用 nil 伪装成 hidden。
- (BOOL)hideHostDockImmediately {
    id manager = [self dockManager];
    [self captureHostDockViewIfNeeded];
    SEL hide = NSSelectorFromString(@"hideDock");
    if (manager && [manager respondsToSelector:hide]) {
        LCOSRunHostAnimationFree(^{
            ((void (*)(id, SEL))objc_msgSend)(manager, hide);
        });
    }
    [self captureHostDockViewIfNeeded];
    [self forceHideHostDockViewWithTag:@"hideImmediately"];
    // manager 不在时 state 是 unknown，但视图已被我们强制 hidden，这就是"不可见"。
    UIView *view = self.cachedHostDockView ?: [self hostDockView];
    if (!view) return NO;
    return view.hidden || [self hostDockVisibilityState] == LCOSHostDockVisibilityHidden;
}

- (void)prepareHostForFullscreenCreationWithCompletion:(void (^)(BOOL hidden))completion {
    if (!completion) return;
    // v1.0.195：只有新桌面虚拟启动（launchApp 已写入 pendingVirtualApp）才预置位。
    // 重复打开已有任务（launchApp 的早退路径）不置位：那时没有出场缩放，窗口照常建。
    if ([LCOSLaunchCoordinator pendingVirtualApp] != nil) {
        self.appearanceLaunchPending = YES;
        self.appearanceLaunchPendingAt = CACurrentMediaTime();
    }
    BOOL hidden = [self hideHostDockImmediately];
    UIView *dockView = self.cachedHostDockView ?: [self hostDockView];
    BOOL absent = (dockView == nil);
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: host dock before creation hidden=%d absent=%d state=%@ visible=%d offscreen=%d dockView=%d t=%.3f %@",
        hidden ? 1 : 0, absent ? 1 : 0, [self hostDockVisibilityName],
        [self isHostDockVisible] ? 1 : 0, [self isHostDockViewOffscreen] ? 1 : 0,
        dockView ? 1 : 0, CACurrentMediaTime(), [self dockManagerStateString]]];
    // absent 表示宿主窗口上确实没有捕获到 Dock 视图；此时不能宣称 hidden，
    // 但也没有任何待隐藏的在屏 Dock，不白等 200ms；新显示入口已被抑制 hook 挡住。
    if (hidden || absent) {
        completion(YES);
        return;
    }
    [self waitForHostDockHideAttempt:0 completion:completion];
}

- (void)waitForHostDockHideAttempt:(NSUInteger)attempt completion:(void (^)(BOOL hidden))completion {
    UIView *dockView = self.cachedHostDockView ?: [self hostDockView];
    LCOSHostDockVisibility visibility = [self hostDockVisibilityState];
    if (!dockView || dockView.hidden || visibility == LCOSHostDockVisibilityHidden) {
        if (attempt > 0) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Launch: host dock hidden before creation waits=%lu absent=%d state=%@ t=%.3f %@",
                (unsigned long)attempt, dockView ? 0 : 1, [self hostDockVisibilityName],
                CACurrentMediaTime(), [self dockManagerStateString]]];
        }
        completion(YES);
        return;
    }
    if (attempt >= 10) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: host dock still visible before creation state=%@ t=%.3f %@",
            [self hostDockVisibilityName], CACurrentMediaTime(), [self dockManagerStateString]]];
        completion(NO);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(20 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        [self hideHostDockImmediately];
        [self waitForHostDockHideAttempt:attempt + 1 completion:completion];
    });
}

- (void)setHostChromeSuppressed:(BOOL)suppressed controller:(UIViewController *)controller {
    id manager = [self dockManager];
    if (self.chromeSuppressed == suppressed) {
        // 已经抑制过：只在宿主真的又把 Dock 摆出来时才再收一次。以前这里无条件
        // hideDock，而 -activateTask: 一次打开会跑两遍、每遍再复查两次——落地后
        // 0.06–0.36 秒里宿主被反复要求隐藏悬浮条，那就是"落地后又动一下"的来源。
        if (suppressed) {
            // 只有可见性三态确认是 visible 才再收一次；unknown/hidden 都不再
            // 反复调 hideDock（旧条件在 nil 上会一直成立）。
            if ([self isHostDockVisible]) {
                [self hideHostDockImmediately];
            }
        } else if (![self isDockSuppressionActive]) {
            // 失败回滚会走"已经未抑制"的 early return：必须把视图 hidden 补回来，
            // 否则 Dock 被我们隐藏后永远不再出现。
            [self restoreHostDockViewIfNeededWithTag:@"unchanged-unsuppressed"];
        }
        return;
    }
    self.chromeSuppressed = suppressed;
    SEL visibility = NSSelectorFromString(suppressed ? @"hideDock" : @"showDock");
    self.transitionGeneration++;
    NSUInteger generation = self.transitionGeneration;
    if (suppressed) {
        [self hideHostDockImmediately];
    } else {
        if (![self isDockSuppressionActive]) {
            [self restoreHostDockViewIfNeededWithTag:@"chrome-restored"];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (generation != self.transitionGeneration || self.chromeSuppressed || self.LCOSForeground) return;
            Class registryClass = NSClassFromString(@"LCOSTaskRegistry");
            SEL shared = NSSelectorFromString(@"shared");
            if (![registryClass respondsToSelector:shared]) return;
            id registry = ((id (*)(id, SEL))objc_msgSend)(registryClass, shared);
            SEL hasNative = NSSelectorFromString(@"hasRunningTasksFromLCOS:");
            BOOL nativeTasks = [registry respondsToSelector:hasNative] && ((BOOL (*)(id, SEL, BOOL))objc_msgSend)(registry, hasNative, NO);
            if (nativeTasks && [manager respondsToSelector:visibility]) ((void (*)(id, SEL))objc_msgSend)(manager, visibility);
        });
    }
}

- (void)restoreHostChromeIfNoLCOSTaskRemains {
    if (self.configuredTasks.count == 0) [self setHostChromeSuppressed:NO controller:nil];
}

static void LCOSHandleDockShowEntry(id self, SEL _cmd, NSString *entryName, void (*original)(id, SEL)) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL suppressed = [coordinator isDockSuppressionActive];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: dock %@ called suppressed=%d t=%.3f %@",
        entryName, suppressed ? 1 : 0, CACurrentMediaTime(), [coordinator dockManagerStateString]]];
    // 抑制期间所有显示/形状入口都直接挡掉。先让宿主的入口播一遍入场弹簧、再把它
    // 藏回去，用户看到的就是"dock 图标隐藏动画"——原生列表启动应用时尤其明显。
    if (suppressed) {
        [coordinator captureHostDockViewIfNeeded];
        [coordinator suppressHostDockViewIfNeededWithTag:entryName];
        [coordinator logKeyWindowGesturesWithTag:entryName];
        return;
    }
    // 抑制结束时若视图还保持 hidden，这里在宿主真正显示之前补一次恢复，
    // 否则宿主把 alpha/位置动画到可见了，视图仍然被 hidden 挡着。
    [coordinator restoreHostDockViewIfNeededWithTag:entryName];
    NSSet<UIView *> *before = [coordinator hostDockWindowSubviews];
    if (original) original(self, _cmd);
    [coordinator scheduleHostDockViewCaptureAfterShowWithBefore:before
                                                           tag:[entryName stringByAppendingString:@"-after"]];
    [coordinator logKeyWindowGesturesWithTag:[entryName stringByAppendingString:@"-after"]];
}

static void LCOSShowDock(id self, SEL _cmd) {
    LCOSHandleDockShowEntry(self, _cmd, @"showDock", orig_showDock);
}

static void LCOSShowDockFromHidden(id self, SEL _cmd) {
    LCOSHandleDockShowEntry(self, _cmd, @"showDockFromHidden", orig_showDockFromHidden);
}

static void LCOSToggleDockVisibility(id self, SEL _cmd) {
    LCOSHandleDockShowEntry(self, _cmd, @"toggleDockVisibility", orig_toggleDockVisibility);
}

static void LCOSToggleDockCollapse(id self, SEL _cmd) {
    LCOSHandleDockShowEntry(self, _cmd, @"toggleDockCollapse", orig_toggleDockCollapse);
}

static void LCOSHideDockToSide(id self, SEL _cmd) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL suppressed = [coordinator isDockSuppressionActive];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: dock hideDockToSide called suppressed=%d t=%.3f %@",
        suppressed ? 1 : 0, CACurrentMediaTime(), [coordinator dockManagerStateString]]];
    if (suppressed) {
        [coordinator captureHostDockViewIfNeeded];
    }
    if (orig_hideDockToSide) orig_hideDockToSide(self, _cmd);
    if ([coordinator isDockSuppressionActive]) {
        [coordinator suppressHostDockViewIfNeededWithTag:@"hideDockToSide"];
    }
    [coordinator logKeyWindowGesturesWithTag:@"hideDockToSide-after"];
}

static void LCOSHideDock(id self, SEL _cmd) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL suppressed = [coordinator isDockSuppressionActive];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: dock hideDock called suppressed=%d t=%.3f %@",
        suppressed ? 1 : 0, CACurrentMediaTime(),
        [coordinator dockManagerStateString]]];
    // 宿主自己调 hideDock（不是我们从 hideHostDockImmediately 调）时，视图此时还
    // 在宿主窗口上；先捕获，后面的异步隐藏动画结束时仍能强制 hidden。
    if (suppressed) {
        [coordinator captureHostDockViewIfNeeded];
    }
    if (orig_hideDock) orig_hideDock(self, _cmd);
    if ([coordinator isDockSuppressionActive]) {
        [coordinator suppressHostDockViewIfNeededWithTag:@"hideDock"];
    }
    [coordinator logKeyWindowGesturesWithTag:@"hideDock-after"];
}

// MARK: - Host presentation hooks

static void LCOSSetupDecoratedView(id self, SEL _cmd) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    // initWindowName... 的顺序是 setupDecoratedView 之后立刻 addRunningApp:，
    // 后者虽然异步，但会先 showDock。必须在 orig_setupDecoratedView 之前立旗，
    // 否则原生列表冷启动存在抑制空窗（v1.0.191 首个应用漏 Dock 的窗口就在这里）。
    if ([self isKindOfClass:UIViewController.class]) {
        [coordinator setHostChromeSuppressed:YES controller:(UIViewController *)self];
    }
    if (orig_setupDecoratedView) orig_setupDecoratedView(self, _cmd);
    [coordinator applyStructuralFullscreenToWindow:self allowLayout:YES];
}

static void LCOSUpdateVerticalConstraints(id self, SEL _cmd) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    // 出场放大期间连宿主这一遍都不跑：它会把 44pt 窗口条那套约束重新装回去，
    // 内容在 0.26 秒里被重排一次，真机上就是"像缩放了两次 / 全屏后再调一下"。
    // 起播前已经落定过（appearance pre-settle），这 0.26 秒里谁都不许再动。
    if (coordinator.appearanceZoomActive) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: appearance blocked host vertical constraints"];
        return;
    }
    if (orig_updateVerticalConstraints) orig_updateVerticalConstraints(self, _cmd);
    UIViewController *window = [self isKindOfClass:UIViewController.class] ? (UIViewController *)self : nil;
    if (window && [coordinator isGeometryLockedForController:window]) {
        // 宿主这一遍会把装饰视图缩成 894、把窗口条放回来；同一个 runloop 内拉回全屏，
        // 并把 settings 重新写成 956 / 62 34。屏幕上不会看到这一帧。
        [coordinator reassertLockedGeometryForController:window];
        return;
    }
    [coordinator applyStructuralFullscreenToWindow:self allowLayout:NO];
}

static void LCOSWindowDidLayoutSubviews(id self, SEL _cmd) {
    if (orig_windowDidLayoutSubviews) orig_windowDidLayoutSubviews(self, _cmd);
    [[LCOSVirtualWindowCoordinator shared] assertSystemChromeForWindowIfNeeded:self];
}

static void LCOSSetUpAppPresenter(id self, SEL _cmd) {
    id window = nil;
    @try { window = [self delegate]; } @catch (NSException *exception) {}
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    [coordinator installSceneSafeAreaHooksIfPossible];
    // 出场期间和落地之后的几何锁定期间，都按"宿主会把这套窗口化约束装回去"处理：
    // 先落全屏约束、再让 orig 跑、最后同一个 runloop 内再落一遍。
    UIViewController *windowController = [window isKindOfClass:UIViewController.class]
        ? (UIViewController *)window : nil;
    BOOL locked = windowController && [coordinator isGeometryLockedForController:windowController];
    // 启动预置位只影响首拍 presenter 的 zoom 判定；applyStructuralFullscreen、几何锁、
    // deferred 隐藏等仍只读 appearanceZoomActive，保持结构全屏原先的落点不变。
    BOOL zooming = coordinator.appearanceZoomActive || [coordinator appearanceLaunchPendingActive];
    BOOL taskFullscreen = windowController &&
        [coordinator isTaskViewFullscreenForWindow:windowController];
    if ((zooming || locked) && windowController && !taskFullscreen) {
        // 首拍 updateSceneSettings 会按 task 视图此刻的尺寸算 frame/安全区。正常起播前
        // 已经 settle 成 440×956；只有异常路径上还没铺满时，才走这条只装约束/layout、
        // 绝不碰 transform 的路径补一次，避免把出场缩放掰回 identity。
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: setUpAppPresenter task view not fullscreen, installing constraints"];
        [coordinator installFullscreenConstraintsDuringAppearanceForWindow:windowController];
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: setUpAppPresenter pre zoom=%d locked=%d fullscreen=%d t=%.3f",
        zooming ? 1 : 0, locked ? 1 : 0, taskFullscreen ? 1 : 0, CACurrentMediaTime()]];
    // Before: the guest view is shown by the original implementation, so the
    // fullscreen geometry has to be in place first. After: the presenter install
    // may rebuild constraints and reintroduce the window bar.
    if (!zooming && !locked) [coordinator applyStructuralFullscreenToWindow:window allowLayout:NO];
    // orig 内部的 FBScene configureParameters: 首拍由 configure 钩子改写成最终值。
    LCOSSetUpAppPresenterInProgress = YES;
    @try {
        if (orig_setUpAppPresenter) orig_setUpAppPresenter(self, _cmd);
    } @finally {
        LCOSSetUpAppPresenterInProgress = NO;
    }
    if (zooming) {
        // 出场期间：orig 刚把宿主那套（带 44pt 条）约束装回去，必须在同一个 runloop
        // 里把全屏约束再落一遍并同步 layout，否则内容会按"有窗口条"的尺寸排到下一帧，
        // 看到的就是上下边被拉伸。这里只碰约束和 layout，不碰任务的 transform/圆角。
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: appearance blocked host presenter rebuild"];
        [coordinator installFullscreenConstraintsDuringAppearanceForWindow:window];
        if (![coordinator registerGuestSceneForController:windowController]) {
            [coordinator registerGuestSceneForController:(UIViewController *)self];
        }
        return;
    }
    if (locked) {
        [coordinator installFullscreenConstraintsDuringAppearanceForWindow:window];
        if (![coordinator registerGuestSceneForController:windowController]) {
            [coordinator registerGuestSceneForController:(UIViewController *)self];
        }
        [coordinator reassertLockedGeometryForController:(UIViewController *)window];
        return;
    }
    [coordinator applyStructuralFullscreenToWindow:window allowLayout:YES];
}

static void LCOSAppSceneVCAppDidExit(id self, SEL _cmd, id scene) {
    UIViewController *controller = [self isKindOfClass:UIViewController.class] ? (UIViewController *)self : nil;
    UIView *exitingView = controller.view;
    // 回调里视图可能先被宿主移出父视图，容器指针必须现在记下来。
    UIView *hosting = exitingView.superview;
    if (orig_appSceneVCAppDidExit) orig_appSceneVCAppDidExit(self, _cmd, scene);
    // 宿主在 appSceneVCAppDidExit 里对 self.view 固定播 0.4 秒 CurlUp 翻页。
    // 只把视图 hidden 停不下来：hidden 不清 layer 的备份帧，翻页仍有最后一帧可翻。
    // 必须把已经挂到 layer 上的动画清掉再让窗口离场——同仓库 LCOrbit 的 -Exited
    // 就是这么做的，是唯一有实证的解法（LC-SS 的 MultitaskSupport 与上游一致，没解）。
    // 只有应用真的不在了才收掉窗口：宿主的"异常终止提示页"分支会保留视图，
    // 那里不能抢走它的画面。
    SEL runningSelector = NSSelectorFromString(@"isAppRunning");
    BOOL stillRunning = NO;
    if ([scene respondsToSelector:runningSelector]) {
        stillRunning = ((BOOL (*)(id, SEL))objc_msgSend)(scene, runningSelector);
    }
    if (exitingView && !stillRunning) {
        // 先记下窗口场景再摘视图：摘掉之后 window 就没了。只移视图不销毁场景的话，
        // 宿主的 SwiftUI 认为这个 UUID 的窗口还开着，之后 openWindow(value: 同一个
        // UUID) 只会把那个空窗口提到前面——应用从此"打不开"（1.0.168 真机日志：
        // deep link accepted=1 之后再也没有 host initialization callback）。
        [[LCOSVirtualWindowCoordinator shared] destroyGuestWindowSceneForController:controller view:exitingView];
        [exitingView.layer removeAllAnimations];
        exitingView.hidden = YES;
        [exitingView removeFromSuperview];
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: host exit animation cancelled"];
    }
    if (!controller) return;
    // 还有别的多任务窗口时不能把任务容器放回 SwiftUI：桌面就挂在它下面，
    // 放回去等于把仍在运行的应用压到桌面之后，应用会直接看不见。
    // 判断必须用"真实在运行的任务数"，不能用 configuredWindows（弱表）。
    LCOSTaskRegistry *registry = [LCOSTaskRegistry shared];
    NSUInteger others = 0;
    for (UIView *task in [registry runningTasksFromLCOS:YES]) if (task != exitingView) others++;
    for (UIView *task in [registry runningTasksFromLCOS:NO]) if (task != exitingView) others++;
    if (others > 0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: hosting kept lifted, other tasks remain count=%lu", (unsigned long)others]];
        return;
    }
    [LCOSHostingViewLift restoreHostingView:hosting];
    // 只有 LCOS 桌面在前台时才把它抬回来；原生列表启动的任务退出后必须让原生界面
    // 露出来，不能把桌面盖上去。
    if ([LCOSCore sharedInstance].isLauncherVisible) {
        [[LCOSCore sharedInstance] reassertDesktopLayerOrder];
    }
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: hosting restored (last task)"];
}

// 几何锁定期间把装饰视图钉在全屏：宿主这两条路会写 settings 并把容器 frame 用 0.3 秒
// 动画搬到窗口化尺寸。settings 那边已经由 -LCOSAppSceneUpdateSettings 就地合并回去，
// 这里只负责容器本身不再动。
static void LCOSReassertLockedHostingFrame(id self) {
    if (![self isKindOfClass:UIViewController.class]) return;
    UIView *view = ((UIViewController *)self).view;
    UIView *hosting = view.superview;
    if (!view || !hosting) return;
    if (CGRectEqualToRect(view.frame, hosting.bounds)) return;
    BOOL animationsWereEnabled = UIView.areAnimationsEnabled;
    if (animationsWereEnabled) [UIView setAnimationsEnabled:NO];
    [view.layer removeAllAnimations];
    view.frame = hosting.bounds;
    if (animationsWereEnabled) [UIView setAnimationsEnabled:YES];
}

static void LCOSUpdateMaximizedFrame(id self, SEL _cmd, id settings) {
    UIViewController *window = [self isKindOfClass:UIViewController.class] ? (UIViewController *)self : nil;
    if (window && [[LCOSVirtualWindowCoordinator shared] isGeometryLockedForController:window]) {
        LCOSReassertLockedHostingFrame(self);
        return;
    }
    if (orig_updateMaximizedFrame) orig_updateMaximizedFrame(self, _cmd, settings);
}

static void LCOSUpdateWindowedFrame(id self, SEL _cmd, id settings) {
    UIViewController *window = [self isKindOfClass:UIViewController.class] ? (UIViewController *)self : nil;
    if (window && [[LCOSVirtualWindowCoordinator shared] isGeometryLockedForController:window]) {
        LCOSReassertLockedHostingFrame(self);
        return;
    }
    if (orig_updateWindowedFrame) orig_updateWindowedFrame(self, _cmd, settings);
}

// 宿主对客进程 scene settings 的写入都要过这里。应用大小（settings.frame）与
// 安全区（peripheryInsets / safeAreaInsetsPortrait）都在这条通道上。
// · 出场放大期间 + 几何锁定期间（前台 + 后台卡片）**就地合并**：让宿主的 block 先跑，
//   然后在同一个 settings 对象里把尺寸、安全区、圆角、状态栏覆盖回最终值。以前出场
//   期间直接 return，连首拍都吞掉；锁定期间则是"先写宿主的值、再发第二次 update 改
//   回来"——客进程会先按 894 排一遍版再改回 956，屏幕上就是"内容跳了一下"。
//   合并之后客进程只收到一次 update，值就是最终全屏值；foreground / 方向 / 风格这些
//   宿主真正想改的东西照旧生效。
static void LCOSAppSceneUpdateSettings(id self, SEL _cmd, id block) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    UIViewController *scene = [self isKindOfClass:UIViewController.class] ? (UIViewController *)self : nil;
    UIViewController *window = scene.parentViewController;
    CGRect lockedFrame = CGRectZero;
    UIEdgeInsets lockedInsets = UIEdgeInsetsZero;
    BOOL zooming = coordinator.appearanceZoomActive;
    BOOL locked = window && [coordinator lockedGeometryForController:window
                                                               frame:&lockedFrame
                                                              insets:&lockedInsets];
    if (zooming || locked) {
        // 出场期间以前直接 return，结果宿主在 setUpAppPresenter 里通过
        // appSceneVCWillActivateScene 写的首拍被吞掉，客进程直到落地合并才收到
        // 第一次 settings；这里改成同一个 block 内合并：宿主 block 先跑（方向/风格/
        // foreground 等照旧生效），紧接着把 frame/insets/圆角/状态栏覆盖成最终值。
        // 客进程只收到一次 update，且这次就是全屏值。
        CGRect frame = locked ? lockedFrame : [coordinator expectedFullscreenFrame];
        UIEdgeInsets insets = locked ? lockedInsets : [coordinator expectedFullscreenInsets];
        CGFloat radius = coordinator.expectedSceneCornerRadius;
        void (^merged)(id) = ^(id settings) {
            if (block) ((void (^)(id))block)(settings);
            NSString *applied = LCOSApplyFinalGuestSettings(settings, frame, insets, radius);
            LCOSLogGuestSettingsBeat(@"appscene-update", frame, insets, radius, applied);
        };
        if (orig_appSceneUpdateSettings) orig_appSceneUpdateSettings(self, _cmd, merged);
        return;
    }
    if (orig_appSceneUpdateSettings) orig_appSceneUpdateSettings(self, _cmd, block);
}

// 读一次客进程场景当前的 settings，判断"写进去会不会真的改变什么"。
// 读不到一律当作"不一样"（宁可多写一次，也不能漏掉真正需要的校正）。
- (BOOL)sceneSettingsAlreadyMatch:(UIViewController *)scene frame:(CGRect)frame insets:(UIEdgeInsets)insets radius:(CGFloat)radius {
    if (![scene isKindOfClass:UIViewController.class]) return NO;
    id presenter = nil;
    @try { presenter = [scene valueForKey:@"presenter"]; } @catch (NSException *exception) { return NO; }
    id fbScene = nil;
    @try { fbScene = [presenter valueForKey:@"scene"]; } @catch (NSException *exception) { return NO; }
    id settings = nil;
    @try { settings = [fbScene valueForKey:@"settings"]; } @catch (NSException *exception) { return NO; }
    if (!settings) return NO;
    SEL frameSel = NSSelectorFromString(@"frame");
    SEL peripherySel = NSSelectorFromString(@"peripheryInsets");
    if (![settings respondsToSelector:frameSel] || ![settings respondsToSelector:peripherySel]) return NO;
    CGRect currentFrame = ((CGRect (*)(id, SEL))objc_msgSend)(settings, frameSel);
    UIEdgeInsets currentInsets = ((UIEdgeInsets (*)(id, SEL))objc_msgSend)(settings, peripherySel);
    if (!CGRectEqualToRect(currentFrame, frame)) return NO;
    if (!UIEdgeInsetsEqualToEdgeInsets(currentInsets, insets)) return NO;
    SEL safeAreaSel = NSSelectorFromString(@"safeAreaInsetsPortrait");
    if ([settings respondsToSelector:safeAreaSel]) {
        UIEdgeInsets currentSafe = ((UIEdgeInsets (*)(id, SEL))objc_msgSend)(settings, safeAreaSel);
        if (!UIEdgeInsetsEqualToEdgeInsets(currentSafe, insets)) return NO;
    }
    if (!LCOSGuestSettingsCornerMatches(settings, radius)) return NO;
    return YES;
}

// 全屏归零回执后复核 scene settings：写入与 settings 快照提交不在同一拍，立即读回
// 可能是旧值（v1.0.208 真机 6/6 都是 match=0 rewrite=1 fixed=0）。v1.0.209 改为
// 延后 0.05s（约 3 帧）再读；不一致才补写一次，再延后 0.05s 复读并记 fixed=1|0。
// 等待期间 expectedSceneCornerRadius 变了（已进入下一段转场）就放弃本次复核。
- (void)confirmFullscreenSceneCornerRadiusForTaskView:(UIView *)view reason:(NSString *)reason {
    if (![view isKindOfClass:UIView.class]) return;
    if (self.expectedSceneCornerRadius > 0.5) return;
    NSString *trace = reason.length ? reason : @"fullscreen";
    __weak typeof(self) weakSelf = self;
    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSVirtualWindowCoordinator *strongSelf = weakSelf;
        UIView *strongView = weakView;
        if (!strongSelf || !strongView) return;
        if (strongSelf.expectedSceneCornerRadius > 0.5) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen corner confirm reason=%@ skipped=expected-radius-changed expected=%.1f t=%.3f",
                trace, strongSelf.expectedSceneCornerRadius, CACurrentMediaTime()]];
            return;
        }
        [strongSelf verifyFullscreenSceneCornerForTaskView:strongView reason:trace attempt:0];
    });
}

- (void)verifyFullscreenSceneCornerForTaskView:(UIView *)view reason:(NSString *)reason attempt:(NSInteger)attempt {
    if (![view isKindOfClass:UIView.class]) return;
    CGFloat expected = self.expectedSceneCornerRadius;
    if (expected > 0.5) return;
    UIViewController *controller = [self controllerForTaskView:view];
    id scene = nil, presenter = nil, fbScene = nil, settings = nil;
    if (controller) {
        @try { scene = [controller valueForKey:@"appSceneVC"]; } @catch (NSException *exception) {}
    }
    if ([scene isKindOfClass:UIViewController.class]) {
        @try { presenter = [scene valueForKey:@"presenter"]; } @catch (NSException *exception) {}
        @try { fbScene = [presenter valueForKey:@"scene"]; } @catch (NSException *exception) {}
        @try { settings = [fbScene valueForKey:@"settings"]; } @catch (NSException *exception) {}
    }
    if (fbScene && ![self.pinnedGuestScenes containsObject:fbScene]) {
        [self.pinnedGuestScenes addObject:fbScene];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: guest scene re-registered during corner confirm reason=%@ t=%.3f",
            reason, CACurrentMediaTime()]];
    }
    NSString *current = LCOSGuestSettingsCornerValueString(settings);
    CFTimeInterval now = CACurrentMediaTime();
    if (!settings) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f readable=0 current=%@ attempt=%ld t=%.3f",
            reason, expected, current, (long)attempt, now]];
        return;
    }
    if (LCOSGuestSettingsCornerMatches(settings, expected)) {
        if (attempt == 0) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f match=1 current=%@ expected=%.1f t=%.3f",
                reason, expected, current, expected, now]];
        } else {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f match=0 rewrite=1 fixed=1 current=%@ expected=%.1f t=%.3f",
                reason, expected, current, expected, now]];
        }
        return;
    }
    if (attempt > 0) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f match=0 rewrite=1 fixed=0 current=%@ expected=%.1f t=%.3f",
            reason, expected, current, expected, now]];
        return;
    }
    SEL update = NSSelectorFromString(@"updateSettingsWithBlock:");
    if (![scene respondsToSelector:update]) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f match=0 rewrite=0 fixed=0 current=%@ expected=%.1f update=unavailable t=%.3f",
            reason, expected, current, expected, now]];
        return;
    }
    UIViewController *window = ((UIViewController *)scene).parentViewController;
    CGRect frame = CGRectZero;
    UIEdgeInsets insets = UIEdgeInsetsZero;
    BOOL locked = window && [self lockedGeometryForController:window frame:&frame insets:&insets];
    if (!locked) {
        SEL frameSel = NSSelectorFromString(@"frame");
        SEL peripherySel = NSSelectorFromString(@"peripheryInsets");
        if (![settings respondsToSelector:frameSel] || ![settings respondsToSelector:peripherySel]) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f match=0 rewrite=0 fixed=0 current=%@ expected=%.1f geometry=unavailable t=%.3f",
                reason, expected, current, expected, now]];
            return;
        }
        frame = ((CGRect (*)(id, SEL))objc_msgSend)(settings, frameSel);
        insets = ((UIEdgeInsets (*)(id, SEL))objc_msgSend)(settings, peripherySel);
    }
    void (^apply)(id) = ^(id targetSettings) {
        NSString *applied = LCOSApplyFinalGuestSettings(targetSettings, frame, insets, expected);
        LCOSLogGuestSettingsBeat(@"radius-confirm", frame, insets, expected, applied);
    };
    // v1.0.210：直接写当前 presenter 的 FBScene（与读回的是同一个对象）；只有它不响应
    // updateSettingsWithBlock: 时才回退 scene 包装方法，避免补写落在旧/另一 scene 上。
    BOOL wrote = NO;
    if (fbScene && [fbScene respondsToSelector:update]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(fbScene, update, apply);
            wrote = YES;
        } @catch (NSException *exception) {
            wrote = NO;
        }
    }
    if (!wrote) {
        @try {
            if (orig_appSceneUpdateSettings) orig_appSceneUpdateSettings(scene, update, apply);
            else ((void (*)(id, SEL, id))objc_msgSend)(scene, update, apply);
        } @catch (NSException *exception) {}
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Window: fullscreen corner confirm reason=%@ radius=%.1f match=0 rewrite=1 current=%@ expected=%.1f verify=+50ms t=%.3f",
        reason, expected, current, expected, CACurrentMediaTime()]];
    NSString *trace = [reason copy];
    __weak typeof(self) weakSelf = self;
    __weak UIView *weakView = view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCOSVirtualWindowCoordinator *strongSelf = weakSelf;
        UIView *strongView = weakView;
        if (!strongSelf || !strongView) return;
        if (strongSelf.expectedSceneCornerRadius > 0.5) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen corner confirm reason=%@ skipped=expected-radius-changed expected=%.1f t=%.3f",
                trace, strongSelf.expectedSceneCornerRadius, CACurrentMediaTime()]];
            return;
        }
        [strongSelf verifyFullscreenSceneCornerForTaskView:strongView reason:trace attempt:attempt + 1];
    });
}

// 用锁定值再写一次 scene settings。直接调原始实现，绕开上面那条 swizzle。
- (void)reapplyLockedSettingsForSceneController:(UIViewController *)scene {
    if (![scene isKindOfClass:UIViewController.class]) return;
    UIViewController *window = scene.parentViewController;
    if (![self isGeometryLockedForController:window]) return;
    NSValue *frameValue = [self.lockedFrames objectForKey:window];
    NSValue *insetsValue = [self.lockedInsets objectForKey:window];
    if (!frameValue || !insetsValue) return;
    if (!orig_appSceneUpdateSettings) return;
    CGRect frame = frameValue.CGRectValue;
    UIEdgeInsets insets = insetsValue.UIEdgeInsetsValue;
    // 值没变就别再推一次 update：宿主在 0.30/0.60 秒各有一次 chrome 复查，每次都写一遍
    // settings，客进程就得为一次"什么都没变"的更新跑一遍。值相同直接跳过，也不再记日志。
    CGFloat radius = self.expectedSceneCornerRadius;
    if ([self sceneSettingsAlreadyMatch:scene frame:frame insets:insets radius:radius]) return;
    SEL update = NSSelectorFromString(@"updateSettingsWithBlock:");
    void (^apply)(id) = ^(id settings) {
        NSString *applied = LCOSApplyFinalGuestSettings(settings, frame, insets, radius);
        LCOSLogGuestSettingsBeat(@"lock-reapply", frame, insets, radius, applied);
    };
    @try {
        orig_appSceneUpdateSettings(scene, update, apply);
    } @catch (NSException *exception) {}
}

#pragma mark - Guest safe area during the zoom

// 必须在 LiveContainer 自己的 UIKitFixesInit 之后安装：那时 -hook__performUpdateWithoutActivation:
// 才指向 UIKit 的原始实现（它自己换上去的那个方法会算 62/scale）。每次上新窗口
// （-setUpAppPresenter:）和 settle 都会再试一次，直到装上为止。
- (void)installSceneSafeAreaHooksIfPossible {
    [self installSceneConfigureHookIfPossible];
    if (LCOSSceneSafeAreaHooksInstalled) return;
    Class sceneClass = NSClassFromString(@"FBScene");
    if (!sceneClass) return;
    SEL update = NSSelectorFromString(@"_performUpdateWithoutActivation:");
    SEL raw = NSSelectorFromString(@"hook__performUpdateWithoutActivation:");
    Method method = class_getInstanceMethod(sceneClass, update);
    Method rawMethod = class_getInstanceMethod(sceneClass, raw);
    if (!method || !rawMethod) return;
    if (method_getImplementation(method) == (IMP)LCOSFBSceneUpdate) return;
    orig_fbscenePerformUpdate = (void *)method_getImplementation(method);
    orig_fbsceneRawUpdate = method_getImplementation(rawMethod);
    LCOSFBSceneRawSelector = raw;
    method_setImplementation(method, (IMP)LCOSFBSceneUpdate);
    LCOSSceneSafeAreaHooksInstalled = YES;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: guest scene safe-area pin installed"];
}

// -setUpAppPresenter 内部走 -[FBScene configureParameters:]，宿主自己的
// updateSceneSettings 在 block 里写入首次 settings（frame 可能还是默认值，圆角取自
// AppSceneVC.view.layer 的 0，statusBarDisabled 取自 isNativeWindow）。用 capture
// 把宿主 block 与最终值合并进同一个 updateSettingsWithBlock:，让客进程收到的第一次
// 配置就已经是最终全屏值，且不会先落地一次宿主中间值。
- (void)installSceneConfigureHookIfPossible {
    if (LCOSSceneConfigureHookInstalled) return;
    Class sceneClass = NSClassFromString(@"FBScene");
    if (!sceneClass) return;
    SEL selector = NSSelectorFromString(@"configureParameters:");
    Method method = class_getInstanceMethod(sceneClass, selector);
    if (!method) return;
    NSMethodSignature *signature = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (!signature) return;
    const char *returnType = signature.methodReturnType;
    if (signature.numberOfArguments != 3 || !returnType ||
        returnType[0] != 'v' || returnType[1] != '\0') return;
    const char *argument = [signature getArgumentTypeAtIndex:2];
    if (!argument || argument[0] != '@') return;
    orig_fbsceneConfigureParameters = (void *)method_getImplementation(method);
    method_setImplementation(method, (IMP)LCOSFBSceneConfigureParameters);
    LCOSSceneConfigureHookInstalled = YES;
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: guest scene configure hook installed"];
}

static void LCOSFBSceneConfigureParameters(id self, SEL _cmd, id block) {
    if (!orig_fbsceneConfigureParameters) return;
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    BOOL tracking = coordinator.pinnedGuestScenes.count > 0;
    BOOL tracked = tracking && [coordinator.pinnedGuestScenes containsObject:self];
    // 与 -LCOSFBSceneUpdate 同一判据：只给正在出场的/已登记的客 scene 写最终
    // settings；后台别的客 scene 的 configure 不能被误写成全屏。
    BOOL finalize = LCOSSetUpAppPresenterInProgress
        || tracked
        || (!tracking && (coordinator.appearanceZoomActive
                          || (coordinator.pinnedSafeAreaValid && coordinator.LCOSForeground)));
    if (!finalize || !block) {
        orig_fbsceneConfigureParameters(self, _cmd, block);
        return;
    }
    CGRect frame = [coordinator expectedFullscreenFrame];
    UIEdgeInsets insets = [coordinator expectedFullscreenInsets];
    CGFloat radius = coordinator.expectedSceneCornerRadius;
    void (^wrapped)(id) = ^(id parameters) {
        if (!parameters) return;
        NSString *source = LCOSSetUpAppPresenterInProgress ? @"setUpAppPresenter" : @"configureParameters";
        LCOSSceneParametersCapture *capture = [[LCOSSceneParametersCapture alloc] init];
        capture.target = parameters;
        @try {
            if (block) ((void (^)(id))block)(capture);
        } @catch (NSException *exception) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: guest configure host block threw %@", exception.name]];
        }
        void (^apply)(id) = ^(id settings) {
            for (id item in capture.settingsBlocks) {
                ((void (^)(id))item)(settings);
            }
            NSString *applied = LCOSApplyFinalGuestSettings(settings, frame, insets, radius);
            LCOSLogGuestSettingsBeat(source, frame, insets, radius, applied);
        };
        @try {
            SEL update = NSSelectorFromString(@"updateSettingsWithBlock:");
            if ([parameters respondsToSelector:update]) {
                // 宿主 block 没写 settings 时也照旧落最终值。
                ((void (*)(id, SEL, id))objc_msgSend)(parameters, update, apply);
            }
            SEL clientUpdate = NSSelectorFromString(@"updateClientSettingsWithBlock:");
            if ([parameters respondsToSelector:clientUpdate]) {
                for (id item in capture.clientBlocks) {
                    ((void (*)(id, SEL, id))objc_msgSend)(parameters, clientUpdate, item);
                }
            }
        } @catch (NSException *exception) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: guest configure settings apply threw %@", exception.name]];
        }
    };
    @try {
        orig_fbsceneConfigureParameters(self, _cmd, wrapped);
    } @catch (NSException *exception) {
        // 不吞异常、也不重试 orig（可能已产生一半副作用）：记一笔后按原样抛回
        // 给调用方，保持未挂钩时的失败语义。
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: guest scene configure hook threw %@", exception.name]];
        @throw;
    }
}

// 出场放大这 0.26 秒里，客进程的安全区由我们自己写：起播前定下的 62/34。
// 这里直接调 UIKit 原始实现，跳过 LiveContainer 那段"superview 安全区 ÷ transform"，
// 否则动画把 superview 缩到 0.164 时，应用会收到 378pt 的顶部安全区并当场重排。
static void LCOSFBSceneUpdate(id self, SEL _cmd, id block) {
    LCOSVirtualWindowCoordinator *coordinator = [LCOSVirtualWindowCoordinator shared];
    // 只覆盖"这个客进程"：登记过（settle 时把它的 FBScene 记下来）并且任务还在台上
    // ——出场动画期间，或前台全屏几何锁定期间。宿主 "62 ÷ transform" 在缩放中会算出
    // 378pt 这种错值，落地后（0.80s 探针、1.5s 自愈、回桌面收缩）也照样会漏过去，
    // 以前只挡 0.26 秒，其余时间客进程每次都要按错值重排一次。
    // 一条都没登记上时退回旧行为（只在动画期间全局覆盖），不会把后台应用也钉成全屏安全区。
    BOOL tracking = coordinator.pinnedGuestScenes.count > 0;
    BOOL tracked = tracking && [coordinator.pinnedGuestScenes containsObject:self];
    // 已登记过客 scene 时只认登记过的：动画期间其它后台应用的 scene update
    // 不能被顺手写成全屏安全区。一条都没登记上时才退回全局兜底。
    BOOL managed = tracked || (!tracking && coordinator.appearanceZoomActive);
    BOOL onStage = coordinator.appearanceZoomActive || coordinator.LCOSForeground;
    if (!managed || !onStage || !coordinator.pinnedSafeAreaValid) {
        if (orig_fbscenePerformUpdate) orig_fbscenePerformUpdate(self, _cmd, block);
        return;
    }
    if (!orig_fbsceneRawUpdate) {
        if (orig_fbscenePerformUpdate) orig_fbscenePerformUpdate(self, _cmd, block);
        return;
    }
    UIEdgeInsets insets = coordinator.pinnedSafeAreaInsets;
    CGRect frame = [coordinator expectedFullscreenFrame];
    CGFloat radius = coordinator.expectedSceneCornerRadius;
    void (^wrapped)(id, id) = ^(id settings, id context) {
        if (block) ((void (^)(id, id))block)(settings, context);
        NSString *applied = LCOSApplyFinalGuestSettings(settings, frame, insets, radius);
        LCOSLogGuestSettingsBeat(@"fbscene-update", frame, insets, radius, applied);
    };
    @try {
        ((void (*)(id, SEL, id))orig_fbsceneRawUpdate)(self, LCOSFBSceneRawSelector, wrapped);
    } @catch (NSException *exception) {
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Window: guest scene update hook threw %@ fallback=1", exception.name]];
        if (orig_fbscenePerformUpdate) orig_fbscenePerformUpdate(self, _cmd, block);
        return;
    }
}

// MARK: - Task lifecycle

- (BOOL)activateTask:(UIView *)view controller:(UIViewController *)controller fromLCOS:(BOOL)fromLCOS {
    if (![view isKindOfClass:UIView.class] || ![controller isKindOfClass:UIViewController.class]) return NO;
    @try {
        if (![self.configuredTasks containsObject:view]) [self.configuredTasks addObject:view];
        [self refreshHostTransformWatchdog];
        self.LCOSForeground = YES;
        // 无论从桌面还是原生列表启动，多任务窗口都由 LCOS 全屏接管:宿主 Dock 必须收起，
        // 否则它的悬浮条和上滑手势会盖在应用上、跟右边缘导航条抢触摸。
        (void)fromLCOS;
        [self setHostChromeSuppressed:YES controller:controller];
        // The window may have been created before this call (an existing task
        // coming back from the background), so apply now and once more after the
        // host finishes its own activation pass for this task.
        [self applyStructuralFullscreenToWindow:controller allowLayout:YES];
        // 宿主自己重排时会把 Dock 又放回来：每次激活（含前置已有任务）都重申，
        // 并在 0.35 秒后复查一次（这里原先还紧跟一次重复的 set YES，已删）。
        // 复查不能压在出场缩放中间，否则等于在动画里跑一遍宿主的 dock/chrome 逻辑。
        __weak LCOSVirtualWindowCoordinator *weakDockSelf = self;
        __weak UIViewController *weakDockController = controller;
        // v1.0.172：以前是 0.30 / 0.60 两次复查，而且 -activateTask: 一次打开会被调用两次
        // （LaunchCoordinator 与 shell 各一次），落地后 0.06–0.36 秒里宿主被反复要求
        // hideDock 四遍——那就是"落地后又动一下"。现在只留一次，且在已经抑制时不再动手。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            LCOSVirtualWindowCoordinator *strongSelf = weakDockSelf;
            UIViewController *strongController = weakDockController;
            if (!strongSelf || !strongController || !strongSelf.LCOSForeground) return;
            BOOL wasSuppressed = strongSelf.chromeSuppressed;
            [strongSelf setHostChromeSuppressed:YES controller:strongController];
            BOOL changed = wasSuppressed != strongSelf.chromeSuppressed;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: chrome re-asserted after %.2fs dockVisible=%d changed=%d t=%.3f",
                0.35, strongSelf.isHostDockVisible ? 1 : 0, changed ? 1 : 0,
                CACurrentMediaTime()]];
        });
        __weak LCOSVirtualWindowCoordinator *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCOSVirtualWindowCoordinator *coordinator = weakSelf;
            if (!coordinator || !view.superview || !view.window) return;
            BOOL applied = [coordinator applyStructuralFullscreenToWindow:controller allowLayout:NO];
            BOOL settled = [coordinator isFullscreenSettledForView:view];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: fullscreen re-asserted settled=%d applied=%d bg=%.2f t=%.3f",
                settled, applied, LCOSViewBackgroundAlpha(view), CACurrentMediaTime()]];
        });
        return YES;
    } @catch (NSException *exception) {
        [self.configuredTasks removeObject:view];
        [self restoreHostChromeIfNoLCOSTaskRemains];
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS Window: maximize failed %@", exception.name]];
        return NO;
    }
}

- (void)taskDidExit:(UIView *)view {
    if (view) {
        UIViewController *controller = [self controllerForTaskView:view];
        BOOL wasLocked = controller && [self isGeometryLockedForController:controller];
        // 圆角从 v1.0.171 起是常驻的（见 LCOSAppearanceBridge）：任务真退出时清回 0，
        // 让这个应用回到原始的方角窗口。客进程可能已经在退出，拿不到就算了。
        NSInteger guestPID = [self guestPIDForTaskView:view];
        if (guestPID > 0) {
            LCOSHostSetGuestCornerRadius(0.0, [NSString stringWithFormat:@"%ld", (long)guestPID]);
        }
        [self unlockGeometryForTaskView:view];
        [self.configuredTasks removeObject:view];
        [self refreshHostTransformWatchdog];
        if (wasLocked) {
            [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: geometry unlocked reason=task-exit"];
        }
    }
    [self restoreHostChromeIfNoLCOSTaskRemains];
}

#pragma mark - 原生回弹看门狗

- (void)beginHostTransformHold { self.hostTransformHold += 1; }
- (void)endHostTransformHold { if (self.hostTransformHold > 0) self.hostTransformHold -= 1; }

// 跟手转场：每次拖动更新都刷新一个 0.35 秒的短路窗口。看门狗只认"这个窗口已经过期"，
// 所以漏调 end 也只是多挡 0.35 秒，不会把原生回弹的善后永久关掉。
- (void)noteInteractiveTransition {
    self.interactiveTransitionUntil = CACurrentMediaTime() + 0.35;
}

- (void)setAppearanceZoomActive:(BOOL)active {
    _appearanceZoomActive = active;
    // shell 已经显式接管出场标记，启动预置位完成使命。
    self.appearanceLaunchPending = NO;
}

- (BOOL)appearanceLaunchPendingActive {
    if (!self.appearanceLaunchPending) return NO;
    if (CACurrentMediaTime() - self.appearanceLaunchPendingAt > 2.0) {
        self.appearanceLaunchPending = NO;
        return NO;
    }
    return YES;
}

- (void)setSwitcherActive:(BOOL)active {
    _switcherActive = active;
    [self refreshHostTransformWatchdog];
}

// 看门狗只在"LCOS 的桌面/后台都不在台上、也没有我们的出场动画"时运行：
// 那种状态下登记过的任务视图本来就该是 identity，任何非 identity 的缩放都是宿主的回弹。
- (void)refreshHostTransformWatchdog {
    BOOL needed = (self.configuredTasks.count > 0);
    if (needed && !self.hostTransformTimer) {
        self.hostTransformTimer = [NSTimer scheduledTimerWithTimeInterval:0.05
                                                                  target:self
                                                                selector:@selector(hostTransformWatchdogTick:)
                                                                userInfo:nil
                                                                 repeats:YES];
        self.hostTransformTimer.tolerance = 0.02;
    } else if (!needed && self.hostTransformTimer) {
        [self.hostTransformTimer invalidate];
        self.hostTransformTimer = nil;
    }
}

- (void)hostTransformWatchdogTick:(NSTimer *)timer {
    if (self.appearanceZoomActive || self.switcherActive || self.hostTransformHold > 0) return;
    // v1.0.172：边缘拖动（应用跟着手指缩小）写的就是这个 transform，以前这里没门，
    // 每 50ms 把手指缩好的视图掰回 1.0——真机上就是拖动全程一抽一抽，
    // 也就是日志里"紧跟 navigation began 的 host transform cancelled"（5/5 全是我们自己）。
    if (CACurrentMediaTime() < self.interactiveTransitionUntil) return;
    if ([LCOSCore sharedInstance].isLauncherVisible) return;
    static CFTimeInterval lastCancelLog = 0;
    for (UIView *view in self.configuredTasks.allObjects) {
        if (![view isKindOfClass:UIView.class] || !view.window) continue;
        CGAffineTransform transform = view.transform;
        if (CGAffineTransformIsIdentity(transform)) continue;
        if (fabs(transform.a - transform.d) > 0.001) continue;   // 非等比缩放不是回弹
        if (transform.a > 0.999) continue;
        [view.layer removeAllAnimations];
        [UIView performWithoutAnimation:^{ view.transform = CGAffineTransformIdentity; }];
        CFTimeInterval now = CACurrentMediaTime();
        if (now - lastCancelLog > 2.0) {
            lastCancelLog = now;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Window: host transform cancelled scale=%.3f (native bounce)", transform.a]];
        }
    }
}

// 只在真有可能回弹的时候开表：任务登记/激活、退回原生界面。
// （configuredTasks 是弱表，任务退出后数量归零会自动停。）

// 唯一一处"整批解锁"：LCOS 把画面交回 LiveContainer 原生界面（桌面被拆掉）。
// 回桌面**不再**走这里——任务只是被藏起来，客进程必须留在 956 / 62·34，
// 否则下次打开又要按窗口化几何重排一次（真机的"内容跳一下"）。
- (void)leaveLCOSForeground {
    self.LCOSForeground = NO;
    // 退回 LiveContainer 原生界面：所有常驻圆角一起清掉（通配），原生界面里不该有圆角窗口。
    LCOSHostSetGuestCornerRadius(0.0, nil);
    BOOL hadLocks = self.geometryLockedWindows.count > 0;
    [self unlockAllGeometry];
    [self setHostChromeSuppressed:NO controller:nil];
    if (hadLocks) {
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Window: geometry unlocked reason=native-exit"];
    }
}

@end
