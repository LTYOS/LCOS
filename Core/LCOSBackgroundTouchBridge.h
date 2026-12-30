#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

/// 后台触摸桥（v1.0.213）：固定大小二进制记录，取代 v1.0.153–212 的文本行追加 + Darwin 通知。
/// 客进程客盾每次触摸只写自己应用哈希对应槽的一条记录（无锁、无半行、无解析）；
/// 宿主后台页的显示链接每帧读环形一次，按时间顺序消费新记录。
/// 记录里的 u/v 是客窗口归一化坐标，宿主乘自己的 bounds 后与空白区 UIPan 走同一套手势。
typedef NS_ENUM(NSInteger, LCOSBackgroundTouchPhase) {
    LCOSBackgroundTouchPhaseBegan = 0,
    LCOSBackgroundTouchPhaseMoved = 1,
    LCOSBackgroundTouchPhaseEnded = 2,
    LCOSBackgroundTouchPhaseCancelled = 3,
};

/// 宿主：后台门禁开始/结束时开关会话（开始时 session+1、清环形并让旧会话记录失效；结束时停用）。
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeHostBegin(void);
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeHostEnd(void);
/// 宿主：主线程每帧调用一次，按时间顺序回调本轮新记录。
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeHostDrain(void (^handler)(LCOSBackgroundTouchPhase phase, uint32_t hash, CGFloat u, CGFloat v, CFTimeInterval time, CGSize windowSize));
/// 客进程：客盾的触摸阶段写入固定槽；没有活动会话时直接忽略。
FOUNDATION_EXPORT void LCOSBackgroundTouchBridgeGuestWrite(LCOSBackgroundTouchPhase phase, uint32_t hash, CGFloat u, CGFloat v, CFTimeInterval time, CGSize windowSize);
