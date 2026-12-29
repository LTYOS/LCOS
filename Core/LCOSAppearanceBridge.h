#pragma once

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 客进程首帧报到的共享文件（App Group）。宿主只在出场动画开始前短暂轮询它。
FOUNDATION_EXPORT NSString *LCOSAppearanceFirstFramePath(void);

/// 客进程：应用变成活跃后挂一条显示链接，等"应用自己的根视图已经建出来、
/// 且至少 10 帧 / 0.22 秒过去"之后，才把时刻写进共享文件（0.60 秒未凑够帧数
/// 也按现有帧上报，1.5 秒兜底）——第 2 帧时窗口里通常还是白屏或启动图，宿主
/// 照着起播就是闪白。只对虚拟窗口里的客应用调用（宿主侧不要调用）。每次应用
/// 活跃都会重新上报一次；写完首帧行即撤显示链接，不再追写 settled 第二行。
FOUNDATION_EXPORT void LCOSGuestInstallFirstFrameReporter(void);

/// 宿主：每次直读客进程写下的首帧时刻（CACurrentMediaTime 同一个系统时钟）。
/// 读不到、或文件里的时刻晚于当前时刻 +1 秒，返回 0；是否属于本次启动由调用方判定。
FOUNDATION_EXPORT CFTimeInterval LCOSHostAppearanceFirstFrameStampFresh(void);

/// 宿主：首帧戳里同时写下的客进程安全区。返回 {-1,-1,-1,-1} 表示这次没写（旧格式）。
/// 用途：客进程第一帧常常是在错的安全区上排出来的（日志里 {31,0,3} / {0,0,34}，
/// 之后才 drift 到 {62,0,34}），宿主若在这之前揭卡，露出来的就是它正在重排的那一帧。
FOUNDATION_EXPORT UIEdgeInsets LCOSHostAppearanceFirstFrameInsets(void);

/// 客进程窗口圆角的共享文件（App Group）。
/// 应用画面在客进程里，宿主 view 的 cornerRadius / masksToBounds 裁不到它；
/// 只有客进程自己的 UIWindow 能裁住应用画出来的所有层，所以出场圆角由宿主
/// 写这个文件 + Darwin 通知，客进程收到后按数值给自己的窗口设圆角。
FOUNDATION_EXPORT NSString *LCOSAppearanceCornerPath(void);

/// 显示安全半径（v1.0.207）：系统物理圆角 − 2pt，本机 62→60；读不到时先回退 44，
/// 最终 42。半径比屏幕圆角小，应用/卡片多填出来的部分会被屏幕自己的圆角裁掉，
/// 不会在四角露出底色的细缝。
FOUNDATION_EXPORT CGFloat LCOSDisplayCornerRadius(void);

/// 宿主：把出场圆角告诉客进程，返回这次请求的共享文件戳（写失败返回 0）。
/// v1.0.207 起圆角契约是"卡片及过渡为显示安全半径（系统回报值 − 2，本机 60），
/// 全屏落定 0"：一次出场会写多次（起播/离开全屏前写安全半径，全屏落定后写 0），
/// 每次写都会覆盖共享文件并广播，
/// 客进程应用后把回执写进 appearance.cornerack；宿主可用下面的 Wait 等回执。
/// guestIdentifier 是这次要打开的应用标识，客进程只认"是我"的那一个：
/// 优先传 LCDataUUID（客进程用 NSHomeDirectory().lastPathComponent 比），
/// 没有时传客进程 pid（客进程用 getpid() 比）。bundleIdentifier 不能用——
/// LiveContainer 的每个客进程跑的都是同一份宿主可执行文件，它在这 8 个进程里
/// 是同一个值，传了等于全系统广播，每次出场都要让所有应用重渲染一遍整窗。
typedef NS_ENUM(NSInteger, LCOSCornerAnimationCurve) {
    LCOSCornerAnimationCurveLinear = 0,
    LCOSCornerAnimationCurveEaseInOut = 1,
    LCOSCornerAnimationCurveEaseOut = 2,
};

/// 宿主：把圆角目标写给客进程。duration>0 时客进程用 CABasicAnimation 从当前圆角
/// 动画到目标（delay 秒后开始），duration<=0 立即落值。delay 只用于把归零排进
/// 放大/回弹动画的最后一段；任何更晚的请求都会取消旧动画。
FOUNDATION_EXPORT CFTimeInterval LCOSHostSetGuestCornerRadius(CGFloat radius, NSString * _Nullable guestIdentifier,
                                                               CFTimeInterval duration, CFTimeInterval delay,
                                                               LCOSCornerAnimationCurve curve);

/// 宿主：等客进程确认已把 radius 写到自己的窗口上。stamp 是上面写圆角返回的戳。
/// 主线程短轮询 ack 文件（每次 2ms，不跑 runloop），最多等 timeout 秒；
/// 返回 YES 表示客进程已确认，NO 表示超时/请求无效（调用方记录后继续，不能卡住手势）。
/// reason 只用于日志（例如 fullscreen-landed / edge-begin / present）。
FOUNDATION_EXPORT BOOL LCOSHostWaitForGuestCornerAck(CFTimeInterval stamp, NSString * _Nullable guestIdentifier, CGFloat radius, CFTimeInterval timeout, NSString * _Nullable reason);

/// 客进程：监听圆角通知，把半径应用到自己进程的所有窗口。只对客应用调用。
FOUNDATION_EXPORT void LCOSGuestInstallCornerRadiusObserver(void);

NS_ASSUME_NONNULL_END
