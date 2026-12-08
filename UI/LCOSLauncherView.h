#pragma once

#import <UIKit/UIKit.h>

@class LCOSGrid;
@class LCOSDock;

@interface LCOSLauncherView : UIViewController

@property (nonatomic, strong) LCOSGrid *grid;
@property (nonatomic, strong) LCOSDock *dock;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UIImageView *wallpaperView;
/// 图标 + 页面指示器 + dock 共用的页面容器：整体绕屏幕中心等比缩放，壁纸留在容器外不缩放。
@property (nonatomic, strong) UIView *pageContainer;
/// 当前页面缩放（1.0 桌面、0.90 应用/后台、拖动中最低 0.85）。只读，改它走 updatePageScale:。
@property (nonatomic, assign, readonly) CGFloat pageScale;
/// 设置页面缩放。内部会自己处理布局被重排时的 transform 还原与重设。
- (void)updatePageScale:(CGFloat)scale;

@end
