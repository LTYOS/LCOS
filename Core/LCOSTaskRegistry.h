#pragma once
#import <UIKit/UIKit.h>

@class LCOSAppModel;

@interface LCOSTaskRegistry : NSObject
+ (instancetype)shared;
- (BOOL)registerTask:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (BOOL)beginVirtualLaunchForBundleName:(NSString *)bundleName uuid:(NSString *)uuid;
- (void)cancelVirtualLaunchForUUID:(NSString *)uuid;
- (BOOL)hasPendingVirtualLaunchForBundleName:(NSString *)bundleName;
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
/// 任务对应的应用模型（名称、图标）。先认任务记录里存的那一个，再退回
/// 待启动请求/后台索引；查到就写回记录，之后不再依赖索引。
- (LCOSAppModel *)appModelForTask:(UIView *)view;
/// 打开应用时把模型挂到任务记录上（出场/回桌面都要用它取图标与名称）。
- (void)attachAppModel:(LCOSAppModel *)model toTask:(UIView *)view;
/// 建一次 uuid -> 应用模型 的索引（主线程，只建一次）。
- (void)prepareAppIndex;
- (UIView *)activeTaskFromLCOS:(BOOL)fromLCOS;
- (void)activateTask:(UIView *)view fromLCOS:(BOOL)fromLCOS;
/// 只做登记（活动任务、最近使用顺序、藏起其它任务），不碰宿主窗口。
/// 宿主激活已经发生时（presentTaskIfReady 那条路）用它，避免同一次打开跑两遍。
- (void)recordTaskActivation:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (BOOL)activateTaskWithUUID:(NSString *)uuid fromLCOS:(BOOL)fromLCOS;
- (BOOL)hasRunningTaskWithUUID:(NSString *)uuid;
/// 按应用 bundle（bundle 文件夹名，兼容 scene 的 bundleId）查正在运行的任务 UUID。
- (NSString * _Nullable)runningTaskUUIDForBundleName:(NSString *)bundleName;
- (BOOL)closeTask:(UIView *)view;
- (BOOL)hasRunningTasksFromLCOS:(BOOL)fromLCOS;
- (id)controllerForTask:(UIView *)view;
@end
