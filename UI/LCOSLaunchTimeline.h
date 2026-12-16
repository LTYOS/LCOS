//
//  LCOSLaunchTimeline.h
//  LCOS
//
//  打开应用只有一条时间轴。同一个"0.24 秒 / 0.62 / 62 圆角"以前在协调器、
//  出场卡、壳的显示链接、回桌面四处各写一份，改一处就漏一处——v1.0.182 起
//  只在这里定义，四处全部引用。
//
//    0       最小卡片（宽 = 图标宽 68.5，scale ≈ 0.156；卡内 alpha = 0）
//    0.62    后台焦点卡（LCOSSwitcherCardScale = 0.681 在 ease-out 曲线上的进度；
//            卡内 alpha 正好 1.0）
//    1.0     全屏（440×956，圆角 62）
//

#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

/// 整段出场/回桌面的时长。CA 关键帧、显示链接、桌面页缩放、卡内淡入共用。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineDuration;

/// 卡片长到后台焦点卡大小那一刻的进度（ease-out 空间，不是时间）。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineCardMilestone;

/// ease-out 三次方：1-(1-t)^3。CA 关键帧采样、显示链接逐帧、接管时的反算都在用它。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineEased(CGFloat t);

/// 卡内内容的透明度：冷启动的黑卡/启动图与热启动的应用活画面**共用这一条**。
/// e=0 全透明，e=0.62（最小卡片）正好 1.0，之后只剩纯缩放。
/// 卡里没有图标，所以不再有"图标先走、卡底后到"的第二条曲线。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineCardAlpha(CGFloat eased);
