//
//  LCOSLaunchTimeline.h
//  LCOS
//
//  打开应用只有一条时间轴。同一个"时长 / 最小卡片 / 圆角"以前在协调器、
//  出场卡、壳的显示链接、回桌面四处各写一份，改一处就漏一处——v1.0.182 起
//  只在这里定义，四处全部引用。
//
//  v1.0.186：整段**一条曲线**（easeInOutCubic，0.34 秒），不再拼两段：
//
//    t = 0      卡上屏：桌面图标大小（scale ≈ 0.156），alpha 0
//    t ≈ 0.10s  缩到最小卡片（scale 0.25）——alpha 正好在这一档到 1
//    t = 0.34s  保持 alpha 1 放大到全屏（440×956，圆角 60）
//
//  alpha 挂在**行程**上（scale 走到最小卡片 = alpha 1），不按时间算：
//  起点、最小卡片、全屏三档在任何设备上都对得上，中间怎么分配时间是曲线的事。
//  以前 alpha 按时间线性走，0.10 秒一到就实心，可那时 scale 只走了全程的一小段
//  ——同一个"到最小卡片"的约定，两套算法给出两个时刻。
//
//  起跑前先留 FirstFrameDelay（0.05 秒）再让 CA 动画开始：点击那一刻主线程马上
//  被宿主建窗占住，第一个可见帧要到 +40~+70ms 才上屏；不留这一段，卡一露面就已经
//  走到 0.24（v1.0.185 冷启动判据），用户看不到"从图标长出来"，只看到闪一下。
//
//  v1.0.198 起这段行程只由**一组 CAAnimationGroup** 沿时间轴驱动（冷卡的卡层与
//  热启动的 task 层共用同一组关键帧），壳层不再用显示链接逐帧写模型、不再有
//  交接/接管帧；时间基准就是点击那一刻，动画组起播时把 beginTime 统一加上
//  FirstFrameDelay。
//  v1.0.199 起动画组与关键帧 removedOnCompletion=YES，撤销前先失效回调 token；
//  不再有 finished=NO 的续接帧。手势在出场中途接管时，按两段手势曲线反解当前
//  presentation 的进度 p0，从 S0 继续拖动。
//  v1.0.203：热启动若目标 scene 未激活而 pending，task 上先挂首帧 hold；
//  scene 激活恢复时时间基准重锚到恢复时刻，不再沿用点击那一刻的旧锚。
//  v1.0.204：pending 恢复重锚后 beginTime=now（hold 已经替掉首帧等待，不再额外
//  加 FirstFrameDelay）；冷启动与正常热启动仍以点击为基准（点击+FirstFrameDelay）。
//
//  回桌面是同一条轴反过来（总 0.28 秒，见 LCOSShellController+Edge.m）：
//  alpha 1 一路缩到最小卡片，再缩到图标大小、同时 alpha 1 → 0。
//

#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

/// 起播起点 alpha：卡与桌面图标同大小时那一档（v1.0.186 起为 0，即从全透明淡入）。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineStartAlpha;

/// 最小卡片：左划导航条不放手、卡片缩到底的那一档（scale 0.25 = 110×239）。
/// 起播时 alpha 在这一档正好到 1；回桌面时从这一档开始淡出。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineMinCardScale;

/// 整段时长：图标大小 → 最小卡片 → 全屏。CA 关键帧、桌面页缩放共用。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineTotalDuration;

/// 起跑前的空档：CA 动画组的 beginTime 推到起播后这么久，首帧才不会从半路出现。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineFirstFrameDelay;

/// easeInOutCubic：t<0.5 用 4t³，否则 1-(2-2t)³/2。两端速度为 0。
/// CA 关键帧采样在用它。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineEased(CGFloat t);

/// 时间 → 缩放（elapsed 不含 FirstFrameDelay）。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineScaleForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

/// 时间 → 路径进度（0 = 起点，1 = 全屏）。中心与缩放共用同一个进度，
/// 卡面才不会一边缩一边和中心错位。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineProgressForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

/// 时间 → 卡内 alpha：从 0 线性涨到最小卡片那一档（progress = progressMin）为 1，
/// 之后恒 1。冷启动的黑卡/启动图与热启动的应用活画面**共用这一条**。
/// （elapsed 不含 FirstFrameDelay）
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineCardAlphaForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

