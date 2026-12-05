#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT void LCOSRecordLaunchSource(NSString *uuid, BOOL fromLCOS);
FOUNDATION_EXPORT NSNumber *LCOSConsumeLaunchSource(NSString *uuid);
