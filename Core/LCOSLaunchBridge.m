#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"
#import <objc/message.h>

NSString *const LCOSNativeInteractionPreferenceKey = @"LCOSNativeNavigationEnabled";

static NSString *LCOSGroupFile(NSString *name) {
    Class sharedUtils = NSClassFromString(@"LCSharedUtils");
    SEL selector = NSSelectorFromString(@"appGroupPath");
    if (![sharedUtils respondsToSelector:selector]) return nil;
    id value = ((id (*)(id, SEL))objc_msgSend)(sharedUtils, selector);
    NSString *path = [value isKindOfClass:NSURL.class] ? [value path] : [value isKindOfClass:NSString.class] ? value : nil;
    return path.length ? [[path stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:name] : nil;
}

static NSMutableDictionary *LCOSPreferences(void) {
    NSString *path = LCOSGroupFile(@"LCOSPreferences.plist");
    NSDictionary *saved = path.length ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    return [saved isKindOfClass:NSDictionary.class] ? [saved mutableCopy] : [NSMutableDictionary dictionary];
}

BOOL LCOSNativeInteractionEnabled(void) {
    NSString *path = LCOSGroupFile(@"LCOSPreferences.plist");
    NSDictionary *preferences = path.length ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    NSNumber *value = [preferences isKindOfClass:NSDictionary.class] ? preferences[LCOSNativeInteractionPreferenceKey] : nil;
    return value ? value.boolValue : YES;
}

void LCOSSetNativeInteractionEnabled(BOOL enabled) {
    NSMutableDictionary *preferences = LCOSPreferences();
    preferences[LCOSNativeInteractionPreferenceKey] = @(enabled);
    NSString *path = LCOSGroupFile(@"LCOSPreferences.plist");
    if (path.length) [preferences writeToFile:path atomically:YES];
}

void LCOSRecordLaunchSource(NSString *uuid, BOOL fromLCOS) {
    LCOSRecordLaunchRequest(uuid, fromLCOS);
}

NSNumber *LCOSConsumeLaunchSource(NSString *uuid) {
    return LCOSConsumeLaunchRequest(uuid) ? @YES : nil;
}
