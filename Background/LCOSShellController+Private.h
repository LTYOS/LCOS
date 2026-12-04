#pragma once

#import <UIKit/UIKit.h>
#import "LCOSShellController.h"
#import "LCOSNavigationBar.h"
#import "LCOSEdgeZone.h"
#import "LCOSBackgroundView.h"

@interface LCOSShellController ()
@property (nonatomic, assign) BOOL fromLCOS;
@property (nonatomic, assign) BOOL hasActiveTask;
@property (nonatomic, assign) BOOL isBackgroundVisible;
@property (nonatomic, weak) UIWindow *overlay;
@property (nonatomic, weak) UIView *launcherView;
@property (nonatomic, weak) UIView *navigationZone;
@property (nonatomic, weak) UIView *backgroundView;
@property (nonatomic, strong) LCOSNavigationBar *navigationBar;
@property (nonatomic, strong) LCOSEdgeZone *edgeZone;
@property (nonatomic, strong) UIView *taskStage;
@property (nonatomic, weak) UIView *activeTask;
@property (nonatomic, strong) LCOSBackgroundView *switcher;
@property (nonatomic, strong) NSMutableArray<UIVisualEffectView *> *hostBlurViews;
@property (nonatomic, strong) NSTimer *dwellTimer;
@property (nonatomic, assign) BOOL transitionActive;
@property (nonatomic, assign) BOOL launchingBackground;
@property (nonatomic, assign) BOOL openingSwitcher;
@property (nonatomic, assign) BOOL dwellReached;
@property (nonatomic, assign) BOOL lastTaskIsBackground;
@property (nonatomic, assign) CGFloat startX;
@property (nonatomic, assign) CGFloat travel;
@property (nonatomic, assign) BOOL standardGuest;
@property (nonatomic, assign) CGPoint dwellPoint;
@property (nonatomic, strong) NSMutableDictionary *taskState;
/// "Home" 在 LCOS 里就是桌面：任务隐藏后必须重新挂回，否则落点是宿主原生界面。
- (void)restoreLCOShome;
/// 同上，但不立即重算穿透区域：调用方要在同一个 CATransaction 里完成翻面。
- (void)restoreLCOShomeRefreshingInteraction:(BOOL)refresh;
/// 桌面在 LCOS 前台且没有应用在舞台上：此时边缘手势进后台，不是"返回桌面"。
- (BOOL)isDesktopFrontmost;
/// 导航条可见性：点按亮起、1.5 秒后淡出。实现在 +Navigation 里，供 shell 主体跨文件调用。
- (void)showTapFeedback;
- (void)fadeNavigationBar;
/// 日志前缀：LCOSShell / NativeShell。
- (NSString *)name;
@end
