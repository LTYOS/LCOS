#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import <QuartzCore/QuartzCore.h>
#import <math.h>

CGFloat const LCOSSwitcherCardScale = 0.681;
static const CGFloat kLCOSCardPitchFactor = 0.93;
static const CGFloat kLCOSCardCenterY = 0.49;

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
        // 视频里标签悬在卡片上方：30pt 图标 + 17pt 半粗名称，没有底色胶囊。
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
        // 标签直接压在模糊背景上，加一点阴影保证浅色壁纸下也看得清。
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
    self.frame = CGRectMake(4, -42, MAX(60, cardWidth - 8), 30);
    self.iconView.frame = CGRectMake(0, 0, 30, 30);
    CGFloat textX = self.iconView.image ? 40 : 0;
    self.nameLabel.frame = CGRectMake(textX, 2, MAX(20, cardWidth - 8 - textX), 24);
}
@end

#pragma mark - 一张卡片

@interface LCOSCardEntry : NSObject
@property (nonatomic, weak) UIView *task;
@property (nonatomic, strong) UIView *cardView;
@property (nonatomic, strong) LCOSCardBadge *label;
@property (nonatomic, assign) BOOL wasHidden;
@property (nonatomic, assign) CGFloat wasAlpha;
@property (nonatomic, assign) BOOL wasInteractive;
@end

@implementation LCOSCardEntry
@end

#pragma mark -

@interface LCOSBackgroundView () <UIGestureRecognizerDelegate, UIScrollViewDelegate>
@property (nonatomic, strong) UIView *cardCanvas;
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, copy) NSArray<UIView *> *taskViews;
@property (nonatomic, strong) NSMutableArray<LCOSCardEntry *> *entries;
@property (nonatomic, assign) NSUInteger focusIndex;
@property (nonatomic, assign) NSUInteger maxVisible;
@property (nonatomic, assign) CGFloat deckOffset;
@property (nonatomic, assign) CGFloat deckStartOffset;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, assign) BOOL dragAxisUndecided;
@property (nonatomic, assign) CGFloat stride;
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
        self.scrollView.delegate = self;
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
- (CGFloat)pitch { return [self cardWidth] * kLCOSCardPitchFactor; }
// 卡片是等比例缩小的截图，视觉圆角也要跟着缩：60 × 0.681 ≈ 41。
- (CGFloat)cardRadius { return [LCOSLayout value:@"sheetRadius"] * LCOSSwitcherCardScale; }

- (LCOSCardEntry *)entryForTask:(UIView *)task {
    if (!task) return nil;
    for (LCOSCardEntry *entry in self.entries) {
        if (entry.task == task) return entry;
    }
    return nil;
}

- (UIView *)snapshotForTask:(UIView *)task {
    UIView *snapshot = [task snapshotViewAfterScreenUpdates:NO];
    if (snapshot) return snapshot;
    // 冷启动首帧可能还没有可截取的图层：退回位图绘制。
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:task.bounds.size];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [task drawViewHierarchyInRect:task.bounds afterScreenUpdates:NO];
    }];
    if (!image) return nil;
    UIImageView *imageView = [[UIImageView alloc] initWithImage:image];
    imageView.contentMode = UIViewContentModeScaleToFill;
    return imageView;
}

- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews {
    NSMutableArray<UIView *> *validTasks = [NSMutableArray array];
    for (UIView *task in taskViews) {
        if ([task isKindOfClass:UIView.class] && task.superview && task.bounds.size.width >= 1 && task.bounds.size.height >= 1) [validTasks addObject:task];
    }
    [self teardownEntries];
    self.taskViews = [validTasks copy];
    self.deckOffset = 0;
    self.deckDragging = NO;
    // 桌面进入：3 张，焦点是最新的一张；应用进入：4 张，焦点是上一个应用。
    self.maxVisible = self.desktopEntry ? 3 : 4;
    if (self.desktopEntry) {
        self.focusIndex = self.taskViews.count > 0 ? self.taskViews.count - 1 : 0;
    } else {
        self.focusIndex = self.taskViews.count > 1 ? self.taskViews.count - 2 : 0;
    }
    for (UIView *task in self.taskViews) {
        LCOSCardEntry *entry = [[LCOSCardEntry alloc] init];
        entry.task = task;
        entry.wasHidden = task.hidden;
        entry.wasAlpha = task.alpha;
        entry.wasInteractive = task.userInteractionEnabled;
        UIView *snapshot = [self snapshotForTask:task];
        UIView *card = [[UIView alloc] initWithFrame:CGRectZero];
        card.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1];
        card.layer.cornerCurve = kCACornerCurveContinuous;
        card.layer.masksToBounds = YES;
        card.layer.cornerRadius = [self cardRadius];
        card.layer.shadowColor = UIColor.blackColor.CGColor;
        card.layer.shadowOpacity = 0.32;
        card.layer.shadowRadius = 22;
        card.layer.shadowOffset = CGSizeMake(0, 14);
        card.userInteractionEnabled = NO;
        if (snapshot) {
            snapshot.frame = card.bounds;
            snapshot.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [card addSubview:snapshot];
        }
        [self.scrollView addSubview:card];
        entry.cardView = card;
        [self.entries addObject:entry];
        // 后台里应用不再绘制：截图盖在上面，真实视图隐藏。
        task.hidden = YES;
        [self attachBadgeForEntry:entry];
    }
    self.emptyLabel.hidden = self.taskViews.count > 0;
    [self setNeedsLayout];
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
    badge.layer.zPosition = 60;
    [self.scrollView addSubview:badge];
    entry.label = badge;
}

- (CGFloat)deltaForIndex:(NSUInteger)index {
    return (CGFloat)index - (CGFloat)self.focusIndex - self.deckOffset;
}

- (CGRect)frameForDelta:(CGFloat)delta {
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    CGFloat w = [self cardWidth];
    CGFloat h = w * (height / MAX(1.0, width));
    CGFloat cx = width / 2.0 + delta * [self pitch];
    CGFloat cy = height * kLCOSCardCenterY;
    return CGRectMake(cx - w / 2, cy - h / 2, w, h);
}

// 焦点卡压住左右邻居；越往外层级越低。
- (NSInteger)zForDelta:(CGFloat)delta {
    NSInteger step = (NSInteger)lround(delta);
    if (step < 0) return 30 + MAX(step, -8);
    if (step > 0) return 30 - 10 * MIN(step, 4);
    return 30;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.presentingTask) return;
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    if (width < 1 || height < 1) return;
    self.blurView.frame = self.bounds;
    self.dimView.frame = self.bounds;
    self.cardCanvas.frame = self.bounds;
    self.scrollView.frame = self.bounds;
    self.scrollView.contentSize = self.bounds.size;
    self.scrollView.contentInset = UIEdgeInsetsZero;
    self.emptyLabel.frame = CGRectMake(24, (height - 30) / 2, width - 48, 30);
    self.stride = [self pitch];
    CGFloat cardRadius = [self cardRadius];
    for (NSUInteger index = 0; index < self.entries.count; index++) {
        LCOSCardEntry *entry = self.entries[index];
        CGFloat delta = [self deltaForIndex:index];
        CGFloat limit = -(CGFloat)(self.maxVisible > 0 ? self.maxVisible - 1 : 0);
        if (delta < limit) delta = limit;
        CGRect frame = [self frameForDelta:delta];
        if (CGRectIsEmpty(frame)) continue;
        entry.cardView.frame = frame;
        entry.cardView.layer.cornerRadius = cardRadius;
        entry.cardView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:entry.cardView.bounds cornerRadius:cardRadius].CGPath;
        entry.cardView.layer.zPosition = (CGFloat)[self zForDelta:delta];
        LCOSCardBadge *label = entry.label;
        if (label) {
            [label layoutInCardWidth:frame.size.width];
            label.frame = CGRectMake(frame.origin.x + 4, frame.origin.y - 42, label.frame.size.width, 30);
            CGFloat visible = MIN(CGRectGetMaxX(frame), width) - MAX(CGRectGetMinX(frame), 0);
            label.alpha = (visible >= 80.0 && self.transitionProgress > 0) ? 1.0 : 0.0;
        }
    }
}

- (void)setTransitionProgress:(CGFloat)progress {
    _transitionProgress = MAX(0, MIN(1, progress));
    // 卡片是截图，不跟着淡入；只让上方的标签淡入。卡片上方不再压暗。
    self.dimView.alpha = 0;
    self.emptyLabel.alpha = _transitionProgress;
    if (_transitionProgress > 0) [self layoutSubviews];
}

- (void)setBackdropActive:(BOOL)active {
    self.blurView.effect = active ? [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark] : nil;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView { [self layoutSubviews]; }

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
    self.deckOffset = 0;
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
    [self layoutIfNeeded];
    [self setNeedsLayout];
}

- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius {
    LCOSCardEntry *entry = [self entryForTask:task];
    if (!entry || CGRectIsEmpty(rect)) return;
    CGRect target = entry.cardView.frame;
    if (CGRectIsEmpty(target)) return;
    [entry.cardView.layer removeAllAnimations];
    entry.cardView.frame = rect;
    entry.cardView.layer.cornerRadius = radius;
    [UIView animateWithDuration:0.26 delay:0
                         options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState
                      animations:^{
        entry.cardView.frame = target;
        entry.cardView.layer.cornerRadius = [self cardRadius];
    } completion:^(BOOL finished) {
        entry.cardView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:entry.cardView.bounds cornerRadius:[self cardRadius]].CGPath;
    }];
}

- (void)animateDeckEntryFromLeft {
    if (self.entries.count == 0) return;
    // deckOffset 为正 = 整排向右偏移；从 +1 回到 0 就是从左侧滑入。
    self.deckOffset = 1.0;
    [self layoutSubviews];
    [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.deckOffset = 0;
        [self layoutSubviews];
    } completion:nil];
}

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

- (void)spreadCardsAroundEntry:(LCOSCardEntry *)entry {
    CGRect tapped = entry.cardView.frame;
    if (CGRectIsEmpty(tapped)) return;
    CGFloat tappedX = CGRectGetMidX(tapped);
    for (LCOSCardEntry *other in self.entries) {
        if (other == entry) continue;
        CGFloat direction = CGRectGetMidX(other.cardView.frame) >= tappedX ? 1.0 : -1.0;
        [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            other.cardView.center = CGPointMake(other.cardView.center.x + direction * 20.0, other.cardView.center.y);
            if (other.label) other.label.center = CGPointMake(other.label.center.x + direction * 20.0, other.label.center.y);
        } completion:nil];
    }
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if ([self rejectsSettlingInput]) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    CGPoint location = [gesture locationInView:self.scrollView];
    LCOSCardEntry *entry = [self entryAtPoint:location];
    if (entry) {
        if (!self.onActivateTask || !self.onActivateTask(entry.task)) return;
        [self prepareForTaskActivation];
        [self spreadCardsAroundEntry:entry];
        entry.cardView.layer.zPosition = 100;
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            entry.cardView.frame = self.bounds;
            entry.cardView.layer.cornerRadius = 0;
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

#pragma mark - 拖动

- (CGFloat)clampDeckOffset:(CGFloat)offset {
    if (offset > 1.0) return 1.0 + (offset - 1.0) * 0.35;
    if (offset < -1.0) return -1.0 + (offset + 1.0) * 0.35;
    return offset;
}

- (void)settleDeck {
    NSInteger count = (NSInteger)self.entries.count;
    if (count <= 0) { self.deckOffset = 0; return; }
    NSInteger target = (NSInteger)llround((CGFloat)self.focusIndex + self.deckOffset);
    target = MAX(0, MIN(count - 1, target));
    CGFloat targetOffset = (CGFloat)target - (CGFloat)self.focusIndex;
    BOOL changed = target != (NSInteger)self.focusIndex;
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.45 delay:0
         usingSpringWithDamping:0.86 initialSpringVelocity:0.0
                         options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{
        self.deckOffset = targetOffset;
        [self layoutSubviews];
    } completion:^(BOOL finished) {
        LCOSBackgroundView *strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.focusIndex = (NSUInteger)target;
        strongSelf.deckOffset = 0;
        [strongSelf setNeedsLayout];
        [strongSelf layoutIfNeeded];
        if (changed) {
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"LCOS Switcher: card focus=%ld count=%ld", (long)target, (long)count]];
        }
    }];
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    if ([self rejectsSettlingInput]) return;
    CGPoint translation = [gesture translationInView:self];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        // Began 时 velocityInView 经常还是 0，用它判定方向会把每一次上滑关闭
        // 都当成横向翻卡；方向留到第一段位移再定。
        self.dragAxisUndecided = YES;
        self.deckDragging = NO;
        self.draggedEntry = nil;
        self.deckStartOffset = self.deckOffset;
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
        } else {
            self.deckStartOffset = self.deckOffset;
        }
    }
    if (self.deckDragging) {
        if (gesture.state == UIGestureRecognizerStateChanged) {
            CGFloat offset = self.deckStartOffset - translation.x / MAX(1.0, self.stride);
            self.deckOffset = [self clampDeckOffset:offset];
            [self layoutSubviews];
        } else {
            self.deckDragging = NO;
            [self settleDeck];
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
                [self layoutSubviews];
            }];
            return;
        }
        [UIView animateWithDuration:0.25 animations:^{
            entry.cardView.alpha = 1;
            entry.label.alpha = 1;
            [self layoutSubviews];
        }];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    // 方向由第一段位移决定（见 handlePan）。后台页没有别的竞争手势，放行即可。
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch { return YES; }

- (void)dealloc {
    [self teardownEntries];
}

@end
