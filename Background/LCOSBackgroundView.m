#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

#pragma mark - 一次布局的状态

@interface LCOSTaskPlacement : NSObject
@property (nonatomic, weak) UIView *task;
@property (nonatomic, strong) UIView *parent;
@property (nonatomic, strong) UIView *shadow;
@property (nonatomic, strong) NSArray<NSLayoutConstraint *> *externalConstraints;
@property (nonatomic, assign) CGPoint center;
@property (nonatomic, assign) CGRect originalFrame;
@property (nonatomic, assign) CGAffineTransform transform;
@property (nonatomic, assign) CGFloat alpha;
@property (nonatomic, assign) CGFloat radius;
@property (nonatomic, assign) CGFloat depth;
@property (nonatomic, assign) BOOL hidden;
@property (nonatomic, assign) BOOL interaction;
@property (nonatomic, assign) BOOL clips;
@property (nonatomic, copy) CALayerCornerCurve cornerCurve;
- (instancetype)initWithTask:(UIView *)task;
- (void)restore;
@end

@implementation LCOSTaskPlacement
- (instancetype)initWithTask:(UIView *)task {
    self = [super init];
    if (self) {
        _task = task;
        _parent = task.superview;
        _center = task.center;
        _originalFrame = task.frame;
        _transform = task.transform;
        _alpha = task.alpha;
        _radius = task.layer.cornerRadius;
        _depth = task.layer.zPosition;
        _hidden = task.hidden;
        _interaction = task.userInteractionEnabled;
        _clips = task.clipsToBounds;
        _cornerCurve = task.layer.cornerCurve;
        NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray array];
        for (UIView *ancestor = _parent; ancestor; ancestor = ancestor.superview) {
            for (NSLayoutConstraint *constraint in ancestor.constraints) {
                if (constraint.firstItem == task || constraint.secondItem == task) [constraints addObject:constraint];
            }
        }
        _externalConstraints = [constraints copy];
        [NSLayoutConstraint deactivateConstraints:_externalConstraints];
        _shadow = [[UIView alloc] initWithFrame:task.bounds];
        _shadow.userInteractionEnabled = NO;
        _shadow.layer.shadowColor = UIColor.blackColor.CGColor;
        _shadow.layer.shadowOpacity = 0.30;
        _shadow.layer.shadowRadius = 18;
        _shadow.layer.shadowOffset = CGSizeMake(0, 10);
        [_parent insertSubview:_shadow belowSubview:task];
        task.hidden = NO;
        task.alpha = 1;
        task.userInteractionEnabled = NO;
    }
    return self;
}

- (void)restore {
    UIView *task = self.task;
    [self.shadow removeFromSuperview];
    if (!task) return;
    // Restore untransformed frame first so a previous card scale cannot become
    // the next presentation's geometry baseline.
    task.transform = CGAffineTransformIdentity;
    task.frame = self.originalFrame;
    task.transform = self.transform;
    task.center = self.center;
    task.alpha = self.alpha;
    task.hidden = self.hidden;
    task.userInteractionEnabled = self.interaction;
    task.clipsToBounds = self.clips;
    task.layer.cornerCurve = self.cornerCurve;
    task.layer.cornerRadius = self.radius;
    task.layer.zPosition = self.depth;
    [NSLayoutConstraint activateConstraints:self.externalConstraints];
}
@end

#pragma mark - 卡片左上角的图标与名称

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
        self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.34];
        self.layer.cornerRadius = 14;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO;
        _iconView = [[UIImageView alloc] initWithFrame:CGRectZero];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.clipsToBounds = YES;
        _iconView.layer.cornerRadius = 5.5;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
        [self addSubview:_iconView];
        _nameLabel = [[UILabel alloc] initWithFrame:CGRectZero];
        _nameLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        _nameLabel.textColor = UIColor.whiteColor;
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_nameLabel];
    }
    return self;
}

- (void)applyName:(NSString *)name icon:(UIImage *)icon {
    self.nameLabel.text = name;
    self.iconView.image = icon;
}

- (void)layoutInCardWidth:(CGFloat)cardWidth {
    CGFloat height = 28;
    CGFloat nameWidth = self.nameLabel.text.length ? ceil([self.nameLabel sizeThatFits:CGSizeMake(240, height)].width) : 0;
    CGFloat iconWidth = self.iconView.image ? 22 : 0;
    CGFloat content = 6 + iconWidth + (iconWidth > 0 && nameWidth > 0 ? 6 : 0) + nameWidth + 10;
    CGFloat badgeWidth = MIN(MAX(44, content), MAX(44, cardWidth - 24));
    self.frame = CGRectMake(12, 12, badgeWidth, height);
    self.iconView.frame = CGRectMake(5, 4, 22, 20);
    self.nameLabel.frame = CGRectMake(5 + iconWidth + (iconWidth > 0 ? 6 : 0), 0, badgeWidth - (5 + iconWidth + 12), height);
}
@end

#pragma mark - 叠放槽位

static const CGFloat kLCOSDeckBackLimit = -2.0;
static const CGFloat kLCOSDeckFrontLimit = 2.0;

typedef struct {
    CGFloat width;   // 卡片宽度 / 屏幕宽度
    CGFloat centerX; // 卡片中心 X / 屏幕宽度
    CGFloat centerY; // 卡片中心 Y / 屏幕高度
} LCOSDeckSlot;

// -2 最老最小，0 主卡最大居中偏右，+1 当前应用停在右缘外，+2 完全出屏。
static const LCOSDeckSlot LCOSDeckSlots[5] = {
    {0.62, 0.360, 0.545},
    {0.70, 0.418, 0.525},
    {0.82, 0.518, 0.500},
    {0.72, 1.200, 0.490},
    {0.62, 1.550, 0.480},
};

static LCOSDeckSlot LCOSDeckSlotAt(CGFloat delta) {
    CGFloat clamped = MAX(kLCOSDeckBackLimit, MIN(kLCOSDeckFrontLimit, delta));
    NSInteger lower = (NSInteger)floor(clamped);
    NSInteger upper = lower + 1;
    if (upper > (NSInteger)kLCOSDeckFrontLimit) {
        lower = (NSInteger)kLCOSDeckFrontLimit;
        upper = lower;
    }
    CGFloat t = clamped - (CGFloat)lower;
    LCOSDeckSlot a = LCOSDeckSlots[lower + 2];
    LCOSDeckSlot b = LCOSDeckSlots[upper + 2];
    LCOSDeckSlot result;
    result.width = a.width + (b.width - a.width) * t;
    result.centerX = a.centerX + (b.centerX - a.centerX) * t;
    result.centerY = a.centerY + (b.centerY - a.centerY) * t;
    return result;
}

#pragma mark -

@interface LCOSBackgroundView () <UIGestureRecognizerDelegate, UIScrollViewDelegate>
@property (nonatomic, strong) UIView *cardCanvas;
@property (nonatomic, strong) UIVisualEffectView *blurView;
@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, copy) NSArray<UIView *> *taskViews;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, NSValue *> *cardFrames;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, UIView *> *cardProxies;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, LCOSCardBadge *> *cardBadges;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, LCOSTaskPlacement *> *placements;
@property (nonatomic, assign) NSUInteger focusIndex;
@property (nonatomic, assign) CGFloat deckOffset;
@property (nonatomic, assign) CGFloat deckStartOffset;
@property (nonatomic, assign) BOOL deckDragging;
@property (nonatomic, assign) BOOL dragAxisUndecided;
@property (nonatomic, assign) CGFloat stride;
@property (nonatomic, assign) CGFloat transitionProgress;
@property (nonatomic, assign) BOOL presentingTask;
@property (nonatomic, weak) UIView *draggedTask;
/// 收尾窗口只记一次日志，避免拖动时刷屏。
@property (nonatomic, assign) BOOL settlingLogged;
@property (nonatomic, assign) BOOL hostSplitLogged;
@end

@implementation LCOSBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = YES;
        self.taskViews = @[];
        self.cardFrames = [NSMutableDictionary dictionary];
        self.cardProxies = [NSMutableDictionary dictionary];
        self.cardBadges = [NSMutableDictionary dictionary];
        self.placements = [NSMutableDictionary dictionary];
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
        // 后台页自己驱动叠放，不再用滚动视图翻页；这里只保留一个统一的坐标容器。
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

- (NSUInteger)placementCount { return self.placements.count; }
- (NSUInteger)cardCount { return self.cardProxies.count; }

- (NSValue *)keyForTask:(UIView *)task { return [NSValue valueWithNonretainedObject:task]; }

- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews {
    // Validate the candidate list once. Never append to the same array while
    // enumerating it, and never clear the incoming tasks before creating cards.
    NSMutableArray<UIView *> *validTasks = [NSMutableArray array];
    for (UIView *task in taskViews) {
        if ([task isKindOfClass:UIView.class] && task.superview && task.bounds.size.width >= 1 && task.bounds.size.height >= 1) [validTasks addObject:task];
    }
    self.taskViews = [validTasks copy];
    [self.cardFrames removeAllObjects];
    [self.cardProxies removeAllObjects];
    [self.cardBadges removeAllObjects];
    [self.placements removeAllObjects];
    self.deckOffset = 0;
    self.deckDragging = NO;
    // 主卡是"上一个应用"：倒数第二张。只有一张时它就是当前应用。
    self.focusIndex = self.taskViews.count > 1 ? self.taskViews.count - 2 : 0;
    for (UIView *task in self.taskViews) {
        NSValue *key = [self keyForTask:task];
        LCOSTaskPlacement *placement = [[LCOSTaskPlacement alloc] initWithTask:task];
        self.placements[key] = placement;
        UIView *proxy = [[UIView alloc] initWithFrame:task.bounds];
        proxy.backgroundColor = UIColor.clearColor;
        proxy.userInteractionEnabled = NO;
        [self.scrollView addSubview:proxy];
        self.cardProxies[key] = proxy;
        [self attachBadgeForTask:task proxy:proxy];
    }
    self.emptyLabel.hidden = self.taskViews.count > 0;
    // 卡片分属不同宿主父视图时，layer.zPosition 只能在各自父视图里排序，
    // 叠放关系不可靠；记一行，真机日志能直接区分"布局错"还是"宿主分家"。
    NSMutableSet<NSValue *> *hosts = [NSMutableSet set];
    for (UIView *task in self.taskViews) {
        if (task.superview) [hosts addObject:[NSValue valueWithNonretainedObject:task.superview]];
    }
    self.hostSplitLogged = NO;
    if (hosts.count > 1) {
        self.hostSplitLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS Switcher: cards split across %lu hosts, z-order is per host", (unsigned long)hosts.count]];
    }
    [self setNeedsLayout];
}

- (void)attachBadgeForTask:(UIView *)task proxy:(UIView *)proxy {
    if (!self.taskInfoProvider) return;
    NSDictionary *info = nil;
    @try {
        info = self.taskInfoProvider(task);
    } @catch (NSException *exception) {
        info = nil;
    }
    if (![info isKindOfClass:NSDictionary.class]) return;
    NSString *name = [info[@"name"] isKindOfClass:NSString.class] ? info[@"name"] : nil;
    UIImage *icon = [info[@"icon"] isKindOfClass:UIImage.class] ? info[@"icon"] : nil;
    if (!name.length && !icon) return;
    LCOSCardBadge *badge = [[LCOSCardBadge alloc] initWithFrame:CGRectZero];
    [badge applyName:name icon:icon];
    [proxy addSubview:badge];
    self.cardBadges[[self keyForTask:task]] = badge;
}

- (CGFloat)deltaForTaskIndex:(NSUInteger)index {
    return (CGFloat)index - (CGFloat)self.focusIndex - self.deckOffset;
}

- (CGRect)frameForTask:(UIView *)task delta:(CGFloat)delta {
    CGSize source = task.bounds.size;
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    if (source.width < 1 || source.height < 1 || width < 1 || height < 1) return CGRectZero;
    LCOSDeckSlot slot = LCOSDeckSlotAt(delta);
    CGFloat scale = (slot.width * width) / source.width;
    if (!isfinite(scale) || scale <= 0) return CGRectZero;
    CGFloat w = source.width * scale;
    CGFloat h = source.height * scale;
    return CGRectMake(slot.centerX * width - w / 2, slot.centerY * height - h / 2, w, h);
}

// 层级：4(当前，右缘) > 3(主卡) > 2 > 1；更老的卡片一起压在 1 下面。
- (NSInteger)zForDelta:(CGFloat)delta {
    NSInteger step = (NSInteger)lround(delta);
    if (step > 1) return 40 + (step - 1) * 5;
    if (step < -2) return 10 + step;
    return 30 + step * 10;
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
    self.stride = MAX(200.0, width * 0.82);
    for (NSUInteger index = 0; index < self.taskViews.count; index++) {
        UIView *task = self.taskViews[index];
        CGFloat delta = [self deltaForTaskIndex:index];
        CGRect frame = [self frameForTask:task delta:delta];
        if (CGRectIsEmpty(frame)) continue;
        NSValue *key = [self keyForTask:task];
        self.cardFrames[key] = [NSValue valueWithCGRect:frame];
        UIView *proxy = self.cardProxies[key];
        proxy.frame = frame;
        proxy.layer.zPosition = (CGFloat)[self zForDelta:delta];
        [self.cardBadges[key] layoutInCardWidth:frame.size.width];
        [self applyDepthForTask:task delta:delta];
        if (self.transitionProgress > 0 && task != self.draggedTask) [self placeTaskInCard:task];
    }
}

- (void)applyDepthForTask:(UIView *)task delta:(CGFloat)delta {
    task.layer.zPosition = (CGFloat)[self zForDelta:delta];
}

- (void)placeTaskInCard:(UIView *)task {
    NSValue *key = [self keyForTask:task];
    LCOSTaskPlacement *placement = self.placements[key];
    UIView *proxy = self.cardProxies[key];
    if (!placement || !proxy || !placement.parent) return;
    CGRect frame = [proxy convertRect:proxy.bounds toView:placement.parent];
    CGSize source = task.bounds.size;
    if (source.width < 1 || source.height < 1 || CGRectIsEmpty(frame) ||
        !isfinite(frame.size.width) || !isfinite(frame.size.height)) return;
    CGFloat sx = frame.size.width / source.width;
    CGFloat sy = frame.size.height / source.height;
    if (!isfinite(sx) || !isfinite(sy) || sx <= 0 || sy <= 0) return;
    // Match LC-SS: absolute scale from the original bounds, never a product
    // of a previous gesture's transform.
    task.transform = CGAffineTransformMakeScale(sx, sy);
    task.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    // 视觉半径始终是 sheetRadius：layer 半径会跟着 transform 一起缩，必须除回来。
    // 桌面的 60、主卡的 60、转场终点的 60 因此是同一个 60。
    task.layer.cornerRadius = [LCOSLayout value:@"sheetRadius"] / MAX(0.01, sx);
    task.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.alpha = 1;
    placement.shadow.bounds = task.bounds;
    placement.shadow.transform = task.transform;
    placement.shadow.center = task.center;
    placement.shadow.layer.zPosition = task.layer.zPosition - 1;
}

- (void)setTransitionProgress:(CGFloat)progress {
    _transitionProgress = MAX(0, MIN(1, progress));
    self.dimView.alpha = 0.18 * _transitionProgress;
    self.scrollView.alpha = _transitionProgress;
    self.emptyLabel.alpha = _transitionProgress;
    if (_transitionProgress > 0) [self layoutSubviews];
}

- (void)setBackdropActive:(BOOL)active {
    self.blurView.effect = active ? [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark] : nil;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView { [self layoutSubviews]; }

// 应用索引是延迟建的，建好后把卡片左上角的图标名称补上，不阻塞后台出场。
- (void)refreshCardBadges {
    for (NSValue *key in self.cardBadges.allKeys) {
        [self.cardBadges[key] removeFromSuperview];
    }
    [self.cardBadges removeAllObjects];
    for (UIView *task in self.taskViews) {
        UIView *proxy = self.cardProxies[[self keyForTask:task]];
        if (proxy) [self attachBadgeForTask:task proxy:proxy];
    }
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)focusMostRecentCard {
    if (self.taskViews.count == 0) return;
    self.focusIndex = self.taskViews.count - 1;
    self.deckOffset = 0;
    [self setNeedsLayout];
    [self layoutIfNeeded];
}

- (void)restoreTaskGeometry {
    [self.layer removeAllAnimations];
    for (LCOSTaskPlacement *placement in self.placements.allValues) [placement restore];
    [self.placements removeAllObjects];
    for (UIView *proxy in self.cardProxies.allValues) [proxy removeFromSuperview];
    [self.cardProxies removeAllObjects];
    [self.cardBadges removeAllObjects];
    [self.cardFrames removeAllObjects];
    self.draggedTask = nil;
    self.deckDragging = NO;
    self.deckOffset = 0;
}

- (void)prepareForTaskActivation {
    self.presentingTask = YES;
    [self.layer removeAllAnimations];
    [self.scrollView.layer removeAllAnimations];
}

- (void)removeTaskFromCards:(UIView *)task {
    if (!task || ![self.taskViews containsObject:task]) return;
    NSMutableArray *tasks = [self.taskViews mutableCopy];
    [tasks removeObjectIdenticalTo:task];
    [self restoreTaskGeometry];
    self.taskViews = @[];
    [self setLiveTaskViews:tasks];
    self.stride = 0;
    [self layoutIfNeeded];
    [self setNeedsLayout];
}

- (void)settleTaskInCard:(UIView *)task {
    if (!task) return;
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        [self placeTaskInCard:task];
    } completion:nil];
}

// 展示后的 0.3 秒内，后台页上的输入只可能是打开它的那根手指的尾巴：
// 松开时会被当成 tap/pan，历史上就出现过"松手直接回桌面"。
- (BOOL)rejectsSettlingInput {
    if (self.presentedAt <= 0) return NO;
    if (CACurrentMediaTime() - self.presentedAt >= 0.3) return NO;
    if (!self.settlingLogged) {
        self.settlingLogged = YES;
        [[LCOSLogManager sharedManager] forceLog:@"LCOS Background: input ignored (settling)"];
    }
    return YES;
}

- (UIView *)taskAtPoint:(CGPoint)point {
    UIView *hit = nil;
    NSInteger best = NSIntegerMin;
    for (UIView *task in self.taskViews) {
        CGRect frame = [self.cardFrames[[self keyForTask:task]] CGRectValue];
        if (CGRectIsEmpty(frame) || !CGRectContainsPoint(frame, point)) continue;
        NSInteger z = (NSInteger)task.layer.zPosition;
        if (z >= best) { best = z; hit = task; }
    }
    return hit;
}

// 点卡片时两侧散开：被点的那张留在原地缩回应用，其它卡片向外让开。
- (void)spreadCardsAroundTask:(UIView *)task {
    CGRect tapped = [self.cardFrames[[self keyForTask:task]] CGRectValue];
    if (CGRectIsEmpty(tapped)) return;
    CGFloat tappedX = CGRectGetMidX(tapped);
    for (UIView *other in self.taskViews) {
        if (other == task) continue;
        CGRect frame = [self.cardFrames[[self keyForTask:other]] CGRectValue];
        if (CGRectIsEmpty(frame)) continue;
        CGFloat direction = CGRectGetMidX(frame) >= tappedX ? 1.0 : -1.0;
        [UIView animateWithDuration:0.16 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            other.center = CGPointMake(other.center.x + direction * 26.0, other.center.y);
        } completion:nil];
    }
}

- (void)handleTap:(UITapGestureRecognizer *)gesture {
    if ([self rejectsSettlingInput]) return;
    if (gesture.state != UIGestureRecognizerStateEnded) return;
    CGPoint location = [gesture locationInView:self.scrollView];
    UIView *task = [self taskAtPoint:location];
    if (task) {
        if (!self.onActivateTask || !self.onActivateTask(task)) return;
        LCOSTaskPlacement *placement = self.placements[[self keyForTask:task]];
        if (!placement) return;
        [self prepareForTaskActivation];
        [self spreadCardsAroundTask:task];
        // 从后排卡片缩回应用时必须盖在所有卡片之上，否则会被主卡和右缘卡压住。
        task.layer.zPosition = 100;
        task.hidden = NO;
        task.alpha = 1;
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            task.transform = placement.transform;
            task.center = placement.center;
            task.layer.cornerRadius = placement.radius;
            self.alpha = 0;
        } completion:^(BOOL finished) {
            [self restoreTaskGeometry];
            [self removeFromSuperview];
            self.presentingTask = NO;
            self.alpha = 1;
            if (self.onTaskPresented) self.onTaskPresented(task);
        }];
        return;
    }
    if (self.onHome) self.onHome();
}

#pragma mark - 拖动

- (CGFloat)clampDeckOffset:(CGFloat)offset {
    // 一次手势最多翻一页，两端留 35% 的橡皮筋阻力。
    if (offset > 1.0) return 1.0 + (offset - 1.0) * 0.35;
    if (offset < -1.0) return -1.0 + (offset + 1.0) * 0.35;
    return offset;
}

- (void)settleDeck {
    NSInteger count = (NSInteger)self.taskViews.count;
    if (count <= 0) { self.deckOffset = 0; return; }
    NSInteger target = (NSInteger)llround((CGFloat)self.focusIndex + self.deckOffset);
    target = MAX(0, MIN(count - 1, target));
    CGFloat targetOffset = (CGFloat)target - (CGFloat)self.focusIndex;
    BOOL changed = target != (NSInteger)self.focusIndex;
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.55 delay:0
         usingSpringWithDamping:0.82 initialSpringVelocity:0.0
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
        self.draggedTask = nil;
        self.deckStartOffset = self.deckOffset;
        return;
    }
    if (self.dragAxisUndecided) {
        if (fabs(translation.x) < 4.0 && fabs(translation.y) < 4.0) return;
        self.dragAxisUndecided = NO;
        self.deckDragging = fabs(translation.x) > fabs(translation.y);
        if (!self.deckDragging) {
            UIView *task = [self taskAtPoint:[gesture locationInView:self.scrollView]];
            if (!task) return;
            [self placeTaskInCard:task];
            self.draggedTask = task;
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
            // 松手：弹簧慢慢回到中间（或翻到相邻一张）。
            [self settleDeck];
        }
        return;
    }
    UIView *task = self.draggedTask;
    if (!task) return;
    if (gesture.state == UIGestureRecognizerStateChanged) {
        CGFloat travel = MIN(0, translation.y) / MAX(0.1, task.transform.a);
        task.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(task.transform.a, task.transform.d), CGAffineTransformMakeTranslation(0, travel));
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        self.draggedTask = nil;
        BOOL remove = gesture.state == UIGestureRecognizerStateEnded &&
            (translation.y < -100 || [gesture velocityInView:self].y < -800);
        if (remove) {
            // 只移除卡片：先把这张活视图和它的卡片阴影一起收掉，宿主 0.4 秒的
            // 翻页动画才不会播出来，也不会留下一个空的深色圆角块。
            NSValue *key = [self keyForTask:task];
            LCOSTaskPlacement *placement = self.placements[key];
            placement.shadow.hidden = YES;
            self.cardProxies[key].hidden = YES;
            self.cardBadges[key].hidden = YES;
            task.hidden = YES;
            task.alpha = 0;
            if (self.onCloseTask && self.onCloseTask(task)) return;
            // 宿主没有接受这次关闭：完整还原卡片。
            placement.shadow.hidden = NO;
            self.cardProxies[key].hidden = NO;
            self.cardBadges[key].hidden = NO;
            task.hidden = NO;
            task.alpha = 1;
        }
        [UIView animateWithDuration:0.25 animations:^{ [self placeTaskInCard:task]; }];
    }
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([gestureRecognizer isKindOfClass:UIPanGestureRecognizer.class]) {
        // 方向由第一段位移决定（见 handlePan）。这里如果按 Began 的速度预筛，
        // 上滑关闭和横向翻卡会互相误判。后台页没有别的竞争手势，放行即可。
        return YES;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch { return YES; }

- (void)dealloc {
    for (LCOSTaskPlacement *placement in self.placements.allValues) [placement restore];
}

@end
