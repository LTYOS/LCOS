#pragma once

#import "LCOSTaskRegistry.h"
#import "LCOSTaskRecord.h"

@interface LCOSTaskRegistry ()
@property (nonatomic, strong) NSMutableArray<LCOSTaskRecord *> *records;
@property (nonatomic, weak) UIView *activeNativeTask;
@property (nonatomic, weak) UIView *activeLCOSTask;
@property (nonatomic, assign) BOOL hooksInstalled;
@property (nonatomic, strong) NSMutableDictionary<NSValue *, NSNumber *> *pendingPresentations;
@property (nonatomic, strong) NSMutableSet<NSValue *> *readyPresenters;
@property (nonatomic, copy) NSString *pendingVirtualBundleName;
@property (nonatomic, copy) NSString *pendingVirtualUUID;
- (LCOSTaskRecord *)recordForTask:(UIView *)view;
- (void)touchRecencyForTask:(UIView *)view;
- (BOOL)isRunning:(UIView *)view;
- (void)presentTaskWhenReady:(UIView *)view fromLCOS:(BOOL)fromLCOS;
- (void)presentTaskIfReady:(UIView *)view;
- (BOOL)hasLifecycleRegistration:(UIView *)view;
- (void)registerTask:(UIView *)view fromLCOS:(BOOL)fromLCOS lifecycleReady:(BOOL)lifecycleReady;
- (NSValue *)pendingKeyForTask:(UIView *)view;
- (BOOL)claimPendingVirtualLaunchForBundleName:(NSString *)callbackName
                                          uuid:(NSString *)uuid
                                    controller:(UIViewController *)controller
                                  resolvedUUID:(NSString * _Nullable * _Nullable)resolvedUUID;
@end
