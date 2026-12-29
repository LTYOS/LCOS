//
//  LCOSGrid.m
//  LCOS.dylib
//

#import "LCOSGrid.h"
#import "LCOSAppIconView.h"
#import "LCOSAppModel.h"
#import "LCOSLogManager.h"
#import "LCOSLayout.h"
#import "LCOSLocalTextShadow.h"
#import <QuartzCore/QuartzCore.h>

// 一个 appModel 在网格里最多对应一个图标；实例相同或 bundleIdentifier 相同都算命中。
static BOOL LCOSAppIconMatchesModel(LCOSAppIconView *icon, LCOSAppModel *appModel) {
    return icon.appModel == appModel ||
        [icon.appModel.bundleIdentifier isEqualToString:appModel.bundleIdentifier];
}

@interface LCOSGrid () <UIScrollViewDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIPageControl *pageControl;
@property (nonatomic, assign) NSInteger currentPage;
@property (nonatomic, assign) CGFloat itemWidth;
@property (nonatomic, assign) CGFloat itemHeight;
@property (nonatomic, assign) NSInteger columns;
@property (nonatomic, assign) NSInteger rows;
@property (nonatomic, assign) NSInteger itemsPerPage;
@property (nonatomic, copy, readwrite, nullable) NSArray<LCOSAppModel *> *allApps;
@property (nonatomic, assign) CGSize lastLayoutSize;
@property (nonatomic, copy) NSDictionary<NSString *, NSNumber *> *lastLayoutValues;
/// 回桌面跟飞时被临时提到页首的图标，以及它在原页里的子视图下标。
@property (nonatomic, weak) LCOSAppIconView *homeFloatingIcon;
@property (nonatomic, assign) NSUInteger homeFloatingOriginalIndex;
/// 跟飞代次：totalDuration 后的 z-order 恢复只对最新一代生效。
@property (nonatomic, assign) NSUInteger homeZOrderGeneration;
/// 启动跟飞临时抬到页首的真实图标与 z-order 代次（与回桌面跟飞独立）。
@property (nonatomic, weak) LCOSAppIconView *launchFloatingIcon;
@property (nonatomic, assign) NSUInteger launchFloatingOriginalIndex;
@property (nonatomic, assign) NSUInteger launchZOrderGeneration;
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel page:(UIView *)pageView inView:(UIView *)view;
- (LCOSAppIconView *)iconViewForAppModel:(LCOSAppModel *)appModel;
- (void)restoreHomeFloatingIcon;
- (void)restoreLaunchFloatingIcon;
@end

@implementation LCOSGrid

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.clipsToBounds = YES;
        self.columns = 4;
        self.rows = 6;
        self.itemsPerPage = self.columns * self.rows;
        self.itemWidth = 60.0;
        self.itemHeight = 80.0;
        self.pages = [NSMutableArray array];

        self.scrollView = [[UIScrollView alloc] initWithFrame:self.bounds];
        self.scrollView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.scrollView.showsHorizontalScrollIndicator = NO;
        self.scrollView.showsVerticalScrollIndicator = NO;
        self.scrollView.pagingEnabled = YES;
        self.scrollView.bounces = YES;
        // 图标必须**立刻**收到 touchesBegan：按压反馈在手指按住的那几十毫秒里
        // 就得看得见。这里不能开 delaysContentTouches —— 它会让 UIScrollView 先
        // 按住触摸约 150ms 判断是不是翻页，普通点击（50–120ms）抬手时图标一次都
        // 收不到 touchesBegan，真机上就是"点一下没反应、按久了才变暗"（v1.0.179）。
        // 翻页仍然安全：canCancelContentTouches 会在 pan 接管时把图标的触摸 cancel
        // 掉，高亮自己复位；一层 shell 手势都不吃单指 pan。
        self.scrollView.delaysContentTouches = NO;
        self.scrollView.canCancelContentTouches = YES;
        self.scrollView.decelerationRate = UIScrollViewDecelerationRateFast;
        self.scrollView.directionalLockEnabled = YES;
        self.scrollView.delegate = self;
        [self addSubview:self.scrollView];
        [[LCOSLogManager sharedManager] forceLog:@"LCOSGrid: scroll view stage"];
        UITapGestureRecognizer *tapGesture = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(gridTapGestureRecognized:)];
        tapGesture.cancelsTouchesInView = NO;
        tapGesture.delaysTouchesBegan = NO;
        tapGesture.delaysTouchesEnded = NO;
        tapGesture.numberOfTapsRequired = 1;
        tapGesture.numberOfTouchesRequired = 1;
        tapGesture.delegate = self;
        [self.scrollView addGestureRecognizer:tapGesture];

        // UIScrollView must retain ownership of its built-in pan gesture
        // delegate. Assigning LCOSGrid here raises NSInvalidArgumentException.
        // Keep only the scrollView delegate for paging callbacks.
        [[LCOSLogManager sharedManager] forceLog:@"LCOSGrid: gestures stage"];

        self.pageControl = [[UIPageControl alloc] initWithFrame:CGRectZero];
        self.pageControl.hidesForSinglePage = YES;
        self.pageControl.userInteractionEnabled = NO;
        self.pageControl.currentPageIndicatorTintColor = UIColor.whiteColor;
        self.pageControl.pageIndicatorTintColor = [UIColor colorWithWhite:1.0 alpha:0.35];
        self.pageControl.preferredIndicatorImage = [UIImage systemImageNamed:@"circle.fill"];
        [self addSubview:self.pageControl];
        [[LCOSLogManager sharedManager] forceLog:@"LCOSGrid: page control stage"];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(layoutSettingsChanged) name:LCOSLayoutDidChangeNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(launcherGestureChanged:) name:@"LCOSLauncherGestureActive" object:nil];
        [[LCOSLogManager sharedManager] forceLog:@"LCOSGrid: init COMPLETE"];
    }
    return self;
}

- (void)setApps:(NSArray<LCOSAppModel *> *)apps {
    _allApps = [apps copy];
    // 先复位再拆旧页：旧页上的图标可能还挂着回桌面关键帧，不能把正在动的层直接丢掉。
    [self resetHomeIconAnimations];
    for (UIView *page in self.pages) [page removeFromSuperview];
    [self.pages removeAllObjects];
    self.lastLayoutSize = CGSizeZero;
    self.lastLayoutValues = nil;

    if (apps.count == 0) {
        self.scrollView.contentSize = CGSizeZero;
        return;
    }

    NSInteger totalPages = (apps.count + self.itemsPerPage - 1) / self.itemsPerPage;
    for (NSInteger pageIndex = 0; pageIndex < totalPages; pageIndex++) {
        UIView *pageView = [[UIView alloc] initWithFrame:CGRectZero];
        pageView.backgroundColor = [UIColor clearColor];
        [self.scrollView addSubview:pageView];
        [self.pages addObject:pageView];

        NSInteger start = pageIndex * self.itemsPerPage;
        NSInteger end = MIN(start + self.itemsPerPage, apps.count);
        for (NSInteger index = start; index < end; index++) {
            LCOSAppModel *app = apps[index];
            LCOSAppIconView *iconView = [[LCOSAppIconView alloc] initWithAppModel:app];
            [pageView addSubview:iconView];
            iconView.translatesAutoresizingMaskIntoConstraints = YES;
        }
    }

    [self layoutPagesIfNeeded:YES];
    [self scrollToPage:0 animated:NO];
    [self refreshLocalTextShadowsForAllPages];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSGrid: loaded %lu apps in %ld pages", (unsigned long)apps.count, (long)totalPages]];
}

- (void)dealloc {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)launcherGestureChanged:(NSNotification *)notification {
    [self setLauncherGestureActive:[notification.object boolValue]];
}

- (void)layoutSettingsChanged {
    // Sliders can send dozens of updates per second. Coalesce them into one
    // layout pass and keep every existing icon/page view alive.
    [NSObject cancelPreviousPerformRequestsWithTarget:self
                                             selector:@selector(applyLayoutSettings)
                                               object:nil];
    [self performSelector:@selector(applyLayoutSettings) withObject:nil afterDelay:0.05];
}

- (void)applyLayoutSettings {
    if (self.pages.count == 0) return;
    self.lastLayoutValues = nil;
    [self layoutPagesIfNeeded:NO];
    for (UIView *page in self.pages) {
        for (UIView *icon in page.subviews) [icon setNeedsLayout];
    }
    [self refreshLocalTextShadowsForAllPages];
    [[LCOSLogManager sharedManager] forceLog:@"LCOSGrid: live layout applied without rebuilding icons"];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.scrollView.frame = self.bounds;
    [self layoutPagesIfNeeded:NO];
    [self refreshLocalTextShadowsForAllPages];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self refreshLocalTextShadowsForAllPages];
}

// v1.0.208：阴影属于桌面静止态，必须在翻页前一次算完所有页。每页标签按它在静止页
// 坐标系里的位置采样（去掉当前页索引与 contentOffset，再按 pageContainer 当前缩放
// 反变换回静止尺寸），不能拿“当前屏上位置”去采，否则离屏页会采到别处壁纸。
- (void)refreshLocalTextShadowsForAllPages {
    if (self.pages.count == 0 || CGRectIsEmpty(self.bounds)) return;
    UIWindow *window = self.window;
    if (!window) return;
    UIView *pageContainer = self.superview;
    if (!pageContainer) return;
    CGFloat pageWidth = self.bounds.size.width;
    if (pageWidth <= 0.0 || self.pages.count == 0) return;
    CGPoint containerCenter = [pageContainer.superview convertPoint:pageContainer.center toView:window];
    CGSize containerSize = pageContainer.bounds.size;
    CGFloat windowWidth = [self.scrollView convertRect:self.scrollView.bounds toView:window].size.width;
    CGFloat scale = self.scrollView.bounds.size.width > 0.0
        ? windowWidth / self.scrollView.bounds.size.width : 1.0;
    if (scale <= 0.0) return;
    CGFloat offsetX = self.scrollView.contentOffset.x;

    for (NSInteger pageIndex = 0; pageIndex < (NSInteger)self.pages.count; pageIndex++) {
        UIView *pageView = self.pages[(NSUInteger)pageIndex];
        for (UIView *subview in pageView.subviews) {
            if (![subview isKindOfClass:LCOSAppIconView.class]) continue;
            LCOSAppIconView *icon = (LCOSAppIconView *)subview;
            [icon layoutIfNeeded];
            CGRect labelRect = [icon nameLabelFrameInView:window];
            if (CGRectIsEmpty(labelRect)) continue;
            // 当前窗口位置 -> pageContainer 坐标（按缩放反变换回静止尺寸）。
            CGRect localRect = CGRectMake(containerCenter.x + (labelRect.origin.x - containerCenter.x) / scale,
                                          containerCenter.y + (labelRect.origin.y - containerCenter.y) / scale,
                                          labelRect.size.width / scale,
                                          labelRect.size.height / scale);
            // 去掉页索引与滚动偏移，再换回静止（未缩放）桌面窗口坐标。
            CGRect restRect = CGRectMake(containerCenter.x + (localRect.origin.x - pageIndex * pageWidth + offsetX) - containerSize.width / 2.0,
                                         containerCenter.y + localRect.origin.y - containerSize.height / 2.0,
                                         localRect.size.width,
                                         localRect.size.height);
            CGFloat luma = [LCOSLocalTextShadow averageLumaForScreenRect:restRect
                                                                  window:window
                                                           wallpaperView:self.wallpaperView];
            [icon updateLocalTextShadowForLuma:luma screenRect:restRect];
        }
    }
}

- (void)layoutPagesIfNeeded:(BOOL)force {
    if (CGRectIsEmpty(self.bounds) || self.pages.count == 0) return;
    NSDictionary<NSString *, NSNumber *> *layoutValues = [LCOSLayout values];
    if (!force && CGSizeEqualToSize(self.lastLayoutSize, self.bounds.size) &&
        [self.lastLayoutValues isEqualToDictionary:layoutValues]) return;
    self.lastLayoutSize = self.bounds.size;
    self.lastLayoutValues = layoutValues;

    CGFloat width = self.bounds.size.width;
    CGFloat height = MAX(1.0, self.bounds.size.height - [LCOSLayout value:@"bottomInset"]);
    CGFloat iconSize = [LCOSLayout value:@"iconSize"];
    CGFloat columnSpacing = [LCOSLayout value:@"columnSpacing"];
    CGFloat availableWidth = MAX(4.0, (width - 32.0 - (self.columns - 1) * columnSpacing) / self.columns);
    self.itemWidth = MAX(1.0, MIN(availableWidth, MAX(iconSize, 72.0)));
    self.itemHeight = MAX(1.0, iconSize + [LCOSLayout value:@"labelGap"] + 18.0);
    CGFloat rowSpacing = [LCOSLayout value:@"rowSpacing"];
    CGFloat topInset = [LCOSLayout value:@"topInset"];
    CGFloat gridWidth = self.columns * self.itemWidth + (self.columns - 1) * columnSpacing;
    CGFloat startX = (width - gridWidth) / 2.0;

    for (NSInteger pageIndex = 0; pageIndex < self.pages.count; pageIndex++) {
        UIView *pageView = self.pages[pageIndex];
        pageView.frame = CGRectMake(pageIndex * width, 0, width, height);
        NSArray<UIView *> *icons = pageView.subviews;
        for (NSInteger index = 0; index < icons.count; index++) {
            NSInteger column = index % self.columns;
            NSInteger row = index / self.columns;
            CGFloat x = startX + column * (self.itemWidth + columnSpacing);
            CGFloat y = topInset + row * (self.itemHeight + rowSpacing);
            // Only change frames. Never remove/recreate an icon during touch tracking.
            icons[index].frame = CGRectMake(x, y, self.itemWidth, self.itemHeight);
        }
    }
    CGFloat pageSize = [LCOSLayout value:@"pageSize"];
    self.pageControl.transform = CGAffineTransformMakeScale(pageSize / 8.0, pageSize / 8.0);
    self.pageControl.frame = CGRectMake(0, height - 24.0 + [LCOSLayout value:@"pageOffset"], width, 24.0);
    self.pageControl.numberOfPages = self.pages.count;
    self.pageControl.currentPage = self.currentPage;
    self.pageControl.currentPageIndicatorTintColor = UIColor.whiteColor;
    self.pageControl.pageIndicatorTintColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    self.scrollView.contentSize = CGSizeMake(width * self.pages.count, height);
}

// 图标矩形：LCOSAppIconView 是 pageView 的直接子视图，appModel 就是判断依据。
// 只做坐标换算，不缓存——翻页、改布局之后每次都能拿到当前位置。
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel page:(UIView *)pageView inView:(UIView *)view {
    if (!appModel || !pageView || !view) return CGRectZero;
    for (UIView *subview in pageView.subviews) {
        if (![subview isKindOfClass:LCOSAppIconView.class]) continue;
        LCOSAppIconView *icon = (LCOSAppIconView *)subview;
        if (!LCOSAppIconMatchesModel(icon, appModel)) continue;
        if (!icon.superview) return CGRectZero;
        // 只取图标本体：整格默认 72×91.5（宽随列宽、高 iconSize+labelGap+18），
        // 中心比图标中心低约 11.5pt，卡片会从名称底下长出来。
        // iconBodyFrame 用 tile 的 bounds+center 取未变换几何，不受回桌面关键帧影响。
        CGRect body = icon.iconBodyFrame;
        CGRect rect = CGRectIsEmpty(body)
            ? [view convertRect:icon.frame fromView:icon.superview]
            : [view convertRect:body fromView:icon];
        return CGRectIsEmpty(rect) ? CGRectZero : rect;
    }
    return CGRectZero;
}

- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view {
    if (!appModel || !view || self.pages.count == 0) return CGRectZero;
    for (UIView *page in self.pages) {
        CGRect rect = [self iconFrameForAppModel:appModel page:page inView:view];
        if (!CGRectIsEmpty(rect)) return rect;
    }
    return CGRectZero;
}

- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view {
    if (!appModel || !view || self.pages.count == 0) return CGRectZero;
    NSInteger page = MAX(0, MIN((NSInteger)self.pages.count - 1, self.currentPage));
    UIView *pageView = self.pages[(NSUInteger)page];
    return [self iconFrameForAppModel:appModel page:pageView inView:view];
}

// 只找当前页的图标：回桌面跟飞只认屏幕上那颗真实图标，别页同名图标不参与。
- (LCOSAppIconView *)iconViewForAppModel:(LCOSAppModel *)appModel {
    if (!appModel || self.pages.count == 0) return nil;
    NSInteger page = MAX(0, MIN((NSInteger)self.pages.count - 1, self.currentPage));
    UIView *pageView = self.pages[(NSUInteger)page];
    for (UIView *subview in pageView.subviews) {
        if (![subview isKindOfClass:LCOSAppIconView.class]) continue;
        LCOSAppIconView *icon = (LCOSAppIconView *)subview;
        if (LCOSAppIconMatchesModel(icon, appModel)) return icon;
    }
    return nil;
}

// 把上一轮被提到页首的图标放回原下标（同页子视图只多不少：setApps 重建前会先 reset）。
- (void)restoreHomeFloatingIcon {
    LCOSAppIconView *icon = self.homeFloatingIcon;
    self.homeFloatingIcon = nil;
    if (!icon) return;
    UIView *page = icon.superview;
    if (!page) return;
    NSUInteger count = page.subviews.count;
    if (count == 0) return;
    NSUInteger index = MIN(self.homeFloatingOriginalIndex, count - 1);
    if ([page.subviews indexOfObject:icon] != index) {
        [page insertSubview:icon atIndex:index];
    }
}

// 回桌面图标跟随卡片（v1.0.204）：关键帧由 Edge 按卡片与页面轨迹采样好后传入，
// 本方法只负责找当前页图标、临时抬升 z-order、播放、到总时长后按代次恢复 z-order。
- (BOOL)playHomeFollowForAppModel:(LCOSAppModel *)appModel
                        animation:(CAKeyframeAnimation *)animation
                      landingTime:(CFTimeInterval)landingTime
                    totalDuration:(CFTimeInterval)totalDuration {
    LCOSAppIconView *icon = [self iconViewForAppModel:appModel];
    if (!icon || !animation || !icon.superview) return NO;
    // 上一轮跟飞若还占着页首（例如连点两次回桌面），先放回原位再抬当前图标。
    [self restoreHomeFloatingIcon];
    UIView *page = icon.superview;
    NSUInteger originalIndex = [page.subviews indexOfObject:icon];
    if (originalIndex == NSNotFound) return NO;
    self.homeZOrderGeneration += 1;
    NSUInteger generation = self.homeZOrderGeneration;
    self.homeFloatingIcon = icon;
    self.homeFloatingOriginalIndex = originalIndex;
    [page bringSubviewToFront:icon];
    [icon playHomeFollowWithAnimation:animation landingTime:landingTime];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.0, totalDuration) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCOSGrid *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.homeZOrderGeneration != generation) return;
        [strongSelf restoreHomeFloatingIcon];
    });
    return YES;
}

- (void)restoreLaunchFloatingIcon {
    LCOSAppIconView *icon = self.launchFloatingIcon;
    self.launchFloatingIcon = nil;
    if (!icon) return;
    UIView *page = icon.superview;
    if (!page) return;
    NSUInteger count = page.subviews.count;
    if (count == 0) return;
    NSUInteger index = MIN(self.launchFloatingOriginalIndex, count - 1);
    if ([page.subviews indexOfObject:icon] != index) {
        [page insertSubview:icon atIndex:index];
    }
}

// 启动图标跟随卡片（v1.0.205）：和回桌面跟飞一样只动当前页真实图标，
// 但使用独立浮起状态，启动交接隐藏桌面时可以保留它而不被回桌面清理误撤。
- (BOOL)playLaunchFollowForAppModel:(LCOSAppModel *)appModel
                          animation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime
                      totalDuration:(CFTimeInterval)totalDuration {
    LCOSAppIconView *icon = [self iconViewForAppModel:appModel];
    if (!icon || !animation || !icon.superview) return NO;
    [self restoreLaunchFloatingIcon];
    [self restoreHomeFloatingIcon];
    UIView *page = icon.superview;
    NSUInteger originalIndex = [page.subviews indexOfObject:icon];
    if (originalIndex == NSNotFound) return NO;
    self.launchZOrderGeneration += 1;
    NSUInteger generation = self.launchZOrderGeneration;
    self.launchFloatingIcon = icon;
    self.launchFloatingOriginalIndex = originalIndex;
    [page bringSubviewToFront:icon];
    [icon playLaunchFollowWithAnimation:animation landingTime:landingTime];

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0.0, totalDuration) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCOSGrid *strongSelf = weakSelf;
        if (!strongSelf || strongSelf.launchZOrderGeneration != generation) return;
        [strongSelf restoreLaunchFloatingIcon];
    });
    return YES;
}

- (void)resetLaunchIconAnimations {
    self.launchZOrderGeneration += 1;
    [self restoreLaunchFloatingIcon];
    for (UIView *page in self.pages) {
        for (UIView *subview in page.subviews) {
            if ([subview isKindOfClass:LCOSAppIconView.class]) {
                [(LCOSAppIconView *)subview resetLaunchAnimation];
            }
        }
    }
}

- (void)resetHomeIconAnimations {
    self.homeZOrderGeneration += 1;
    [self restoreHomeFloatingIcon];
    self.launchZOrderGeneration += 1;
    [self restoreLaunchFloatingIcon];
    for (UIView *page in self.pages) {
        for (UIView *subview in page.subviews) {
            if ([subview isKindOfClass:LCOSAppIconView.class]) {
                LCOSAppIconView *icon = (LCOSAppIconView *)subview;
                [icon resetHomeAnimation];
                [icon resetLaunchAnimation];
            }
        }
    }
}

// 启动交接（hideLauncherForLaunchHandoff）专用：只清回桌面跟飞，保留正在进行的
// 启动跟飞与它的 z-order/代次。
- (void)resetHomeIconAnimationsPreservingLaunchFollow {
    self.homeZOrderGeneration += 1;
    [self restoreHomeFloatingIcon];
    for (UIView *page in self.pages) {
        for (UIView *subview in page.subviews) {
            if ([subview isKindOfClass:LCOSAppIconView.class]) {
                [(LCOSAppIconView *)subview resetHomeAnimation];
            }
        }
    }
}

- (void)scrollToPage:(NSInteger)page animated:(BOOL)animated {
    if (page < 0 || page >= self.pages.count) return;
    self.currentPage = page;
    [self.scrollView setContentOffset:CGPointMake(page * self.bounds.size.width, 0) animated:animated];
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView.bounds.size.width <= 0 || self.pages.count == 0) return;
    NSInteger page = (NSInteger)floor(scrollView.contentOffset.x / scrollView.bounds.size.width + 0.5);
    NSInteger maximumPage = MAX(0, (NSInteger)self.pages.count - 1);
    self.currentPage = MAX(0, MIN(page, maximumPage));
    self.pageControl.currentPage = self.currentPage;
}

- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self scrollViewDidScroll:scrollView];
}

- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)scrollView {
    [self scrollViewDidScroll:scrollView];
}

- (UIPanGestureRecognizer *)pagingGestureRecognizer { return self.scrollView.panGestureRecognizer; }

- (void)setLauncherGestureActive:(BOOL)active {
    BOOL enabled = !active;
    // Reassigning scrollEnabled during an active pan can cancel an otherwise
    // valid one-finger page swipe. Only change it on an actual state change.
    if (self.scrollView.scrollEnabled != enabled) self.scrollView.scrollEnabled = enabled;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    if (gestureRecognizer == self.scrollView.panGestureRecognizer || otherGestureRecognizer == self.scrollView.panGestureRecognizer) {
        // Single-finger horizontal paging belongs to the grid. Do not let a
        // three-finger shell gesture delay or replace it.
        UIPanGestureRecognizer *pan = self.scrollView.panGestureRecognizer;
        if (pan.numberOfTouches != 1) return NO;
        CGPoint velocity = [pan velocityInView:self.scrollView];
        return fabs(velocity.x) > fabs(velocity.y);
    }
    return NO;
}

- (void)gridTapGestureRecognized:(UITapGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateEnded || !self.scrollView.isScrollEnabled) return;
    CGPoint location = [gesture locationInView:self.scrollView];
    // scrollView's location is in its content coordinate system (includes
    // contentOffset). Walk the icon frames directly; convertPoint is not
    // needed because pageView and icons are all scrollView descendants.
    for (NSInteger pageIndex = 0; pageIndex < self.pages.count; pageIndex++) {
        UIView *pageView = self.pages[pageIndex];
        if (!CGRectContainsPoint(pageView.frame, location)) continue;
        CGPoint pagePoint = CGPointMake(location.x - pageView.frame.origin.x,
                                        location.y - pageView.frame.origin.y);
        for (NSInteger index = 0; index < pageView.subviews.count; index++) {
            UIView *iconView = pageView.subviews[index];
            if (!CGRectContainsPoint(iconView.frame, pagePoint)) continue;
            NSInteger globalIndex = pageIndex * self.itemsPerPage + index;
            if (globalIndex >= self.allApps.count) return;
            LCOSAppModel *app = self.allApps[globalIndex];
            [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSGrid: icon tap - %@", app.displayName]];
            if (self.onAppTapped) self.onAppTapped(app);
            return;
        }
    }
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOSGrid: tap on empty area at %@", NSStringFromCGPoint(location)]];
}

@end
