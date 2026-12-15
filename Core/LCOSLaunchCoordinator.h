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

/// 点击那一刻就把占位卡建好、摆到图标位，但**先不显示**（屏幕上还是桌面自己的图标）。
/// 几何固定：客进程窗口比例 440×956、圆角恒为 62，从图标中心、宽 = 图标宽等比放大到
/// 全屏；卡内是正方形图标（圆角按桌面比例遮罩、不拉伸），卡底是纯黑（冷启动）。
/// 冷启动 opaqueBase=YES（黑卡，有启动图就换成启动图），热启动 opaqueBase=NO
///（透明底，底下是活画面）。
/// 宿主窗口建好后由 shell 用 -takeLaunchCurtainWithProgress: 接管。
+ (void)prepareLaunchCurtainForModel:(LCOSAppModel *)model
                          iconFrame:(CGRect)iconFrame
                         opaqueBase:(BOOL)opaqueBase;
/// 点击这一刻起播：卡上屏 + CA 关键帧 + 卡底淡入 + 桌面页收缩/整页失焦（同一条时间轴）。
/// 只有"看得见的部分"在这里——启动请求在点击那一刻就发出去了，这一段失败最多没有动画。
+ (BOOL)kickoffLaunchVisualsForModel:(LCOSAppModel *)model;
/// 桌面页收缩（1.0 → 0.93）+ 整页失焦，一次启动只发一次：起播与接管谁先到谁发。
/// 正常路径由 -kickoffLaunchVisualsForModel: 在点击那一帧发出；没建出卡（例如第一次
/// 启动、还没有容器 UUID）时由 shell 在起播前补发。
+ (void)beginDesktopHandoffVisuals;
/// 接管：撤掉独立动画，返回卡 + 由起播时刻算出的缓出进度（0–1）。只接时间轴、不重播。
/// 没有卡时返回 nil、进度 0。
+ (nullable LCOSLaunchCurtain *)takeLaunchCurtainWithProgress:(nullable CGFloat *)outProgress;
/// 立刻撤掉（启动失败、被新一次启动顶掉、超时）。
+ (void)cancelLaunchCurtain;

/// 宿主启动时调用一次：读上一轮留下的起播阶段标记（见 .m 里的说明）。
/// 上一次死在起播块里就打开安全模式——本进程不建占位卡、不动桌面页缩放与模糊，
/// 先保证"应用能打开"，动画下一版再说。
+ (void)auditPreviousLaunch;

@end

NS_ASSUME_NONNULL_END
