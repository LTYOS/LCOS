#pragma once
#import <UIKit/UIKit.h>

@interface LCOSTaskRegistry : NSObject
+ (instancetype)shared;
- (BOOL)registerTask:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (void)taskDidFinishInitialization:(UIViewController *)controller error:(NSError *)error;
- (void)taskPresenterDidBecomeReady:(id)scene;
- (void)unregisterTask:(UIView *)view;
- (void)unregisterTaskWithUUID:(NSString *)uuid;
- (void)unregisterTaskWithController:(UIViewController *)controller;
- (BOOL)isTaskRunning:(UIView *)view;
- (NSArray<UIView *> *)runningTasksFromLCOS:(BOOL)fromLCOS;
- (UIView *)activeTaskFromLCOS:(BOOL)fromLCOS;
- (void)activateTask:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (BOOL)activateTaskWithUUID:(NSString *)uuid fromLCOS:(BOOL)fromLCOS;
- (BOOL)hasRunningTaskWithUUID:(NSString *)uuid;
- (BOOL)closeTask:(UIView *)view;
- (BOOL)hasRunningTasksFromLCOS:(BOOL)fromLCOS;
- (id)controllerForTask:(UIView *)view;
@end
