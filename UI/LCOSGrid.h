#pragma once

#import <UIKit/UIKit.h>

@class CAKeyframeAnimation;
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
 回桌面图标跟随卡片（v1.0.204）：只找**当前页**的图标本体，用调用方按卡片与页面
 轨迹采样好的 CA 关键帧驱动它；同时把它临时提到页面子视图最前（名称标签压到本体下、
 阴影隐藏由 LCOSAppIconView 处理），totalDuration 秒后恢复原 z-order。
 找不到当前页图标、或图标已不在页上时返回 NO，调用方改走无图标回桌面路径。
 */
- (BOOL)playHomeFollowForAppModel:(LCOSAppModel *)appModel
                        animation:(CAKeyframeAnimation *)animation
                      landingTime:(CFTimeInterval)landingTime
                    totalDuration:(CFTimeInterval)totalDuration;

/// 启动图标跟随卡片（v1.0.205）：只找当前页真实图标，独立于回桌面跟飞地抬升 z-order 并播放。
- (BOOL)playLaunchFollowForAppModel:(LCOSAppModel *)appModel
                          animation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime
                      totalDuration:(CFTimeInterval)totalDuration;

/// 复位所有图标的回桌面动画、图片、标签层级与临时 z-order（回桌面计算图标矩形前、移除旧页建新页前调用）。
- (void)resetHomeIconAnimations;
/// 只清回桌面跟飞，保留启动跟飞。
- (void)resetHomeIconAnimationsPreservingLaunchFollow;
/// 复位启动跟飞、启动浮起层级与代次。
- (void)resetLaunchIconAnimations;

/// 局部文字阴影采样用的桌面壁纸视图（v1.0.205）；Launcher 在创建 grid 后设置。
@property (nonatomic, weak, nullable) UIImageView *wallpaperView;
/// 按所有页图标标签的静止位置重算局部文字阴影（应用重建、布局/壁纸变更、窗口出现、页缩放回到 1.0 时调用）。
- (void)refreshLocalTextShadowsForAllPages;

@end

NS_ASSUME_NONNULL_END
