#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"

void LCOSRecordLaunchSource(NSString *uuid, BOOL fromLCOS) {
    LCOSRecordLaunchRequest(uuid, fromLCOS);
}

NSNumber *LCOSConsumeLaunchSource(NSString *uuid) {
    return LCOSConsumeLaunchRequest(uuid) ? @YES : nil;
}
