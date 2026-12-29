#import "LCOSLaunchBridge.h"
#import "LCOSDataStore.h"

NSNumber *LCOSConsumeLaunchSource(NSString *uuid) {
    return LCOSConsumeLaunchRequest(uuid) ? @YES : nil;
}

NSString *LCOSNormalizedBundleName(NSString *bundleName) {
    if (![bundleName isKindOfClass:NSString.class]) return nil;
    NSString *trimmed = [bundleName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return nil;
    NSString *name = trimmed.lastPathComponent;
    return name.length ? name : nil;
}

BOOL LCOSBundleNamesEqual(NSString *a, NSString *b) {
    NSString *nameA = LCOSNormalizedBundleName(a);
    NSString *nameB = LCOSNormalizedBundleName(b);
    return nameA != nil && nameB != nil && [nameA isEqualToString:nameB];
}
