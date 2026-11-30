#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import <objc/message.h>

static NSTimeInterval const LCOSRequestTTL = 15.0;
static NSString *LCOSDataRootError = nil;

NSString *LCOSDataRootErrorDescription(void) {
    return LCOSDataRootError;
}

NSString *LCOSDataRootDirectory(void) {
    static NSString *root;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class shared = NSClassFromString(@"LCSharedUtils");
        SEL selector = NSSelectorFromString(@"appGroupPath");
        if ([shared respondsToSelector:selector]) {
            id group = ((id (*)(id, SEL))objc_msgSend)(shared, selector);
            NSString *path = [group isKindOfClass:NSURL.class] ? [group path] : [group isKindOfClass:NSString.class] ? group : nil;
            if (path.length) root = [[path stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:@"LCOS"];
        }
        if (!root.length) {
            NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            root = [documents stringByAppendingPathComponent:@"LCOS"];
        }
        NSError *error = nil;
        BOOL created = root.length && [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:&error];
        if (!created) LCOSDataRootError = [NSString stringWithFormat:@"无法创建 LCOS 数据目录：%@", error.localizedDescription ?: @"路径不可用"];
    });
    return root;
}

NSString *LCOSDataFile(NSString *component) {
    NSString *root = LCOSDataRootDirectory();
    if (!root.length || !component.length || [component containsString:@".."]) return nil;
    NSString *path = [root stringByAppendingPathComponent:component];
    NSError *error = nil;
    BOOL created = [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&error];
    if (!created) {
        LCOSDataRootError = [NSString stringWithFormat:@"无法创建 LCOS 子目录：%@", error.localizedDescription ?: @"路径不可用"];
        return nil;
    }
    return path;
}

BOOL LCOSWritePropertyListAtomically(id object, NSString *path) {
    if (!path.length) return NO;
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    BOOL written = data.length && [data writeToFile:path options:NSDataWritingAtomic error:&error];
    if (!written) [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS State: atomic write failed %@", error.localizedDescription]];
    return written;
}

NSDictionary *LCOSReadPropertyListDictionary(NSString *path) {
    if (!path.length) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:nil];
    if (!data.length) return nil;
    id object = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:nil];
    return [object isKindOfClass:NSDictionary.class] ? object : nil;
}

static BOOL LCOSValidRequest(NSDictionary *state, NSString *phase) {
    NSNumber *timestamp = state[@"timestamp"];
    BOOL valid = [state[@"phase"] isEqualToString:phase] && [timestamp isKindOfClass:NSNumber.class] &&
        fabs(NSDate.date.timeIntervalSince1970 - timestamp.doubleValue) <= LCOSRequestTTL;
    if (!valid) [[LCOSLogManager sharedManager] forceLog:[NSString stringWithFormat:@"LCOS State: discarded expired or invalid %@", phase]];
    return valid;
}

BOOL LCOSReadDesktopVisible(void) {
    return [LCOSReadPropertyListDictionary(LCOSDataFile(@"LCOSDesktop.plist"))[@"visible"] boolValue];
}

void LCOSSaveDesktopVisible(BOOL visible) {
    LCOSWritePropertyListAtomically(@{@"visible": @(visible)}, LCOSDataFile(@"LCOSDesktop.plist"));
}

BOOL LCOSRecordLaunchRequest(NSString *uuid, BOOL fromLCOS) {
    if (!fromLCOS || !uuid.length) return YES;
    return LCOSWritePropertyListAtomically(@{@"phase": @"Launching", @"uuid": uuid,
        @"timestamp": @(NSDate.date.timeIntervalSince1970)}, LCOSDataFile(@"LCOSLaunchRequest.plist"));
}

BOOL LCOSConsumeLaunchRequest(NSString *uuid) {
    NSString *path = LCOSDataFile(@"LCOSLaunchRequest.plist");
    NSDictionary *state = LCOSReadPropertyListDictionary(path);
    if (![state[@"uuid"] isEqualToString:uuid] || !LCOSValidRequest(state, @"Launching")) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return NO;
    }
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    return YES;
}

BOOL LCOSPeekLaunchRequest(NSString *uuid) {
    NSDictionary *state = LCOSReadPropertyListDictionary(LCOSDataFile(@"LCOSLaunchRequest.plist"));
    return [state[@"uuid"] isEqualToString:uuid] && LCOSValidRequest(state, @"Launching");
}

void LCOSClearLaunchRequest(void) {
    [NSFileManager.defaultManager removeItemAtPath:LCOSDataFile(@"LCOSLaunchRequest.plist") error:nil];
}

BOOL LCOSRecordHostReturnRequest(void) {
    return LCOSWritePropertyListAtomically(@{@"phase": @"ReturningToHost", @"destination": @"LCOSLauncher",
        @"requestID": NSUUID.UUID.UUIDString, @"timestamp": @(NSDate.date.timeIntervalSince1970)}, LCOSDataFile(@"LCOSHostReturn.plist"));
}

BOOL LCOSConsumeHostReturnRequest(void) {
    NSString *path = LCOSDataFile(@"LCOSHostReturn.plist");
    NSDictionary *state = LCOSReadPropertyListDictionary(path);
    if (!LCOSValidRequest(state, @"ReturningToHost") || ![state[@"destination"] isEqualToString:@"LCOSLauncher"]) return NO;
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    return YES;
}

void LCOSClearHostReturnRequest(void) {
    [NSFileManager.defaultManager removeItemAtPath:LCOSDataFile(@"LCOSHostReturn.plist") error:nil];
}

void LCOSMarkStandardGuestSession(void) {
    LCOSWritePropertyListAtomically(@{@"mode": @"standard"}, LCOSDataFile(@"LCOSGuestSession.plist"));
}

BOOL LCOSHasStandardGuestSession(void) {
    return [LCOSReadPropertyListDictionary(LCOSDataFile(@"LCOSGuestSession.plist"))[@"mode"] isEqualToString:@"standard"];
}

void LCOSClearStandardGuestSession(void) {
    [NSFileManager.defaultManager removeItemAtPath:LCOSDataFile(@"LCOSGuestSession.plist") error:nil];
}
