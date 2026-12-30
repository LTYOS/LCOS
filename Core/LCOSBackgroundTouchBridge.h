#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

/// 后台触摸桥（v1.0.214）：保序事件环，取代 v1.0.153–213 的文本行＋Darwin 通知与 v1.0.213 的单槽覆盖写。
/// 客进程客盾每次触摸事件写一条自己的固定槽环形记录（先写记录、再推进槽头 latestSeq）；
/// 宿主后台页的显示链接每帧读槽头表，只对 latestSeq 前进的槽读整个环并按 seq 顺序消费。
/// 一次触摸的 Began/Moved/Ended 即使在同一帧内批量写成也不会互相覆盖。
/// u/v 是客窗口内的归一化坐标（0..1，对应客窗 bounds），不是宿主屏幕坐标：
/// 宿主必须按 hash 找到来源卡片，用该卡片事件时刻的 center/scale 把本地坐标还原成屏幕坐标后再进手势状态机。
typedef NS_ENUM(NSInteger, LCOSBackgroundTouchPhase) {
    LCOSBackgroundTouchPhaseBegan = 0,
    LCOSBackgroundTouchPhaseMoved = 1,
    LCOSBackgroundTouchPhaseEnded = 2,
    LCOSBackgroundTouchPhaseCancelled = 3,
};

/// 宿主：后台门禁开始/结束时开关会话（开始时 session+1、清文件并让旧会话记录失效；结束时停用）。
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeHostBegin(void);
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeHostEnd(void);
/// 宿主：主线程每帧调用一次，按采样时刻顺序回调本轮全部新记录（同一次触摸内保持 Began→Moved→Ended）。
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeHostDrain(void (^handler)(LCOSBackgroundTouchPhase phase, uint32_t hash, CGFloat u, CGFloat v, CFTimeInterval time, CGSize windowSize));
/// 客进程：客盾的触摸阶段写入自己槽位的环形缓冲；没有活动会话时直接忽略。
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeGuestWrite(LCOSBackgroundTouchPhase phase, uint32_t hash, CGFloat u, CGFloat v, CFTimeInterval time, CGSize windowSize);
