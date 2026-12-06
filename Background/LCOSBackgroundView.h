#pragma once
#import <UIKit/UIKit.h>

/// 后台卡片的统一缩放比例。所有卡片同一个尺寸，折叠时只改位置。
extern CGFloat const LCOSSwitcherCardScale;

typedef NSDictionary<NSString *, id> *LCOSCardInfo;

@interface LCOSBackgroundView : UIView
@property (nonatomic, copy) void (^onHome)(void);
@property (nonatomic, copy) BOOL (^onActivateTask)(UIView *taskView);
@property (nonatomic, copy) BOOL (^onCloseTask)(UIView *taskView);
@property (nonatomic, copy) void (^onTaskPresented)(UIView *taskView);
/// 卡片上方的名称与图标，返回 @{@"name": NSString, @"icon": UIImage}；可以返回 nil。
@property (nonatomic, copy) LCOSCardInfo (^taskInfoProvider)(UIView *taskView);
/// 点卡片回应用时，任务在 shell 根视图里的真实矩形（含宿主自己的缩放）。
@property (nonatomic, copy) CGRect (^returnRectProvider)(UIView *taskView);
@property (nonatomic, strong, readonly) UIView *cardCanvas;
@property (nonatomic, strong, readonly) UIVisualEffectView *blurView;
@property (nonatomic, strong, readonly) UIView *dimView;
@property (nonatomic, strong, readonly) UIScrollView *scrollView;
@property (nonatomic, copy, readonly) NSArray<UIView *> *taskViews;
@property (nonatomic, assign, readonly) NSUInteger placementCount;
@property (nonatomic, assign, readonly) NSUInteger cardCount;
/// 居中那张卡在 taskViews 里的下标。
@property (nonatomic, assign, readonly) NSUInteger focusIndex;
/// 从桌面进入：铺 3 张、整排从左侧滑入；从应用进入：4 张、当前应用在右缘外。
@property (nonatomic, assign) BOOL desktopEntry;
/// 后台页被展示的时刻（CACurrentMediaTime）。刚展示的一小段里拒绝输入：
/// 那时落在页面上的只可能是"打开后台的那根手指"的尾巴。
@property (nonatomic, assign) NSTimeInterval presentedAt;
/// 任务离场前把当前画面缓存下来。后台卡片只认这份缓存，绝不去截隐藏的视图。
+ (void)captureSnapshotForTask:(UIView *)taskView;
- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews;
- (void)setTransitionProgress:(CGFloat)progress;
- (void)restoreTaskGeometry;
- (void)prepareForTaskActivation;
- (void)removeTaskFromCards:(UIView *)task;
- (void)setBackdropActive:(BOOL)active;
/// 应用索引建好后补上卡片上方的图标与名称。
- (void)refreshCardBadges;
/// 当前应用的截图从它在屏幕上的当前位置缩到卡片位（应用进入后台的过渡）。
- (void)animateEntryForTask:(UIView *)task fromRect:(CGRect)rect cornerRadius:(CGFloat)radius;
/// 桌面进入后台：整排卡片从屏幕左侧滑入。
- (void)animateDeckEntryFromLeft;
@end
