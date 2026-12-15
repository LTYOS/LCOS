#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;

@interface LCOSTaskRecord : NSObject
@property (nonatomic, weak) UIView *view;
@property (nonatomic, strong) UIViewController *controller;
@property (nonatomic, assign) BOOL fromLCOS;
@property (nonatomic, copy) NSString *uuid;
/// 这个任务是从哪个应用模型打开/恢复的。回桌面的图标落地动画要在没有后台索引
/// 的情况下也能拿到图标，所以模型跟着记录走，不再只靠 prepareAppIndex 那张表。
@property (nonatomic, strong) LCOSAppModel *appModel;
@end
