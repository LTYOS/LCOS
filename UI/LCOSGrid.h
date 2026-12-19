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
 回桌面缩小这一段：只摆图标的 transform（0.5–1.0），动画由壳的动画块负责——
 调用方在同一个 UIView 动画块里写任务和图标，两者才是同一条曲线、同一帧落地。
 */
- (void)setIconScale:(CGFloat)scale forAppModel:(LCOSAppModel *)appModel;

/**
 回桌面落地后图标的那一下回弹：从 fromScale（clamp 到 0.5–1.0）单向长回 1.0，
 0.20 秒 ease-out，不过冲、不回缩。
 */
- (void)bounceIconForAppModel:(LCOSAppModel *)appModel fromScale:(CGFloat)fromScale;

@end

NS_ASSUME_NONNULL_END
