//
//  LCOSDock.m
//  LCOS.dylib
//  Liquid Glass dock - iOS 26+ 系统 UIGlassEffect，iOS 15–25 保留高斯回退
//

#import "LCOSDock.h"
#import "LCOSLogManager.h"

// Private UICustomBlurEffect for pure gaussian blur without system gray tint.
// 只用于 iOS 15–25 回退；iOS 26+ 走公开的 UIGlassEffect。
@interface UICustomBlurEffect : UIBlurEffect
+ (instancetype)effectWithBlurRadius:(CGFloat)radius;
+ (instancetype)effectWithStyle:(NSInteger)style;
@end

@interface LCOSDock ()
@property (nonatomic, strong) UIVisualEffectView *effectView;
@property (nonatomic, strong) UIView *tintView;
@property (nonatomic, strong) CAGradientLayer *edgeGradient;
@property (nonatomic, strong) CAGradientLayer *sheenGradient;
/// 首次有 window 时补打一次真实 trait/effective/window 日志（init 时 window 还是 nil）。
@property (nonatomic, assign) BOOL glassEnvironmentLogged;
@end

@implementation LCOSDock

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        [self setupGlass];
    }
    return self;
}

- (UIBlurEffect *)legacyGlassBlur {
    // Use UICustomBlurEffect for pure gaussian blur (no system gray material).
    Class customBlur = NSClassFromString(@"UICustomBlurEffect");
    if (customBlur) {
        // effectWithBlurRadius: gives pure blur without color tint
        if ([customBlur respondsToSelector:@selector(effectWithBlurRadius:)]) {
            return [customBlur effectWithBlurRadius:24.0];
        }
        // Fallback: style 1 = light, but without material saturation
        if ([customBlur respondsToSelector:@selector(effectWithStyle:)]) {
            UICustomBlurEffect *effect = [customBlur effectWithStyle:1];
            // Set blurRadius via KVC on the internal effect settings
            @try {
                [effect setValue:@24.0 forKey:@"blurRadius"];
            } @catch (NSException *e) {}
            return effect;
        }
    }
    // Ultimate fallback: systemThinMaterial (least gray of system materials)
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial];
}

- (void)setupLegacyGlassWithRadius:(CGFloat)radius {
    UIVisualEffectView *effectView = [[UIVisualEffectView alloc] initWithEffect:[self legacyGlassBlur]];
    effectView.layer.cornerRadius = radius;
    effectView.layer.cornerCurve = kCACornerCurveContinuous;
    effectView.layer.masksToBounds = YES;
    effectView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // NO vibrancy - it adds system gray tint. Pure blur only.
    effectView.alpha = 0.9;
    self.effectView = effectView;
    [self addSubview:effectView];

    // Very subtle white tint (liquid glass feel) - minimal to avoid gray
    self.tintView = [[UIView alloc] init];
    self.tintView.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.03];
    self.tintView.layer.cornerRadius = radius;
    self.tintView.layer.cornerCurve = kCACornerCurveContinuous;
    self.tintView.layer.masksToBounds = YES;
    self.tintView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tintView.userInteractionEnabled = NO;
    [self addSubview:self.tintView];

    // === GLASS EDGE HIGHLIGHTS ===
    // Top-left + bottom-right specular highlights via gradient stroke.
    self.edgeGradient = [CAGradientLayer layer];
    self.edgeGradient.frame = self.bounds;
    self.edgeGradient.cornerRadius = radius;
    self.edgeGradient.cornerCurve = kCACornerCurveContinuous;

    // Gradient colors: bright top-left -> dim middle -> bright bottom-right
    UIColor *bright = [UIColor colorWithWhite:1.0 alpha:0.65];
    UIColor *dim = [UIColor colorWithWhite:1.0 alpha:0.06];
    self.edgeGradient.colors = @[
        (id)bright.CGColor,
        (id)dim.CGColor,
        (id)dim.CGColor,
        (id)bright.CGColor
    ];
    self.edgeGradient.locations = @[@0.0, @0.25, @0.75, @1.0];
    // Diagonal from top-left (0,0) to bottom-right (1,1)
    self.edgeGradient.startPoint = CGPointMake(0, 0);
    self.edgeGradient.endPoint = CGPointMake(1, 1);

    // Mask so gradient only shows as a ~1.2pt stroke along the rounded edge
    CAShapeLayer *strokeMask = [CAShapeLayer layer];
    strokeMask.fillColor = [UIColor clearColor].CGColor;
    strokeMask.strokeColor = [UIColor blackColor].CGColor;
    strokeMask.lineWidth = 1.2;
    self.edgeGradient.mask = strokeMask;
    [self.layer addSublayer:self.edgeGradient];

    // === SOFT SHEEN ===
    // Subtle diagonal sheen sweeping across the glass for depth
    self.sheenGradient = [CAGradientLayer layer];
    self.sheenGradient.frame = self.bounds;
    self.sheenGradient.cornerRadius = radius;
    self.sheenGradient.cornerCurve = kCACornerCurveContinuous;
    self.sheenGradient.colors = @[
        (id)[UIColor colorWithWhite:1.0 alpha:0.10].CGColor,
        (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
        (id)[UIColor colorWithWhite:1.0 alpha:0.0].CGColor,
        (id)[UIColor colorWithWhite:1.0 alpha:0.06].CGColor
    ];
    self.sheenGradient.locations = @[@0.0, @0.35, @0.65, @1.0];
    self.sheenGradient.startPoint = CGPointMake(0, 0);
    self.sheenGradient.endPoint = CGPointMake(1, 1);
    self.sheenGradient.masksToBounds = YES;
    [self.layer addSublayer:self.sheenGradient];

    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Dock: material=legacy-blur radius=%.1f t=%.3f", radius, CACurrentMediaTime()]];
}

- (void)setupGlass {
    self.backgroundColor = [UIColor clearColor];
    self.clipsToBounds = NO;

    // iOS 26/27 dock: continuous rounded corners, ~34pt radius
    CGFloat radius = 34.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.cornerRadius = radius;

    // Soft floating shadow
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOffset = CGSizeMake(0, 4);
    self.layer.shadowOpacity = 0.10;
    self.layer.shadowRadius = 16;

    if (@available(iOS 26.0, *)) {
        // v1.0.208：.regular 在真机/壁纸下叠出明显灰底，改用 .clear；系统玻璃自己负责
        // 折射/高光，不叠加白 tint、edgeGradient、sheenGradient，interactive 仍为 NO。
        UIGlassEffect *effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleClear];
        effect.interactive = NO;
        UIVisualEffectView *effectView = [[UIVisualEffectView alloc] initWithEffect:effect];
        effectView.alpha = 1.0;
        effectView.layer.cornerRadius = radius;
        effectView.layer.cornerCurve = kCACornerCurveContinuous;
        effectView.layer.masksToBounds = YES;
        effectView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.effectView = effectView;
        [self addSubview:effectView];

        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Dock: material=system-glass style=clear interactive=0 radius=%.1f trait=%ld effective=%ld window=%d t=%.3f",
            radius, (long)self.traitCollection.userInterfaceStyle,
            (long)(self.window ? self.window.traitCollection.userInterfaceStyle : self.traitCollection.userInterfaceStyle),
            self.window ? 1 : 0, CACurrentMediaTime()]];
    } else {
        [self setupLegacyGlassWithRadius:radius];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) {
        self.glassEnvironmentLogged = NO;
        return;
    }
    [self logGlassEnvironmentIfNeeded];
}

- (void)logGlassEnvironmentIfNeeded {
    if (!self.window || self.glassEnvironmentLogged) return;
    if (@available(iOS 26.0, *)) {
        self.glassEnvironmentLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Dock: glass env style=clear trait=%ld effective=%ld window=%d t=%.3f",
            (long)self.traitCollection.userInterfaceStyle,
            (long)self.window.traitCollection.userInterfaceStyle,
            self.window ? 1 : 0, CACurrentMediaTime()]];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self logGlassEnvironmentIfNeeded];
    self.effectView.frame = self.bounds;
    if (self.tintView) {
        self.tintView.frame = self.bounds;
    }
    if (self.edgeGradient) {
        self.edgeGradient.frame = self.bounds;
        // Update stroke mask path for current bounds
        CAShapeLayer *strokeMask = (CAShapeLayer *)self.edgeGradient.mask;
        if ([strokeMask isKindOfClass:[CAShapeLayer class]]) {
            CGFloat inset = 0.6; // half of lineWidth so stroke is fully visible
            CGRect pathRect = CGRectInset(self.bounds, inset, inset);
            strokeMask.path = [UIBezierPath bezierPathWithRoundedRect:pathRect
                                                       cornerRadius:self.layer.cornerRadius - inset].CGPath;
            strokeMask.frame = self.bounds;
        }
    }
    if (self.sheenGradient) {
        self.sheenGradient.frame = self.bounds;
    }
}

@end
