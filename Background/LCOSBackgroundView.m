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
static const CGFloat kLCOSLabelGap = 42.0;   // 30pt 标签 + 12pt 间距
static const CGFloat kLCOSLabelMinVisible = 80.0;

#pragma mark - 离场画面缓存

// 每个任务离开前台时留一张画面；后台页只读这张图，不去截被隐藏的视图。
static NSMapTable<UIView *, UIImage *> *LCOSCardSnapshotCache(void) {
    static NSMapTable<UIView *, UIImage *> *cache = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMapTable weakToStrongObjectsMapTable];
    });
    return cache;
}

#pragma mark - 卡片上方的图标与名称

@interface LCOSCardBadge : UIView
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *nameLabel;
- (void)applyName:(NSString *)name icon:(UIImage *)icon;
- (void)layoutInCardWidth:(CGFloat)cardWidth;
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

- (void)layoutInCardWidth:(CGFloat)cardWidth {
    self.frame = CGRectMake(4, -kLCOSLabelGap, MAX(60, cardWidth - 8), 30);
    self.iconView.frame = CGRectMake(0, 0, 30, 30);
    CGFloat textX = self.iconView.image ? 40 : 0;
    self.nameLabel.frame = CGRectMake(textX, 2, MAX(20, cardWidth - 8 - textX), 24);
}
@end

#pragma mark - 一张卡片

@interface LCOSCardEntry : NSObject
@property (nonatomic, weak) UIView *task;
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) UIView *previewView;
@property (nonatomic, strong) LCOSCardBadge *label;
@property (nonatomic, assign) BOOL wasHidden;
@property (nonatomic, assign) CGFloat wasAlpha;
@property (nonatomic, assign) BOOL wasInteractive;
@end

@implementation LCOSCardEntry
@end

#pragma mark -

@interface LCOSBackgroundView () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIView *cardCanvas;
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, copy) NSArray<UIView *> *taskViews;
@property (nonatomic, strong) NSMutableArray<LCOSCardEntry *> *entries;
@property (nonatomic, assign) NSUInteger focusIndex;
@property (nonatomic, assign) CGFloat deckShiftX;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, assign) BOOL dragAxisUndecided;
@property (nonatomic, assign) CGFloat transitionProgress;
@property (nonatomic, assign) BOOL presentingTask;
@property (nonatomic, weak) LCOSCardEntry *draggedEntry;
@property (nonatomic, assign) CGPoint draggedBaseCenter;
/// 收尾窗口只记一次日志，避免拖动时刷屏。
@property (nonatomic, assign) BOOL settlingLogged;
@end

@implementation LCOSBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.taskViews = @[];
        self.entries = [NSMutableArray array];
        self.blurView = [[UIVisualEffectView alloc] initWithEffect:nil];
        [self addSubview:self.blurView];
        self.dimView = [[UIView alloc] init];
        self.dimView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.18];
        self.dimView.alpha = 0;
        [self addSubview:self.dimView];
        self.cardCanvas = [[UIView alloc] init];
        self.cardCanvas.backgroundColor = UIColor.clearColor;
        self.cardCanvas.clipsToBounds = NO;
        [self addSubview:self.cardCanvas];
        // 卡片和标签都放在这一层里；坐标就是后台页自己的坐标。
        self.scrollView = [[UIScrollView alloc] init];
        self.scrollView.backgroundColor = UIColor.clearColor;
        self.scrollView.clipsToBounds = NO;
        self.scrollView.scrollEnabled = NO;
        self.scrollView.showsHorizontalScrollIndicator = NO;
        self.scrollView.showsVerticalScrollIndicator = NO;
        [self.cardCanvas addSubview:self.scrollView];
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

- (NSUInteger)placementCount { return self.entries.count; }
- (NSUInteger)cardCount { return self.entries.count; }

- (CGFloat)cardWidth { return self.bounds.size.width * LCOSSwitcherCardScale; }
- (CGFloat)cardHeight {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    return [self cardWidth] * (height / MAX(1.0, width));
}
// 卡片是等比例缩小的截图，视觉圆角也跟着缩：60 × 0.681 ≈ 41。
- (CGFloat)cardRadius { return [LCOSLayout value:@"sheetRadius"] * LCOSSwitcherCardScale; }

#pragma mark - 画面缓存

+ (void)captureSnapshotForTask:(UIView *)taskView {
    if (![taskView isKindOfClass:UIView.class]) return;
    if (taskView.bounds.size.width < 1 || taskView.bounds.size.height < 1) return;
    if (taskView.hidden || taskView.alpha < 0.01) return;
    UIImage *image = nil;
    @try {
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
        // 卡片最宽 300pt，1x 足够；4 张约 7MB，关闭后台即释放。
        format.scale = 1.0;
        format.opaque = YES;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:taskView.bounds.size format:format];
        image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [taskView drawViewHierarchyInRect:taskView.bounds afterScreenUpdates:NO];
        }];
    } @catch (NSException *exception) {
        image = nil;
    }
    if (image) [LCOSCardSnapshotCache() setObject:image forKey:taskView];
}

- (UIView *)previewForTask:(UIView *)task {
    UIImage *image = [LCOSCardSnapshotCache() objectForKey:task];
    if (!image && !task.hidden && task.alpha > 0.01) {
        [LCOSBackgroundView captureSnapshotForTask:task];
        image = [LCOSCardSnapshotCache() objectForKey:task];
    }
    if (!image) return nil;
    UIImageView *imageView = [[UIImageView alloc] initWithImage:image];
    imageView.contentMode = UIViewContentModeScaleToFill;
    imageView.userInteractionEnabled = NO;
    return imageView;
}

- (UIView *)placeholderForEntry:(LCOSCardEntry *)entry {
    UIView *holder = [[UIView alloc] initWithFrame:CGRectZero];
    holder.backgroundColor = UIColor.clearColor;
    holder.userInteractionEnabled = NO;
    NSDictionary *info = nil;
    if (self.taskInfoProvider) {
        @try { info = self.taskInfoProvider(entry.task); } @catch (NSException *exception) { info = nil; }
    }
    UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
    if (!icon) icon = [UIImage systemImageNamed:@"app.fill"];
    CGFloat side = [self cardWidth] * 0.30;
    UIImageView *iconView = [[UIImageView alloc] initWithImage:icon];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.frame = CGRectMake(([self cardWidth] - side) / 2.0, ([self cardHeight] - side) / 2.0, side, side);
    iconView.layer.cornerRadius = side * 0.225;
    iconView.layer.cornerCurve = kCACornerCurveContinuous;
    iconView.clipsToBounds = YES;
    iconView.tintColor = [UIColor colorWithWhite:1 alpha:0.6];
    [holder addSubview:iconView];
    return holder;
}

#pragma mark - 卡片装配

- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews {
    NSMutableArray<UIView *> *validTasks = [NSMutableArray array];
    for (UIView *task in taskViews) {
        if ([task isKindOfClass:UIView.class] && task.superview) [validTasks addObject:task];
    }
    [self teardownEntries];
    self.taskViews = [validTasks copy];
    self.deckShiftX = 0;
    self.deckDragging = NO;
    // 桌面进入：焦点是最新的一张；应用进入：焦点是上一个应用，当前应用在 +1 槽。
    if (self.desktopEntry) {
        self.focusIndex = self.taskViews.count > 0 ? self.taskViews.count - 1 : 0;
    } else {
        self.focusIndex = self.taskViews.count > 1 ? self.taskViews.count - 2 : 0;
    }
    CGFloat cardRadius = [self cardRadius];
    for (UIView *task in self.taskViews) {
        LCOSCardEntry *entry = [[LCOSCardEntry alloc] init];
        entry.task = task;
        entry.wasHidden = task.hidden;
        entry.wasAlpha = task.alpha;
        entry.wasInteractive = task.userInteractionEnabled;
        UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
        card.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1];
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.layer.masksToBounds = YES;
        card.layer.cornerRadius = cardRadius;
        card.layer.shadowColor = UIColor.blackColor.CGColor;
        card.layer.shadowOpacity = 0.32;
        card.layer.shadowRadius = 22;
        card.layer.shadowOffset = CGSizeMake(0, 14);
        card.userInteractionEnabled = NO;
        UIView *preview = [self previewForTask:task];
        if (!preview) preview = [self placeholderForEntry:entry];
        preview.frame = CGRectMake(0, 0, [self cardWidth], [self cardHeight]);
        [card addSubview:preview];
        entry.previewView = preview;
        [self.scrollView addSubview:card];
        entry.cardView = card;
        [self.entries addObject:entry];
        // 后台里应用不再绘制：截图盖在上面，真实视图隐藏。
        task.hidden = YES;
        [self attachBadgeForEntry:entry];
    }
    self.emptyLabel.hidden = self.taskViews.count > 0;
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)attachBadgeForEntry:(LCOSCardEntry *)entry {
    if (!self.taskInfoProvider || !entry) return;
    NSDictionary *info = nil;
    @try {
        info = self.taskInfoProvider(entry.task);
    } @catch (NSException *exception) {
        info = nil;
    }
    if (![info isKindOfClass:NSDictionary.class]) return;
    NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
    UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
    if (!name.length && !icon) return;
    LCOSCardBadge *badge = [[LCOSCardBadge alloc] initWithFrame:CGRectZero];
    [badge applyName:name icon:icon];
    [self.scrollView addSubview:badge];
    entry.label = badge;
}

#pragma mark - 折叠槽位

// 槽位只跟"相对焦点的序号"有关：-2 贴左边、-1 露出一条、0 居中偏右、+1 大半个在屏幕外。
- (CGFloat)slotXForDelta:(NSInteger)delta {
    CGFloat width = self.bounds.size.width;
    if (delta <= -3) return -width;                    // 完全滑出左边
    if (delta >= 2) return width * 2.0;                // 完全滑出右边
    return kLCOSSlotRatios[delta + 2] * width;
}

- (CGFloat)visibleWidthForFrame:(CGRect)frame delta:(NSInteger)delta {
    CGFloat width = self.bounds.size.width;
    CGFloat left = MAX(CGRectGetMinX(frame), 0);
    CGFloat right = width;
    if (delta < 1) right = MIN(right, [self slotXForDelta:delta + 1] + self.deckShiftX);
    if (delta <= -3) right = MIN(right, 0);
    return MAX(0, right - left);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutChrome];
    if (self.presentingTask) return;
    [self layoutCards];
}

- (void)layoutChrome {
    self.blurView.frame = self.bounds;
    self.dimView.frame = self.bounds;
    self.cardCanvas.frame = self.bounds;
    self.scrollView.frame = self.bounds;
    self.scrollView.contentSize = self.bounds.size;
    self.scrollView.contentInset = UIEdgeInsetsZero;
    CGFloat height = self.bounds.size.height;
    self.emptyLabel.frame = CGRectMake(24, (height - 30) / 2, self.bounds.size.width - 48, 30);
}

- (void)layoutCards {
    CGFloat width = self.bounds.size.width;
    if (width < 1 || self.bounds.size.height < 1) return;
    CGFloat cardRadius = [self cardRadius];
    CGFloat cardWidth = [self cardWidth];
    CGFloat cardHeight = [self cardHeight];
    CGFloat cy = self.bounds.size.height * kLCOSCardCenterY;
    for (NSUInteger index = 0; index < self.entries.count; index++) {
        LCOSCardEntry *entry = self.entries[index];
        NSInteger delta = (NSInteger)index - (NSInteger)self.focusIndex;
        CGFloat x = 0;
        if (self.entries.count == 1) {
            // 只有一张卡时没有可观的对折，直接摆正。
            x = (width - cardWidth) / 2.0;
        } else {
            x = [self slotXForDelta:delta];
        }
        x += self.deckShiftX;
        CGRect frame = CGRectMake(x, cy - cardHeight / 2.0, cardWidth, cardHeight);
        entry.cardView.frame = frame;
        entry.cardView.layer.cornerRadius = cardRadius;
        entry.cardView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:entry.cardView.bounds cornerRadius:cardRadius].CGPath;
        entry.cardView.layer.zPosition = 30 + (CGFloat)delta;
        entry.previewView.frame = CGRectMake(0, 0, cardWidth, cardHeight);
        LCOSCardBadge *label = entry.label;
        if (label) {
            [label layoutInCardWidth:cardWidth];
            label.frame = CGRectMake(frame.origin.x + 4, frame.origin.y - kLCOSLabelGap, label.frame.size.width, 30);
            label.layer.zPosition = 30 + (CGFloat)delta + 0.5;
            CGFloat visible = [self visibleWidthForFrame:frame delta:delta];
            label.alpha = (visible >= kLCOSLabelMinVisible && self.transitionProgress > 0) ? 1.0 : 0.0;
        }
    }
}

- (void)setTransitionProgress:(CGFloat)progress {
    _transitionProgress = MAX(0, MIN(1, progress));
    // 卡片是截图，不跟着淡入；只让上方的标签淡入。卡片上方不再压暗。
    self.dimView.alpha = 0;
    self.emptyLabel.alpha = _transitionProgress;
    [self layoutCards];
}

- (void)setBackdropActive:(BOOL)active {
    self.blurView.effect = active ? [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark] : nil;
}

- (void)refreshCardBadges {
    for (LCOSCardEntry *entry in self.entries) {
        [entry.label removeFromSuperview];
        entry.label = nil;
    }
    for (LCOSCardEntry *entry in self.entries) [self attachBadgeForEntry:entry];
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)teardownEntries {
    for (LCOSCardEntry *entry in self.entries) {
        [entry.cardView removeFromSuperview];
        [entry.label removeFromSuperview];
        UIView *task = entry.task;
        if (task) {
            task.hidden = entry.wasHidden;
            task.alpha = entry.wasAlpha;
            task.userInteractionEnabled = entry.wasInteractive;
        }
    }
    [self.entries removeAllObjects];
}

- (void)restoreTaskGeometry {
    [self.layer removeAllAnimations];
    [self teardownEntries];
    self.draggedEntry = nil;
    self.deckDragging = NO;
    self.deckShiftX = 0;
}

- (void)prepareForTaskActivation {
    self.presentingTask = YES;
    [self.layer removeAllAnimations];
    [self.scrollView.layer removeAllAnimations];
}

- (void)removeTaskFromCards:(UIView *)task {
    LCOSCardEntry *entry = [self entryForTask:task];
    if (!entry) return;
    NSMutableArray<UIView *> *tasks = [self.taskViews mutableCopy];
    [tasks removeObjectIdenticalTo:task];
    [self teardownEntries];
    self.taskViews = @[];
    [self setLiveTaskViews:tasks];
}

- (LCOSCardEntry *)entryForTask:(UIView *)task {
    if (!task) return nil;
    for (LCOSCardEntry *entry in self.entries) {
        if (entry.task == task) return entry;
    }
    return nil;
}

#pragma mark - 进场

- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius {
    LCOSCardEntry *entry = [self entryForTask:task];
    if (!entry || CGRectIsEmpty(rect)) return;
    [self layoutCards];
    CGRect resting = entry.cardView.frame;
    if (CGRectIsEmpty(resting)) return;
    CGFloat scale = rect.size.width / MAX(1.0, resting.size.width);
    scale = MAX(0.5, MIN(2.0, scale));
    [entry.cardView.layer removeAllAnimations];
    entry.cardView.transform = CGAffineTransformMakeScale(scale, scale);
    entry.cardView.center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
    entry.cardView.layer.zPosition = 99;
    entry.cardView.layer.cornerRadius = [self cardRadius] / MAX(0.5, scale);
    // 进场这一下标签先不出现：它钉在落位点，卡片还在滑，等落位再一起亮。
    entry.label.alpha = 0;
    [UIView animateWithDuration:0.26 delay:0
                         options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                      animations:^{
        entry.cardView.transform = CGAffineTransformIdentity;
        entry.cardView.center = CGPointMake(CGRectGetMidX(resting), CGRectGetMidY(resting));
        entry.cardView.layer.cornerRadius = [self cardRadius];
    } completion:^(BOOL finished) {
        [self layoutCards];
    }];
}

- (void)animateDeckEntryFromLeft {
    if (self.entries.count == 0) return;
    // 整排先压到屏幕左侧，再滑回槽位。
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

- (LCOSCardEntry *)entryAtPoint:(CGPoint)point {
    LCOSCardEntry *hit = nil;
    NSInteger best = NSIntegerMin;
    for (LCOSCardEntry *entry in self.entries) {
        CGRect frame = entry.cardView.frame;
        if (CGRectIsEmpty(frame) || !CGRectContainsPoint(frame, point)) continue;
        NSInteger z = (NSInteger)entry.cardView.layer.zPosition;
        if (z >= best) { best = z; hit = entry; }
    }
    return hit;
}

- (CGRect)activationRectForTask:(UIView *)task {
    CGRect rect = CGRectZero;
    if (self.returnRectProvider) {
        @try { rect = self.returnRectProvider(task); } @catch (NSException *exception) { rect = CGRectZero; }
    }
    if (CGRectIsEmpty(rect)) rect = self.bounds;
    return rect;
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if ([self rejectsSettlingInput]) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    CGPoint location = [gesture locationInView:self.scrollView];
    LCOSCardEntry *entry = [self entryAtPoint:location];
    if (entry) {
        if (!self.onActivateTask || !self.onActivateTask(entry.task)) return;
        [self prepareForTaskActivation];
        CGRect target = [self activationRectForTask:entry.task];
        CGFloat scale = target.size.width / MAX(1.0, entry.cardView.bounds.size.width);
        scale = MAX(0.5, MIN(2.0, scale));
        CGPoint center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Switcher: activate task rect=%@ scale=%.2f", NSStringFromCGRect(target), scale]];
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            entry.cardView.transform = CGAffineTransformMakeScale(scale, scale);
            entry.cardView.center = center;
            entry.cardView.layer.cornerRadius = 0;
            entry.cardView.layer.zPosition = 100;
            for (LCOSCardEntry *other in self.entries) {
                if (other == entry) continue;
                other.cardView.alpha = 0;
                other.label.alpha = 0;
            }
        } completion:^(BOOL finished) {
            [self restoreTaskGeometry];
            [self removeFromSuperview];
            self.presentingTask = NO;
            if (self.onTaskPresented) self.onTaskPresented(entry.task);
        }];
        return;
    }
    if (self.onHome) self.onHome();
}

#pragma mark - 折叠拖动

- (void)settleDeckWithTranslation:(CGPoint)translation velocity:(CGPoint)velocity {
    NSInteger count = (NSInteger)self.entries.count;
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
        // Began 时 velocityInView 经常还是 0，方向留到第一段位移再定。
        self.dragAxisUndecided = YES;
        self.deckDragging = NO;
        self.draggedEntry = nil;
        return;
    }
    if (self.dragAxisUndecided) {
        if (fabs(translation.x) < 4.0 && fabs(translation.y) < 4.0) return;
        self.dragAxisUndecided = NO;
        self.deckDragging = fabs(translation.x) > fabs(translation.y);
        if (!self.deckDragging) {
            LCOSCardEntry *entry = [self entryAtPoint:[gesture locationInView:self.scrollView]];
            if (!entry) return;
            self.draggedEntry = entry;
            self.draggedBaseCenter = entry.cardView.center;
        }
    }
    if (self.deckDragging) {
        if (gesture.state == UIGestureRecognizerStateChanged) {
            CGFloat dx = translation.x;
            BOOL canForward = (NSInteger)self.focusIndex + 1 < (NSInteger)self.entries.count;
            BOOL canBack = self.focusIndex > 0;
            if ((dx < 0 && !canForward) || (dx > 0 && !canBack)) dx *= 0.25;
            self.deckShiftX = dx;
            [self layoutCards];
        } else {
            [self settleDeckWithTranslation:translation velocity:[gesture velocityInView:self]];
        }
        return;
    }
    LCOSCardEntry *entry = self.draggedEntry;
    if (!entry) return;
    if (gesture.state == UIGestureRecognizerStateChanged) {
        CGFloat travel = MIN(0, translation.y);
        entry.cardView.center = CGPointMake(self.draggedBaseCenter.x, self.draggedBaseCenter.y + travel);
        entry.cardView.alpha = MAX(0.35, 1.0 + travel / 400.0);
        entry.label.alpha = entry.cardView.alpha;
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        self.draggedEntry = nil;
        BOOL remove = gesture.state == UIGestureRecognizerStateEnded &&
            (translation.y < -100 || [gesture velocityInView:self].y < -800);
        if (remove) {
            [UIView animateWithDuration:0.22 animations:^{
                entry.cardView.center = CGPointMake(entry.cardView.center.x, entry.cardView.center.y - 140);
                entry.cardView.alpha = 0;
                entry.label.alpha = 0;
            } completion:^(BOOL finished) {
                if (self.onCloseTask && self.onCloseTask(entry.task)) return;
                entry.cardView.alpha = 1;
                entry.label.alpha = 1;
                [self layoutCards];
            }];
            return;
        }
        [UIView animateWithDuration:0.25 animations:^{
            entry.cardView.alpha = 1;
            entry.label.alpha = 1;
            [self layoutCards];
        }];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    // 同一根手指的收尾输入由 rejectsSettlingInput 拒掉，这里放行。
    return YES;
}

- (void)dealloc {
    [self teardownEntries];
}

@end
