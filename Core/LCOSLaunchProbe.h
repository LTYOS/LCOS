//
//  LCOSLaunchProbe.h
//  LCOS
//
//  启动事务探针（v1.0.196，v1.0.198 双口径）：把一次打开应用从 presentTask 起播到
//  cover 销毁的关键拍点串到同一条事务里，并带一个子线程看门狗记录主线程停顿：
//  主队列 8ms 心跳与 display link 心跳同时断 >20ms 才记 `main stall`，只有主队列
//  心跳断记 `heartbeat starved (display link alive)`。壳层探针的 `display link gap >40ms`
//  归出场探针，不混入这里的 `main stall`。只写日志、不改行为；所有 API 都在主线程
//  调用，日志经 LCOSLogManager 线程安全写入。
//

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

/// 开始一次启动事务（会先把上一次未结束的事务以 superseded 结束）。
FOUNDATION_EXPORT void LCOSLaunchProbeBegin(NSString *source);

/// 记录一次设置写入拍点（fbscene-update / guest settings 等，只在事务进行中记录）。
FOUNDATION_EXPORT void LCOSLaunchProbeBeat(NSString *kind, NSString * _Nullable detail);

/// 记录一次阶段拍点（首帧门禁通过、reveal 前后、cover 落地等）。
FOUNDATION_EXPORT void LCOSLaunchProbeMark(NSString *phase, NSString * _Nullable detail);

/// 结束当前事务并停止看门狗。
FOUNDATION_EXPORT void LCOSLaunchProbeEnd(NSString * _Nullable reason);

NS_ASSUME_NONNULL_END
