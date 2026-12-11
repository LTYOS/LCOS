#import "LCOSAppearanceBridge.h"
#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// 出场缩放的"首帧"信号。
//
// 客应用跑在独立进程里，宿主拿到的是跨进程托管图层：宿主截不到它的画面
// （drawViewHierarchy / snapshotViewAfterScreenUpdates 只会得到黑图），
// 也无法从宿主侧知道它第一帧什么时候上屏。可验证的信号只有一个：客进程自己知道。
// 客进程在应用变为活跃后挂一条显示链接，第二帧回调时（此时第一帧已经提交并上屏）
// 把时刻写进 App Group 的共享文件；宿主在起播前轮询这个时刻，
// 有画面才起播，从而不会把一张白色空窗口放大给用户看。
//
// 为什么不用 Darwin 通知：这里只需要"最多 0.6 秒、每 50ms 看一眼"的短轮询，
// 读一个 64 字节的文件比跨进程回调更简单，也不用关心通知丢失或重复投递。

NSString *LCOSAppearanceFirstFramePath(void) {
    return LCOSSharedStateFile(@"appearance.firstframe");
}

#pragma mark - 客进程：首帧上报

@interface LCOSGuestFirstFrameReporter : NSObject
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, assign) NSInteger frames;
@property (nonatomic, assign) BOOL reported;
@end

@implementation LCOSGuestFirstFrameReporter

- (void)arm {
    if (self.reported || self.link) return;
    self.frames = 0;
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    self.link = link;
}

- (void)tick:(CADisplayLink *)link {
    self.frames += 1;
    // 第一帧的回调发生时首帧刚提交；第二帧回调时画面已经真正上屏。
    if (self.frames < 2) return;
    [self finish];
}

- (void)finish {
    self.reported = YES;
    [self.link invalidate];
    self.link = nil;
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) return;
    NSString *line = [NSString stringWithFormat:@"%.6f\n", CACurrentMediaTime()];
    NSError *error = nil;
    BOOL written = [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error];
    [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:
        @"LCOS Appearance: guest first frame %@", written ? @"reported" : @"write failed"]];
}

@end

void LCOSGuestInstallFirstFrameReporter(void) {
    static LCOSGuestFirstFrameReporter *reporter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        reporter = [[LCOSGuestFirstFrameReporter alloc] init];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) {
            [reporter arm];
        }];
        // 冷启动时 tweak 可能晚于 didBecomeActive 加载，那就现在挂上。
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            dispatch_async(dispatch_get_main_queue(), ^{ [reporter arm]; });
        }
    });
}

#pragma mark - 宿主：读取

CFTimeInterval LCOSHostAppearanceFirstFrameStamp(void) {
    static CFTimeInterval cachedStamp = 0;
    static CFTimeInterval cachedAt = 0;
    CFTimeInterval now = CACurrentMediaTime();
    if (cachedAt > 0 && now - cachedAt < 0.05) return cachedStamp;
    cachedAt = now;
    cachedStamp = 0;
    NSString *path = LCOSAppearanceFirstFramePath();
    if (!path.length) return 0;
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) return 0;
    CFTimeInterval stamp = text.doubleValue;
    // 没写成功、或被别的进程写坏：当作没有。
    if (stamp <= 0 || stamp > now + 1.0) return 0;
    cachedStamp = stamp;
    return stamp;
}
