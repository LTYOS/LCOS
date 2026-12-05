#import "LCOSShellController+Private.h"
#import "LCOSCore+Private.h"
#import "LCOSLogManager.h"

@implementation LCOSShellController (Navigation)

// 条只有一个实例，由 LCOSCore 持有；这里只转发，不再各自维护可见性。
// 淡出只走 flashEdgeBar 内部的调度：它排的定时器只有它能取消，
// 再从 shell 这边另排一个，就会出现"刚亮又被按下去"的竞争。
- (void)flashNavigationBar {
    [[LCOSCore sharedInstance] flashEdgeBar];
}

@end
