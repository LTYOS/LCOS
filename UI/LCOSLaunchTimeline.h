//
//  LCOSLaunchTimeline.h
//  LCOS
//
//  打开应用只有一条时间轴。同一个"时长 / 最小卡片 / 圆角"以前在协调器、
//  出场卡、壳的显示链接、回桌面四处各写一份，改一处就漏一处——v1.0.182 起
//  只在这里定义，四处全部引用。
//
//  v1.0.185 起分三段（冷热启动共用，卡内一律不放图标）：
//
//    0        卡上屏：桌面图标大小（scale ≈ iconSide/屏宽 ≈ 0.156），alpha 0.25，
//             圆心 = 图标中心
//    0.10s    缩到最小卡片（scale 0.25 = 110×239），alpha 0.25 → 1
//    0.34s    保持 alpha 1 继续放大到全屏（440×956，圆角 62）
//
//  回桌面是同一条轴反过来（总 0.28s，见 LCOSShellController+Edge.m）：
//  alpha 1 缩到最小卡片，再缩到图标大小、同时 alpha 1 → 0.25，最后淡到 0。
//
//  时间基准是**点击那一刻**：CA 关键帧、壳的显示链接、接管时的取值全部按
//  "起播时刻到现在" 计算，热启动才不会比冷启动慢半拍。
//

#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

/// 起播起点 alpha：卡与桌面图标同大小时那一档。回桌面的淡出终点也是它。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineStartAlpha;

/// 最小卡片：左划导航条不放手、卡片缩到底的那一档（scale 0.25 = 110×239）。
/// 起播第一段缩到它，回桌面第一段也缩到它。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineMinCardScale;

/// 起播第一段：图标大小 → 最小卡片，alpha StartAlpha → 1。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineFadeDuration;

/// 起播第二段：最小卡片 → 全屏（alpha 恒 1）。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineDuration;

/// 整段 = 第一段 + 第二段。CA 关键帧、显示链接、桌面页缩放共用。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineTotalDuration;

/// ease-out 三次方：1-(1-t)^3。CA 关键帧采样、显示链接逐帧、接管时的反算都在用它。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineEased(CGFloat t);

/// 时间 → 缩放。fromScale = 桌面图标那一档（调用方按 图标宽/屏宽 算好传进来），
/// 第一段从它缩到最小卡片，第二段从最小卡片放大到 1.0。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineScaleForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

/// 时间 → 路径进度（0 = 起点，1 = 全屏）。中心与缩放共用同一个进度，
/// 卡面才不会一边缩一边和中心错位。接管时按它算圆心。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineProgressForElapsed(CFTimeInterval elapsed, CGFloat fromScale);

/// 时间 → 卡内 alpha（第一段 StartAlpha → 1，之后恒 1）。
/// 冷启动的黑卡/启动图与热启动的应用活画面**共用这一条**。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineCardAlpha(CFTimeInterval elapsed);
