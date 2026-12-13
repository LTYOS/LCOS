#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

NS_ASSUME_NONNULL_BEGIN

/// iOS 26 风格的应用图标网格，支持分页翻页
@interface LCOSGrid : UIView

@property (nonatomic, strong) NSMutableArray *pages;
@property (nonatomic, strong) NSMutableArray *currentPageItems;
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

/**
 应用图标在**当前页**的矩形（换算到 view 坐标）。用于从应用缩回桌面图标。
 当前页没有该应用、或应用在别的页时返回 CGRectZero。
 */
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view;

/**
 当前页的应用模型（按图标顺序）。启动图预热只先渲这一页：
 全部应用一起渲要 5 秒、每 80ms 压一次主线程，正好压在"进桌面"和"点图标"上。
 */
- (NSArray<LCOSAppModel *> *)modelsForCurrentPage;


@end

NS_ASSUME_NONNULL_END
