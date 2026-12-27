//
//  LCOSAppIconView.m
//  LCOS.dylib
//

#import "LCOSAppIconView.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import "LCOSLocalTextShadow.h"
#import <QuartzCore/QuartzCore.h>

// 按下 60ms 压到 30% 黑，松开 60ms 恢复。起播不再等这段（点击那一刻就起播）。
// v1.0.183 起卡里没有图标了：按下去变暗的就只有桌面上这颗图标本人，
// 暗度是本文件的常量，不再需要和卡里的图标对齐。
// v1.0.180：反馈能看见的前提是 touchesBegan 立刻到达，网格那条
// "delaysContentTouches = YES"因此改成了 NO（见 UI/LCOSGrid.m）。
// 没建出卡的那条路（没有窗口、没有容器 UUID）仍然靠这里给出反馈。
static const CGFloat kLCOSIconPressAlpha = 0.30;

// 回桌面跟飞期间：大图标阶段阴影会按比例放大，先隐藏，落地时恢复常驻值。
static const CGFloat kLCOSHomeIconRestingShadowOpacity = 0.25;
static NSString *const kLCOSHomeIconFollowKey = @"lcos.home.icon.follow";
static NSString *const kLCOSLaunchIconFollowKey = @"lcos.launch.icon.follow";

@interface LCOSAppIconView ()

@property (nonatomic, strong) UIImageView *iconImageView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIView *highlightView;
/// 只装图标本体与按压层：回桌面只动它，名称标签留在外面不缩放。
/// 回桌面关键帧挂在 tile.layer.transform 上，layout 只写 bounds+center、绝不写 frame。
@property (nonatomic, strong) UIView *tileView;
/// 跟飞代次：landing 时刻的标签/阴影恢复只对最新一代生效，reset 或再次播放即作废。
@property (nonatomic, assign) NSUInteger homeFollowGeneration;
@property (nonatomic, assign) NSUInteger launchFollowGeneration;
@property (nonatomic, assign) BOOL homeFollowActive;
@property (nonatomic, assign) BOOL launchFollowActive;
/// 局部文字阴影（v1.0.205）：只保存当前开关与是否已做过首次判据，attributed 文本按需生成。
@property (nonatomic, assign) BOOL localTextShadowOn;
@property (nonatomic, assign) BOOL localTextShadowEvaluated;

- (void)restoreFollowChromeIfNeeded;
- (void)applyLocalTextShadowIfNeeded;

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

#pragma mark - 回桌面跟随卡片

- (void)playHomeFollowWithAnimation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime {
    UIView *tile = self.tileView;
    if (!tile || !animation) return;
    [self resetLaunchAnimation];
    self.homeFollowGeneration += 1;
    NSUInteger generation = self.homeFollowGeneration;
    self.homeFollowActive = YES;
    // 大图标阶段：名称标签压到图标本体层下，避免小字浮在大图标上；
    // 阴影按比例放大会很脏，先隐藏，落地（landingTime）再恢复。
    if (self.nameLabel.superview == self) {
        [self insertSubview:self.nameLabel belowSubview:tile];
    }
    self.iconImageView.layer.shadowOpacity = 0.0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tile.layer removeAnimationForKey:kLCOSHomeIconFollowKey];
    tile.layer.transform = CATransform3DIdentity;
    [tile.layer addAnimation:animation forKey:kLCOSHomeIconFollowKey];
    [CATransaction commit];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.0, landingTime) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCOSAppIconView *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.homeFollowGeneration != generation) return;
        strongSelf.homeFollowActive = NO;
        [strongSelf restoreFollowChromeIfNeeded];
    });
}

- (void)playLaunchFollowWithAnimation:(CAKeyframeAnimation *)animation
                          landingTime:(CFTimeInterval)landingTime {
    UIView *tile = self.tileView;
    if (!tile || !animation) return;
    [self resetHomeAnimation];
    self.launchFollowGeneration += 1;
    NSUInteger generation = self.launchFollowGeneration;
    self.launchFollowActive = YES;
    if (self.nameLabel.superview == self) {
        [self insertSubview:self.nameLabel belowSubview:tile];
    }
    self.iconImageView.layer.shadowOpacity = 0.0;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [tile.layer removeAnimationForKey:kLCOSLaunchIconFollowKey];
    tile.layer.transform = CATransform3DIdentity;
    [tile.layer addAnimation:animation forKey:kLCOSLaunchIconFollowKey];
    [CATransaction commit];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.0, landingTime) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCOSAppIconView *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.launchFollowGeneration != generation) return;
        strongSelf.launchFollowActive = NO;
        [strongSelf restoreFollowChromeIfNeeded];
    });
}

- (void)restoreFollowChromeIfNeeded {
    if (self.homeFollowActive || self.launchFollowActive) return;
    if (self.nameLabel.superview == self) {
        [self bringSubviewToFront:self.nameLabel];
    }
    self.iconImageView.layer.shadowOpacity = kLCOSHomeIconRestingShadowOpacity;
}

- (void)resetHomeAnimation {
    self.homeFollowGeneration += 1;
    self.homeFollowActive = NO;
    UIView *tile = self.tileView;
    if (tile) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [tile.layer removeAnimationForKey:kLCOSHomeIconFollowKey];
        tile.layer.transform = CATransform3DIdentity;
        [CATransaction commit];
    }
    self.iconImageView.image = self.appModel.icon;
    [self restoreFollowChromeIfNeeded];
}

- (void)resetLaunchAnimation {
    self.launchFollowGeneration += 1;
    self.launchFollowActive = NO;
    UIView *tile = self.tileView;
    if (tile) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [tile.layer removeAnimationForKey:kLCOSLaunchIconFollowKey];
        tile.layer.transform = CATransform3DIdentity;
        [CATransaction commit];
    }
    [self restoreFollowChromeIfNeeded];
}

- (CGRect)nameLabelFrameInView:(UIView *)view {
    if (!self.nameLabel || !view) return CGRectZero;
    return [self.nameLabel convertRect:self.nameLabel.bounds toView:view];
}

#pragma mark - 局部文字阴影（v1.0.205）

- (void)applyLocalTextShadowIfNeeded {
    UILabel *label = self.nameLabel;
    if (!label) return;
    if (!self.localTextShadowOn) {
        label.attributedText = nil;
        label.text = self.appModel.displayName;
        label.shadowColor = nil;
        label.layer.shadowOpacity = 0.0;
        return;
    }
    // 亮处：白字 + 黑色柔边阴影（2.5pt 模糊、偏移 (0,1)、alpha 0.6），用 attributed 的 NSShadow；
    // 同时确保 label 自身属性阴影关闭，最终只有一种阴影。
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = NSTextAlignmentCenter;
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    NSShadow *shadow = [[NSShadow alloc] init];
    shadow.shadowColor = [UIColor colorWithWhite:0.0 alpha:0.6];
    shadow.shadowBlurRadius = 2.5;
    shadow.shadowOffset = CGSizeMake(0.0, 1.0);
    NSDictionary<NSAttributedStringKey, id> *attributes = @{
        NSFontAttributeName: label.font,
        NSForegroundColorAttributeName: UIColor.whiteColor,
        NSParagraphStyleAttributeName: paragraph,
        NSShadowAttributeName: shadow,
    };
    label.attributedText = [[NSAttributedString alloc] initWithString:self.appModel.displayName ?: @""
                                                           attributes:attributes];
    label.shadowColor = nil;
    label.layer.shadowOpacity = 0.0;
}

- (void)updateLocalTextShadowForLuma:(CGFloat)luma screenRect:(CGRect)screenRect {
    BOOL on = [LCOSLocalTextShadow needsShadowForLuma:luma];
    if (self.localTextShadowEvaluated && self.localTextShadowOn == on) return;
    self.localTextShadowEvaluated = YES;
    self.localTextShadowOn = on;
    [self applyLocalTextShadowIfNeeded];
    NSString *appName = self.appModel.bundleIdentifier ?: self.appModel.displayName ?: @"?";
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS AppIcon: local shadow app=%@ luma=%.3f shadow=%d rect=%@ t=%.3f",
        appName, luma, on ? 1 : 0, NSStringFromCGRect(screenRect), CACurrentMediaTime()]];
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
