//
//  LCOSLaunchCurtain.h
//  LCOS
//
//  冷启动占位卡：客进程还没画出第一帧时，用它盖住任务视图那张"白纸窗口"。
//  内容 = 应用图标 + 从图标平均色得到的底色（等价于应用的启动图），
//  几何、圆角、缩放全部由 shell 按任务视图同步，动画里不会错位。
//

#import <UIKit/UIKit.h>

@interface LCOSLaunchCurtain : UIView

/// icon 为空时退回深色底、不画图标，仍然可以当占位卡用。
+ (instancetype)curtainWithIcon:(UIImage *)icon;

@end
