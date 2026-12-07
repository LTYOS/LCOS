#import "LCOSBackgroundView.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <math.h>

CGFloat const LCOSSwitcherCardScale = 0.681;

// 卡片垂直中心（占屏高）。折叠槽位都以屏宽比例定义，换机型不用改代码。
static const CGFloat kLCOSCardCenterY = 0.49;
// d = -2 / -1 / 0 / +1 四个槽位的左边缘：0、10%、20%、68%。
static const CGFloat kLCOSSlotRatios[4] = {0.00, 0.10, 0.20, 0.68};
// 4 张卡时的水平微调：2 号左移 18（1 号图标正好贴住 2 号图标），
// 3 号右移 18，4 号右移 36（2 倍）。只有 4 张卡时生效，3 张卡保持原槽位。
static const CGFloat kLCOSSlotOffsets[4] = {0.0, -18.0, 18.0, 36.0};
// 4 张卡时以焦点卡为准的高度增量：4 号上下各外扩 5（一个视觉导航条宽度），
// 2 号比焦点小 10，1 号比焦点小 20。宽度按同一比例跟着变。
static const CGFloat kLCOSSizeDeltas[4] = {-20.0, -10.0, 0.0, 10.0};
// 卡片视觉半径：60 × 0.681 ≈ 41。卡片大小不同，按 scale 反算图层半径才能一样。
static const CGFloat kLCOSCardVisualRadius = 41.0;
static const CGFloat kLCOSLabelGap = 42.0;    // 30pt 标签 + 12pt 间距
static const CGFloat kLCOSLabelInset = 22.0;  // 标签左边缘相对卡片左边缘
// 收拢态里 2 号的位置：平时 1 号露出宽度（26pt）的一半。
static const CGFloat kLCOSCompactMiddleX = 13.0;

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
    // 图标尺寸固定：翻卡时不在 26/30 之间跳；名字常驻，只由 alpha 控制显隐。
    CGFloat iconSide = 30.0;
    self.iconView.frame = CGRectMake(0, 0, iconSide, iconSide);
    // 桌面图标 68.5pt 用 20pt 圆角，这里按同一比例换算，视觉上是同一条弧。
    self.iconView.layer.cornerRadius = MIN(20.0, iconSide * 20.0 / 68.5);
    self.nameLabel.hidden = NO;
    CGFloat textX = iconSide + 10.0;
    self.nameLabel.frame = CGRectMake(textX, 3, MAX(20, width - textX), 24);
}
@end

#pragma mark - 一张卡片

@interface LCOSCardPlacement : NSObject
@property (nonatomic, weak) UIView *task;
/// 卡片上一层透明挡板：只吸触摸，没有任何手势，后台里手指落不到应用。
@property (nonatomic, strong) UIView *shield;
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
/// 上一次布局时的相对序号：只在焦点真正变化时播名字淡入淡出。
@property (nonatomic, assign) NSInteger lastDelta;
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
@property (nonatomic, strong) NSMutableArray<UIView *> *clearedRadiusViews;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *clearedRadiusValues;
/// 后台期间被临时关掉交互的任务窗口；退出后台时逐个恢复。
@property (nonatomic, strong) NSMutableArray<UIWindow *> *blockedWindows;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *blockedWindowValues;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, weak) LCOSCardPlacement *draggedPlacement;
@property (nonatomic, assign) CGPoint draggedBaseCenter;
/// 收尾窗口只记一次日志，避免拖动时刷屏。
@property (nonatomic, assign) BOOL settlingLogged;
- (UIView *)commonHostForTasks:(NSArray<UIView *> *)tasks;
- (void)installBackdropForTasks:(NSArray<UIView *> *)tasks;
- (LCOSCardBadge *)badgeForTask:(UIView *)task;
- (void)layoutCards;
- (CGFloat)cardLeftForDelta:(NSInteger)delta;
- (CGFloat)cardHeightDeltaForDelta:(NSInteger)delta;
- (CGFloat)cardAlphaForDelta:(NSInteger)delta;
- (void)clearAncestorRoundingForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreAncestorRounding;
- (CGFloat)aspectForTask:(UIView *)task;
- (void)blockTaskWindowsForTasks:(NSArray<UIView *> *)tasks;
- (void)restoreBlockedWindows;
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

// 后台只有一层：任务宿主里的 SystemThinMaterialDark + 0.06 压暗。所有卡片共享，
// overlay 保持透明。起手（armEdgeTransition）就装，进后台复用同一层，不再换层。
static const void *kLCOSBackdropKey = &kLCOSBackdropKey;

+ (void)installBackdropInHost:(UIView *)host {
    if (!host) return;
    NSArray<UIView *> *views = objc_getAssociatedObject(host, kLCOSBackdropKey);
    if (![views isKindOfClass:NSArray.class] || views.count != 2) {
        UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
        blur.userInteractionEnabled = NO;
        blur.accessibilityElementsHidden = YES;
        UIView *dim = [[UIView alloc] init];
        dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.06];
        dim.userInteractionEnabled = NO;
        views = @[blur, dim];
        objc_setAssociatedObject(host, kLCOSBackdropKey, views, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIView *blur = views.firstObject;
    UIView *dim = views.lastObject;
    for (UIView *view in views) {
        view.frame = host.bounds;
        view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    }
    if (blur.superview != host) [host insertSubview:blur atIndex:0];
    if (dim.superview != host) [host insertSubview:dim aboveSubview:blur];
}

+ (void)removeBackdropFromHost:(UIView *)host {
    if (!host) return;
    NSArray<UIView *> *views = objc_getAssociatedObject(host, kLCOSBackdropKey);
    if (![views isKindOfClass:NSArray.class]) return;
    for (UIView *view in views) [view removeFromSuperview];
}

- (void)installBackdropForTasks:(NSArray<UIView *> *)tasks {
    UIView *host = [self commonHostForTasks:tasks];
    if (!host || host == self) host = nil;
    self.taskHost = host;
    if (!host) return;
    [LCOSBackgroundView installBackdropInHost:host];
}

// 卡片视觉半径 = kLCOSCardVisualRadius，所以图层半径要按 scale 反算：
// 任务 440 宽还是 404 宽，落到卡片上看到的是同一条弧。
- (CGFloat)cardRadiusForScale:(CGFloat)scale {
    if (scale < 0.02) return kLCOSCardVisualRadius;
    return kLCOSCardVisualRadius / scale;
}

// 宿主给任务父链加过 10pt 圆角（DecoratedAppSceneViewController），
// 卡片里再切一刀就是"弧度不一样"。后台期间临时清零，收尾恢复。
- (void)clearAncestorRoundingForTasks:(NSArray<UIView *> *)tasks {
    [self restoreAncestorRounding];
    self.clearedRadiusViews = [NSMutableArray array];
    self.clearedRadiusValues = [NSMutableArray array];
    for (UIView *task in tasks) {
        for (UIView *view = task.superview; view && view != self && view.window;
             view = view.superview) {
            if (view != task && !CGRectIsEmpty(view.bounds) &&
                view.layer.cornerRadius > 0.5 && view.layer.masksToBounds) {
                if (![self.clearedRadiusViews containsObject:view]) {
                    [self.clearedRadiusViews addObject:view];
                    [self.clearedRadiusValues addObject:@(view.layer.cornerRadius)];
                    view.layer.cornerRadius = 0;
                }
            }
            if (view == view.window) break;
        }
    }
}

- (void)restoreAncestorRounding {
    for (NSUInteger index = 0; index < self.clearedRadiusViews.count; index++) {
        UIView *view = self.clearedRadiusViews[index];
        NSNumber *value = index < self.clearedRadiusValues.count ? self.clearedRadiusValues[index] : nil;
        if (view && value) view.layer.cornerRadius = value.doubleValue;
    }
    [self.clearedRadiusViews removeAllObjects];
    [self.clearedRadiusValues removeAllObjects];
}

// 卡片高度按任务自己的宽高比算：LiveContainer 的任务窗口有 404.8×879.5 这类
// 非全屏几何，用屏幕比例算会把卡片裁短一截。
- (CGFloat)aspectForTask:(UIView *)task {
    CGSize size = task.bounds.size;
    if (size.width > 1 && size.height > 1) return size.height / size.width;
    CGFloat width = self.bounds.size.width;
    return self.bounds.size.height / MAX(1.0, width);
}

// 后台页期间把任务所在窗口整体关掉交互。参考项目靠独立 OverviewWindow 做到这点，
// 我们没有独立窗口，就用同一窗口上的封锁：任何没被 overlay 接住的触摸也到不了应用。
- (void)blockTaskWindowsForTasks:(NSArray<UIView *> *)tasks {
    [self restoreBlockedWindows];
    self.blockedWindows = [NSMutableArray array];
    self.blockedWindowValues = [NSMutableArray array];
    for (UIView *task in tasks) {
        UIWindow *window = task.window;
        if (!window || window == self.window) continue;
        if ([self.blockedWindows containsObject:window]) continue;
        [self.blockedWindows addObject:window];
        [self.blockedWindowValues addObject:@(window.userInteractionEnabled)];
        window.userInteractionEnabled = NO;
    }
}

- (void)restoreBlockedWindows {
    for (NSUInteger index = 0; index < self.blockedWindows.count; index++) {
        UIWindow *window = self.blockedWindows[index];
        NSNumber *value = index < self.blockedWindowValues.count ? self.blockedWindowValues[index] : nil;
        if (window) window.userInteractionEnabled = value ? value.boolValue : YES;
    }
    [self.blockedWindows removeAllObjects];
    [self.blockedWindowValues removeAllObjects];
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
    // 焦点永远是"最新那张左边的一张"：4 张时 3 号居中、当前应用在 +1 槽；
    // 3 张用 2/3/4 号位、2 张用 3/4 号位、1 张居中，桌面进入与应用进入同一套。
    self.focusIndex = self.taskViews.count > 1 ? self.taskViews.count - 2 : 0;
    [self installBackdropForTasks:validTasks];
    [self clearAncestorRoundingForTasks:validTasks];
    [self blockTaskWindowsForTasks:validTasks];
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

        UIView *shield = [[UIView alloc] initWithFrame:CGRectZero];
        shield.backgroundColor = UIColor.clearColor;
        // 只吸触摸、不带任何手势：就算 overlay 让路，手指也落不到应用上。
        shield.userInteractionEnabled = YES;
        [task.superview insertSubview:shield atIndex:0];
        placement.shield = shield;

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
- (CGFloat)cardLeftForDelta:(NSInteger)delta {
    CGFloat width = self.bounds.size.width;
    if (delta >= 2) return width * 2.0;
    // 焦点右边已经没有卡：收拢态。1 号贴着左缘不动，2 号左移到平时 1 号露出的一半，
    // 焦点卡居中。左滑到最上面那张时就是这个形态。
    BOOL compact = (NSInteger)self.focusIndex + 1 >= (NSInteger)self.placements.count;
    if (compact) {
        if (delta <= -3) return -width;
        if (delta == -2) return 0;
        if (delta == -1) return kLCOSCompactMiddleX;
        return (width - [self cardWidth]) / 2.0;
    }
    if (delta <= -3) return -width;
    CGFloat left = kLCOSSlotRatios[delta + 2] * width;
    // 4 张卡：2 号左移 18（1 号图标贴住 2 号图标），3 号右移 18，4 号右移 36。
    left += kLCOSSlotOffsets[delta + 2];
    return left;
}

- (CGFloat)cardHeightDeltaForDelta:(NSInteger)delta {
    if (delta <= -3 || delta >= 2) return 0;
    return kLCOSSizeDeltas[delta + 2];
}

// 1 号 80%、2 号 90%，其余不透明。
- (CGFloat)cardAlphaForDelta:(NSInteger)delta {
    if (delta <= -2) return 0.8;
    if (delta == -1) return 0.9;
    return 1.0;
}

// 卡片高度 = 基准高度 ×（任务自身宽高比 / 屏幕宽高比）：4 张时位置与宽度不变，
// 任务窗口不是全屏几何时卡片也不会比画面高出一截或短一截。
- (CGRect)cardRectForDelta:(NSInteger)delta task:(UIView *)task {
    CGFloat width = self.bounds.size.width;
    CGFloat baseWidth = [self cardWidth];
    CGFloat baseHeight = [self cardHeight];
    if (width < 1 || baseHeight < 1 || baseWidth < 1) return CGRectZero;
    CGFloat screenAspect = self.bounds.size.height / MAX(1.0, width);
    CGFloat taskAspect = [self aspectForTask:task];
    CGFloat aspectFactor = taskAspect / MAX(0.01, screenAspect);
    CGFloat height = MAX(80.0, (baseHeight + [self cardHeightDeltaForDelta:delta]) * aspectFactor);
    CGFloat cardWidth = height / MAX(0.01, taskAspect);
    CGFloat x;
    if (self.placements.count <= 1) x = (width - cardWidth) / 2.0;
    else x = [self cardLeftForDelta:delta];
    x += self.deckShiftX;
    CGFloat y = self.bounds.size.height * kLCOSCardCenterY - height / 2.0;
    return CGRectMake(x, y, cardWidth, height);
}

- (CGFloat)visibleWidthForDelta:(NSInteger)delta rect:(CGRect)rect {
    CGFloat width = self.bounds.size.width;
    CGFloat left = MAX(CGRectGetMinX(rect), 0);
    CGFloat right = width;
    if (delta < 1) right = MIN(right, [self cardLeftForDelta:delta + 1] + self.deckShiftX);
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
        CGRect rect = [self cardRectForDelta:delta task:placement.task];
        placement.cardRect = rect;
        if (!placement.task.superview) continue;
        if (placement.task == self.entryTask) {
            // 进场中：保持在手势里的尺寸，等 animateEntryForTask 弹簧到卡片位。
            placement.task.userInteractionEnabled = NO;
            UIView *shield = placement.shield;
            if (shield.superview) {
                CGSize source = placement.task.bounds.size;
                shield.bounds = CGRectMake(0, 0, source.width, source.height);
                shield.center = placement.task.center;
                shield.transform = placement.task.transform;
                shield.layer.zPosition = 30 + (CGFloat)delta + 0.25;
            }
            if (placement.label) placement.label.alpha = 0;
            continue;
        }
        [self applyCardRect:rect delta:delta toPlacement:placement];
        CGFloat visible = [self visibleWidthForDelta:delta rect:rect];
        if (placement.label) {
            // 标签排在整排卡片之上，不再靠"露出的宽度"决定生死：只要这张卡还有
            // 一截在屏幕上就显示，缩到 1/4 的跟手过程里也一直看得见。
            placement.label.alpha = (visible > 1.0 && self.transitionProgress > 0)
                ? [self cardAlphaForDelta:delta] : 0.0;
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
    CGFloat radius = [self cardRadiusForScale:scale];
    task.transform = CGAffineTransformMakeScale(scale, scale);
    task.center = center;
    task.layer.cornerRadius = radius;
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.layer.zPosition = 30 + (CGFloat)delta;
    // 后台里卡片就是应用本身：每次布局都重申一次只读，不让别处的修复闭包改回来。
    task.userInteractionEnabled = NO;
    // 1 号 80%、2 号 90%：越靠左越淡。
    task.alpha = [self cardAlphaForDelta:delta];
    placement.baseCenter = center;

    UIView *shield = placement.shield;
    if (shield.superview) {
        shield.bounds = CGRectMake(0, 0, source.width, source.height);
        shield.center = center;
        shield.transform = task.transform;
        shield.layer.zPosition = 30 + (CGFloat)delta + 0.25;
    }

    LCOSCardBadge *label = placement.label;
    if (label) {
        label.showsName = (delta == 0);
        CGFloat labelWidth = MAX(60.0, rect.size.width - kLCOSLabelInset - 8.0);
        [label layoutForWidth:labelWidth];
        CGPoint origin = [self convertPoint:CGPointMake(rect.origin.x + kLCOSLabelInset,
                                                       rect.origin.y - kLCOSLabelGap)
                                    toView:label.superview];
        label.frame = CGRectMake(origin.x, origin.y, delta == 0 ? labelWidth : 26.0, 30);
        [label layoutForWidth:label.frame.size.width];
        // 名字只在焦点卡上出现：从别的卡翻到焦点位时淡入，翻走时淡出。
        CGFloat nameAlpha = (delta == 0) ? 1.0 : 0.0;
        if (fabs(label.nameLabel.alpha - nameAlpha) > 0.02) {
            [UIView animateWithDuration:0.18 delay:0
                options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                             animations:^{ label.nameLabel.alpha = nameAlpha; }
                             completion:nil];
        } else {
            label.nameLabel.alpha = nameAlpha;
        }
        // 标签排在整排卡片之上：卡片互相压住时图标仍然连成一行；
        // 手指拎起某张卡时由 handlePan 把那一张的标签收掉，卡片盖住画面。
        label.layer.zPosition = 1000 + (CGFloat)delta;
    }
}

- (void)setTransitionProgress:(CGFloat)progress {
    _transitionProgress = MAX(0, MIN(1, progress));
    [self layoutCards];
}

#pragma mark - 收尾与激活

- (void)teardownPlacements {
    for (LCOSCardPlacement *placement in self.placements) {
        [placement.shield removeFromSuperview];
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
    [LCOSBackgroundView removeBackdropFromHost:self.taskHost];
    [self restoreAncestorRounding];
    [self restoreBlockedWindows];
    self.taskHost = nil;
}

// 焦点卡的缩放比例：进场落位后导航条要缩到这个比例，再淡出。
- (CGFloat)focusCardScale {
    if (self.focusIndex >= self.placements.count) return LCOSSwitcherCardScale;
    LCOSCardPlacement *placement = self.placements[self.focusIndex];
    UIView *task = placement.task;
    if (!task || task.bounds.size.width < 1 || CGRectIsEmpty(placement.cardRect)) return LCOSSwitcherCardScale;
    return placement.cardRect.size.width / task.bounds.size.width;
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
    CGRect cardRect = [self cardRectForDelta:delta task:task];
    CGSize source = task.bounds.size;
    if (source.width < 1) return;
    CGFloat scale = cardRect.size.width / source.width;
    CGPoint center = [self convertPoint:CGPointMake(CGRectGetMidX(cardRect), CGRectGetMidY(cardRect)) toView:task.superview];
    placement.cardRect = cardRect;
    placement.baseCenter = center;
    // 先固定四个角的弧度，再从手势里的尺寸弹簧回卡片位；
    // 收尾半径按目标 scale 反算：任务 440 宽还是 404 宽，视觉上都是同一条弧。
    task.layer.cornerRadius = [LCOSLayout value:@"sheetRadius"];
    task.layer.cornerCurve = kCACornerCurveContinuous;
    task.layer.masksToBounds = YES;
    task.layer.zPosition = 60;
    CGFloat targetRadius = [self cardRadiusForScale:scale];
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.55 delay:0
         usingSpringWithDamping:0.82 initialSpringVelocity:0.0
                         options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                      animations:^{
        task.transform = CGAffineTransformMakeScale(scale, scale);
        task.center = center;
        task.layer.cornerRadius = targetRadius;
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
    } completion:^(BOOL finished) {
    }];
}

#pragma mark - 输入

// 后台页每次触摸落在哪个视图：验收时能直接看出 overlay 有没有被绕过。
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *target = [super hitTest:point withEvent:event];
    if (event && event.type == UIEventTypeTouches) {
        static NSUInteger LCOSBackgroundHitLogs = 0;
        if (LCOSBackgroundHitLogs < 60) {
            LCOSBackgroundHitLogs += 1;
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                @"BG touch x=%.0f y=%.0f hit=%@", point.x, point.y,
                target ? NSStringFromClass(target.class) : @"nil"]];
        }
    }
    return target;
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
    CGPoint tapPoint = [gesture locationInView:self];
    LCOSCardPlacement *placement = [self placementAtPoint:tapPoint];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"BG tap x=%.0f y=%.0f card=%d", tapPoint.x, tapPoint.y, placement ? 1 : 0]];
    if (!placement) {
        if (self.onHome) self.onHome();
        return;
    }
    UIView *task = placement.task;
    if (!self.onActivateTask || !self.onActivateTask(task)) return;
    [self prepareForTaskActivation];
    [self restoreOtherCardsForActivation:placement];
    // 这一张的标签在卡片放大时留在原地会浮在半空，一并收掉。
    [UIView animateWithDuration:0.15 animations:^{ placement.label.alpha = 0; }];
    CGPoint center = [self convertPoint:CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds)) toView:task.superview];
    [[LCOSLogManager sharedManager] forceLog:@"LCOS Switcher: activate task (live view -> fullscreen)"];
    __weak typeof(self) weakSelf = self;
    [UIView animateWithDuration:0.30 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        task.transform = CGAffineTransformIdentity;
        task.center = center;
        task.alpha = 1.0;
        task.layer.cornerRadius = 0;
        task.layer.zPosition = 100;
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
            other.label.alpha = 0;
        }
    }];
}

#pragma mark - 折叠拖动

- (void)settleDeckWithTranslation:(CGPoint)translation velocity:(CGPoint)velocity {
    NSInteger count = (NSInteger)self.placements.count;
    NSInteger target = (NSInteger)self.focusIndex;
    // 一半卡位 = 顶卡从 +1 槽滑到焦点槽距离的一半（含 4 张卡时的水平微调）。
    CGFloat threshold = ([self cardLeftForDelta:1] - [self cardLeftForDelta:0]) * 0.5;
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
            // 拎起卡片：这一张的图标与名称立刻收起，卡片上滑不会压在画面里。
            placement.label.hidden = YES;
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
        // 这张卡的标签在拎起时已经收起：卡片上滑不会把图标和名称压在画面里。
    } else if (gesture.state == UIGestureRecognizerStateEnded || gesture.state == UIGestureRecognizerStateCancelled) {
        self.draggedPlacement = nil;
        BOOL remove = gesture.state == UIGestureRecognizerStateEnded &&
            (translation.y < -100 || [gesture velocityInView:self].y < -800);
        if (remove) {
            [UIView animateWithDuration:0.22 animations:^{
                task.center = CGPointMake(task.center.x, task.center.y - 140);
                task.alpha = 0;
                placement.label.alpha = 0;
            } completion:^(BOOL finished) {
                if (self.onCloseTask && self.onCloseTask(task)) return;
                task.alpha = 1;
                placement.label.hidden = NO;
                [self layoutCards];
            }];
            return;
        }
        [UIView animateWithDuration:0.25 animations:^{
            task.center = self.draggedBaseCenter;
        } completion:^(BOOL finished) {
            placement.label.hidden = NO;
            [self layoutCards];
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
