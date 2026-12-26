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
 回桌面缩小这一段：只给图标本体播一条 CA transform 关键帧（远边锚定、名称不动）。
 landingScale 是图标自身的落点比例（如 0.94），不是任务/图标尺寸比；
 allowPop=YES 且淡出开始不早于 0.04 秒时先做不可见的 1.0→1.05 放大。
 任务仍在同一条 UIView 动画里缩到图标位置；两组动画由 +Edge.m 同步起播、同一帧落地。
 */
- (void)playHomeShrinkForAppModel:(LCOSAppModel *)appModel
                     landingScale:(CGFloat)landingScale
              shrinkStartFraction:(CGFloat)shrinkStartFraction
                         duration:(CFTimeInterval)duration
                         allowPop:(BOOL)allowPop;

/**
 回桌面落地后图标本体的那一下回弹：从 fromScale 单向长回 1.0，
 LCOSHomeIconBounceDuration（0.13 秒）ease-out，不过冲、不回缩。
 */
- (void)playHomeBounceForAppModel:(LCOSAppModel *)appModel fromScale:(CGFloat)fromScale;

/// 复位所有图标的回桌面动画与缩放（回桌面计算图标矩形前、移除旧页建新页前调用）。
- (void)resetHomeIconAnimations;

@end

NS_ASSUME_NONNULL_END
