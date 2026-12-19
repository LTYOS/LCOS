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
//    t = 0.34s  保持 alpha 1 放大到全屏（440×956，圆角 62）
//
//  alpha 挂在**行程**上（scale 走到最小卡片 = alpha 1），不按时间算：
//  起点、最小卡片、全屏三档在任何设备上都对得上，中间怎么分配时间是曲线的事。
//  以前 alpha 按时间线性走，0.10 秒一到就实心，可那时 scale 只走了全程的一小段
//  ——同一个"到最小卡片"的约定，两套算法给出两个时刻。
//
//  起跑前先留 FirstFrameDelay（0.05 秒）再让 CA 动画开始：点击那一刻主线程马上
//  被宿主建窗占住，第一个可见帧要到 +40~+70ms 才上屏；不留这一段，卡一露面就已经
//  走到 0.24（v1.0.185 冷启动判据），用户看不到"从图标长出来"，只看到闪一下。
//  壳的显示链接把同一段延迟减掉，两条时间轴才是同一格。
//
//  时间基准是**点击那一刻**：CA 关键帧按"起播时刻到现在"计算；壳的第一帧接管后，
//  以呈现层反算的 elapsed 重设显示链接起点，后续帧从屏幕真正走到的那一格继续。
//  v1.0.192 起不再让显示链接沿着旧墙钟追上/越过呈现进度（那就是"又缩放一次"）。
//
//  回桌面是同一条轴反过来（总 0.28 秒，见 LCOSShellController+Edge.m）：
//  alpha 1 一路缩到最小卡片，再缩到图标大小、同时 alpha 1 → 0。
//
//

#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

/// 起播起点 alpha：卡与桌面图标同大小时那一档（v1.0.186 起为 0，即从全透明淡入）。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineStartAlpha;

/// 最小卡片：左划导航条不放手、卡片缩到底的那一档（scale 0.25 = 110×239）。
/// 起播时 alpha 在这一档正好到 1；回桌面时从这一档开始淡出。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineMinCardScale;

/// 整段时长：图标大小 → 最小卡片 → 全屏。CA 关键帧、显示链接、桌面页缩放共用。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineTotalDuration;

/// 起跑前的空档：CA 动画的 beginTime 推到提交后这么久，首帧才不会从半路出现。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineFirstFrameDelay;

/// easeInOutCubic：t<0.5 用 4t³，否则 1-(2-2t)³/2。两端速度为 0。
/// CA 关键帧采样、显示链接逐帧、接管时的反算都在用它。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineEased(CGFloat t);

/// 时间 → 缩放（elapsed 不含 FirstFrameDelay）。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineScaleForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

/// 时间 → 路径进度（0 = 起点，1 = 全屏）。中心与缩放共用同一个进度，
/// 卡面才不会一边缩一边和中心错位。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineProgressForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

/// 已有行程进度 → elapsed（LCOSLaunchTimelineProgressForElapsed 的反函数）。
/// 交接时用呈现层的 progress 反算屏幕上真正走到的那一格，重设显示链接的时间基准；
/// 否则墙钟继续前进，下一帧会从呈现进度跳到墙钟进度（就是"缩放过程又缩放一次"）。
FOUNDATION_EXPORT CFTimeInterval LCOSLaunchTimelineElapsedForProgress(CGFloat progress);

/// 时间 → 卡内 alpha：从 0 线性涨到最小卡片那一档（progress = progressMin）为 1，
/// 之后恒 1。冷启动的黑卡/启动图与热启动的应用活画面**共用这一条**。
/// （elapsed 不含 FirstFrameDelay）
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineCardAlphaForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

