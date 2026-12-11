#pragma once

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 客进程首帧报到的共享文件（App Group）。宿主只在出场动画开始前短暂轮询它。
FOUNDATION_EXPORT NSString *LCOSAppearanceFirstFramePath(void);

/// 客进程：应用变成活跃后挂一条显示链接，第二帧回调时说明首帧已经提交，
/// 把时刻写进共享文件。只对虚拟窗口里的客应用调用（宿主侧不要调用）。
/// 每个进程只报一次：它表达的就是"这个应用把画面画出来了"。
FOUNDATION_EXPORT void LCOSGuestInstallFirstFrameReporter(void);

/// 宿主：读客进程写下的首帧时刻（CACurrentMediaTime 同一个系统时钟）。
/// 读不到、或文件里的时刻比现在早太多，返回 0。50ms 内复用上次结果。
FOUNDATION_EXPORT CFTimeInterval LCOSHostAppearanceFirstFrameStamp(void);

NS_ASSUME_NONNULL_END
