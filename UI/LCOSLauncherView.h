#pragma once

#import <UIKit/UIKit.h>

@class CAKeyframeAnimation;
@class LCOSGrid;
@class LCOSDock;
@class LCOSAppModel;

@interface LCOSLauncherView : UIViewController

@property (nonatomic, strong) LCOSGrid *grid;
@property (nonatomic, strong) LCOSDock *dock;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIImageView *wallpaperView;
/// 图标 + 页面指示器 + dock 共用的页面容器：整体绕屏幕中心等比缩放，壁纸留在容器外不缩放。
@property (nonatomic, strong) UIView *pageContainer;
/// 当前页面缩放（1.0 桌面、LCOSDesktopPageScale=0.93 应用/后台）。只读，改它走 updatePageScale:。
@property (nonatomic, assign, readonly) CGFloat pageScale;
/// 当前整页模糊进度（0 清晰 / 1 全模糊）。收尾时用它判断"还要不要退模糊"。
@property (nonatomic, assign, readonly) CGFloat backdropBlurProgress;
/// 设置页面缩放。内部会自己处理布局被重排时的 transform 还原与重设。
- (void)updatePageScale:(CGFloat)scale;
/// 打开应用 / 进后台时整页失焦的模糊进度（0 = 清晰，1 = 全模糊）。
/// 参考 iOS 26：模糊几乎在点击那一瞬就到位（约 0.1 秒），并且**不压暗**——
/// 我们以前那层深色材质让背景发灰发闷，就是这个"不通透"。
- (void)setBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration;
/// v1.0.205：与卡片 beginTime 对齐的延迟版本；delay=0 等同旧入口。
- (void)setBackdropBlurProgress:(CGFloat)progress animated:(BOOL)animated duration:(NSTimeInterval)duration delay:(NSTimeInterval)delay;
/// 应用图标在所有页里的矩形（换算到 view 坐标）；找不到返回 CGRectZero。
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view;
/// 回桌面图标跟随卡片（v1.0.204）：用 Edge 按卡片与页面轨迹采样好的关键帧驱动当前页
/// 真实图标本体；找不到当前页图标返回 NO（调用方走无图标回桌面路径）。
- (BOOL)playHomeFollowForAppModel:(LCOSAppModel *)appModel
                        animation:(CAKeyframeAnimation *)animation
                      landingTime:(CFTimeInterval)landingTime
                    totalDuration:(CFTimeInterval)totalDuration;
/// 启动图标跟随卡片（v1.0.205）：直接在当前页真实图标上放大，不缩小、不回弹。
- (BOOL)playLaunchFollowForAppModel:(LCOSAppModel *)appModel
                          animation:(CAKeyframeAnimation *)animation
                        landingTime:(CFTimeInterval)landingTime
                      totalDuration:(CFTimeInterval)totalDuration;
/// 复位所有图标本体的回桌面动画、层级、阴影与原图（回桌面计算图标矩形前、隐藏桌面/重建图标前调用）。
- (void)resetHomeIconAnimations;
/// 只清回桌面跟飞，保留启动跟飞（启动交接隐藏桌面时用）。
- (void)resetHomeIconAnimationsPreservingLaunchFollow;
/// 复位启动跟飞与它的浮起层级（取消/超时/回桌面/切后台/动画落地后调用）。
- (void)resetLaunchIconAnimations;
/// 应用图标在当前页的矩形（换算到 view 坐标）；当前页没有它返回 CGRectZero。
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view;

@end
