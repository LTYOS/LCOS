#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>

CGFloat const LCOSSwitcherCardScale = 0.681;
static const CGFloat kLCOSCardGap = 8.0;
static const CGFloat kLCOSCardCenterY = 0.49;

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
        _shadow.layer.shadowRadius = 20;
        _shadow.layer.shadowOffset = CGSizeMake(0, 12);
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
        // 坐标容器：每张卡片一个 proxy，卡片上方的标签挂在 proxy 上。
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
    // 当前应用居中：焦点就是最后一张，旧应用在它左边依次排开。
    self.focusIndex = self.taskViews.count > 0 ? self.taskViews.count - 1 : 0;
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

- (CGFloat)cardWidth { return self.bounds.size.width * LCOSSwitcherCardScale; }
- (CGFloat)pitch { return [self cardWidth] + kLCOSCardGap; }

- (CGFloat)deltaForTaskIndex:(NSUInteger)index {
    return (CGFloat)index - (CGFloat)self.focusIndex - self.deckOffset;
}

- (CGRect)frameForTask:(UIView *)task delta:(CGFloat)delta {
    CGSize source = task.bounds.size;
    CGFloat width = self.bounds.size.width, height = self.bounds.size.height;
    if (source.width < 1 || source.height < 1 || width < 1 || height < 1) return CGRectZero;
    CGFloat w = width * LCOSSwitcherCardScale;
    CGFloat scale = w / source.width;
    if (!isfinite(scale) || scale <= 0) return CGRectZero;
    CGFloat h = source.height * scale;
    CGFloat cx = width / 2.0 + delta * [self pitch];
    CGFloat cy = height * kLCOSCardCenterY;
    return CGRectMake(cx - w / 2, cy - h / 2, w, h);
}

// 只有居中那张完整可见，其余都只露一条边；焦点卡在最上面。
- (NSInteger)zForDelta:(CGFloat)delta {
    return fabs(delta) < 0.5 ? 30 : 20;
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
        LCOSCardBadge *badge = self.cardBadges[key];
        [badge layoutInCardWidth:frame.size.width];
        // 只露出几点的卡片不显示标签，避免半个名字挂在边缘。
        CGFloat visible = MIN(CGRectGetMaxX(frame), width) - MAX(CGRectGetMinX(frame), 0);
        badge.alpha = (visible >= 90.0 && self.transitionProgress > 0) ? 1.0 : 0.0;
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
    // 视频里卡片就是应用本身缩放过去：layer 半径保持 sheetRadius，不除以缩放。
    // 缩到 0.681 后视觉半径约 41，和桌面圆弧是同一条曲线。
    task.layer.cornerRadius = [LCOSLayout value:@"sheetRadius"];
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
    // 卡片本身是活视图，不跟着淡入；只让上方的标签淡入。
    // dimView 不再压暗卡片（视频里卡片始终是原亮度）。
    self.dimView.alpha = 0;
    self.emptyLabel.alpha = _transitionProgress;
    if (_transitionProgress > 0) [self layoutSubviews];
}

- (void)setBackdropActive:(BOOL)active {
    self.blurView.effect = active ? [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark] : nil;
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView { [self layoutSubviews]; }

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
        // 被点的卡片要盖住其它卡片，否则从旁边缩回应用时会被焦点卡压住。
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
        // 方向由第一段位移决定（见 handlePan）。后台页没有别的竞争手势，放行即可。
        return YES;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch { return YES; }

- (void)dealloc {
    for (LCOSTaskPlacement *placement in self.placements.allValues) [placement restore];
}

@end
