//
//  LCOSLaunchProbe.m
//  LCOS
//
//  启动事务探针 + 主线程停顿看门狗（v1.0.196）。
//
//  为什么不用 `old frame detected reason=window-jump` 抓"屏面旧帧"：那个判据只看窗口
//  hidden/alpha 签名，旧桌面帧整层重放时签名根本没变。这里改为按帧采样导航条
//  presentationLayer 的时间序列（见 LCOSShellController 的 screen replay 判据）。
//

#import "LCOSLaunchProbe.h"
#import "LCOSLogManager.h"
#import <stdatomic.h>

static const uint64_t kLCOSLaunchProbeStallThresholdNs = 20ULL * NSEC_PER_MSEC;
static const uint64_t kLCOSLaunchProbeHeartbeatIntervalNs = 8ULL * NSEC_PER_MSEC;
static const uint64_t kLCOSLaunchProbeWatchdogIntervalNs = 10ULL * NSEC_PER_MSEC;
static const uint64_t kLCOSLaunchProbeLeewayNs = 1ULL * NSEC_PER_MSEC;
static const int64_t kLCOSLaunchProbeMaxDurationNs = 10LL * NSEC_PER_SEC;

static uint64_t LCOSLaunchProbeNowNs(void) {
    return (uint64_t)(CACurrentMediaTime() * (CFTimeInterval)NSEC_PER_SEC);
}

@interface LCOSLaunchProbeSession : NSObject {
    _Atomic uint64_t _heartbeatNs;
    _Atomic int _active;
    uint64_t _stallStartNs;
    uint64_t _stallHeartbeatNs;
    BOOL _stallOpen;
}
@property (nonatomic, assign) CFTimeInterval startTime;
@property (nonatomic, strong, nullable) dispatch_source_t mainTimer;
@property (nonatomic, strong, nullable) dispatch_source_t watchdogTimer;
@property (nonatomic, strong) dispatch_queue_t watchdogQueue;
@property (nonatomic, strong) NSString *source;
- (void)start;
- (void)stop;
@end

@implementation LCOSLaunchProbeSession

- (instancetype)init {
    self = [super init];
    if (self) {
        _watchdogQueue = dispatch_queue_create("com.lcos.launchprobe.watchdog", DISPATCH_QUEUE_SERIAL);
        _stallStartNs = 0;
        _stallHeartbeatNs = 0;
        _stallOpen = NO;
    }
    return self;
}

- (void)start {
    atomic_store_explicit(&_active, 1, memory_order_relaxed);
    atomic_store_explicit(&_heartbeatNs, LCOSLaunchProbeNowNs(), memory_order_relaxed);

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!timer) return;
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0),
                              kLCOSLaunchProbeHeartbeatIntervalNs, kLCOSLaunchProbeLeewayNs);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        LCOSLaunchProbeSession *session = weakSelf;
        if (!session || !atomic_load_explicit(&session->_active, memory_order_relaxed)) return;
        atomic_store_explicit(&session->_heartbeatNs, LCOSLaunchProbeNowNs(), memory_order_relaxed);
    });
    self.mainTimer = timer;
    dispatch_resume(timer);

    dispatch_async(self.watchdogQueue, ^{
        LCOSLaunchProbeSession *session = weakSelf;
        if (!session || !atomic_load_explicit(&session->_active, memory_order_relaxed)) return;
        session->_stallStartNs = atomic_load_explicit(&session->_heartbeatNs, memory_order_relaxed);
        session->_stallHeartbeatNs = session->_stallStartNs;
        session->_stallOpen = NO;
        dispatch_source_t watchdog = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, session.watchdogQueue);
        if (!watchdog) return;
        dispatch_source_set_timer(watchdog, dispatch_time(DISPATCH_TIME_NOW, (int64_t)kLCOSLaunchProbeWatchdogIntervalNs),
                                  kLCOSLaunchProbeWatchdogIntervalNs, kLCOSLaunchProbeLeewayNs);
        __weak typeof(session) weakSession = session;
        dispatch_source_set_event_handler(watchdog, ^{
            LCOSLaunchProbeSession *live = weakSession;
            if (!live || !atomic_load_explicit(&live->_active, memory_order_relaxed)) return;
            uint64_t now = LCOSLaunchProbeNowNs();
            uint64_t beat = atomic_load_explicit(&live->_heartbeatNs, memory_order_relaxed);
            if (!live->_stallOpen) {
                if (now > beat && now - beat > kLCOSLaunchProbeStallThresholdNs) {
                    live->_stallOpen = YES;
                    live->_stallStartNs = beat;
                    live->_stallHeartbeatNs = beat;
                    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                        @"LCOS LaunchTx: main stall begin t=%.3f start=%.3f age=%.1fms",
                        (double)now / NSEC_PER_SEC, (double)beat / NSEC_PER_SEC,
                        (double)(now - beat) / NSEC_PER_MSEC]];
                }
            } else if (beat != live->_stallHeartbeatNs) {
                uint64_t end = beat;
                uint64_t duration = end > live->_stallStartNs ? end - live->_stallStartNs : 0;
                live->_stallOpen = NO;
                live->_stallHeartbeatNs = beat;
                [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
                    @"LCOS LaunchTx: main stall end t=%.3f start=%.3f dur=%.1fms",
                    (double)now / NSEC_PER_SEC, (double)live->_stallStartNs / NSEC_PER_SEC,
                    (double)duration / NSEC_PER_MSEC]];
            }
        });
        session.watchdogTimer = watchdog;
        dispatch_resume(watchdog);
    });
}

- (void)stopMainTimer {
    dispatch_source_t timer = self.mainTimer;
    self.mainTimer = nil;
    if (!timer) return;
    dispatch_source_set_event_handler(timer, ^{});
    dispatch_source_cancel(timer);
}

- (void)stopWatchdogTimer {
    dispatch_source_t timer = self.watchdogTimer;
    self.watchdogTimer = nil;
    if (timer) {
        dispatch_source_set_event_handler(timer, ^{});
        dispatch_source_cancel(timer);
    }
    if (_stallOpen) {
        uint64_t beat = atomic_load_explicit(&_heartbeatNs, memory_order_relaxed);
        uint64_t end = beat > _stallStartNs ? beat : _stallStartNs;
        uint64_t duration = end - _stallStartNs;
        _stallOpen = NO;
        [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
            @"LCOS LaunchTx: main stall end t=%.3f start=%.3f dur=%.1fms",
            (double)end / NSEC_PER_SEC, (double)_stallStartNs / NSEC_PER_SEC,
            (double)duration / NSEC_PER_MSEC]];
    }
}

- (void)stop {
    atomic_store_explicit(&_active, 0, memory_order_relaxed);
    if (NSThread.isMainThread) {
        [self stopMainTimer];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self stopMainTimer];
        });
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.watchdogQueue, ^{
        [weakSelf stopWatchdogTimer];
    });
}

@end

static LCOSLaunchProbeSession *LCOSLaunchProbeCurrent = nil; // 仅主线程访问

static NSString *LCOSLaunchProbeDetailSuffix(NSString *label, NSString * _Nullable detail) {
    return detail.length ? [NSString stringWithFormat:@" %@=%@", label, detail] : @"";
}

static void LCOSLaunchProbeLogLine(NSString *line) {
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS LaunchTx: %@", line]];
}

void LCOSLaunchProbeBegin(NSString *source) {
    if (LCOSLaunchProbeCurrent) {
        LCOSLaunchProbeEnd(@"superseded");
    }
    CFTimeInterval now = CACurrentMediaTime();
    LCOSLaunchProbeSession *session = [[LCOSLaunchProbeSession alloc] init];
    session.startTime = now;
    session.source = source ?: @"-";
    LCOSLaunchProbeCurrent = session;
    [session start];
    LCOSLaunchProbeLogLine([NSString stringWithFormat:
        @"begin source=%@ t=%.3f", session.source, now]);
    // 兜底：任何一条异常路径漏了 End，也绝不让心跳/看门狗定时器永久跑下去。
    __weak LCOSLaunchProbeSession *weakSession = session;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kLCOSLaunchProbeMaxDurationNs),
                   dispatch_get_main_queue(), ^{
        if (weakSession && LCOSLaunchProbeCurrent == weakSession) {
            LCOSLaunchProbeEnd(@"auto-timeout");
        }
    });
}

void LCOSLaunchProbeBeat(NSString *kind, NSString * _Nullable detail) {
    LCOSLaunchProbeSession *session = LCOSLaunchProbeCurrent;
    if (!session) return;
    CFTimeInterval now = CACurrentMediaTime();
    LCOSLaunchProbeLogLine([NSString stringWithFormat:
        @"beat kind=%@%@ dt=%.1fms t=%.3f", kind ?: @"-",
        LCOSLaunchProbeDetailSuffix(@"detail", detail),
        (now - session.startTime) * 1000.0, now]);
}

void LCOSLaunchProbeMark(NSString *phase, NSString * _Nullable detail) {
    LCOSLaunchProbeSession *session = LCOSLaunchProbeCurrent;
    if (!session) return;
    CFTimeInterval now = CACurrentMediaTime();
    LCOSLaunchProbeLogLine([NSString stringWithFormat:
        @"mark phase=%@%@ dt=%.1fms t=%.3f", phase ?: @"-",
        LCOSLaunchProbeDetailSuffix(@"detail", detail),
        (now - session.startTime) * 1000.0, now]);
}

void LCOSLaunchProbeEnd(NSString * _Nullable reason) {
    LCOSLaunchProbeSession *session = LCOSLaunchProbeCurrent;
    if (!session) return;
    LCOSLaunchProbeCurrent = nil;
    CFTimeInterval now = CACurrentMediaTime();
    CFTimeInterval duration = now - session.startTime;
    NSString *resolvedReason = reason.length ? reason : @"-";
    [session stop];
    LCOSLaunchProbeLogLine([NSString stringWithFormat:
        @"end reason=%@ dur=%.1fms t=%.3f", resolvedReason, duration * 1000.0, now]);
}
