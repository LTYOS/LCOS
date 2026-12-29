#pragma once
#import <UIKit/UIKit.h>
#import <stdint.h>

/// 后台卡片的基础缩放比例（焦点卡）。4 张卡时其余卡片以它为准递进大小。
extern CGFloat const LCOSSwitcherCardScale;

typedef NSDictionary<NSString *, id> *LCOSCardInfo;

@interface LCOSBackgroundView : UIView
@property (nonatomic, copy) void (^onHome)(void);
@property (nonatomic, copy) BOOL (^onActivateTask)(UIView *taskView);
@property (nonatomic, copy) BOOL (^onCloseTask)(UIView *taskView);
@property (nonatomic, copy) void (^onTaskPresented)(UIView *taskView);
/// 卡片开始放大成全屏之前回调（几何变化前）：壳层在这里把客窗口圆角写回显示安全半径（设备默认圆角，本机 62、回退 44）并等回执。
@property (nonatomic, copy) void (^onTaskWillPresent)(UIView *taskView);
/// v1.0.209：卡片放大成全屏的完成点回调（在 restoreTaskGeometry 撤掉卡片圆角/遮罩之前）：
/// 壳层在这里把客窗口圆角直接写 0，随后宿主再撤卡片遮罩。
@property (nonatomic, copy) void (^onTaskReachedFullscreen)(UIView *taskView);
/// 退场第一帧回调（带本次退场时长）：桌面页要和卡片同步开始放大，
/// 不能等卡片飞完才动。两条退场路径（左滑、整体淡出）都会触发。
@property (nonatomic, copy) void (^onExitBegan)(NSTimeInterval duration);
/// 卡片上方的名称与图标，返回 @{@"name": NSString, @"icon": UIImage}；可以返回 nil。
@property (nonatomic, copy) LCOSCardInfo (^taskInfoProvider)(UIView *taskView);
@property (nonatomic, copy, readonly) NSArray<UIView *> *taskViews;
@property (nonatomic, assign, readonly) NSUInteger placementCount;
@property (nonatomic, assign, readonly) NSUInteger cardCount;
/// 居中那张卡在 taskViews 里的下标。
@property (nonatomic, assign, readonly) NSUInteger focusIndex;
/// 从桌面进入：3 张、整排从左侧滑入；从应用进入：4 张、当前应用在右缘外。
@property (nonatomic, assign) BOOL desktopEntry;
/// 焦点卡的最终缩放比例：导航条收缩到这个比例再淡出。
- (CGFloat)focusCardScale;
/// 某张卡（nil = 焦点卡）的最终矩形 / 缩放：导航条缩进这张卡的位置。
- (CGRect)cardRectForTask:(UIView *)task;
- (CGFloat)cardScaleForTask:(UIView *)task;
/// 退出后台：卡片按各自速度从屏幕左侧滑出，背景淡化，完成后回调。
- (void)animateExitToLeftWithCompletion:(void (^)(void))completion;
/// 退出后台的统一收尾：卡片与背景一起淡出（不再瞬间消失），完成后回调。
- (void)fadeOutBackgroundWithCompletion:(void (^)(void))completion;
/// 正在退场：收尾只做一次，避免重复淡出。
@property (nonatomic, assign, readonly) BOOL exiting;
/// 后台页被展示的时刻（CACurrentMediaTime）。刚展示的一小段里拒绝输入：
/// 那时落在页面上的只可能是"打开后台的那根手指"的尾巴。
@property (nonatomic, assign) NSTimeInterval presentedAt;
/// 进场中那张卡：setLiveTaskViews 先保持它在手势里的尺寸，
/// 由 animateEntryForTask 从当前位置弹簧到卡片位。
@property (nonatomic, weak) UIView *entryTask;
/// 卡片就是真实任务视图：按卡片矩形做 transform，不截图、不隐藏。
- (void)setLiveTaskViews:(NSArray<UIView *> *)taskViews;
- (void)setTransitionProgress:(CGFloat)progress;
- (void)restoreTaskGeometry;
- (void)prepareForTaskActivation;
- (void)removeTaskFromCards:(UIView *)taskView;
/// 应用索引建好后刷新卡片上方的图标与名称。
- (void)refreshCardBadges;
/// 当前应用从手势里的尺寸弹簧回卡片位（应用进入后台的收尾）。
- (void)animateEntryForTask:(UIView *)taskView fromRect:(CGRect)rect cornerRadius:(CGFloat)radius;
/// 桌面进入后台：整排卡片从屏幕左侧滑入。
- (void)animateDeckEntryFromLeft;
/// 跨进程触摸桥：客进程把落在卡片上的手指回传过来。
/// phase：0 began / 1 moved / 2 ended / 3 cancelled；u、v 是客应用窗口内的归一化坐标，
/// hash 用来认出这是哪一张卡，time 是客进程自己的采样时刻（求速度用，不能用宿主收包时间）。
/// 卡片区域与后台空白处走同一套手势。
- (void)relayTouchPhase:(NSInteger)phase hash:(uint32_t)hash u:(CGFloat)u v:(CGFloat)v time:(CFTimeInterval)time;
@end
