#import "LCOSDataStore.h"
#import "LCOSLogManager.h"
#import <objc/message.h>

static NSTimeInterval const LCOSRequestTTL = 15.0;
static NSString *LCOSDataRootError = nil;

NSString *LCOSDataRootErrorDescription(void) {
    return LCOSDataRootError;
}

static BOOL LCOSCreateDirectory(NSString *path, NSString *label) {
    if (!path.length) return NO;
    NSError *error = nil;
    BOOL created = [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:&error];
    if (!created) LCOSDataRootError = [NSString stringWithFormat:@"无法创建%@：%@", label, error.localizedDescription ?: @"路径不可用"];
    return created;
}

/// LC_HOME_PATH is LiveContainer's physical host home, including in a Guest.
/// Using it for visible data avoids resolving a Guest's virtual Documents.
static NSString *LCOSHostDocumentsDirectory(void) {
    const char *home = getenv("LC_HOME_PATH");
    if (home) return [[NSFileManager.defaultManager stringWithFileSystemRepresentation:home length:strlen(home)] stringByAppendingPathComponent:@"Documents"];
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
}

NSString *LCOSSharedStateRootDirectory(void) {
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
        if (!root.length) root = [LCOSHostDocumentsDirectory() stringByAppendingPathComponent:@"LCOS/Shared"];
        LCOSCreateDirectory(root, @"LCOS 共享状态目录");
    });
    return root;
}

NSString *LCOSDataRootDirectory(void) {
    static NSString *root;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        root = [LCOSHostDocumentsDirectory() stringByAppendingPathComponent:@"LCOS"];
        if (!LCOSCreateDirectory(root, @"LCOS 数据目录")) return;
        // Migrate only user-managed files. Never move the launch/return plist
        // protocol, whose shared location and TTL must remain unchanged.
        NSString *legacyRoot = LCOSSharedStateRootDirectory();
        if (![legacyRoot isEqualToString:root]) {
            for (NSString *name in @[@"Wallpaper", @"wallpaper.jpg", @"Backups"]) {
                NSString *source = [legacyRoot stringByAppendingPathComponent:name];
                NSString *destination = [root stringByAppendingPathComponent:name];
                if ([NSFileManager.defaultManager fileExistsAtPath:source] &&
                    ![NSFileManager.defaultManager fileExistsAtPath:destination]) {
                    if (!LCOSCreateDirectory(destination.stringByDeletingLastPathComponent, @"LCOS 迁移目录")) break;
                    NSError *error = nil;
                    if (![NSFileManager.defaultManager moveItemAtPath:source toPath:destination error:&error]) {
                        LCOSDataRootError = [NSString stringWithFormat:@"旧数据迁移失败（%@）：%@", name, error.localizedDescription ?: @"未知错误"];
                    }
                }
            }
        }
    });
    return root;
}

static NSString *LCOSFileInRoot(NSString *root, NSString *component, NSString *label) {
    if (!root.length || !component.length || [component containsString:@".."]) return nil;
    NSString *path = [root stringByAppendingPathComponent:component];
    return LCOSCreateDirectory(path.stringByDeletingLastPathComponent, label) ? path : nil;
}

NSString *LCOSDataFile(NSString *component) {
    return LCOSFileInRoot(LCOSDataRootDirectory(), component, @"LCOS 数据子目录");
}

NSString *LCOSSharedStateFile(NSString *component) {
    return LCOSFileInRoot(LCOSSharedStateRootDirectory(), component, @"LCOS 共享状态子目录");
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
    id object = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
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
    return [LCOSReadPropertyListDictionary(LCOSSharedStateFile(@"LCOSDesktop.plist"))[@"visible"] boolValue];
}

void LCOSSaveDesktopVisible(BOOL visible) {
    LCOSWritePropertyListAtomically(@{@"visible": @(visible)}, LCOSSharedStateFile(@"LCOSDesktop.plist"));
}

BOOL LCOSRecordLaunchRequest(NSString *uuid, BOOL fromLCOS) {
    if (!fromLCOS || !uuid.length) return YES;
    return LCOSWritePropertyListAtomically(@{@"phase": @"Launching", @"uuid": uuid,
        @"timestamp": @(NSDate.date.timeIntervalSince1970)}, LCOSSharedStateFile(@"LCOSLaunchRequest.plist"));
}

BOOL LCOSConsumeLaunchRequest(NSString *uuid) {
    NSString *path = LCOSSharedStateFile(@"LCOSLaunchRequest.plist");
    NSDictionary *state = LCOSReadPropertyListDictionary(path);
    if (![state[@"uuid"] isEqualToString:uuid] || !LCOSValidRequest(state, @"Launching")) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return NO;
    }
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    return YES;
}

BOOL LCOSPeekLaunchRequest(NSString *uuid) {
    NSDictionary *state = LCOSReadPropertyListDictionary(LCOSSharedStateFile(@"LCOSLaunchRequest.plist"));
    return [state[@"uuid"] isEqualToString:uuid] && LCOSValidRequest(state, @"Launching");
}

void LCOSClearLaunchRequest(void) {
    [NSFileManager.defaultManager removeItemAtPath:LCOSSharedStateFile(@"LCOSLaunchRequest.plist") error:nil];
}

BOOL LCOSRecordHostReturnRequest(void) {
    return LCOSWritePropertyListAtomically(@{@"phase": @"ReturningToHost", @"destination": @"LCOSLauncher",
        @"requestID": NSUUID.UUID.UUIDString, @"timestamp": @(NSDate.date.timeIntervalSince1970)}, LCOSSharedStateFile(@"LCOSHostReturn.plist"));
}

BOOL LCOSConsumeHostReturnRequest(void) {
    NSString *path = LCOSSharedStateFile(@"LCOSHostReturn.plist");
    NSDictionary *state = LCOSReadPropertyListDictionary(path);
    if (!LCOSValidRequest(state, @"ReturningToHost") || ![state[@"destination"] isEqualToString:@"LCOSLauncher"]) return NO;
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    return YES;
}

void LCOSClearHostReturnRequest(void) {
    [NSFileManager.defaultManager removeItemAtPath:LCOSSharedStateFile(@"LCOSHostReturn.plist") error:nil];
}

void LCOSMarkStandardGuestSession(void) {
    LCOSWritePropertyListAtomically(@{@"mode": @"standard"}, LCOSSharedStateFile(@"LCOSGuestSession.plist"));
}

BOOL LCOSHasStandardGuestSession(void) {
    return [LCOSReadPropertyListDictionary(LCOSSharedStateFile(@"LCOSGuestSession.plist"))[@"mode"] isEqualToString:@"standard"];
}

void LCOSClearStandardGuestSession(void) {
    [NSFileManager.defaultManager removeItemAtPath:LCOSSharedStateFile(@"LCOSGuestSession.plist") error:nil];
}
