//
//  LCOSLaunchTimeline.h
//  LCOS
//
//  打开应用只有一条时间轴。同一个"时长 / 最小卡片 / 圆角"以前在协调器、
//  出场卡、壳的显示链接、回桌面四处各写一份，改一处就漏一处——v1.0.182 起
//  只在这里定义，四处全部引用。
//
//  v1.0.184 起分两段（冷热启动共用，卡内一律不放图标）：
//
//    0        卡上屏：最小卡片（scale 0.25，110×239），alpha 0，圆心 = 图标中心
//    0.10s    淡入结束：这一段几何**不动**，只有 alpha 0→1
//    0.34s    全屏（440×956，圆角 62），ease-out 放大
//
//  回桌面是同一条轴反过来：alpha 1 缩到最小卡片（0.25），再 alpha 1→0 落地到图标。
//

#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

/// 最小卡片：左划导航条不放手、卡片缩到底的那一档（scale 0.25 = 110×239）。
/// 起播的 alpha 0→1 在这里完成；回桌面的 alpha 1→0 也从这里开始。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineMinCardScale;

/// 淡入段：卡停在最小卡片，alpha 0→1。热启动也走这一段，不再一上来就是半透明画面。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineFadeDuration;

/// 放大段：最小卡片 → 全屏。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineDuration;

/// 整段 = 淡入 + 放大。CA 关键帧、显示链接、桌面页缩放共用。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineTotalDuration;

/// ease-out 三次方：1-(1-t)^3。CA 关键帧采样、显示链接逐帧、接管时的反算都在用它。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineEased(CGFloat t);

/// 时间 → 几何进度（0 = 最小卡片，1 = 全屏）。淡入段恒 0：那 0.10 秒里卡不动。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineScaleProgress(CFTimeInterval elapsed);

/// 时间 → 卡内 alpha（淡入段线性 0→1，之后恒 1）。
/// 冷启动的透明黑卡/启动图与热启动的应用活画面**共用这一条**。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineCardAlpha(CFTimeInterval elapsed);

/// 几何进度 → 对应的时间。接管一张已经起播的卡时，用它把时间轴摆到同一位置。
/// progress ≤ 0 落回淡入段起点（0），冷启动接管时进度一定远大于 0，不会走这一支。
FOUNDATION_EXPORT CFTimeInterval LCOSLaunchTimelineElapsedForScaleProgress(CGFloat progress);
