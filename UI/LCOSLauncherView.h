#pragma once

#import <UIKit/UIKit.h>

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
/// 应用图标在所有页里的矩形（换算到 view 坐标）；找不到返回 CGRectZero。
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel inView:(UIView *)view;
/// 回桌面图标本体的收缩动画（远边锚定、名称不动、CA 关键帧）。
/// landingScale 是图标自身落点比例（如 0.94）；allowPop 只在卡片全程盖住放大后的图标时为 YES。
- (void)playHomeShrinkForAppModel:(LCOSAppModel *)appModel
                     landingScale:(CGFloat)landingScale
              shrinkStartFraction:(CGFloat)shrinkStartFraction
                         duration:(CFTimeInterval)duration
                         allowPop:(BOOL)allowPop;
/// 回桌面落地后图标本体的回弹（0.94 → 1.0，单向，0.13 秒 ease-out）。
- (void)playHomeBounceForAppModel:(LCOSAppModel *)appModel fromScale:(CGFloat)fromScale;
/// 复位所有图标本体的回桌面动画与缩放（回桌面计算图标矩形前、隐藏桌面/重建图标前调用）。
- (void)resetHomeIconAnimations;
/// 应用图标在当前页的矩形（换算到 view 坐标）；当前页没有它返回 CGRectZero。
- (CGRect)iconFrameForAppModel:(LCOSAppModel *)appModel onCurrentPageInView:(UIView *)view;

@end
