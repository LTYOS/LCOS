# 01 · 架构

## 1 定位与边界

- LCOS 是 LiveContainer 的 iPhone 桌面 / 手势插件，目标 iOS 15.0+ arm64，Release 只产出 `LCOS.dylib` [契约·README；代码事实·v1.0.196]。
- 产品分工：LiveContainer 负责应用运行；LCOS 负责接近 iOS 26 的桌面、导航条、返回与后台任务切换 [契约·长期目标]。LCOS 不实现应用沙盒/安装器，不替换 LiveContainer 的应用运行能力。
- 宿主 UI 只在 LiveContainer 宿主进程存在；客应用进程只装首帧上报、圆角观察与触摸/门禁桥，不创建 LCOS 桌面 [代码事实·v1.0.196；`Core/LCOSCore.m` `LCOSIsLiveContainerHost`，约 360–378 行]。
- 文档边界：本库只做架构、机制、规则、方法、里程碑；流程门禁见 `lcos-ios-tweak-dev`。

## 2 进程模型

- **宿主进程**：LiveContainer 宿主加载 `LCOS.dylib`。`LCOSIsLiveContainerHost()` 通过 `NSUserDefaults` 的 `lcMainBundle`/`guestAppInfo` 识别宿主；只有宿主安装完整 UI、窗口、hook 与桌面 [代码事实·v1.0.196；`Core/LCOSCore.m` 约 23 行、360–378 行]。
- **客应用进程**：LiveContainer 的客应用独立进程运行，host/guest pid 不同；同一份 dylib 在客进程只安装 guest 通道。除 `LCOSGuestInstallFirstFrameReporter`/`LCOSGuestInstallCornerRadiusObserver` 外，触摸门禁、客盾与触摸桥在 `Core/LCOSCore+Window.m` 的 guest hook 中安装 [代码事实·v1.0.196]。
- **跨进程画面**：客应用窗口是跨进程托管图层。宿主用 `drawViewHierarchyInRect:` / `snapshotViewAfterScreenUpdates:` 只能得到黑图；后台卡片由真实任务视图做 transform 显示画面 [代码事实·v1.0.196；`Background/LCOSBackgroundView.m`；`Core/LCOSCore+Window.m`]。
- **跨进程通信**：App Group 共享状态文件（`Core/LCOSDataStore`）＋ Darwin 通知/心跳（圆角、后台门禁、触摸桥）＋ 首帧戳轮询（`Core/LCOSAppearanceBridge.m`）[代码事实·v1.0.196]。
- **首帧上报**：客进程 reporter 要求活跃后至少 0.22s（10 帧）且根视图已有子视图；0.60s 仍未凑够帧数也按现状上报首帧戳与安全区。之后 6–8 帧/≥0.08s、stable 4 帧写第二行 settled，v1.0.194 起宿主只把它当观察值 [代码事实·v1.0.196；`Core/LCOSAppearanceBridge.m` 约 92–206 行]。
- **圆角归属**：v1.0.172 起圆角只由客进程窗口施加；宿主通过共享文件＋Darwin 通知下发半径（屏幕圆角 62），读不到系统值回退 44 [代码事实·v1.0.196；`Core/LCOSAppearanceBridge.m`]。
- **触摸桥**：客进程用 `LCOSGuestTouchShield` 接住卡片区触摸，写入共享文件并发送 `com.ltyos.lcos.guest.touch.bridge`；宿主读取后驱动后台页同一套手势，应用内容收不到事件 [代码事实·v1.0.196；`Core/LCOSCore+Window.m` 约 435–640 行]。

## 3 窗口层级

层级契约（低 → 高）：**LiveContainer 宿主播窗口 → LCOS 桌面 → 后台 switcher → 应用 → 导航与手势区** [契约；`Core/LCOSCore+Window.m` `layoutSystemLayers` 注释]。

| 层 | 载体 | 关键属性 |
|---|---|---|
| 宿主播窗口 | `UIWindowScene` 的宿主主窗口 | LCOS 桌面、任务、启动卡都挂在宿主主窗口 root 上（`LCOSDesktopMount`；`UI/LCOSLaunchCurtain.m` 开关 `lcos_curtain_host_window` 默认开）[代码事实·v1.0.196] |
| 启动覆盖层 | `LCOSLaunchCoverWindow` | `UIWindowLevelNormal + 74.0`；预暖、透明、`userInteractionEnabled=NO`；内部 wallpaper/page/blur，落地后可切静态纯黑 [代码事实·v1.0.196；`UI/LCOSLaunchCoverWindow.m` 约 93 行、265 行] |
| overlay 窗口 | `LCOSCore.overlayWindow` | `UIWindowLevelNormal + 100`；设置模态、手势识别器与兜底挂载 [代码事实·v1.0.196；`Core/LCOSCore.m`] |
| 后台页 | `LCOSShellController` + `LCOSBackgroundView` | 挂在宿主/任务层；4 张活任务卡 [代码事实·v1.0.196] |
| 边缘层 | `LCOSEdgeWindow` | `UIWindowLevelAlert - 1.0`；独立透明窗口，内含 `LCOSEdgeContainerView`（导航条，不接收触摸）与固定 `LCOSEdgeZone` 触摸面 [代码事实·v1.0.196；`Core/LCOSCore+Edge.m:191` 附近] |
| 边缘保活铺底 | `LCOSEdgeWindow` 内 | 宽=热区宽（至少 32）、高 150、纯黑 alpha 0.004，位于条同高位置；看绘制面积而非 alpha 保活 [代码事实·v1.0.196；`Core/LCOSCore+Edge.m` `kLCOSEdgeVeilHeight=150`] |

- 后台/任务窗口排除条件：`windowLevel >= UIWindowLevelAlert - 0.5` 的窗口不属于 LCOS 可接管的普通应用窗口 [代码事实·v1.0.196；`Core/LCOSCore+Window.m` `LCOSWindowOwnsScreen`]。
- 模态页面出现（`overlayWindow.rootViewController.presentedViewController != nil`）时边缘层退出；设置从 overlay 的 root 以 `UINavigationController` 模态呈现 [代码事实·v1.0.196；`Core/LCOSCore+Gesture.m`]。

## 4 源码地图

- `Background/`：`LCOSShellController`（+`Edge`、+`Navigation`、+`Private.h`）负责启动/揭盖/回桌面/后台切换；`LCOSBackgroundView` 负责 4 卡后台页、卡片手势、触摸桥手势与背景渐入。
- `Core/LCOSCore`（+`Edge`/`Gesture`/`Lifecycle`/`Transition`/`Window`）：单例、窗口创建、桌面挂载、hitTest/sendEvent 门禁、手势注册、背景门禁心跳与客盾、导航条计算。
- `Core/LCOSVirtualWindowCoordinator`：任务全屏几何、几何锁、安全区唯一来源、`appearanceZoomActive`/`appearanceLaunchPending`/`switcherActive`/host transform hold、客窗口 presenter hook [代码事实·v1.0.196]。
- `Core/LCOSTaskRegistry`（+`Private`/`Records`）、`LCOSTaskRecord`、`LCOSAppModel`：运行任务、启动来源、最近使用、任务↔模型挂接。
- `Core/LCOSAppearanceBridge`：首帧戳、settled 第二行、安全区、圆角下发与客进程观察；v1.0.197 起客进程在窗口 `didMoveToWindow`/`makeKeyAndVisible` 当拍同步应用目标圆角 [代码事实·v1.0.197]。
- `Core/LCOSLaunchCoordinator`、`LCOSLaunchBridge`：点击起播卡、启动请求与跨进程交接。
- `Core/LCOSLaunchProbe`（v1.0.196 新增）：`LCOSLaunchProbeBegin/Beat/Mark/End`，记录 `LCOS LaunchTx:` 事务时间轴并检测主线程停顿；v1.0.197 起移除 `guest-settings` Beat 接入，减少启动期噪音 [代码事实·v1.0.196/197]。
- `Core/LCOSDataStore`、`LCOSPassThroughWindow`：共享/用户数据文件与穿透窗口。
- `UI/`：`LCOSLauncherView`（桌面页、26pt 高斯）、`LCOSLaunchCurtain`（起播卡，含 v1.0.196 `freezeBaseToStaticBlack`）、`LCOSLaunchCoverWindow`（含 v1.0.196 `freezeToStaticBlack` 与 v1.0.197 呈现标记层）、`LCOSLaunchTimeline`、`LCOSNavigationBar`、`LCOSEdgeZone`、`LCOSDock`、`LCOSAppIconView`、`LCOSFolder`、`LCOSGrid`、`LCOSLayout`、`LCOSDesktopMount`、`LCOSHostingViewLift`、`LCOSWallpaper`。
- `Gestures/LCOSGestureHandler`：旧壳保留；手势实际注册已移到 `LCOSCore+Gesture.m`（注释放明只是兼容入口）[代码事实·v1.0.196]。
- `Settings/`：`LCOSSettingsView`、`LCOSPersonalizationView`、`LCOSDeveloperSettingsView`、`LCOSLayoutSettingsView`、`LCOSSigningView`、`LCOSLogManager`、`LCOSUpdateManager`（+`Install`/`Network`/`Private`）。
- `docs/`：v1.0.196 建库，只含本文件、02、03、05 与 INDEX。

## 5 任务生命周期

- 任务由 `LCOSTaskRegistry` 登记：`registerTask:fromLCOS:`、`activateTask:fromLCOS:`、`recordTaskActivation:fromLCOS:`、`unregisterTask:`、`closeTask:`；记录含 `view/controller/fromLCOS/uuid/appModel`（`LCOSTaskRecord`）[代码事实·v1.0.196]。
- 启动来源 `fromLCOS` 决定返回目标：从 LCOS 桌面启动回桌面；从 LiveContainer 原生界面启动回原生界面 [契约；`Core/LCOSTaskRegistry`]。
- 进入/退出后台与回桌面都不解锁几何；几何只留 **task-exit / native-exit** 两个出口解锁（`unlockGeometryForTaskView:` / `unlockAllGeometry`）[契约·v1.0.169/170；代码事实·v1.0.196；`Core/LCOSVirtualWindowCoordinator.m` 约 891–920 行]。
- 启动流程从 `presentTask:` 开始：按来源决定是否播出场；完成全屏几何与安全区预落定；等客首帧；接管/起播卡；显示链接与揭盖；落地后进入 finish probe；超时/进后台/任务退出/回桌面/切后台页等路径收尾（详见 02）[代码事实·v1.0.196；`Background/LCOSShellController.m`]。
- `LCOSVirtualWindowCoordinator` 的 `appearanceZoomActive` 在出场缩放中阻止结构式几何/设置写入；v1.0.195 起延后到 cover 真正销毁后清除；首拍 presenter 通过 `appearanceLaunchPending` 让 `zooming=1` [代码事实·v1.0.195]。
- 关闭后台卡：`closeTask:` 后触发 task-exit 路径；上滑关闭不得播放宿主原生翻页动画 [契约；代码事实·v1.0.196]。

## 6 几何与常量

| 项 | 值 | 依据 |
|---|---|---|
| 客窗口/卡片基准 | 440×956，圆角恒 62 | `[契约·v1.0.174]`；`UI/LCOSLaunchCurtain.h` |
| 起播起点 | 图标宽 68.5pt，scale≈0.156，从图标中心起 | `[契约·v1.0.185]`；`UI/LCOSLaunchTimeline.h` |
| 最小卡片 | scale 0.25 ≈ 110×239 | `[代码事实·v1.0.196]`；`LCOSLaunchTimeline.m` |
| 启动时间轴 | 总 0.34s，首帧空档 0.05s，easeInOutCubic；alpha 0 起，到最小卡时=1 | `[契约·v1.0.186]`；`UI/LCOSLaunchTimeline.m:10-12` |
| 回桌面时间轴 | 总 0.28s；恢复 0.94→1.0 回弹 | `[契约·v1.0.186]`；`Background/LCOSShellController+Edge.m` |
| 揭盖后淡出 | 0.12s easeIn（首帧空档 0.05s 后整段可走） | `[契约·v1.0.186；代码事实·v1.0.196]` |
| 桌面页缩放 | 0.93 | `[代码事实·v1.0.196]`；`Core/LCOSCore+Window.m:219` |
| 后台卡片缩放 | 0.681；1 号卡 80%，2–4 号 100%，无阴影 | `[契约]`；`Background/LCOSBackgroundView.m:15` |
| 桌面/后台高斯 | 26pt 纯高斯，全应用只此一层、无压暗 | `[代码事实·v1.0.183；v1.0.195 复核]`；`UI/LCOSLauncherView.m` `kLCOSDesktopBlurRadius = 26.0` |
| 覆盖层高斯 | 26pt（`kLCOSCoverBlurRadius`） | `[代码事实·v1.0.196]`；`UI/LCOSLaunchCoverWindow.m:14` |
| 全屏安全区 | 唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:` | `[契约·v1.0.188]`；`Core/LCOSVirtualWindowCoordinator.m` |
| 边缘热区 | 宽 `MAX(32, width*0.07)`、高 150、额外上下 88 命中扩展（zone 高 238） | `[代码事实·v1.0.196]`；`Core/LCOSCore+Edge.m:226-238` |
| 导航条 | 23×150；空闲 alpha 0 | `[契约]`；`Core/LCOSCore+Edge.m:234-236` |
| 保活铺底 | 32×150 纯黑 alpha 0.004 | `[代码事实·v1.0.137]`；`Core/LCOSCore+Edge.m:255` |
| 后台滑入门槛 | 松手按缩放档位判定（p<0.2 回应用、0.2–1.5 进后台、>1.5 回桌面）；快滑判据 `travel > 24 && velocity < -120`；全模糊距离为屏宽 10.5%（440 宽约 46pt） | `[代码事实·v1.0.196]`；`Background/LCOSShellController+Edge.m` 约 227、305–325 行 |
| 后台右滑回桌面 | 右缘左滑（翻译量）≥40pt | `[代码事实·v1.0.133]`；`LCOSShellController+Edge.m:258` |
| 手势门槛 | 三指长按 1.0s 进设置；Dock 单指上滑 > 屏高 0.18；桌面三指下滑 > 屏高 0.18 | `[契约]`；`Core/LCOSCore+Gesture.m:120,149` 等 |
| 触摸门禁心跳 | 宿主每 0.5s 发 Darwin 心跳；客进程 2s 收不到自动解除 | `[代码事实·v1.0.153]`；`Core/LCOSCore+Window.m` 约 294–380、607–640 行 |
| 启动探针 | 心跳 8ms、watchdog 10ms、主线程停顿 >20ms 打点、事务上限 10s 自动 End | `[代码事实·v1.0.196]`；`Core/LCOSLaunchProbe.m` |
| 呈现标记 | cover 上 1×1 透明层，opacity 与出场同锚点、同 0.34s easeInOutCubic（24 段 keyframe）；任务与卡按呈现进度钳位 | `[代码事实·v1.0.197]`；`UI/LCOSLaunchCoverWindow.m` |
| 落地呈现门禁 | 模型到终点后：marker≥0.999 连续 2 tick 且导航条 presented≥0.80 才落地；0.6s 兜底强制落地；日志 `presentationLagMs`/`landingDelayMs` | `[代码事实·v1.0.197]`；`Background/LCOSShellController.m` |
| 屏面旧帧判据 | 条模型 alpha≥0.8，presented 峰值≥0.5、现值<0.5、回落>0.25 时打一次 `reason=bar-presented-fell-back`，带 `marker` 与整屏 `lag` | `[代码事实·v1.0.196/197]`；`Background/LCOSShellController.m` `sampleAppearanceFinishProbe` |

## 7 数据、日志、设置、更新

- **用户数据目录**：`LCOSDataRootDirectory()`；`LCOSDataFile(component)` 解析子路径，拒绝 `..`。旧数据迁移失败写 `LCOSDataRootErrorDescription()` [代码事实·v1.0.196；`Core/LCOSDataStore.m`]。
- **共享状态目录**：`LCOSSharedStateRootDirectory()`；`LCOSSharedStateFile(component)` 读写宿主↔客进程文件 [代码事实·v1.0.196]。
- **共享 plist**（`Core/LCOSDataStore.h`）：`LCOSDesktop.plist`（visible）；`LCOSLaunchRequest.plist`；`LCOSHostReturn.plist`；`LCOSGuestSession.plist`（`mode=standard`，标准模式客会话标记）；对应 API `LCOSReadDesktopVisible/LCOSSaveDesktopVisible`、`LCOSRecord/Consume/Peek/ClearLaunchRequest`、`LCOSRecord/Consume/ClearHostReturnRequest`、`LCOSMark/Has/ClearStandardGuestSession` [代码事实·v1.0.196]。
- **首帧/圆角文件**：`Core/LCOSAppearanceBridge.m` 的 `LCOSAppearanceFirstFramePath()` 与 `LCOSAppearanceCornerPath()` 位于共享状态区；首帧文件两行：`首帧时间戳 + 安全区`，第二行 `settled 时间戳 + 子视图数` [代码事实·v1.0.196]。
- **日志**：`Settings/LCOSLogManager` 单例；runtime 日志写到共享状态 `logs/runtime.json`，带轮转文件与文件锁；读取单文件 >262144 bytes 视为不可用；`moveLogsToVisibleDirectory:` 移到 `Documents/LCOS/logs` 并继续在共享位置记；`forceLog:`、`clearLogs`、`exportLogsAsJSON` [代码事实·v1.0.196；`Settings/LCOSLogManager.h/.m`]。
- **设置**：标题“LCOS 设置”；section“桌面”（个性化桌面）与“功能与维护”（开发者功能、检查更新、导出日志）；更新状态显示当前版本与最新/发现新版；忽略版本可用“恢复检查”清除 [代码事实·v1.0.196；`Settings/LCOSSettingsView.m` 约 70–170 行]。
- **更新**：`LCOSUpdateManager` 查 `LTYOS/LCOS` GitHub latest release（官方线路失败有网络容错线路）；`LCOSIgnoredReleaseVersion` 存忽略版本；安装目标为宿主 `Documents/Tweaks`，下载暂存 `.LCOS.dylib.download`；签名调用 `signFilesWithZSignWithURLs:completionHandler:`；更新前备份到 `Documents/LCOS/Backups/LCOS-<版本>.dylib`，只保留当前这一份，替换失败自动恢复 [代码事实·v1.0.196；`Settings/LCOSUpdateManager*.m`]。

## 8 启动熔断与恢复

- 位置 `Core/LCOSCore.m`；`boot.state` = `<版本> <连续失败次数>`，`boot.step` = 启动步号（1 overlay / 2 桌面 / 3 等启动窗口结束）；两者走 `LCOSSharedStateFile` [代码事实·v1.0.178；v1.0.196 复核]。
- 首次构建时 `LCOSBootFuseCheck` 读版本：版本变了失败计数重新开始；连续两次失败未到初始化/桌面挂载完成，则 `LCOSBootInert=YES`，本进程完全惰性（不建 overlay/桌面/钩子）[代码事实·v1.0.196]。
- 启动审计：下次启动先写 previous boot died at step=N；`LCOSBootStepFinish` 清零失败计数并删除步号 [代码事实·v1.0.196]。
- 完成条件：桌面真的上屏（`mountDesktopInHostWindow` 成功）立即 finish；没等到则 3 秒兜底 finish [代码事实·v1.0.196；`Core/LCOSCore+Lifecycle.m`]。
- 跳闸当轮会把次数写回 0，不会永久锁死；恢复方式是修好启动路径并正常走到 finish/3 秒兜底 [代码事实·v1.0.196]。
