//
//  LCOSLaunchCurtain.m
//  LCOS
//
//  卡片本体。几何见头文件：固定比例 440×956、固定显示安全圆角（设备默认圆角，本机 62、回退 44）、只做等比缩放。
//  v1.0.198 起这里只有三组东西：
//   1. 唯一一组 CAAnimationGroup（transform.scale + position + opacity），同一组
//      keyTimes、同一个 beginTime、同一个 duration；fillMode=both、removedOnCompletion=YES。
//      主线程被宿主建窗占住时渲染服务器照走，模型直接是终点，没有逐帧接管/交接；
//   2. 卡底：**纯黑**（v1.0.180 起不再用图标主色）；应用有启动图时，启动图直接
//      写进黑底把它覆盖（启动图在桌面空闲时预热缓存，点击后不再同步渲染）。整张卡
//      的 layer.opacity 挂在**行程**上（LCOSLaunchTimelineCardAlphaForElapsed），和
//      transform 同一组 keyTimes、同一个 beginTime：起点 alpha 0，到最小卡片那一档
//      正好 1，之后一路上屏实心；
//   3. 落地后保持卡底静态不动（有启动图继续显示启动图，没有则纯黑），供揭盖前稳定画面。
//

#import "LCOSLaunchCurtain.h"
#import "LCOSLaunchTimeline.h"
#import "LCOSAppearanceBridge.h"
#import "LCOSLogManager.h"
#import "LCOSCore.h"
#import "LCOSLaunchCoverWindow.h"

static NSString *const LCOSCurtainLaunchKey = @"lcos.curtain.launch";
static NSString *const LCOSCurtainHostWindowKey = @"lcos_curtain_host_window";
// 当前正在展示的卡（弱引用）：reassert 只需要把这一张重新 raise / 重挂。
static __weak LCOSLaunchCurtain *LCOSMountedCurtain = nil;

@interface LCOSLaunchCurtain ()
/// 卡底：黑卡 / 启动图容器。
@property (nonatomic, strong, nullable) UIView *baseView;
/// 卡底里的启动图（建卡时写入，跟着 baseView 的 alpha 走）。
@property (nonatomic, strong, nullable) UIImageView *baseImageView;
@property (nonatomic, assign) BOOL opaqueBase;
/// 关键帧真正的 beginTime（= 点击时刻 + FirstFrameDelay）。
@property (nonatomic, assign) CFTimeInterval animationBeginTime;
@end

@implementation LCOSLaunchCurtain

+ (instancetype)curtainWithBaseImage:(nullable UIImage *)baseImage
                          opaqueBase:(BOOL)opaqueBase {
    LCOSLaunchCurtain *curtain = [[LCOSLaunchCurtain alloc] initWithFrame:CGRectZero];
    // 卡永远不碰触摸：它盖在应用上，漏过去一根手指就会打断开场手势。
    curtain.userInteractionEnabled = NO;
    curtain.clipsToBounds = YES;
    curtain.layer.cornerCurve = kCACornerCurveContinuous;
    // v1.0.209：整段缩放保持显示安全圆角不变（看到的弧随整体缩放），落地瞬间由 Shell
    // 把卡片与客窗口圆角一起写 0，不做圆角动画。
    curtain.layer.cornerRadius = LCOSDisplayCornerRadius();
    curtain.opaqueBase = opaqueBase;
    // 卡自己永远透明：底色在 baseView 一层，整张卡的 opacity 由动画组推进。
    curtain.backgroundColor = UIColor.clearColor;
    if (opaqueBase) {
        UIView *base = [[UIView alloc] initWithFrame:CGRectZero];
        base.userInteractionEnabled = NO;
        // 卡底就是纯黑（和实时后台卡片的深色底同一观感）；应用有启动图时
        // 在下面直接写入图片，换的是图不是颜色。
        base.backgroundColor = UIColor.blackColor;
        [curtain addSubview:base];
        curtain.baseView = base;
        if (baseImage) {
            UIImageView *image = [[UIImageView alloc] initWithImage:baseImage];
            image.contentMode = UIViewContentModeScaleAspectFill;
            image.clipsToBounds = YES;
            image.userInteractionEnabled = NO;
            image.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [base addSubview:image];
            curtain.baseImageView = image;
        }
    }
    return curtain;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.baseView.frame = self.bounds;
    self.baseImageView.frame = self.baseView.bounds;
}

#pragma mark - 挂载层（宿主主窗口 / overlay）

+ (BOOL)hostWindowMountEnabled {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults objectForKey:LCOSCurtainHostWindowKey] == nil) return YES;
    return [defaults boolForKey:LCOSCurtainHostWindowKey];
}

+ (UIView *)preferredContainerForOverlay:(UIWindow *)overlay {
    if ([self hostWindowMountEnabled]) {
        UIWindow *host = [LCOSCore capturedHostMainWindow];
        UIView *root = host.rootViewController.view;
        if (root) return root;
    }
    UIView *overlayRoot = overlay.rootViewController.view;
    return overlayRoot ?: overlay;
}

// v1.0.201：对带 transform 的视图写 frame，UIKit 会按反变换重算 bounds/center
// （写容器 bounds 得到的是 容器 bounds ÷ scale，440×956 被撑成 2820×6128 的全屏
// 大小）。挂载与重挂只在 identity 时写 frame；非 identity 只写 bounds 尺寸，中心
// 保持不动（重挂的坐标换算由调用方负责）。
- (void)resizeToContainerBounds:(CGRect)bounds {
    if (CATransform3DIsIdentity(self.layer.transform)) {
        self.frame = bounds;
        return;
    }
    self.bounds = CGRectMake(0.0, 0.0, bounds.size.width, bounds.size.height);
}

- (void)mountInContainer:(UIView *)container {
    if (!container) return;
    if (self.superview != container) {
        [self removeFromSuperview];
        [self resizeToContainerBounds:container.bounds];
        // 卡几何固定 440×956 且入场期间带 transform：不跟随容器自动改 frame。
        self.autoresizingMask = UIViewAutoresizingNone;
        [container addSubview:self];
    } else if (container.subviews.lastObject != self) {
        [container bringSubviewToFront:self];
    }
    LCOSMountedCurtain = self;
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Launch: curtain mounted container=%@ bounds=%@ hostWindow=%d t=%.3f",
        NSStringFromClass(container.class), NSStringFromCGRect(container.bounds),
        [[self class] hostWindowMountEnabled] ? 1 : 0, CACurrentMediaTime()]];
}

- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    // 摘下去就注销挂载指针：否则后续 layout 的 reassertLayerOrder 会把已经
    // 淡出/撤掉的卡重新挂回宿主 root（僵尸卡）。重挂时 -mountInContainer:
    // 会重新登记。
    if (!self.superview && LCOSMountedCurtain == self) LCOSMountedCurtain = nil;
}

+ (void)reassertLayerOrder {
    LCOSLaunchCurtain *curtain = LCOSMountedCurtain;
    if (!curtain) return;
    if (!curtain.superview) {
        LCOSMountedCurtain = nil;
        return;
    }
    if ([LCOSLaunchCoverWindow coverContainingCurtain:curtain]) {
        // 冷启动卡挂在独立覆盖层里：覆盖层自己管理层级，绝不能按旧规则重挂回宿主 root。
        LCOSMountedCurtain = curtain;
        return;
    }
    UIWindow *overlay = [LCOSCore sharedInstance].overlayWindow;
    UIView *preferred = [self preferredContainerForOverlay:overlay];
    if (!preferred) return;
    if (curtain.superview != preferred) {
        // 宿主窗口重建（或首次捕获到宿主窗口）后旧 root 已经不可见：重挂到新容器最上层。
        // 重挂前把模型中心换算过去，避免动画中途换容器时卡片跳位。
        UIView *oldSuperview = curtain.superview;
        CGPoint oldCenter = curtain.center;
        CGPoint newCenter = [oldSuperview convertPoint:oldCenter toView:preferred];
        [curtain removeFromSuperview];
        // v1.0.201：起播前（prepare 后、动画前）卡带非 identity transform，直接写
        // frame 会把卡撑成全屏；统一走 transform-safe 的尺寸写入。
        [curtain resizeToContainerBounds:preferred.bounds];
        curtain.autoresizingMask = UIViewAutoresizingNone;
        [preferred addSubview:curtain];
        curtain.center = newCenter;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Launch: curtain remounted container=%@ bounds=%@ t=%.3f",
            NSStringFromClass(preferred.class), NSStringFromCGRect(preferred.bounds), CACurrentMediaTime()]];
    } else if (preferred.subviews.lastObject != curtain) {
        [preferred bringSubviewToFront:curtain];
    }
    LCOSMountedCurtain = curtain;
}

#pragma mark - 起播（唯一一组 CA 动画）

- (void)prepareAtCenter:(CGPoint)center scale:(CGFloat)scale {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.transform = CATransform3DMakeScale(MAX(0.01, scale), MAX(0.01, scale), 1.0);
    self.layer.position = center;
    self.layer.opacity = 0.0f;
    [CATransaction commit];
}

- (nullable CAAnimationGroup *)startLaunchAnimationFromCenter:(CGPoint)fromCenter
                                                   fromScale:(CGFloat)fromScale
                                                    toCenter:(CGPoint)toCenter
                                                    duration:(CFTimeInterval)duration
                                                       steps:(NSInteger)steps
                                                   beginTime:(CFTimeInterval)beginTime
                                                    delegate:(nullable id)delegate {
    if (steps < 2 || duration <= 0) return nil;
    NSUInteger count = (NSUInteger)steps + 1;
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *scales = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSNumber *> *alphas = [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSValue *> *positions = [NSMutableArray arrayWithCapacity:count];
    for (NSInteger i = 0; i <= steps; i++) {
        CGFloat t = (CGFloat)i / (CGFloat)steps;
        CFTimeInterval elapsed = t * duration;
        CGFloat scale = LCOSLaunchTimelineScaleForElapsed(elapsed, fromScale);
        CGFloat progress = LCOSLaunchTimelineProgressForElapsed(elapsed, fromScale);
        [times addObject:@(t)];
        [scales addObject:@(scale)];
        [alphas addObject:@(LCOSLaunchTimelineCardAlphaForElapsed(elapsed, fromScale))];
        [positions addObject:[NSValue valueWithCGPoint:
            CGPointMake(fromCenter.x + (toCenter.x - fromCenter.x) * progress,
                        fromCenter.y + (toCenter.y - fromCenter.y) * progress)]];
    }
    CAKeyframeAnimation *(^keyframe)(NSString *, NSArray *) = ^CAKeyframeAnimation *(NSString *key, NSArray *values) {
        CAKeyframeAnimation *animation = [CAKeyframeAnimation animationWithKeyPath:key];
        animation.values = values;
        animation.keyTimes = times;
        animation.duration = duration;
        animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        animation.fillMode = kCAFillModeBoth;
        animation.removedOnCompletion = YES;
        return animation;
    };
    CAAnimationGroup *group = [CAAnimationGroup animation];
    group.animations = @[
        keyframe(@"transform.scale", scales),
        keyframe(@"position", positions),
        keyframe(@"opacity", alphas),
    ];
    group.duration = duration;
    group.beginTime = beginTime > 0 ? beginTime : CACurrentMediaTime() + LCOSLaunchTimelineFirstFrameDelay;
    group.fillMode = kCAFillModeBoth;
    group.removedOnCompletion = YES;
    group.delegate = delegate;
    self.animationBeginTime = group.beginTime;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // 模型直接写成终点：动画组自带 beginTime/fillMode，空档里顶第 0 帧；
    // removedOnCompletion=YES，自然结束或被撤组后都只会看到全屏终点。
    self.layer.transform = CATransform3DIdentity;
    self.layer.position = toCenter;
    self.layer.opacity = 1.0f;
    [CATransaction commit];
    [self.layer addAnimation:group forKey:LCOSCurtainLaunchKey];
    return group;
}

- (BOOL)hasLaunchImage {
    return self.baseImageView != nil;
}

- (void)holdBaseStatic {
    UIView *base = self.baseView;
    if (!base) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // 落地 hold 只确认卡底保持当前内容（有启动图就是启动图，没有就是纯黑），不隐藏、不清空。
    base.backgroundColor = UIColor.blackColor;
    base.alpha = 1.0;
    base.layer.opacity = 1.0f;
    self.baseImageView.hidden = NO;
    [CATransaction commit];
}

@end
