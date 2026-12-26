//
//  LCOSAppIconView.m
//  LCOS.dylib
//

#import "LCOSAppIconView.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"

// 按下 60ms 压到 30% 黑，松开 60ms 恢复。起播不再等这段（点击那一刻就起播）。
// v1.0.183 起卡里没有图标了：按下去变暗的就只有桌面上这颗图标本人，
// 暗度是本文件的常量，不再需要和卡里的图标对齐。
// v1.0.180：反馈能看见的前提是 touchesBegan 立刻到达，网格那条
// "delaysContentTouches = YES"因此改成了 NO（见 UI/LCOSGrid.m）。
// 没建出卡的那条路（没有窗口、没有容器 UUID）仍然靠这里给出反馈。
static const CGFloat kLCOSIconPressAlpha = 0.30;

FOUNDATION_EXPORT CGFloat const LCOSHomeIconPopScale = 1.05;
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconPopDuration = 0.04;
FOUNDATION_EXPORT CFTimeInterval const LCOSHomeIconBounceDuration = 0.13;

static NSString *const kLCOSHomeIconShrinkKey = @"lcos.home.icon.shrink";
static NSString *const kLCOSHomeIconBounceKey = @"lcos.home.icon.bounce";

// 纯缩放 + 可选平移。anchorOffset 是图标中心到"远边"向量的反方向（远角相对中心的偏移）：
// 缩放 s 时把中心挪 (1-s)*anchorOffset，远角就固定不动、只朝屏幕中心长/缩。
// anchorOffset=CGPointZero 即绕图标本体中心缩放。
static CATransform3D LCOSHomeIconTransform(CGFloat scale, CGPoint anchorOffset) {
    CATransform3D t = CATransform3DIdentity;
    t.m11 = scale;
    t.m22 = scale;
    t.m41 = (1.0 - scale) * anchorOffset.x;
    t.m42 = (1.0 - scale) * anchorOffset.y;
    return t;
}

@interface LCOSAppIconView ()

@property (nonatomic, strong) UIImageView *iconImageView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIView *highlightView;
/// 只装图标本体与按压层：回桌面只缩它，名称标签留在外面不缩放。
/// 回桌面关键帧挂在 tile.layer.transform 上，layout 只写 bounds+center、绝不写 frame。
@property (nonatomic, strong) UIView *tileView;

@end

@implementation LCOSAppIconView

- (instancetype)initWithAppModel:(LCOSAppModel *)appModel {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _appModel = appModel;
        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = NO;
        self.userInteractionEnabled = YES;

        self.tileView = [[UIView alloc] initWithFrame:CGRectZero];
        self.tileView.backgroundColor = [UIColor clearColor];
        self.tileView.clipsToBounds = NO;
        self.tileView.userInteractionEnabled = NO;
        [self addSubview:self.tileView];

        // Icon image view
        self.iconImageView = [[UIImageView alloc] initWithFrame:CGRectZero];
        self.iconImageView.image = appModel.icon;
        self.iconImageView.contentMode = UIViewContentModeScaleAspectFit;
        self.iconImageView.clipsToBounds = YES;
        self.iconImageView.layer.cornerRadius = 20;
        self.iconImageView.layer.cornerCurve = kCACornerCurveContinuous;
        self.iconImageView.layer.shadowColor = [UIColor blackColor].CGColor;
        self.iconImageView.layer.shadowOpacity = 0.25;
        self.iconImageView.layer.shadowRadius = 8;
        self.iconImageView.layer.shadowOffset = CGSizeMake(0, 4);
        [self.tileView addSubview:self.iconImageView];

        // 按压反馈层：点下去图标暗一点点、松手马上恢复，然后再走启动。
        // 只盖图标本体（不含名称），不接触摸。
        self.highlightView = [[UIView alloc] initWithFrame:CGRectZero];
        self.highlightView.backgroundColor = [UIColor blackColor];
        self.highlightView.alpha = 0.0;
        self.highlightView.userInteractionEnabled = NO;
        self.highlightView.layer.cornerCurve = kCACornerCurveContinuous;
        [self.tileView addSubview:self.highlightView];

        // Name label (iOS 26 style - below icon, tight spacing)
        self.nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        self.nameLabel.text = appModel.displayName;
        self.nameLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        self.nameLabel.textColor = [UIColor whiteColor];
        self.nameLabel.shadowColor = nil;
        self.nameLabel.textAlignment = NSTextAlignmentCenter;
        self.nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        self.nameLabel.numberOfLines = 1;
        self.nameLabel.backgroundColor = [UIColor clearColor];
        [self addSubview:self.nameLabel];
    }
    return self;
}

- (CGRect)iconBodyFrame {
    UIView *tile = self.tileView;
    if (!tile || CGRectIsEmpty(tile.bounds)) return CGRectZero;
    // tile 的 transform 在回桌面时挂着关键帧（presentation 不是 identity），
    // frame 会被反变换重算；bounds + center 是模型层的未变换几何，才是本体位置。
    CGFloat w = tile.bounds.size.width;
    CGFloat h = tile.bounds.size.height;
    return CGRectMake(tile.center.x - w / 2.0, tile.center.y - h / 2.0, w, h);
}

#pragma mark - 回桌面缩放

// 远角相对本体中心的偏移：图标在屏幕中心右边就固定右远角，在下边就固定下远角。
// 方向与 +Edge.m 的卡片包住检查同一规则（用屏幕中心比对图标本体中心）。
- (CGPoint)homeAnchorOffset {
    UIView *tile = self.tileView;
    UIWindow *window = self.window;
    if (!tile || !window) return CGPointZero;
    CGPoint screenCenter = [self convertPoint:CGPointMake(CGRectGetMidX(window.bounds),
                                                         CGRectGetMidY(window.bounds))
                                     fromView:window];
    CGPoint center = tile.center;
    CGFloat halfW = tile.bounds.size.width / 2.0;
    CGFloat halfH = tile.bounds.size.height / 2.0;
    return CGPointMake(center.x >= screenCenter.x ? halfW : -halfW,
                       center.y >= screenCenter.y ? halfH : -halfH);
}

- (void)playHomeShrinkWithLandingScale:(CGFloat)landingScale
                   shrinkStartFraction:(CGFloat)shrinkStartFraction
                              duration:(CFTimeInterval)duration
                              allowPop:(BOOL)allowPop {
    UIView *tile = self.tileView;
    if (!tile || duration <= 0.0) return;
    CGFloat endScale = MAX(0.01, landingScale);
    CGFloat fadeStart = MAX(0.0, MIN(1.0, shrinkStartFraction));
    CGFloat popFraction = LCOSHomeIconPopDuration / duration;
    // 放大只允许发生在 0.04 秒内、且淡出不能在这之前开始；否则用户会看到 1.0→1.05。
    allowPop = allowPop && popFraction < 0.999 && popFraction <= fadeStart;

    CGPoint anchor = allowPop ? [self homeAnchorOffset] : CGPointZero;
    CATransform3D endTransform = LCOSHomeIconTransform(endScale, CGPointZero);
    CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    anim.duration = duration;
    anim.fillMode = kCAFillModeBoth;
    anim.removedOnCompletion = YES;

    if (allowPop) {
        CATransform3D popped = LCOSHomeIconTransform(LCOSHomeIconPopScale, anchor);
        CAMediaTimingFunction *easeOut = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        if (fadeStart > popFraction + 0.001 && fadeStart < 0.999) {
            anim.keyTimes = @[@0.0, @(popFraction), @(fadeStart), @1.0];
            anim.values = @[
                [NSValue valueWithCATransform3D:LCOSHomeIconTransform(1.0, anchor)],
                [NSValue valueWithCATransform3D:popped],
                [NSValue valueWithCATransform3D:popped],
                [NSValue valueWithCATransform3D:endTransform],
            ];
            anim.timingFunctions = @[
                easeOut,
                [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear],
                easeOut,
            ];
        } else {
            anim.keyTimes = @[@0.0, @(popFraction), @1.0];
            anim.values = @[
                [NSValue valueWithCATransform3D:LCOSHomeIconTransform(1.0, anchor)],
                [NSValue valueWithCATransform3D:popped],
                [NSValue valueWithCATransform3D:endTransform],
            ];
            anim.timingFunctions = @[easeOut, easeOut];
        }
    } else {
        anim.keyTimes = @[@0.0, @1.0];
        anim.values = @[
            [NSValue valueWithCATransform3D:LCOSHomeIconTransform(1.0, CGPointZero)],
            [NSValue valueWithCATransform3D:endTransform],
        ];
        anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    }

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tile.layer removeAnimationForKey:kLCOSHomeIconShrinkKey];
    [tile.layer removeAnimationForKey:kLCOSHomeIconBounceKey];
    tile.layer.transform = endTransform;
    [tile.layer addAnimation:anim forKey:kLCOSHomeIconShrinkKey];
    [CATransaction commit];
}

- (void)playHomeBounceFromScale:(CGFloat)fromScale {
    UIView *tile = self.tileView;
    if (!tile) return;
    CGFloat startScale = (fromScale > 0.0 && fromScale < 1.0) ? fromScale : 1.0;
    CAKeyframeAnimation *bounce = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    bounce.values = @[
        [NSValue valueWithCATransform3D:LCOSHomeIconTransform(startScale, CGPointZero)],
        [NSValue valueWithCATransform3D:CATransform3DIdentity],
    ];
    bounce.keyTimes = @[@0.0, @1.0];
    bounce.duration = LCOSHomeIconBounceDuration;
    bounce.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    bounce.fillMode = kCAFillModeBoth;
    bounce.removedOnCompletion = YES;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tile.layer removeAnimationForKey:kLCOSHomeIconShrinkKey];
    [tile.layer removeAnimationForKey:kLCOSHomeIconBounceKey];
    tile.layer.transform = CATransform3DIdentity;
    [tile.layer addAnimation:bounce forKey:kLCOSHomeIconBounceKey];
    [CATransaction commit];
}

- (void)resetHomeAnimation {
    UIView *tile = self.tileView;
    if (!tile) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tile.layer removeAnimationForKey:kLCOSHomeIconShrinkKey];
    [tile.layer removeAnimationForKey:kLCOSHomeIconBounceKey];
    tile.layer.transform = CATransform3DIdentity;
    [CATransaction commit];
}

#pragma mark - 按压反馈

- (void)updatePressHighlight:(BOOL)pressed {
    if (!self.highlightView) return;
    [UIView animateWithDuration:pressed ? 0.06 : 0.06
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.highlightView.alpha = pressed ? kLCOSIconPressAlpha : 0.0;
    } completion:nil];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    [self updatePressHighlight:YES];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesEnded:touches withEvent:event];
    [self updatePressHighlight:NO];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    [self updatePressHighlight:NO];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat iconSize = MIN([LCOSLayout value:@"iconSize"], w);

    // tile 可能正压着回桌面关键帧（transform 非 identity）：frame 会被反变换改写，
    // 这里只写 bounds 和 center，transform 原样保留，绝不写 tile.frame。
    UIView *tile = self.tileView;
    tile.bounds = CGRectMake(0, 0, iconSize, iconSize);
    tile.center = CGPointMake(w / 2.0, iconSize / 2.0);

    CGFloat cornerRadius = MIN([LCOSLayout value:@"cornerRadius"], iconSize / 2.0);
    self.iconImageView.layer.cornerRadius = cornerRadius;
    self.iconImageView.bounds = CGRectMake(0, 0, iconSize, iconSize);
    self.iconImageView.center = CGPointMake(iconSize / 2.0, iconSize / 2.0);

    self.highlightView.layer.cornerRadius = cornerRadius;
    self.highlightView.bounds = CGRectMake(0, 0, iconSize, iconSize);
    self.highlightView.center = CGPointMake(iconSize / 2.0, iconSize / 2.0);

    self.nameLabel.frame = CGRectMake(0, iconSize + [LCOSLayout value:@"labelGap"], w, 16.0);
}

@end
