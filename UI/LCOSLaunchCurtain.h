//
//  LCOSLaunchCurtain.h
//  LCOS
//
//  冷启动占位卡：客进程还没画出第一帧时，用它盖住任务视图那张"白纸窗口"。
//  内容优先用应用自己的启动图（LaunchScreen），取不到才退回"图标 + 平均色底"。
//  几何、圆角、缩放全部由调用方按任务视图同步，动画里不会错位。
//

#import <UIKit/UIKit.h>

@interface LCOSLaunchCurtain : UIView

/// launchImage 为 nil 时退回图标卡；两者都为 nil 时是纯深色底，仍然能当占位卡。
+ (instancetype)curtainWithIcon:(UIImage *)icon launchImage:(UIImage *)launchImage;

@end
