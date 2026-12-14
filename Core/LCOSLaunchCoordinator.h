#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;
@class LCOSLaunchCurtain;

NS_ASSUME_NONNULL_BEGIN

@interface LCOSLaunchCoordinator : NSObject
+ (void)launchApp:(LCOSAppModel *)app;
+ (void)completeLaunchIfTaskReady:(UIView *)task;
+ (void)cancelPendingVirtualLaunch;
/// 桌面发起的启动仍在进行中：宿主正在创建应用窗口，它首帧之前是空窗口。
+ (BOOL)pendingVirtualLaunchActive;
/// 这次桌面启动对应的应用模型（还没被 clearPendingVirtualApp 清掉时有效）。
/// 第一次启动时任务注册表里的应用索引可能还没建好，出场动画靠它拿图标与 bundle。
+ (nullable LCOSAppModel *)pendingVirtualApp;
/// 从"手指点了应用"到现在的毫秒数（判据用；没有进行中的启动时返回 -1）。
/// 冷启动要等客进程起来，这段时间必须可量：点→dispatch→宿主回调→首帧→起播。
+ (double)millisecondsSinceLaunchRequest;

/// 点击那一刻就在屏幕上起播的占位卡。几何固定：客进程窗口比例 440×956、圆角恒为 62，
/// 从图标中心、宽 = 图标宽等比放大到全屏；卡里的图标同时被拉伸铺满并淡出。
/// 冷启动 opaqueBase=YES（启动图或黑卡），热启动 opaqueBase=NO（透明底，底下是活画面）。
/// 宿主窗口建好后由 shell 用 -takeLaunchCurtainWithProgress: 接管。
+ (void)startLaunchCurtainForModel:(LCOSAppModel *)model
                         iconFrame:(CGRect)iconFrame
                        opaqueBase:(BOOL)opaqueBase;
/// 接管：停掉独立动画、按屏幕上那一帧定格，返回卡 + 它此刻的缓出进度（0–1）。
/// 没有卡时返回 nil、进度 0。
+ (nullable LCOSLaunchCurtain *)takeLaunchCurtainWithProgress:(nullable CGFloat *)outProgress;
/// 立刻撤掉（启动失败、被新一次启动顶掉、超时）。
+ (void)cancelLaunchCurtain;

@end

NS_ASSUME_NONNULL_END
