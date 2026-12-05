#import "LCOSShellController+Private.h"
#import "LCOSCore+Private.h"
#import "LCOSLogManager.h"

@implementation LCOSShellController (Navigation)

// 条只有一个实例，由 LCOSCore 持有；这里只转发，不再各自维护可见性。
- (void)flashNavigationBar {
    [[LCOSCore sharedInstance] flashEdgeBar];
}

- (void)fadeNavigationBar {
    [[LCOSCore sharedInstance] fadeEdgeBar];
}

@end
