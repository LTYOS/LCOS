//
//  LCOSLaunchTimeline.h
//  LCOS
//
//  打开应用只有一条时间轴。以前同一个"0.24 秒 / 0.62 / 62 圆角"在协调器、
//  出场卡、壳的显示链接、回桌面四处各写一份，改一处就漏一处——v1.0.182 起
//  只在这里定义，四处全部引用。
//
//    0       图标位（宽 = 图标宽 68.5，scale ≈ 0.156）
//    0.62    后台焦点卡（LCOSSwitcherCardScale = 0.681 在 ease-out 曲线上的进度）
//    1.0     全屏（440×956，圆角 62）
//

#pragma once

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

/// 整段出场/回桌面的时长。CA 关键帧、显示链接、桌面页缩放、卡底淡入共用。
FOUNDATION_EXPORT CFTimeInterval const LCOSLaunchTimelineDuration;

/// 卡片长到后台焦点卡大小那一刻的进度（ease-out 空间，不是时间）。
FOUNDATION_EXPORT CGFloat const LCOSLaunchTimelineCardMilestone;

/// ease-out 三次方：1-(1-t)^3。CA 关键帧采样、显示链接逐帧、接管时的反算都在用它。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineEased(CGFloat t);

/// 冷启动卡底（黑卡/启动图）的透明度：图标先走，卡底从 e=0.15 才开始淡入，
/// e=0.62（最小卡片）正好 1.0，之后整段不再变。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineBaseAlpha(CGFloat eased);

/// 热启动应用画面的透明度：从接管那一帧的进度 seed 起算，到 0.62 正好实心。
/// 和卡底同一个里程碑，冷热启动在"最小卡片"那一帧都是不透明的。
FOUNDATION_EXPORT CGFloat LCOSLaunchTimelineLiveAlpha(CGFloat eased, CGFloat seed);
