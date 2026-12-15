//
//  LCOSAppIconView.m
//  LCOS.dylib
//

#import "LCOSAppIconView.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"

// 按下 60ms 压到 30% 黑，松开 60ms 恢复。起播不再等这段（点击那一刻就起播），
// 暗度由卡里的图标接过去——这里必须和 LCOSLaunchCurtain 的
// kLCOSCurtainIconPressAlpha 一致，否则卡上屏时图标会"变亮一下"。
// v1.0.180：反馈能看见的前提是 touchesBegan 立刻到达，网格那条
// "delaysContentTouches = YES"因此改成了 NO（见 UI/LCOSGrid.m）。
// 没建出卡的那条路（没有窗口、没有容器 UUID）仍然靠这里给出反馈。
static const CGFloat kLCOSIconPressAlpha = 0.30;

@interface LCOSAppIconView ()

@property (nonatomic, strong) UIImageView *iconImageView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UIView *highlightView;

@end

@implementation LCOSAppIconView

- (instancetype)initWithAppModel:(LCOSAppModel *)appModel {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _appModel = appModel;
        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = NO;
        self.userInteractionEnabled = YES;
        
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
        self.iconImageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:self.iconImageView];

        // 按压反馈层：点下去图标暗一点点、松手马上恢复，然后再走启动。
        // 只盖图标本体（不含名称），不接触摸。
        self.highlightView = [[UIView alloc] initWithFrame:CGRectZero];
        self.highlightView.backgroundColor = [UIColor blackColor];
        self.highlightView.alpha = 0.0;
        self.highlightView.userInteractionEnabled = NO;
        self.highlightView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:self.highlightView];
        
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
        self.nameLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:self.nameLabel];
        
        }
    return self;
}

- (CGRect)iconBodyFrame {
    return self.iconImageView.frame;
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
    self.iconImageView.autoresizingMask = UIViewAutoresizingNone;
    self.nameLabel.autoresizingMask = UIViewAutoresizingNone;
    self.iconImageView.layer.cornerRadius = MIN([LCOSLayout value:@"cornerRadius"], iconSize / 2.0);
    self.iconImageView.frame = CGRectMake((w - iconSize) / 2.0, 0, iconSize, iconSize);
    self.highlightView.frame = self.iconImageView.frame;
    self.highlightView.layer.cornerRadius = self.iconImageView.layer.cornerRadius;
    self.nameLabel.frame = CGRectMake(0, iconSize + [LCOSLayout value:@"labelGap"], w, 16.0);
}

@end
