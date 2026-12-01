#pragma once

#import <Foundation/Foundation.h>

/// Files the user manages alongside the host Documents/Tweaks directory.
FOUNDATION_EXPORT NSString *LCOSDataRootDirectory(void);
FOUNDATION_EXPORT NSString *LCOSDataRootErrorDescription(void);
FOUNDATION_EXPORT NSString *LCOSDataFile(NSString *component);
/// Private protocol state shared between LiveContainer and its Guest apps.
FOUNDATION_EXPORT NSString *LCOSSharedStateRootDirectory(void);
FOUNDATION_EXPORT NSString *LCOSSharedStateFile(NSString *component);
FOUNDATION_EXPORT BOOL LCOSWritePropertyListAtomically(id object, NSString *path);
FOUNDATION_EXPORT NSDictionary *LCOSReadPropertyListDictionary(NSString *path);
FOUNDATION_EXPORT BOOL LCOSReadDesktopVisible(void);
FOUNDATION_EXPORT void LCOSSaveDesktopVisible(BOOL visible);
FOUNDATION_EXPORT BOOL LCOSRecordLaunchRequest(NSString *uuid, BOOL fromLCOS);
FOUNDATION_EXPORT BOOL LCOSConsumeLaunchRequest(NSString *uuid);
FOUNDATION_EXPORT BOOL LCOSPeekLaunchRequest(NSString *uuid);
FOUNDATION_EXPORT void LCOSClearLaunchRequest(void);
FOUNDATION_EXPORT BOOL LCOSRecordHostReturnRequest(void);
FOUNDATION_EXPORT BOOL LCOSConsumeHostReturnRequest(void);
FOUNDATION_EXPORT void LCOSClearHostReturnRequest(void);
FOUNDATION_EXPORT void LCOSMarkStandardGuestSession(void);
FOUNDATION_EXPORT BOOL LCOSHasStandardGuestSession(void);
FOUNDATION_EXPORT void LCOSClearStandardGuestSession(void);
