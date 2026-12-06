#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

CGFloat const LCOSSwitcherCardScale = 0.681;

// 卡片垂直中心（占屏高）。折叠槽位都以屏宽比例定义，换机型不用改代码。
static const CGFloat kLCOSCardCenterY = 0.49;
// d = -2 / -1 / 0 / +1 四个槽位的左边缘：0、10%、20%、68%。
static const CGFloat kLCOSSlotRatios[4] = {0.00, 0.10, 0.20, 0.68};
static const CGFloat kLCOSLabelGap = 42.0;    // 30pt 标签 + 12pt 间距
static const CGFloat kLCOSIconOnlyMinVisible = 40.0;

#pragma mark - 卡片上方的图标与名称

@interface LCOSCardBadge : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, assign) BOOL showsName;
- (void)applyName:(NSString *)name icon:(UIImage *)icon;
- (void)layoutForWidth:(CGFloat)width;
@end

@implementation LCOSCardBadge
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.userInteractionEnabled = NO;
        _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.clipsToBounds = YES;
        _iconView.layer.cornerRadius = 7;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_iconView];
        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        _nameLabel.textColor = UIColor.whiteColor;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _nameLabel.layer.shadowColor = UIColor.blackColor.CGColor;
        _nameLabel.layer.shadowOpacity = 0.5;
        _nameLabel.layer.shadowRadius = 6;
        _nameLabel.layer.shadowOffset = CGSizeMake(0, 1);
        [self addSubview:_nameLabel];
    }
    return self;
}

- (void)applyName:(NSString *)name icon:(UIImage *)icon {
    self.nameLabel.text = name;
    self.iconView.image = icon;
}

- (void)layoutForWidth:(CGFloat)width {
    CGFloat iconSide = self.showsName ? 30.0 : 26.0;
    self.iconView.frame = CGRectMake(0, (30.0 - iconSide) / 2.0, iconSide, iconSide);
    self.iconView.layer.cornerRadius = iconSide * 0.225;
    self.nameLabel.hidden = !self.showsName;
    if (self.showsName) {
        CGFloat textX = iconSide + 10.0;
        self.nameLabel.frame = CGRectMake(textX, 2, MAX(20, width - textX), 24);
    } else {
        self.nameLabel.frame = CGRectZero;
    }
}
@end

#pragma mark - 一张卡片

@interface LCOSCardPlacement : NSObject
@property (nonatomic, weak) UIView *task;
@property (nonatomic, strong) UIView *shadow;
@property (nonatomic, strong) LCOSCardBadge *label;
/// 卡片位（后台页坐标）与任务在父视图里的落位中心。
@property (nonatomic, assign) CGRect cardRect;
@property (nonatomic, assign) CGPoint baseCenter;
@property (nonatomic, assign) BOOL wasHidden;
@property (nonatomic, assign) BOOL wasInteractive;
@property (nonatomic, assign) BOOL wasMasksToBounds;
@property (nonatomic, assign) CGFloat wasAlpha;
@property (nonatomic, assign) CGFloat wasRadius;
@property (nonatomic, assign) CGFloat wasZ;
@end

@implementation LCOSCardPlacement
@end

#pragma mark -

@interface LCOSBackgroundView () <UIGestureRecognizerDelegate>
@property (nonatomic, copy) NSArray<UIView *> *taskViews;
@property (nonatomic, strong) NSMutableArray<LCOSCardPlacement *> *placements;
@property (nonatomic, assign) NSUInteger focusIndex;
@property (nonatomic, assign) CGFloat transitionProgress;
@property (nonatomic, assign) CGFloat deckShiftX;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, assign) BOOL dragAxisUndecided;
@property (nonatomic, assign) BOOL presentingTask;
@property (nonatomic, weak) UIView *taskHost;
@property (nonatomic, strong) UIVisualEffectView *backdrop;
@property (nonatomic, strong) UIView *backdropDim;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, weak) LCOSCardPlacement *draggedPlacement;
@property (nonatomic, assign) CGPoint draggedBaseCenter;
/// 收尾窗口只记一次日志，避免拖动时刷屏。
@property (nonatomic, assign) BOOL settlingLogged;
- (UIView *)commonHostForTasks:(NSArray<UIView *> *)tasks;
- (void)installBackdropForTasks:(NSArray<UIView *> *)tasks;
- (LCOSCardBadge *)badgeForTask:(UIView *)task;
- (void)layoutCards;
- (LCOSCardPlacement *)placementForTask:(UIView *)task;
- (LCOSCardPlacement *)placementAtPoint:(CGPoint)point;
- (void)applyCardRect:(CGRect)rect delta:(NSInteger)delta toPlacement:(LCOSCardPlacement *)placement;
- (void)teardownPlacements;
- (void)restoreOtherCardsForActivation:(LCOSCardPlacement *)focus;
- (void)settleDeckWithTranslation:(CGPoint)translation velocity:(CGPoint)velocity;
@end

@implementation LCOSBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.taskViews = @[];
        self.placements = [NSMutableArray array];
        self.emptyLabel = [[UILabel alloc] init];
        self.emptyLabel.text = @"没有正在运行的 App";
        self.emptyLabel.textColor = [UIColor colorWithWhite:1 alpha:0.85];
        self.emptyLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        self.emptyLabel.textAlignment = NSTextAlignmentCenter;
        self.emptyLabel.hidden = YES;
        [self addSubview:self.emptyLabel];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
        tap.delegate = self;
        [self addGestureRecognizer:tap];
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        pan.delegate = self;
        [self addGestureRecognizer:pan];
    }
    return self;
}

- (NSUInteger)placementCount { return self.placements.count; }
- (NSUInteger)cardCount { return self.placements.count; }

- (CGFloat)cardWidth { return self.bounds.size.width * LCOSSwitcherCardScale; }
- (CGFloat)cardHeight {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    return [self cardWidth] * (height / MAX(1.0, width));
}

#pragma mark - 宿主与背景

- (UIView *)commonHostForTasks:(NSArray<UIView *> *)tasks {
    UIView *host = nil;
    for (UIView *task in tasks) {
        if (!task.superview) continue;
        if (!host) { host = task.superview; continue; }
        UIView *candidate = host;
        while (candidate && ![task isDescendantOfView:candidate]) candidate = candidate.superview;
        host = candidate;
    }
    return host;
}

// 后台只有一层：任务宿主里的 SystemMaterialDark，所有卡片共享，overlay 保持透明。
- (void)installBackdropForTasks:(NSArray<UIView *> *)tasks {
    UIView *host = [self commonHostForTasks:tasks];
    if (!host || host == self) host = nil;
    self.taskHost = host;
    if (!host) return;
    UIVisualEffectView *backdrop = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    backdrop.frame = host.bounds;
    backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    backdrop.userInteractionEnabled = NO;
    [host insertSubview:backdrop atIndex:0];
    UIView *dim = [[UIView alloc] initWithFrame:host.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.12];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    dim.userInteractionEnabled = NO;
    [host insertSubview:dim aboveSubview:backdrop];
    self.backdrop = backdrop;
    self.backdropDim = dim;
}

#pragma mark - 卡片装配

- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews {
    NSMutableArray<UIView *> *validTasks = [NSMutableArray array];
    for (UIView *task in taskViews) {
        if ([task isKindOfClass:UIView.class] && task.superview) [validTasks addObject:task];
    }
    [self teardownPlacements];
    self.taskViews = [validTasks copy];
    self.deckShiftX = 0;
    self.deckDragging = NO;
    // 桌面进入：焦点是最新的一张；应用进入：焦点是上一个应用，当前应用在 +1 槽。
    if (self.desktopEntry) {
        self.focusIndex = self.taskViews.count > 0 ? self.taskViews.count - 1 : 0;
    } else {
        self.focusIndex = self.taskViews.count > 1 ? self.taskViews.count - 2 : 0;
    }
    [self installBackdropForTasks:validTasks];
    BOOL siblingLabels = (self.taskHost != nil);
    for (UIView *task in validTasks) {
        if (task.superview != self.taskHost) { siblingLabels = NO; break; }
    }
    for (UIView *task in validTasks) {
        LCOSCardPlacement *placement = [[LCOSCardPlacement alloc] init];
        placement.task = task;
        placement.wasHidden = task.hidden;
        placement.wasAlpha = task.alpha;
        placement.wasInteractive = task.userInteractionEnabled;
        placement.wasRadius = task.layer.cornerRadius;
        placement.wasZ = task.layer.zPosition;
        placement.wasMasksToBounds = task.layer.masksToBounds;

        UIView *shadow = [[UIView alloc] initWithFrame:CGRectZero];
        shadow.backgroundColor = UIColor.blackColor;
        shadow.userInteractionEnabled = NO;
        shadow.layer.shadowColor = UIColor.blackColor.CGColor;
        shadow.layer.shadowOpacity = 0.32;
        shadow.layer.shadowRadius = 22;
        shadow.layer.shadowOffset = CGSizeMake(0, 14);
        // 插在最前面：zPosition 决定绘制顺序，同时不改变宿主 subviews.lastObject 的语义。
        [task.superview insertSubview:shadow atIndex:0];
        placement.shadow = shadow;

        LCOSCardBadge *badge = [self badgeForTask:task];
        if (badge) {
            if (siblingLabels) [self.taskHost insertSubview:badge atIndex:0];
            else [self addSubview:badge];
            placement.label = badge;
        }
        [self.placements addObject:placement];
        // 后台里卡片就是应用本身：保持绘制，只关掉交互。
        task.hidden = NO;
        task.alpha = 1;
        task.userInteractionEnabled = NO;
    }
    self.emptyLabel.hidden = self.taskViews.count > 0;
    [self layoutCards];
}

- (LCOSCardBadge *)badgeForTask:(UIView *)task {
    if (!self.taskInfoProvider) return nil;
    NSDictionary *info = nil;
    @try { info = self.taskInfoProvider(task); } @catch (NSException *exception) { info = nil; }
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
    UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
    if (!name.length && !icon) return nil;
    LCOSCardBadge *badge = [[LCOSCardBadge alloc] initWithFrame:CGRectZero];
    [badge applyName:name icon:icon];
    return badge;
}

- (void)refreshCardBadges {
    // 应用索引是延后建的：出场时可能还没拿到名称/图标，这里补齐并更新。
    BOOL siblingLabels = (self.taskHost != nil);
    for (LCOSCardPlacement *placement in self.placements) {
        UIView *task = placement.task;
        if (!task) continue;
        if (placement.label) {
            NSDictionary *info = nil;
            @try { info = self.taskInfoProvider ? self.taskInfoProvider(task) : nil; } @catch (NSException *exception) { info = nil; }
            NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
            UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
            [placement.label applyName:name icon:icon];
            continue;
        }
        LCOSCardBadge *badge = [self badgeForTask:task];
        if (!badge) continue;
        if (siblingLabels && task.superview == self.taskHost) [self.taskHost insertSubview:badge atIndex:0];
        else [self addSubview:badge];
        placement.label = badge;
    }
    [self layoutCards];
}

#pragma mark - 折叠槽位

// 槽位只跟"相对焦点的序号"有关：-2 贴左边、-1 露出一条、0 居中偏右、+1 大半个在屏幕外。
- (CGFloat)slotXForDelta:(NSInteger)delta {
    CGFloat width = self.bounds.size.width;
    if (delta <= -3) return -width;
    if (delta >= 2) return width * 2.0;
    return kLCOSSlotRatios[delta + 2] * width;
}

- (CGRect)cardRectForDelta:(NSInteger)delta {
    CGFloat width = self.bounds.size.width;
    CGFloat cardWidth = [self cardWidth];
    CGFloat cardHeight = [self cardHeight];
    CGFloat x;
    if (self.placements.count == 1) x = (width - cardWidth) / 2.0;
    else x = [self slotXForDelta:delta];
    x += self.deckShiftX;
    CGFloat y = self.bounds.size.height * kLCOSCardCenterY - cardHeight / 2.0;
    return CGRectMake(x, y, cardWidth, cardHeight);
}

- (CGFloat)visibleWidthForDelta:(NSInteger)delta rect:(CGRect)rect {
    CGFloat width = self.bounds.size.width;
    CGFloat left = MAX(CGRectGetMinX(rect), 0);
    CGFloat right = width;
    if (delta < 1) right = MIN(right, [self slotXForDelta:delta + 1] + self.deckShiftX);
    if (delta <= -3) right = MIN(right, 0);
    return MAX(0, right - left);
}

#pragma mark - 布局

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = self.bounds.size.height;
    self.emptyLabel.frame = CGRectMake(24, (height - 30) / 2, self.bounds.size.width - 48, 30);
    if (self.presentingTask) return;
    [self layoutCards];
}

- (LCOSCardPlacement *)placementForTask:(UIView *)task {
    if (!task) return nil;
    for (LCOSCardPlacement *placement in self.placements) {
        if (placement.task == task) return placement;
    }
    return nil;
}

- (void)layoutCards {
    if (self.presentingTask) return;
    CGFloat width = self.bounds.size.width;
    if (width < 1 || self.bounds.size.height < 1) return;
    for (NSUInteger index = 0; index < self.placements.count; index++) {
        LCOSCardPlacement *placement = self.placements[index];
        NSInteger delta = (NSInteger)index - (NSInteger)self.focusIndex;
        CGRect rect = [self cardRectForDelta:delta];
        placement.cardRect = rect;
        if (!placement.task.superview) continue;
        if (placement.task == self.entryTask) {
            // 进场中：保持在手势里的尺寸，等 animateEntryForTask 弹簧到卡片位。
            if (placement.label) placement.label.alpha = 0;
            continue;
        }
        [self applyCardRect:rect delta:delta toPlacement:placement];
        CGFloat visible = [self visibleWidthForDelta:delta rect:rect];
        if (placement.label) {
            placement.label.alpha = (visible >= kLCOSIconOnlyMinVisible && self.transitionProgress > 0) ? 1.0 : 0.0;
        }
    }
}

- (void)applyCardRect:(CGRect)rect delta:(NSInteger)delta toPlacement:(LCOSCardPlacement *)placement {
    UIView *task = placement.task;
    if (!task.superview || CGRectIsEmpty(rect)) return;
    CGSize source = task.bounds.size;
    if (source.width < 1 || source.height < 1) return;
    CGFloat scale = rect.size.width / source.width;
    CGPoint screenCenter = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    CGPoint center = [self convertPoint:screenCenter toView:task.superview];
    CGFloat radius = [LCOSLayout value:@"sheetRadius"];
    task.transform = CGAffineTransformMakeScale(scale, scale);
    task.center = center;
    task.layer.cornerRadius = radius;
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.layer.zPosition = 30 + (CGFloat)delta;
    placement.baseCenter = center;

    UIView *shadow = placement.shadow;
    if (shadow.superview) {
        shadow.transform = CGAffineTransformIdentity;
        shadow.bounds = CGRectMake(0, 0, source.width, source.height);
        shadow.center = center;
        shadow.transform = task.transform;
        shadow.layer.cornerRadius = radius;
        shadow.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:shadow.bounds cornerRadius:radius].CGPath;
        shadow.layer.zPosition = 30 + (CGFloat)delta - 0.6;
    }

    LCOSCardBadge *label = placement.label;
    if (label) {
        label.showsName = (delta == 0);
        [label layoutForWidth:rect.size.width - 8.0];
        CGPoint origin = [self convertPoint:CGPointMake(rect.origin.x + 4.0, rect.origin.y - kLCOSLabelGap) toView:label.superview];
        label.frame = CGRectMake(origin.x, origin.y, label.showsName ? MAX(60, rect.size.width - 8.0) : 26.0, 30);
        [label layoutForWidth:label.frame.size.width];
        // 标签在卡片图层下面：上滑时卡片盖住它，正常时它露在卡片上方。
        label.layer.zPosition = 30 + (CGFloat)delta - 0.5;
    }
}

- (void)setTransitionProgress:(CGFloat)progress {
    _transitionProgress = MAX(0, MIN(1, progress));
    [self layoutCards];
}

#pragma mark - 收尾与激活

- (void)teardownPlacements {
    for (LCOSCardPlacement *placement in self.placements) {
        [placement.shadow removeFromSuperview];
        [placement.label removeFromSuperview];
        UIView *task = placement.task;
        if (task.superview) {
            // 一切收尾都归一成全屏：应用被宿主临时缩放/放大的几何不能带回来。
            task.transform = CGAffineTransformIdentity;
            task.frame = task.superview.bounds;
            task.layer.cornerRadius = 0;
            task.layer.masksToBounds = NO;
            task.layer.zPosition = placement.wasZ;
            task.hidden = placement.wasHidden;
            task.alpha = placement.wasAlpha;
            task.userInteractionEnabled = placement.wasInteractive;
        }
    }
    [self.placements removeAllObjects];
    [self.backdrop removeFromSuperview];
    [self.backdropDim removeFromSuperview];
    self.backdrop = nil;
    self.backdropDim = nil;
    self.taskHost = nil;
}

- (void)restoreTaskGeometry {
    [self.layer removeAllAnimations];
    [self teardownPlacements];
    self.draggedPlacement = nil;
    self.deckDragging = NO;
    self.deckShiftX = 0;
    self.entryTask = nil;
}

- (void)prepareForTaskActivation {
    self.presentingTask = YES;
    [self.layer removeAllAnimations];
}

- (void)removeTaskFromCards:(UIView *)task {
    if (![self placementForTask:task]) return;
    NSMutableArray<UIView *> *tasks = [self.taskViews mutableCopy];
    [tasks removeObjectIdenticalTo:task];
    [self teardownPlacements];
    self.taskViews = @[];
    [self setLiveTaskViews:tasks];
}

#pragma mark - 进场

- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius {
    LCOSCardPlacement *placement = [self placementForTask:task];
    if (!placement || !task.superview) return;
    NSUInteger index = [self.placements indexOfObject:placement];
    NSInteger delta = (NSInteger)index - (NSInteger)self.focusIndex;
    CGRect cardRect = [self cardRectForDelta:delta];
    CGSize source = task.bounds.size;
    if (source.width < 1) return;
    CGFloat scale = cardRect.size.width / source.width;
    CGPoint center = [self convertPoint:CGPointMake(CGRectGetMidX(cardRect), CGRectGetMidY(cardRect)) toView:task.superview];
    placement.cardRect = cardRect;
    placement.baseCenter = center;
    placement.shadow.transform = CGAffineTransformIdentity;
    placement.shadow.bounds = CGRectMake(0, 0, source.width, source.height);
    placement.shadow.center = [self convertPoint:CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect)) toView:task.superview];
    placement.shadow.transform = task.transform;
    // 先固定四个角的弧度，再从手势里的尺寸弹簧回卡片位。
    task.layer.cornerRadius = [LCOSLayout value:@"sheetRadius"];
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.layer.zPosition = 60;
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.55 delay:0
         usingSpringWithDamping:0.82 initialSpringVelocity:0.0
                         options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{
        task.transform = CGAffineTransformMakeScale(scale, scale);
        task.center = center;
        placement.shadow.transform = task.transform;
        placement.shadow.center = center;
    } completion:^(BOOL finished) {
        LCOSBackgroundView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.entryTask = nil;
        [strongSelf layoutCards];
    }];
}

- (void)animateDeckEntryFromLeft {
    if (self.placements.count == 0) return;
    self.deckShiftX = -self.bounds.size.width * 0.55;
    [self layoutCards];
    [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.deckShiftX = 0;
        [self layoutCards];
    } completion:nil];
}

#pragma mark - 输入

- (BOOL)rejectsSettlingInput {
    if (self.presentedAt <= 0) return NO;
    if (CACurrentMediaTime() - self.presentedAt >= 0.3) return NO;
    if (!self.settlingLogged) {
        self.settlingLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Background: input ignored (settling)"];
    }
    return YES;
}

- (LCOSCardPlacement *)placementAtPoint:(CGPoint)point {
    LCOSCardPlacement *hit = nil;
    NSInteger best = NSIntegerMin;
    for (LCOSCardPlacement *placement in self.placements) {
        CGRect rect = placement.cardRect;
        if (CGRectIsEmpty(rect) || !CGRectContainsPoint(rect, point)) continue;
        NSInteger z = (NSInteger)placement.task.layer.zPosition;
        if (z >= best) { best = z; hit = placement; }
    }
    return hit;
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if ([self rejectsSettlingInput]) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    LCOSCardPlacement *placement = [self placementAtPoint:[gesture locationInView:self]];
    if (!placement) {
        if (self.onHome) self.onHome();
        return;
    }
    UIView *task = placement.task;
    if (!self.onActivateTask || !self.onActivateTask(task)) return;
    [self prepareForTaskActivation];
    [self restoreOtherCardsForActivation:placement];
    CGPoint center = [self convertPoint:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds)) toView:task.superview];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Switcher: activate task (live view -> fullscreen)"];
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        task.transform = CGAffineTransformIdentity;
        task.center = center;
        task.layer.cornerRadius = 0;
        task.layer.zPosition = 100;
        placement.shadow.transform = CGAffineTransformIdentity;
        placement.shadow.center = center;
    } completion:^(BOOL finished) {
        LCOSBackgroundView *strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf restoreTaskGeometry];
        [strongSelf removeFromSuperview];
        strongSelf.presentingTask = NO;
        if (strongSelf.onTaskPresented) strongSelf.onTaskPresented(task);
    }];
}

- (void)restoreOtherCardsForActivation:(LCOSCardPlacement *)focus {
    [UIView animateWithDuration:0.18 animations:^{
        for (LCOSCardPlacement *other in self.placements) {
            if (other == focus) continue;
            other.task.alpha = 0;
            other.shadow.alpha = 0;
            other.label.alpha = 0;
        }
    }];
}

#pragma mark - 折叠拖动

- (void)settleDeckWithTranslation:(CGPoint)translation velocity:(CGPoint)velocity {
    NSInteger count = (NSInteger)self.placements.count;
    NSInteger target = (NSInteger)self.focusIndex;
    // 一半卡位 = 顶卡从 +1 槽滑到焦点槽距离的一半。
    CGFloat threshold = (kLCOSSlotRatios[3] - kLCOSSlotRatios[2]) * self.bounds.size.width * 0.5;
    if (translation.x <= -threshold || (velocity.x <= -700 && translation.x < -20)) {
        if ((NSInteger)self.focusIndex + 1 < count) target = (NSInteger)self.focusIndex + 1;
    } else if (translation.x >= threshold || (velocity.x >= 700 && translation.x > 20)) {
        if ((NSInteger)self.focusIndex > 0) target = (NSInteger)self.focusIndex - 1;
    }
    self.deckDragging = NO;
    self.deckShiftX = 0;
    self.focusIndex = (NSUInteger)MAX(0, target);
    [UIView animateWithDuration:0.32 delay:0
         usingSpringWithDamping:0.9 initialSpringVelocity:0.0
                         options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{
        [self layoutCards];
    } completion:^(BOOL finished) {
        if (finished) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Switcher: card focus=%ld count=%ld", (long)self.focusIndex, (long)count]];
        }
    }];
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    if ([self rejectsSettlingInput]) return;
    CGPoint translation = [gesture translationInView:self];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.dragAxisUndecided = YES;
        self.deckDragging = NO;
        self.draggedPlacement = nil;
        return;
    }
    if (self.dragAxisUndecided) {
        if (fabs(translation.x) < 4.0 && fabs(translation.y) < 4.0) return;
        self.dragAxisUndecided = NO;
        self.deckDragging = fabs(translation.x) > fabs(translation.y);
        if (!self.deckDragging) {
            LCOSCardPlacement *placement = [self placementAtPoint:[gesture locationInView:self]];
            if (!placement) return;
            self.draggedPlacement = placement;
            self.draggedBaseCenter = placement.baseCenter;
        }
    }
    if (self.deckDragging) {
        if (gesture.state == UIGestureRecognizerStateChanged) {
            CGFloat dx = translation.x;
            BOOL canForward = (NSInteger)self.focusIndex + 1 < (NSInteger)self.placements.count;
            BOOL canBack = self.focusIndex > 0;
            if ((dx < 0 && !canForward) || (dx > 0 && !canBack)) dx *= 0.25;
            self.deckShiftX = dx;
            [self layoutCards];
        } else {
            [self settleDeckWithTranslation:translation velocity:[gesture velocityInView:self]];
        }
        return;
    }
    LCOSCardPlacement *placement = self.draggedPlacement;
    if (!placement || !placement.task.superview) return;
    UIView *task = placement.task;
    if (gesture.state == UIGestureRecognizerStateChanged) {
        CGFloat travel = MIN(0, translation.y);
        task.center = CGPointMake(self.draggedBaseCenter.x, self.draggedBaseCenter.y + travel);
        placement.shadow.center = task.center;
        // 卡片往上走会盖住自己的标签（标签在卡片图层下面）。
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        self.draggedPlacement = nil;
        BOOL remove = gesture.state == UIGestureRecognizerStateEnded &&
            (translation.y < -100 || [gesture velocityInView:self].y < -800);
        if (remove) {
            [UIView animateWithDuration:0.22 animations:^{
                task.center = CGPointMake(task.center.x, task.center.y - 140);
                task.alpha = 0;
                placement.shadow.alpha = 0;
                placement.label.alpha = 0;
            } completion:^(BOOL finished) {
                if (self.onCloseTask && self.onCloseTask(task)) return;
                task.alpha = 1;
                placement.shadow.alpha = 1;
                [self layoutCards];
            }];
            return;
        }
        [UIView animateWithDuration:0.25 animations:^{
            task.center = self.draggedBaseCenter;
            placement.shadow.center = self.draggedBaseCenter;
        }];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    return YES;
}

- (void)dealloc {
    [self teardownPlacements];
}

@end
