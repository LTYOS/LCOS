#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// iOS 26 风格的应用图标网格，支持分页翻页
@interface LCOSGrid : UIView

@property (nonatomic, strong) NSMutableArray *pages;
@property (nonatomic, strong, readonly) UIPanGestureRecognizer *pagingGestureRecognizer;

/** 设置要显示的应用模型数组（会自动分页） */
- (void)setApps:(NSArray<LCOSAppModel *> *)apps;
/** 当前网格里的全部应用（桌面空闲预热启动图用）。 */
@property (nonatomic, copy, readonly, nullable) NSArray<LCOSAppModel *> *allApps;

/** 点击图标回调 */
@property (nonatomic, copy, nullable) void (^onAppTapped)(LCOSAppModel *appModel);

/** Suspends paging while another full-screen gesture owns the touch. */
- (void)setLauncherGestureActive:(BOOL)active;

/**
 应用图标在所有页里的矩形（换算到 view 坐标）。用于从桌面图标放大。
 找不到返回 CGRectZero。
 */
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view;

/**
 应用图标在**当前页**的矩形（换算到 view 坐标）。用于从应用缩回桌面图标。
 当前页没有该应用、或应用在别的页时返回 CGRectZero。
 */
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view;

/**
 回桌面图标收尾：只给图标本体播一条 settle CA transform 关键帧（远边预放大、名称不动）。
 landingScale 是图标自身的落点比例（如 0.94），不是任务/图标尺寸比；
 fadeStartFraction 是卡片淡出起点占卡片总时长的比例，图标保持到淡出中段（alpha≈0.5）
 再以 0.10 秒缩到 landingScale 并回中心，最后以 0.13 秒回弹到 1.0；allowPop 只决定是否先做
 不可见的 1.0→1.05 放大。卡片与桌面仍在原来的 0.28 秒曲线里落地，图标收尾跨过落地继续播。
 */
- (void)playHomeSettleForAppModel:(LCOSAppModel *)appModel
                     landingScale:(CGFloat)landingScale
                fadeStartFraction:(CGFloat)fadeStartFraction
                     cardDuration:(CFTimeInterval)cardDuration
                         allowPop:(BOOL)allowPop;

/// 复位所有图标的回桌面动画与缩放（回桌面计算图标矩形前、移除旧页建新页前调用）。
- (void)resetHomeIconAnimations;

@end

NS_ASSUME_NONNULL_END
