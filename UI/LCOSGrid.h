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

/** 点击图标回调 */
@property (nonatomic, copy, nullable) void (^onAppTapped)(LCOSAppModel *appModel);

/** Suspends paging while another full-screen gesture owns the touch. */
- (void)setLauncherGestureActive:(BOOL)active;

/**
 应用图标在所有页里的矩形（换算到 view 坐标）。用于从桌面图标放大。
 找不到返回 CGRectZero。
 */
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view;

/** 应用回到桌面时图标的那一下回弹（参考 iOS 26：图标先缩一点再弹回原尺寸）。 */
/// 回桌面落地：图标从 fromScale 长回 1.0（单向、不回缩）。fromScale 由壳给出，
/// 和卡片落地的缩放是同一个值。
- (void)bounceIconForAppModel:(LCOSAppModel *)appModel fromScale:(CGFloat)fromScale;

/// 回桌面缩小的那一段：把图标按 scale 摆好（要写在壳的动画块里，跟着同一条曲线缩），
/// 落地时再由 -bounceIconForAppModel:fromScale: 长回去。一份图标、一条时间轴。
- (void)setIconScale:(CGFloat)scale forAppModel:(LCOSAppModel *)appModel;

/**
 应用图标在**当前页**的矩形（换算到 view 坐标）。用于从应用缩回桌面图标。
 当前页没有该应用、或应用在别的页时返回 CGRectZero。
 */
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view;


@end

NS_ASSUME_NONNULL_END
