#pragma once
#import <UIKit/UIKit.h>

@interface LCOSBackgroundView : UIView
@property (nonatomic, copy) void (^onHome)(void);
@property (nonatomic, copy) BOOL (^onActivateTask)(UIView *taskView);
@property (nonatomic, copy) BOOL (^onCloseTask)(UIView *taskView);
@property (nonatomic, copy) void (^onTaskPresented)(UIView *taskView);
@property (nonatomic, strong, readonly) UIView *cardCanvas;
@property (nonatomic, strong, readonly) UIVisualEffectView *blurView;
@property (nonatomic, strong, readonly) UIView *dimView;
@property (nonatomic, strong, readonly) UIScrollView *scrollView;
@property (nonatomic, copy, readonly) NSArray<UIView *> *taskViews;
@property (nonatomic, assign, readonly) NSUInteger placementCount;
@property (nonatomic, assign, readonly) NSUInteger cardCount;
/// 后台页被展示的时刻（CACurrentMediaTime）。刚展示的一小段里拒绝输入：
/// 那时落在页面上的只可能是"打开后台的那根手指"的尾巴。
@property (nonatomic, assign) NSTimeInterval presentedAt;
- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews;
- (void)setTransitionProgress:(CGFloat)progress;
- (void)restoreTaskGeometry;
- (void)prepareForTaskActivation;
- (void)removeTaskFromCards:(UIView *)task;
- (void)setBackdropActive:(BOOL)active;
@end
