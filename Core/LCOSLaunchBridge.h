#pragma once

#import <Foundation/Foundation.h>

FOUNDATION_EXPORT NSNumber *LCOSConsumeLaunchSource(NSString *uuid);
/// bundle 文件夹名归一化（去首尾空白，只取最后一段）；空值返回 nil。
FOUNDATION_EXPORT NSString *LCOSNormalizedBundleName(NSString *bundleName);
/// 按归一化后的 bundle 名比较；任一为空或只有空白时返回 NO。
FOUNDATION_EXPORT BOOL LCOSBundleNamesEqual(NSString *a, NSString *b);
