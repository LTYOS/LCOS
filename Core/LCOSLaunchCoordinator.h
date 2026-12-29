#pragma once

#import <UIKit/UIKit.h>

@class LCOSAppModel;
@class LCOSLaunchCurtain;
@class LCOSLauncherView;

NS_ASSUME_NONNULL_BEGIN

/// 起播动画组的 CAAnimationDelegate 落地回调（v1.0.198：落地只由这一个回调触发）。
@protocol LCOSLaunchLandingObserver <NSObject>
- (void)launchAnimationDidLand:(BOOL)finished
                    finalScale:(CGFloat)scale
                   finalCenter:(CGPoint)center
                    finalAlpha:(CGFloat)alpha;
@end

@interface LCOSLaunchCoordinator : NSObject
+ (void)launchApp:(LCOSAppModel *)app;
+ (void)completeLaunchIfTaskReady:(UIView *)task;
+ (void)cancelPendingVirtualLaunch;
/// 桌面发起的启动仍在进行中：宿主正在创建应用窗口，它首帧之前是空窗口。
+ (BOOL)pendingVirtualLaunchActive;
/// 这次桌面启动对应的应用模型（还没被 clearPendingVirtualApp 清掉时有效）。
/// 第一次启动时任务注册表里的应用索引可能还没建好，出场动画靠它拿图标与 bundle。
+ (nullable LCOSAppModel *)pendingVirtualApp;
/// 宿主回调/scene 确认了真实任务 UUID：回填待启动模型与 pending 记录，
/// 避免超时、完成判断和后续点击继续使用占位或旧 UUID。
+ (void)noteResolvedVirtualLaunchUUID:(nullable NSString *)uuid;
/// 记录宿主 addRunningApp 回调（最多保留最近 8 条），超时日志用它核对回调证据。
+ (void)recordHostLaunchCallbackWithName:(nullable NSString *)name uuid:(nullable NSString *)uuid;
+ (NSString *)hostLaunchCallbackHistory;
/// 从"手指点了应用"到现在的毫秒数（判据用；没有进行中的启动时返回 -1）。
/// 冷启动要等客进程起来，这段时间必须可量：点→dispatch→宿主回调→首帧→起播。
+ (double)millisecondsSinceLaunchRequest;

/// 冷启动点击那一刻就把占位卡建好、摆到图标位，但**先不显示**（屏幕上还是桌面自己的图标）。
/// 几何固定：客进程窗口比例 440×956、圆角恒为显示安全半径（系统回报值 − 2，本机 60），从图标中心、宽 = 图标宽等比放大到
/// 全屏；卡内只有一层底（v1.0.183 起不放图标），纯黑底 + 启动图。
/// 卡上只挂一组 CAAnimationGroup，模型直接终点；落地只由组回调触发。
+ (void)prepareLaunchCurtainForModel:(LCOSAppModel *)model
                          iconFrame:(CGRect)iconFrame
                         opaqueBase:(BOOL)opaqueBase;
/// 热启动点击：不再建透明卡，只记这次点击的时间轴 anchor（beginTime = 点击 + 0.05s）。
/// 等 shell 的 presentTask 把 task 挂出来后，正常用同一组 CA 动画把 task 从图标位送到全屏；
/// 若目标 scene 未激活，先挂首帧 hold（见下），激活后重锚再起播。
+ (void)noteLaunchTapForModel:(LCOSAppModel *)model
                    iconFrame:(CGRect)iconFrame
                   opaqueBase:(BOOL)opaqueBase;
/// 点击这一刻起播：卡上屏 + 唯一一组 CA 动画 + 桌面页收缩/整页失焦（同一条时间轴）。
/// 只有"看得见的部分"在这里——启动请求在点击那一刻就发出去了，这一段失败最多没有动画。
+ (BOOL)kickoffLaunchVisuals;
/// 这一轮冷启动的卡（没有或已撤时 nil）；shell 用它识别"这次是冷启动有卡"。
+ (nullable LCOSLaunchCurtain *)currentLaunchCurtain;
/// 桌面页收缩（1.0 → 0.93）+ 整页失焦，一次启动只发一次。
+ (void)beginDesktopHandoffVisuals;
/// 热启动：给 task.layer 挂与冷卡同一组 CA 动画（scale + position + opacity），
/// 模型恒全屏 identity / alpha 1；动画期间不改模型、不撤动画。
/// 没有本轮点击 anchor 时现起一条（now + FirstFrameDelay）。
/// v1.0.206：返回 YES 表示动画组与 token 确实装上了；NO 表示没有 token（task 为空或
/// 组构建失败），壳层据此立刻走 animation-skipped 收尾，圆角不再等 4s 兜底。
/// 当前热启动放大动画距自然落地的剩余秒数（没有热动画/已落地返回 0）。
/// 壳用它把客窗口圆角归零动画排进放大动画的最后一段。
+ (CFTimeInterval)hotLaunchAnimationRemainingDuration;
+ (BOOL)startHotLaunchAnimationForTask:(UIView *)task
                            fromCenter:(CGPoint)fromCenter
                             fromScale:(CGFloat)fromScale
                              toCenter:(CGPoint)toCenter;
/// 热启动 pending（目标 scene 尚未前台激活）：在 task.layer 上固定动画组首帧
/// （fromCenter/fromScale/首帧 alpha），独立 key `lcos.launch.task.hold`，fillMode=Both、
/// beginTime 远未来，不设 token/delegate；模型保持全屏。正式起播或取消时撤掉，绝不残留。
+ (void)holdHotLaunchStartForTask:(UIView *)task
                       fromCenter:(CGPoint)fromCenter
                        fromScale:(CGFloat)fromScale
                         toCenter:(CGPoint)toCenter;
/// 热启动 pending 恢复后、正式安装动画组之前调用一次：保留 active 与 landingObserver，
/// 把时间轴重锚到 now（tapTime=now，beginTime=now），避免旧点击锚过期；
/// pending 期间首帧 hold 已占屏，恢复后不再额外留 FirstFrameDelay。
+ (void)rebaseHotLaunchTimelineForPendingResume;
/// 落地回调的接收者（shell 每次 presentTask 设置）；时间轴对象弱持有。
+ (void)setLandingObserver:(nullable id<LCOSLaunchLandingObserver>)observer;
/// 立刻撤掉（启动失败、被新一次启动顶掉、超时、进后台）。
+ (void)cancelLaunchCurtain;
/// v1.0.205：撤掉启动图标跟飞并复位图标层级/阴影，冷启动交接时恢复 cover 快照层。
/// 取消、超时、回桌面、切后台、卡片不透明时调用。
+ (void)resetLaunchIconFollowWithReason:(NSString *)reason;
/// 只失效当前安装的回调 token（不撤动画/不清时间轴）：壳层接管或异常收尾时先调它，
/// 之后旧动画组迟到的回调（含 finished=NO）只会被记录并丢弃（v1.0.199）。
+ (void)invalidateLaunchAnimationWithReason:(NSString *)reason;

/// 桌面空闲时预热冷启动覆盖层（拍快照前的空窗口）与各应用启动图缓存。
/// 点击后不再同步渲染启动图；调用多次安全。
+ (void)prewarmLaunchCoverWithLauncher:(nullable LCOSLauncherView *)launcher;

/// 宿主启动时调用一次：读上一轮留下的起播阶段标记（见 .m 里的说明）。
/// v1.0.206：上一次死在起播块里只跳过下一次占位卡（一次性）；热任务动画、图标跟飞、
/// 桌面页收缩与预热照常，下一条可动画的启动仍会装上动画组。
+ (void)auditPreviousLaunch;

@end

NS_ASSUME_NONNULL_END
