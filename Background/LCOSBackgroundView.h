#pragma once
#import <UIKit/UIKit.h>

/// 后台卡片的统一缩放比例。所有卡片同一个尺寸，当前应用居中。
extern CGFloat const LCOSSwitcherCardScale;

typedef NSDictionary<NSString *, id> *LCOSCardInfo;

@interface LCOSBackgroundView : UIView
@property (nonatomic, copy) void (^onHome)(void);
@property (nonatomic, copy) BOOL (^onActivateTask)(UIView *taskView);
@property (nonatomic, copy) BOOL (^onCloseTask)(UIView *taskView);
@property (nonatomic, copy) void (^onTaskPresented)(UIView *taskView);
/// 卡片上方的名称与图标，返回 @{@"name": NSString, @"icon": UIImage}；可以返回 nil。
@property (nonatomic, copy) LCOSCardInfo (^taskInfoProvider)(UIView *taskView);
@property (nonatomic, strong, readonly) UIView *cardCanvas;
@property (nonatomic, strong, readonly) UIVisualEffectView *blurView;
@property (nonatomic, strong, readonly) UIView *dimView;
@property (nonatomic, strong, readonly) UIScrollView *scrollView;
@property (nonatomic, copy, readonly) NSArray<UIView *> *taskViews;
@property (nonatomic, assign, readonly) NSUInteger placementCount;
@property (nonatomic, assign, readonly) NSUInteger cardCount;
/// 居中那张卡在 taskViews 里的下标。默认最后一张：当前应用居中，左边是上一个应用。
@property (nonatomic, assign, readonly) NSUInteger focusIndex;
/// 后台页被展示的时刻（CACurrentMediaTime）。刚展示的一小段里拒绝输入：
/// 那时落在页面上的只可能是"打开后台的那根手指"的尾巴。
@property (nonatomic, assign) NSTimeInterval presentedAt;
- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews;
- (void)setTransitionProgress:(CGFloat)progress;
- (void)restoreTaskGeometry;
- (void)prepareForTaskActivation;
- (void)removeTaskFromCards:(UIView *)task;
- (void)setBackdropActive:(BOOL)active;
/// 从应用滑进后台的第一次落位：从手势中的当前 transform 动画到卡片位置，
/// 而不是先弹回全屏再瞬间变成卡片。
- (void)settleTaskInCard:(UIView *)task;
/// 应用索引建好后补上卡片上方的图标与名称。
- (void)refreshCardBadges;
@end
