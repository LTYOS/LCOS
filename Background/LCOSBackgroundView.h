#pragma once
#import <UIKit/UIKit.h>
#import <stdint.h>

/// 后台卡片的基础缩放比例（焦点卡）。4 张卡时其余卡片以它为准递进大小。
extern CGFloat const LCOSSwitcherCardScale;

typedef NSDictionary<NSString *, id> *LCOSCardInfo;

/// 后台页（v1.0.222）：卡片几何/动画由后台页内唯一 CADisplayLink 逐帧写 layer。
/// 输入唯一来源是宿主裸触摸 touchesBegan/Moved/Ended/Cancelled（屏幕坐标）：后台门禁在窗口/容器/
/// 识别器之外递归关闭任务视图层树 allowsHitTesting（托管场景 CALayerHost 的 CA 命中），卡片与
/// 空白触摸都落到后台页，1:1 直接跟手；不再有客盾 local 闭环/预测/桥。拖动只置 needsRender，
/// 由显示链接每帧统一渲染一次。普通/收缩/折叠拖动全部只走连续槽位布局，不再有单卡 1:1 抬升；
/// 弹簧只在两端越界触发：左端 p<0 恢复 v1.0.221 手感——锚点卡 1:1 跟手、其余卡叠橡皮筋
/// deckOverscrollX；左端回弹改 0.80s smoothstep（起止速度 0）；右端折叠叠槽后整叠指数缩小、
/// 回原位保持 0.50s 临界阻尼弹簧；普通换页仍 0.35s easeOutCubic。进场、点卡回应用、点空白退场、
/// 点卡收起/补位等动画由 CADisplayLink 逐帧写 layer 改为 Core Animation 关键帧（渲染服务器插值，
/// 不锁帧）；进场起点在屏幕左缘外（焦点卡右缘=0、相邻卡再左 40×|δ|）以 1.18× 起始尺寸滑入并
/// 缩回正常卡大小；点卡回应用时侧卡保持横向滑出/淡出，缩放按焦点卡相同倍率（含两侧图标标签跟随）；
/// 点空白退场只左移不改透明度；标签名字按 |delta| 连续淡入淡出、图标常显；上滑关闭时邻卡按拖动
/// 进度向移除后槽位靠拢（下滑/回落反向退回）；收缩态左滑折叠到“所有卡叠槽 5、旧 5 号大小”
/// （5 淡出、6/7 同槽同位只露 7）；松手 T=0.30s 惯性；点击只用按下点命中的卡片/空白。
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
/// 退出后台：卡片按各自速度从屏幕左侧滑出，背景淡化，完成后回调。
- (void)animateExitToLeftWithCompletion:(void (^)(void))completion;
/// 退出后台的统一收尾：卡片与背景一起淡出（不再瞬间消失），完成后回调。
- (void)fadeOutBackgroundWithCompletion:(void (^)(void))completion;
/// 正在退场：收尾只做一次，避免重复淡出。
@property (nonatomic, assign, readonly) BOOL exiting;
/// 后台页被展示的时刻（CACurrentMediaTime）。刚展示的一小段里拒绝输入：
/// 那时落在页面上的只可能是"打开后台的那根手指"的尾巴。
@property (nonatomic, assign) NSTimeInterval presentedAt;
/// 进场中那张卡：setLiveTaskViews 前由壳写入，记下它手势里的尺寸/位置作为进场起点；
/// 标签随卡片同一进度移动并淡入。进场/拖动/回弹/点卡放大/退场/删卡补位全部由同一驱动写 layer。
@property (nonatomic, weak) UIView *entryTask;
/// 卡片就是真实任务视图：按卡片矩形写 layer transform/position，不截图、不隐藏。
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
@end
