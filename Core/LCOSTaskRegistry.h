#pragma once
#import <UIKit/UIKit.h>

@class LCOSAppModel;

@interface LCOSTaskRegistry : NSObject
+ (instancetype)shared;
- (BOOL)registerTask:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (BOOL)beginVirtualLaunchForBundleName:(NSString *)bundleName uuid:(NSString *)uuid;
- (void)cancelVirtualLaunchForUUID:(NSString *)uuid;
- (BOOL)completeVirtualLaunchForTask:(UIView *)view;
- (void)taskDidFinishInitialization:(UIViewController *)controller error:(NSError *)error;
- (void)taskPresenterDidBecomeReady:(id)scene;
- (void)unregisterTask:(UIView *)view;
- (void)unregisterTaskWithUUID:(NSString *)uuid;
- (void)unregisterTaskWithController:(UIViewController *)controller;
- (BOOL)isTaskRunning:(UIView *)view;
- (NSArray<UIView *> *)runningTasksFromLCOS:(BOOL)fromLCOS;
/// 最近使用顺序（最老在前，当前应用在最后）。后台卡片只认这个顺序。
- (NSArray<UIView *> *)tasksByRecencyFromLCOS:(BOOL)fromLCOS;
/// 任务对应的应用模型（名称、图标）。按 dataUUID 反查，进程内缓存。
- (LCOSAppModel *)appModelForTask:(UIView *)view;
/// 建一次 uuid -> 应用模型 的索引（主线程，只建一次）。
- (void)prepareAppIndex;
- (UIView *)activeTaskFromLCOS:(BOOL)fromLCOS;
- (void)activateTask:(UIView *)view fromLCOS:(BOOL)fromLCOS;
/// 只做登记（活动任务、最近使用顺序、藏起其它任务），不碰宿主窗口。
/// 宿主激活已经发生时（presentTaskIfReady 那条路）用它，避免同一次打开跑两遍。
- (void)recordTaskActivation:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (BOOL)activateTaskWithUUID:(NSString *)uuid fromLCOS:(BOOL)fromLCOS;
- (BOOL)hasRunningTaskWithUUID:(NSString *)uuid;
- (BOOL)closeTask:(UIView *)view;
- (BOOL)hasRunningTasksFromLCOS:(BOOL)fromLCOS;
- (id)controllerForTask:(UIView *)view;
@end
