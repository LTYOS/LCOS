#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 客进程首帧报到的共享文件（App Group）。宿主只在出场动画开始前短暂轮询它。
FOUNDATION_EXPORT NSString *LCOSAppearanceFirstFramePath(void);

/// 客进程：应用变成活跃后挂一条显示链接，等"应用自己的根视图已经建出来、
/// 且至少 3 帧 / 0.12 秒过去"之后，才把时刻写进共享文件——第 2 帧时窗口里
/// 通常还是白屏或启动图，宿主照着起播就是闪白。只对虚拟窗口里的客应用调用
/// （宿主侧不要调用）。每次应用活跃都会重新上报一次。
FOUNDATION_EXPORT void LCOSGuestInstallFirstFrameReporter(void);

/// 宿主：读客进程写下的首帧时刻（CACurrentMediaTime 同一个系统时钟）。
/// 读不到、或文件里的时刻比现在早太多，返回 0。50ms 内复用上次结果。
FOUNDATION_EXPORT CFTimeInterval LCOSHostAppearanceFirstFrameStamp(void);

/// 客进程窗口圆角的共享文件（App Group）。
/// 应用画面在客进程里，宿主 view 的 cornerRadius / masksToBounds 裁不到它；
/// 只有客进程自己的 UIWindow 能裁住应用画出来的所有层，所以出场圆角由宿主
/// 写这个文件 + Darwin 通知，客进程收到后按数值给自己的窗口设圆角。
FOUNDATION_EXPORT NSString *LCOSAppearanceCornerPath(void);

/// 屏幕物理圆角（显示面板自己的圆角）。读不到时回退 44：它一定不会比屏幕圆角大，
/// 应用按它裁出来的四个角永远落在屏幕自己的裁切范围里，落地那一刻看不出差别。
FOUNDATION_EXPORT CGFloat LCOSDisplayCornerRadius(void);

/// 宿主：把出场圆角告诉客进程。一次出场只在起播前写一次，落地不再改写。
/// bundleIdentifier 是这次要打开的应用：客进程只有自己的 bundle 匹配、或自己
/// 正处在前台时才应用——否则每个在后台的应用每次出场都要重渲染一遍整窗。
FOUNDATION_EXPORT void LCOSHostSetGuestCornerRadius(CGFloat radius, NSString * _Nullable bundleIdentifier);

/// 客进程：监听圆角通知，把半径应用到自己进程的所有窗口。只对客应用调用。
FOUNDATION_EXPORT void LCOSGuestInstallCornerRadiusObserver(void);

NS_ASSUME_NONNULL_END
