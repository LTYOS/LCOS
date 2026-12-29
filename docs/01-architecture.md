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
- **首帧上报**：客进程 reporter 要求活跃后至少 0.22s（10 帧）且根视图已有子视图；0.60s 仍未凑够帧数也按现状上报，1.5s 兜底上报。只写单行「首帧时刻 + 客进程安全区」，写完即撤显示链接并失效；同一进程每次应用活跃重新上报。宿主每次直读该行；首帧戳必须晚于本次点击时刻（20ms 时钟容差）才算本次有效，防上次启动旧戳 [代码事实·v1.0.198；`Core/LCOSAppearanceBridge.m`、`Background/LCOSShellController.m -pollAppearanceFirstFrameForTask:deadline:polls:`]。
- **圆角归属**：v1.0.172 起圆角由 LCOS 客进程窗口施加；v1.0.204 起契约是“**卡片及过渡显示安全半径，全屏终态 0**”，v1.0.207 起安全半径统一由 `LCOSDisplayCornerRadius()` 取系统回报值 − 2pt（本机 60，回退 42），不散写 60。v1.0.208 起改为**单一期望值** `expectedSceneCornerRadius`（默认 `LCOSDisplayCornerRadius()`，全屏入口写 0）：所有 scene settings 写入入口（首拍、`settleSceneSettingsForTaskView:`、`LCOSAppSceneUpdateSettings` hook、`reapplyLockedSettingsForSceneController:`、`confirmFullscreenSceneCornerRadiusForTaskView:reason:`）与客窗口 layer 都只取该值；`sceneSettingsAlreadyMatch:` 把 radius 纳入比较；`LCOSHostSetGuestCornerRadius` 五参数把 radius/guest/duration/delay/curve 写入共享文件 6 列并同步 `expectedSceneCornerRadius`，兼容旧 3 列；客进程 `LCOSGuestCornerApplier` 在 duration>0 时用 `CABasicAnimation` 从当前圆角动画到目标（delay 秒后开始），duration<=0 立即落值并写回执；`LCOSHostWaitForGuestCornerAck` 每 2ms 轮询、上限 40/60ms。删除 0.5 秒 `scheduleGuestCornerRadiusZeroForTask:reason:delay:` 及代次/task 字段；全屏归零改为跟着动画最后一段：冷启动揭盖前写 0（幕布 0.12s 圆角动画遮住）、热启动在剩余放大动画最后 0.12s 收角且落地立即 `timeout=0.04` 复核、`switcher-return` 在 0.30s 放大最后 0.12s（delay 0.18）收角、`edge-cancel` 在 0.20s 回弹最后 0.12s（delay 0.08）收角；`edge-rejected` 与露出式兜底立即写 0；`gesture-handoff` 由手势接管、不归零；归零回执后 `confirmFullscreenSceneCornerRadiusForTaskView:reason:` 只读复核 scene settings，不一致才补写一次（`match=1` / `rewrite=1 fixed=0|1` / `unavailable` 日志）。v1.0.200 点击预写客圆角（现为显示安全半径）与客进程 0.05–1.60s 重试直到有窗口、窗口可见/key/活跃补读、3 秒新鲜度与几何漂移探针保留；宿主任务视图不裁切（`masksToBounds=NO`），底色仍只由结构式全屏清成透明 [契约·v1.0.204/205/207/208；代码事实·v1.0.196/200/201/204/207/208；`Core/LCOSAppearanceBridge.m`、`UI/LCOSLauncherView.m`、`Background/LCOSShellController.m`、`Background/LCOSShellController+Edge.m`、`Core/LCOSVirtualWindowCoordinator.m`]。
- **触摸桥**：客进程用 `LCOSGuestTouchShield` 接住卡片区触摸，写入共享文件并发送 `com.ltyos.lcos.guest.touch.bridge`；宿主读取后驱动后台页同一套手势，应用内容收不到事件 [代码事实·v1.0.196；`Core/LCOSCore+Window.m` 约 435–640 行]。

## 3 窗口层级

层级契约（低 → 高）：**LiveContainer 宿主播窗口 → LCOS 桌面 → 后台 switcher → 应用 → 导航与手势区** [契约；`Core/LCOSCore+Window.m` `layoutSystemLayers` 注释]。

| 层 | 载体 | 关键属性 |
|---|---|---|
| 宿主播窗口 | `UIWindowScene` 的宿主主窗口 | LCOS 桌面、任务、启动卡都挂在宿主主窗口 root 上（`LCOSDesktopMount`；`UI/LCOSLaunchCurtain.m` 开关 `lcos_curtain_host_window` 默认开）[代码事实·v1.0.196] |
| 启动覆盖层 | `LCOSLaunchCoverWindow` | `UIWindowLevelNormal + 74.0`；空闲时窗口已上屏但 rootView 隐藏、透明、`userInteractionEnabled=NO`、不能成为 key/focused；`prepared` 时显示 rootView、内部 wallpaper/page/blur；v1.0.202 落地 hold 保持卡底静态（有启动图继续显示启动图，无启动图保持纯黑）、保留卡后桌面快照；v1.0.205 起启动图标跟飞期间可 `setHandoffBackdropHidden:YES` 临时隐藏快照页/背景/模糊层露出宿主真实桌面，桌面交接视觉在同一次 `beginDesktopHandoffVisuals` 里经 `startHandoffVisualsIfNeededWithDelay:` 按 0.34s/延迟启动；v1.0.206 `setHandoffBackdropHidden:` 改为直接写 ivar `_handoffBackdropHidden`（v1.0.205 在 setter 里写 self 同名属性导致无限递归崩溃）[代码事实·v1.0.196/200/202/205/206；`UI/LCOSLaunchCoverWindow.m`] |
| overlay 窗口 | `LCOSCore.overlayWindow` | `UIWindowLevelNormal + 100`；设置模态、手势识别器与兜底挂载 [代码事实·v1.0.196；`Core/LCOSCore.m`] |
| 后台页 | `LCOSShellController` + `LCOSBackgroundView` | 挂在宿主/任务层；4 张活任务卡 [代码事实·v1.0.196] |
| 边缘层 | `LCOSEdgeWindow` | `UIWindowLevelAlert - 1.0`；独立透明窗口，内含 `LCOSEdgeContainerView`（导航条，不接收触摸）与固定 `LCOSEdgeZone` 触摸面 [代码事实·v1.0.196；`Core/LCOSCore+Edge.m:191` 附近] |
| 边缘保活铺底 | `LCOSEdgeWindow` 内 | 宽=热区宽（至少 32）、高 150、纯黑 alpha 0.004，位于条同高位置；看绘制面积而非 alpha 保活 [代码事实·v1.0.196；`Core/LCOSCore+Edge.m` `kLCOSEdgeVeilHeight=150`] |

- 后台/任务窗口排除条件：`windowLevel >= UIWindowLevelAlert - 0.5` 的窗口不属于 LCOS 可接管的普通应用窗口 [代码事实·v1.0.196；`Core/LCOSCore+Window.m` `LCOSWindowOwnsScreen`]。
- 模态页面出现（`overlayWindow.rootViewController.presentedViewController != nil`）时边缘层退出；设置从 overlay 的 root 以 `UINavigationController` 模态呈现 [代码事实·v1.0.196；`Core/LCOSCore+Gesture.m`]。

## 4 源码地图

- `Background/`：`LCOSShellController`（+`Edge`、+`Navigation`、+`Private.h`）负责启动/揭盖/回桌面/后台切换；`LCOSBackgroundView` 负责 4 卡后台页、卡片手势、触摸桥手势与背景渐入。
- `Core/LCOSCore`（+`Edge`/`Gesture`/`Lifecycle`/`Transition`/`Window`）：单例、窗口创建、桌面挂载、hitTest/sendEvent 门禁、手势注册、背景门禁心跳与客盾、导航条计算。
- `Core/LCOSVirtualWindowCoordinator`：任务全屏几何、几何锁、安全区唯一来源、`appearanceZoomActive`/`appearanceLaunchPending`/`switcherActive`/host transform hold、客窗口 presenter hook；v1.0.201 起结构式全屏同时唯一清空宿主任务视图底色（`view.backgroundColor=clearColor`，日志 `bg=%.2f`）[代码事实·v1.0.196/201]。
- `Core/LCOSTaskRegistry`（+`Private`/`Records`）、`LCOSTaskRecord`、`LCOSAppModel`：运行任务、启动来源、最近使用、任务↔模型挂接。
- `Core/LCOSAppearanceBridge`：首帧单行戳、安全区、圆角下发与客进程观察；主机圆角探针等新一轮首帧戳晚于本次圆角写入后才取基准，并按 0.05/0.20/0.40/0.80/1.50s 采样；圆角戳早于本客进程启动则视为上一轮旧文件直接跳过。v1.0.200 起客进程安装时 `applyFromDisk` 后调用 `armApplyRetries`（0.05–1.60s 主队列重试，直到 `appliedToWindows` 才停），并监听 `UIWindowDidBecomeVisible/Key` 与 `UIApplicationDidBecomeActive` 补读；`LCOSHostSetGuestCornerRadius` 日志与客侧 `guest window corner radius` 日志保留。v1.0.204 起宿主写半径可等客进程回执：客进程落窗后写共享文件 `appearance.cornerack`（`<target> <radius> <stamp> <now>`，同戳只写一次，写失败不记已回执），宿主 `LCOSHostWaitForGuestCornerAck` 每 2ms 读文件校验 target/radius(±0.51)/stamp(±0.0006)，上限 40/60ms，超时记录后继续。v1.0.208 起圆角命令文件扩为 `<target> <radius> <stamp> <duration> <delay> <curve>` 6 列（旧 3 列按立即落值兼容），客侧 `applyRadius:duration:delay:curve:animated:` 以 `CABasicAnimation` 同步动画 window.layer 与 rootViewController.view.layer（`lcos.cornerRadius`），并新增全屏归零后的 scene settings 只读复核 `confirmFullscreenSceneCornerRadiusForTaskView:reason:` [代码事实·v1.0.198/200/204/208；`Core/LCOSAppearanceBridge.m` `LCOSGuestCornerApplier`、`Core/LCOSVirtualWindowCoordinator.m`]。
- `Core/LCOSLaunchCoordinator`、`LCOSLaunchBridge`：点击记锚点、冷启动建卡起播、热启动给 task.layer 挂同一组 CAAnimationGroup；动画组与关键帧 `removedOnCompletion=YES`，每次安装发新 token（身份＋generation＋cold），回调只认当前 token，只有 `finished=YES` 才通知壳落地，`finished=NO` 只记日志丢弃；主动撤销先失效 token 再撤动画；v1.0.201 起冷启卡先以 identity 挂载再 `prepareAtCenter:` 摆起点，`landed`/`animation started` 补 `bounds`/`late` 判据；v1.0.203 起热启动目标 scene 未激活时先给 task 挂首帧 hold（远未来 `beginTime`、无 token/delegate、不动模型），恢复时 `rebaseHotLaunchTimelineForPendingResume` 重锚后再装正式组；v1.0.204 起该重锚把 `beginTime` 设为 `now`（去掉额外 `FirstFrameDelay`；普通冷启动/已激活热启动仍保留 50ms 起点缓冲）；v1.0.205 起加入启动图标跟飞：时间轴记录 `followModel`，点击即 `noteLaunchTapForModel:` 起 `hot-tap`，热启动落地起 `hot-start`，pending 恢复起 `hot-resume`，冷启动在 `kickoffLaunchVisuals` 起 `cold-kickoff`（`desktopInHostWindow` 时隐藏 cover 快照层露出真实桌面）；跟飞与卡片同 `beginTime`、61 关键帧/0.34s，卡片 alpha 到 1 或回桌面/后台/新出场/失败时 `resetLaunchIconFollowWithReason:` 撤动画并恢复快照与图标；v1.0.206 起删除整进程 `LCOSLaunchVisualsDisabled` 安全模式，上次死在启动视觉时只在下次 `prepareLaunchCurtainForModel:` 一次性跳过占位卡（`LCOSLaunchPlaceholderSkipPending`），热任务动画、图标跟飞、桌面页收缩与预热照常；`startHotAnimation`/`startHotLaunchAnimationForTask:` 返回 `BOOL`，无 token 时壳立即 `animation-skipped`；v1.0.208 起启动请求走状态机：点击与 `launchApp:` 都先刷新容器 UUID，再按 UUID/bundle 查注册表运行任务，命中即 `resolvePendingVirtualLaunchForRunningApp:` 热激活、不发深链不等回调；无运行任务才发深链，同 bundle 已有 pending 时合并重复点击；宿主回调按 bundle 或 UUID 认领并回填 `resolvedUUID`；15 秒超时前重读 plist 并按 bundle 复查，命中则热激活并撤销提示，仍无任务才 `showLaunchFailure:reason:` 弹窗、`restoreDesktopForFailedLaunch` 还原桌面 [代码事实·v1.0.199/201/203/204/205/206/208]。v1.0.204 的 `Core/LCOSHighResIcon`（回桌面高清图标）已于 v1.0.205 整体删除。
- `Core/LCOSLaunchProbe`（v1.0.196 新增）：`LCOSLaunchProbeBegin/Beat/Mark/End` 记录 `LCOS LaunchTx:` 事务时间轴；v1.0.198 起双口径心跳（主队列 8ms 心跳 + CADisplayLink 心跳），两者同时断 >20ms 才记 `main stall`，否则记 `heartbeat starved (display link alive)`；移除 `guest-settings` Beat [代码事实·v1.0.196/197/198]。
- `Core/LCOSDataStore`、`LCOSPassThroughWindow`：共享/用户数据文件与穿透窗口。
- `UI/`：`LCOSLauncherView`（桌面页、26pt 高斯；v1.0.200 点击预写客圆角；v1.0.204 回桌面图标跟飞路由 `playHomeFollowForAppModel:animation:landingTime:totalDuration:` 与判据日志；v1.0.205 启动跟飞 `playLaunchFollowForAppModel:animation:landingTime:totalDuration:`、换壁纸/页缩放回到 1.0 时 `refreshLocalTextShadowsForAllPages`；v1.0.208 点击 `onAppTapped` 每次先 `refreshContainerFolderNameFromHostInfo`，按 UUID/bundle 查运行任务并回填，日志 `match=uuid|bundle|none`）、`LCOSLaunchCurtain`（冷启动起播卡，仅保留卡层与单组 CA 动画；v1.0.202 起 `holdBaseStatic` 保持卡底静态、有启动图继续显示启动图；v1.0.201 挂载/重挂走 `resizeToContainerBounds:`，仅 identity 写 frame、否则只写 bounds 尺寸）、`LCOSLaunchCoverWindow`（启动覆盖层，含 `holdCurtain`；空闲态窗口已上屏但 rootView 隐藏、clear、不可交互且不能成为 key/focused；`prepared` 时显示 rootView；scene 在空闲态绑定，异 scene 或 prepared 残留时销毁重建；点击前下一 runloop 预建并上屏，`destroyCover`/回前台补建；v1.0.205 `setHandoffBackdropHidden:` 隐藏/恢复快照页与背景、`startHandoffVisualsIfNeededWithDelay:` 启动交接视觉；v1.0.206 setter 直写 ivar 修复递归），`LCOSLaunchTimeline`（v1.0.203 热启动 pending 恢复时重锚时间基准；v1.0.204 重锚 `beginTime=now`）、`LCOSNavigationBar`、`LCOSEdgeZone`、`LCOSDock`（v1.0.207 iOS 26+ 公开 `UIGlassEffect` `.regular`/`interactive=NO`，v1.0.208 改为 `.clear`/`interactive=NO` 并新增 `didMoveToWindow` 一次性 trait/effective/window 日志，iOS 15–25 保留高斯回退，本版不补 Dock 图标）、`LCOSAppIconView`（v1.0.202 私有 `tileView` 只装 `iconImageView`+`highlightView`；v1.0.204 回桌面真实图标跟飞：`iconBodyFrame` 读未变换的 `tile.bounds/center`，`tileView.clipsToBounds=NO`，`playHomeFollowWithAnimation:landingTime:` 挂 `lcos.home.icon.follow`，`nameLabel` 插到 `tileView` 之下、隐藏图标阴影，落地 `restoreFollowChromeIfNeeded`，`resetHomeAnimation` 升代并复原 `appModel.icon`；v1.0.205 启动跟飞 `playLaunchFollowWithAnimation:landingTime:` 挂 `lcos.launch.icon.follow`（独立代次，与回桌面跟飞互不清除）、`nameLabelFrameInView:`、局部文字阴影 `updateLocalTextShadowForLuma:screenRect:`；删除 `restoreHomeIconChrome`；v1.0.207 删除 attributed/NSShadow，改为 `nameLabel.layer` 黑柔边阴影（opacity 0.7、radius 2.0、offset (0,1)）并记录 `layer=`）、`LCOSFolder`、`LCOSGrid`（v1.0.204 `iconViewForAppModel:` 只找当前页；`playHomeFollowForAppModel:` 按代次临时 `bringSubviewToFront:` 并在总时长后恢复原 index；`resetHomeIconAnimations` 升代复位当前页全部图标；v1.0.205 `playLaunchFollowForAppModel:`/`launchFloatingIcon`/`launchZOrderGeneration`、`resetLaunchIconAnimations`、`resetHomeIconAnimationsPreservingLaunchFollow`、`wallpaperView`、`refreshLocalTextShadowsForAllPages`（v1.0.208 全页静止坐标一次预评估，删除旧当前页 `refreshLocalTextShadows` 与滚动结束补算））、`LCOSLayout`、`LCOSDesktopMount`、`LCOSHostingViewLift`、`LCOSWallpaper`、`LCOSLocalTextShadow`（v1.0.206 单一 `CGBitmapContext`、约 1/4 点等比例网格、壁纸本地坐标采样、sRGB→线性 LUT、image+视图尺寸缓存、网格/采样自检日志；v1.0.205 的 64×64 双 context 实现已替换；v1.0.207 起只做采样，文字阴影由 `LCOSAppIconView` 写到 `nameLabel.layer`；v1.0.208 起由 Grid 全页预评估驱动、翻页中不再补算）。
- `Gestures/LCOSGestureHandler`：旧壳保留；手势实际注册已移到 `LCOSCore+Gesture.m`（注释放明只是兼容入口）[代码事实·v1.0.196]。
- `Settings/`：`LCOSSettingsView`、`LCOSPersonalizationView`、`LCOSDeveloperSettingsView`、`LCOSLayoutSettingsView`、`LCOSSigningView`、`LCOSLogManager`、`LCOSUpdateManager`（+`Install`/`Network`/`Private`）。
- `docs/`：v1.0.196 建库，只含本文件、02、03、05 与 INDEX。

## 5 任务生命周期

- 任务由 `LCOSTaskRegistry` 登记：`registerTask:fromLCOS:`、`activateTask:fromLCOS:`、`recordTaskActivation:fromLCOS:`、`unregisterTask:`、`closeTask:`；记录含 `view/controller/fromLCOS/uuid/appModel`（`LCOSTaskRecord`）[代码事实·v1.0.196]。
- 启动来源 `fromLCOS` 决定返回目标：从 LCOS 桌面启动回桌面；从 LiveContainer 原生界面启动回原生界面 [契约；`Core/LCOSTaskRegistry`]。
- 进入/退出后台与回桌面都不解锁几何；几何只留 **task-exit / native-exit** 两个出口解锁（`unlockGeometryForTaskView:` / `unlockAllGeometry`）[契约·v1.0.169/170；代码事实·v1.0.196；`Core/LCOSVirtualWindowCoordinator.m` 约 891–920 行]。
- 启动流程从 `presentTask:` 开始：按来源决定是否播出场；完成全屏几何与安全区预落定；冷启动先起播卡（task 模型恒全屏/alpha=0），热启动直接给 task.layer 挂同一组 CA 动画（模型恒全屏 identity/alpha=1，交互关）；目标 scene 未激活的热启动先挂 task 首帧 hold、恢复时重锚时间轴再装正式组（v1.0.203）；落地只由当前 token 的 `finished=YES` 回调触发，冷启动需等首帧/几何/安全区就绪再揭盖，热启动动画完成即恢复交互；出场收尾分出口：`animation-complete` 自然落地、`fallback-4s`/`timeout-8s`/`background` 露出式兜底、`return-home`/`task-exit`/`superseded`/`switcher` abort 不露任务；出场中途起手手势先做交接（热启动采样 presentation 续算，冷启动已揭盖只清出场逻辑，未揭盖只置 pending）；4s/8s 超时保留（详见 02）；v1.0.208 起启动入口以 LCOS 状态机为主：刷新容器 UUID → 按 UUID/bundle 查运行任务 → 命中直接热激活并回填模型，宿主回调只负责首次创建容器的 UUID；15 秒兜底重读 plist 并按 bundle 复查，命中则热激活撤销提示，否则失败弹窗并独立还原桌面 [代码事实·v1.0.199/203/208；`Background/LCOSShellController.m`、`Core/LCOSLaunchCoordinator.m`、`Core/LCOSTaskRegistry.m`、`UI/LCOSLauncherView.m`]。
- `LCOSVirtualWindowCoordinator` 的 `appearanceZoomActive` 在出场缩放中阻止结构式几何/设置写入；v1.0.199 的清除入口：揭盖完成（`removeAppearanceCurtain`）、露出式兜底与 abort 收尾、手势交接（`gesture-handoff`）；首拍 presenter 通过 `appearanceLaunchPending` 让 `zooming=1` [代码事实·v1.0.199]。
- 关闭后台卡：`closeTask:` 后触发 task-exit 路径；上滑关闭不得播放宿主原生翻页动画 [契约；代码事实·v1.0.196]。

## 6 几何与常量

| 项 | 值 | 依据 |
|---|---|---|
| 客窗口/卡片基准 | 440×956；卡片及过渡期圆角为显示安全半径（v1.0.207 系统回报值 − 2，本机 60，回退 42），全屏终态圆角 0（v1.0.208 起客窗口 layer 与 scene settings 统一取 `expectedSceneCornerRadius`，由物理屏裁切）；归零跟随动画最后一段：冷启动揭盖前写 0、热启动剩余 0.12s、后台返回放大最后 0.12s（delay 0.18）、`edge-cancel` 回弹最后 0.12s（delay 0.08）、`edge-rejected` 与露出式兜底立即；归零回执后只读复核 scene settings | `[契约·v1.0.205/207/208]`；`UI/LCOSLaunchCurtain.h`、`Core/LCOSAppearanceBridge.h`、`Core/LCOSVirtualWindowCoordinator.m`、`Background/LCOSShellController+Edge.m` |
| 起播起点 | 图标宽 68.5pt，scale≈0.156，从图标中心起 | `[契约·v1.0.185]`；`UI/LCOSLaunchTimeline.h` |
| 最小卡片 | scale 0.25 ≈ 110×239 | `[代码事实·v1.0.196]`；`LCOSLaunchTimeline.m` |
| 启动时间轴 | 总 0.34s，首帧空档 0.05s，easeInOutCubic；卡/任务只挂一组 CAAnimationGroup（组与关键帧 `removedOnCompletion=YES`、`fillMode=Both`），模型直接到终点，alpha 0 起、到最小卡时=1 | `[契约·v1.0.186]`；`[代码事实·v1.0.199]`；`UI/LCOSLaunchTimeline.m`、`UI/LCOSLaunchCurtain.m`、`Core/LCOSLaunchCoordinator.m` |
| 回桌面时间轴 | 总 0.28s 落地 + 0.13s 图标回弹；任务卡片与真实桌面图标同步跟飞，落点 0.94 倍图标位（v1.0.203 的 settle 尾段已删） | `[契约·v1.0.204]`；`[代码事实·v1.0.204]`；`Background/LCOSShellController+Edge.m`、`UI/LCOSAppIconView.m` |
| 回桌面图标跟飞 | 真实桌面图标（非副本）在卡片下层跟飞：t=0 图标本体缩放到卡片当期中心/宽度；0–0.28s 96 段采样关键帧（补偿卡片 easeInOut 与桌面页 easeOut）使每帧视觉中心=卡片中心、视觉宽度=卡片宽度；t=0.28 到 0.94 倍图标位，0.28–0.41s 0.13s easeOut 回弹到 identity；卡片淡出起点=图标方块完整落入桌面可见区（2000 步扫描，容差 0.25pt，未满足取 0.98）；名称标签不缩放、飞行期间插到图标本体层下；目标图标临时提到最前并按代次恢复 z-order；（v1.0.205 起只用真实图标，无高清图分支） | `[契约·v1.0.204]`；`[代码事实·v1.0.204/205]`；`UI/LCOSAppIconView.m`、`UI/LCOSGrid.m`、`UI/LCOSLauncherView.m`、`Background/LCOSShellController+Edge.m` |
| 启动图标跟飞 | 真实桌面图标在卡片下层跟随启动卡片：每帧视觉中心=卡片中心、视觉宽度=卡片宽度（61 关键帧/60 段采样，补偿卡片 easeInOut 与页面 easeOut）；不缩小、不回弹、不飞回，卡片 alpha 到 1 即撤；热启动点击即起、pending 恢复重锚 `beginTime=now`；冷启动交接保留，跟飞期间隐藏 cover 快照层、失活恢复；独立 key `lcos.launch.icon.follow` 与代次，回桌面/后台/新出场复位 | `[契约·v1.0.205]`；`[代码事实·v1.0.205]`；`UI/LCOSAppIconView.m`、`UI/LCOSGrid.m`、`UI/LCOSLauncherView.m`、`Core/LCOSLaunchCoordinator.m`、`UI/LCOSLaunchCoverWindow.m` |
| 局部文字阴影 | v1.0.206 起壁纸按视图尺寸每约 4pt 一格绘入单一 sRGB `CGBitmapContext`（等宽高比、第 0 行为视觉顶部），LUT 转线性 luma 缓存；按标签屏幕矩形转换到壁纸本地坐标、外扩 2pt 取格平均；<0.30 不加阴影，≥0.30 给 `nameLabel.layer` 加黑色柔边阴影（v1.0.207：opacity 0.7、radius 2.0、offset (0,1)，`nameLabel` 始终普通 text，不写 attributed/NSShadow）；缓存键 image+视图尺寸，换壁纸失效并重建；v1.0.208 起翻页前按所有页标签静止坐标一次预评估（`refreshLocalTextShadowsForAllPages`：标签矩形按 `pageContainer` 缩放反变换回静止尺寸、去掉页索引与 `contentOffset`），应用重建/布局/换壁纸/窗口出现/页缩放回到 1.0 触发，翻页全程不再补算 | `[契约·v1.0.205]`；`[代码事实·v1.0.205/206/207/208]`；`UI/LCOSLocalTextShadow.m`、`UI/LCOSAppIconView.m`、`UI/LCOSGrid.m`、`UI/LCOSLauncherView.m` |
| 揭盖后淡出 | 0.12s easeOut；冷启动仅落地且首帧/几何/安全区就绪后启动 | `[契约·v1.0.186]`；`[代码事实·v1.0.198]`；`Background/LCOSShellController.m -revealAppearanceContentForTask:` |
| 桌面页缩放 | 0.93 | `[代码事实·v1.0.196]`；`Core/LCOSCore+Window.m:219` |
| 后台卡片缩放 | 0.681；1 号卡 80%，2–4 号 100%，无阴影 | `[契约]`；`Background/LCOSBackgroundView.m:15` |
| 桌面/后台高斯 | 26pt 纯高斯，全应用只此一层、无压暗 | `[代码事实·v1.0.183；v1.0.195 复核]`；`UI/LCOSLauncherView.m` `kLCOSDesktopBlurRadius = 26.0` |
| 覆盖层高斯 | 26pt（`kLCOSCoverBlurRadius`） | `[代码事实·v1.0.196]`；`UI/LCOSLaunchCoverWindow.m:14` |
| 全屏安全区 | 唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:` | `[契约·v1.0.188]`；`Core/LCOSVirtualWindowCoordinator.m` |
| 边缘热区 | 宽 `MAX(32, width*0.07)`、高 150、额外上下 88 命中扩展（zone 高 238） | `[代码事实·v1.0.196]`；`Core/LCOSCore+Edge.m:226-238` |
| 导航条 | 23×150；空闲 alpha 0 | `[契约]`；`Core/LCOSCore+Edge.m:234-236` |
| 保活铺底 | 32×150 纯黑 alpha 0.004 | `[代码事实·v1.0.137]`；`Core/LCOSCore+Edge.m:255` |
| 后台滑入门槛 | 松手按缩放档位判定：band=(1-卡缩放)*0.5，appliedScale > 1-band 回应用，appliedScale < 卡缩放-band 回桌面，其余进后台；快滑 `travel > 24 && velocity < -120` 回桌面；全模糊距离为屏宽 10.5%（440 宽约 46pt）；热启动出场中途起手按 `p=p0+travel/距离` 续算且缩放不超过采样值 S0 | `[代码事实·v1.0.199]`；`Background/LCOSShellController+Edge.m` |
| 后台右滑回桌面 | 右缘左滑（翻译量）≥40pt | `[代码事实·v1.0.133]`；`LCOSShellController+Edge.m:258` |
| 手势门槛 | 三指长按 1.0s 进设置；Dock 单指上滑 > 屏高 0.18；桌面三指下滑 > 屏高 0.18 | `[契约]`；`Core/LCOSCore+Gesture.m:120,149` 等 |
| 触摸门禁心跳 | 宿主每 0.5s 发 Darwin 心跳；客进程 2s 收不到自动解除 | `[代码事实·v1.0.153]`；`Core/LCOSCore+Window.m` 约 294–380、607–640 行 |
| 启动探针 | 双口径：主队列 8ms 心跳 + CADisplayLink 心跳；两者同时断 >20ms 才记 `main stall`，否则 `heartbeat starved (display link alive)`；事务上限 10s 自动 End | `[代码事实·v1.0.198]`；`Core/LCOSLaunchProbe.m` |
| 出场兜底 | 出口分类：`animation-complete`（热露出/冷 hold 后首帧就绪揭盖）、`fallback-4s`/`timeout-8s`/`background` 露出式兜底（写规范全屏 alpha=1/交互开并撤卡）、`return-home`/`task-exit`/`superseded`/`switcher` abort（不写任务几何/alpha/可见性；`showBackground` 在冷未揭盖时 abort 后 returnHome）；首帧 2s 只告警、5s 标记 ready；`finished=NO` 只记日志丢弃交 4s 兜底，不再续接关键帧 | `[代码事实·v1.0.199]`；`Background/LCOSShellController.m`、`Core/LCOSLaunchCoordinator.m` |
| 出场只读探针 | display link 每帧采样，值变化即打；间隔 >40ms 即使值不变也打；每 250ms 心跳；每行带 cover/edge/task 的 scene/activationState/hidden；无动画标 `(model)`，有动画读 presentationLayer 并带 key/beginTime/duration | `[代码事实·v1.0.198]`；`Background/LCOSShellController.m -sampleAppearanceFinishProbe` |
| 几何漂移探针 | 客进程圆角戳须晚于本客进程启动；等宿主新首帧戳晚于本次圆角写入后取 key window bounds/insets 基准，再在 0.05/0.20/0.40/0.80/1.50s 采样；v1.0.208 起全屏归零回执后由 `confirmFullscreenSceneCornerRadiusForTaskView:reason:` 只读复核 scene settings，仅不一致补写一次并记 `fullscreen corner confirm` | `[代码事实·v1.0.198/208]`；`Core/LCOSAppearanceBridge.m`、`Core/LCOSVirtualWindowCoordinator.m` |
| 导航条淡入 | 单条 CABasicAnimation layer opacity 0→0.85，0.18s easeOut；窗口未上屏/scene 非前台时记 hold、模型 alpha=0、监听 `UISceneDidActivateNotification`，就绪后补起 | `[契约]`；`[代码事实·v1.0.198]`；`Core/LCOSCore+Edge.m -fadeInEdgeBarThenHold:` |

## 7 数据、日志、设置、更新

- **用户数据目录**：`LCOSDataRootDirectory()`；`LCOSDataFile(component)` 解析子路径，拒绝 `..`。旧数据迁移失败写 `LCOSDataRootErrorDescription()` [代码事实·v1.0.196；`Core/LCOSDataStore.m`]。
- **共享状态目录**：`LCOSSharedStateRootDirectory()`；`LCOSSharedStateFile(component)` 读写宿主↔客进程文件 [代码事实·v1.0.196]。
- **共享 plist**（`Core/LCOSDataStore.h`）：`LCOSDesktop.plist`（visible）；`LCOSLaunchRequest.plist`；`LCOSHostReturn.plist`；`LCOSGuestSession.plist`（`mode=standard`，标准模式客会话标记）；对应 API `LCOSReadDesktopVisible/LCOSSaveDesktopVisible`、`LCOSRecord/Consume/ClearLaunchRequest`、`LCOSRecord/Consume/ClearHostReturnRequest`、`LCOSMark/Has/ClearStandardGuestSession` [代码事实·v1.0.196]。
- **首帧/圆角文件**：`Core/LCOSAppearanceBridge.m` 的 `LCOSAppearanceFirstFramePath()` 与 `LCOSAppearanceCornerPath()` 位于共享状态区；首帧文件只有一行 `首帧时间戳 + 安全区`；圆角文件格式 `<target> <radius> <stamp> [duration delay curve]`（v1.0.208 扩为 6 列，旧 3 列兼容）；v1.0.204 增圆角回执 `appearance.cornerack`，格式 `<target> <radius> <stamp> <now>`；v1.0.208 起归零回执后只读复核客 scene settings [代码事实·v1.0.198/204/208]。
- **日志**：`Settings/LCOSLogManager` 单例；runtime 日志写到共享状态 `logs/runtime.json`，带轮转文件与文件锁；读取单文件 >262144 bytes 视为不可用；`moveLogsToVisibleDirectory:` 移到 `Documents/LCOS/logs` 并继续在共享位置记；`forceLog:`、`clearLogs`、`exportLogsAsJSON` [代码事实·v1.0.196；`Settings/LCOSLogManager.h/.m`]。
- **设置**：标题“LCOS 设置”；section“桌面”（个性化桌面）与“功能与维护”（开发者功能、检查更新、导出日志）；更新状态显示当前版本与最新/发现新版；忽略版本可用“恢复检查”清除 [代码事实·v1.0.196；`Settings/LCOSSettingsView.m` 约 70–170 行]。
- **更新**：`LCOSUpdateManager` 查 `LTYOS/LCOS` GitHub latest release（官方线路失败有网络容错线路）；`LCOSIgnoredReleaseVersion` 存忽略版本；安装目标为宿主 `Documents/Tweaks`，下载暂存 `.LCOS.dylib.download`；签名调用 `signFilesWithZSignWithURLs:completionHandler:`；更新前备份到 `Documents/LCOS/Backups/LCOS-<版本>.dylib`，只保留当前这一份，替换失败自动恢复 [代码事实·v1.0.196；`Settings/LCOSUpdateManager*.m`]。

## 8 启动熔断与恢复

- 位置 `Core/LCOSCore.m`；`boot.state` = `<版本> <连续失败次数>`，`boot.step` = 启动步号（1 overlay / 2 桌面 / 3 等启动窗口结束）；两者走 `LCOSSharedStateFile` [代码事实·v1.0.178；v1.0.196 复核]。
- 首次构建时 `LCOSBootFuseCheck` 读版本：版本变了失败计数重新开始；连续两次失败未到初始化/桌面挂载完成，则 `LCOSBootInert=YES`，本进程完全惰性（不建 overlay/桌面/钩子）[代码事实·v1.0.196]。
- 启动审计：下次启动先写 previous boot died at step=N；`LCOSBootStepFinish` 清零失败计数并删除步号 [代码事实·v1.0.196]。
- 完成条件：桌面真的上屏（`mountDesktopInHostWindow` 成功）立即 finish；没等到则 3 秒兜底 finish [代码事实·v1.0.196；`Core/LCOSCore+Lifecycle.m`]。
- 跳闸当轮会把次数写回 0，不会永久锁死；恢复方式是修好启动路径并正常走到 finish/3 秒兜底 [代码事实·v1.0.196]。
