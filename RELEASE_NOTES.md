# LCOS v1.0.192

主题：**冷启动交接按呈现层反算并重设显示链接时间基准；Dock 抑制改用三态可见性与多入口 hook，不再反射 Swift hostingController。** 本版只修 handoff 时间基准和 Dock 抑制，不切换 `LCMultitaskMode`，也不完整复刻第三方插件。

## 1. 冷启动交接重设时间基准（消除“缩放过程中又缩放一次”）
- 根因：`UI/LCOSLaunchCurtain.m -handOverFromAnimationWithScale:center:` 已把 presentation 的
  scale/position 写回模型，但 `Background/LCOSShellController.m -appearanceTick:` 的 handoff
  分支没有重设 `appearanceStartTime`。下一帧仍按点击时的旧墙钟算 elapsed，模型进度会跨过
  交接后的 gap 突然前跳（旧日志 `handoff gap` 24–41ms，`cur.anim=2→0`），屏幕上就是缩放
  过程中又缩放一次。
- 方案：
  - `UI/LCOSLaunchTimeline.{h,m}` 新增 `LCOSLaunchTimelineElapsedForProgress()`，作为
    `LCOSLaunchTimelineProgressForElapsed()` 的反函数（两条 easeInOutCubic 分支分别解出
    `t = cbrt(e/4)` 与 `t = 1 - cbrt(2(1-e))/2`）。
  - `Background/LCOSShellController.m -appearanceTick:` handoff 时以呈现层 scale 反算
    `baselineE`，再反算 `presentedElapsed`，写回 `appearanceStartTime = now - presentedElapsed`
    和 `appearanceElapsed`；后续帧从屏幕真正走到的那一格继续，不再沿旧墙钟追上/越过呈现进度。
  - 等待首帧的短版兜底按 `kFastDuration / LCOSLaunchTimelineTotalDuration` 换算反算时间。
  - `appearance handoff` 日志新增 `rebased=1 presentedElapsed=..ms elapsed=..ms`；`d` 仍表示
    CA 呈现值与模型目标值之差，`>0.005` 仍打 `handoff mismatch`。
- 覆盖：从 LCOS 桌面启动（点击卡）时的冷/热启动；首帧接管后只保留一条时间轴。

## 2. Dock 抑制：三态可见性、窗口遍历与多入口 hook
- 根因：
  - LiveContainer 的 `MultitaskDockManager.isVisible` / `isDockHidden` 是 `@Published` Swift
    属性，没有 `@objc`，旧实现用 `respondsToSelector` 查询恒为 0，`isHostDockVisible`
    永远返回 NO，日志里 `isVisible.sel=0 isDockHidden.sel=0`。
  - 旧实现反射 `MultitaskDockManager.hostingController` ivar，实机上取不到，`dock.v=nil`；
    旧 `isHostDockViewOffscreen` 对 nil 返回 YES，`hideHostDockImmediately` 把“没拿到视图”
    误报成“已隐藏”，于是不再重试。
  - 旧实现只 hook `showDock` / `hideDock`，漏掉 `showDockFromHidden`、
    `toggleDockVisibility`、`toggleDockCollapse`、`hideDockToSide`。
  - `DecoratedAppSceneViewController -initWindowName...` 的顺序是 `setupDecoratedView` →
    `addRunningApp:`（内部异步 `showDock`）。旧 `LCOSSetupDecoratedView` 先调 orig 再 apply，
    没有在 `setupDecoratedView` 之前立抑制旗标，原生列表冷启动存在 Dock 显示空窗。
  - `MultitaskDockView.keyWindow` 取
    `(UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first`，
    不一定是 `isKeyWindow`；LCOS 桌面活跃时 overlay 也可能拿到 key。只查当前 keyWindow
    会漏掉 Dock 实际所在的宿主窗口。
- 方案：
  - `Core/LCOSVirtualWindowCoordinator.m` 新增三态 `LCOSHostDockVisibility`
    （Unknown/Hidden/Visible）与 `hostDockVisibilityState` / `hostDockVisibilityName`；
    `isHostDockVisible` 只在三态为 Visible 时为 YES，`isHostDockViewOffscreen` 不再把 nil
    当已隐藏。
  - 删除 `hostingControllerOfDockManager` 反射与 `launchChromeSuppressed` 第二旗标；
    改为在已连接场景的所有 `UIWindowScene.windows` 直接子视图中，按“紧凑、贴左右边缘、
    类名含 HostingView/Dock 或 responder 链含 HostingController/Dock”识别 Dock 视图，
    用 weak 缓存并给它的 `didMoveToSuperview` 挂 hook。
  - 必需 hook `showDock`、`hideDock`；可选 hook `showDockFromHidden`、
    `toggleDockVisibility`、`toggleDockCollapse`、`hideDockToSide`，按
    `present/ok/absent/invalid` 记录结果；显示入口统一走 `LCOSHandleDockShowEntry`，
    抑制期间直接挡掉，不再先播宿主入场弹簧再藏回去。
  - `LCOSSetupDecoratedView` 在 orig 之前设置 `chromeSuppressed=YES`；`LCOSHideDock` /
    `LCOSHideDockToSide` 先捕获视图再走原实现并复检；`hideHostDockImmediately` 先捕获、
    再调 `hideDock`、再 forceHide，只有确认视图 hidden 或三态为 Hidden 才返回 YES。
  - `dockManagerStateString` 删除 `isVisible` / `isDockHidden` 假 selector 字段，
    改为 `dock.state=visible|hidden|unknown`；`dockProbeStateString` 不再重复追加 `dock.v`。
  - `activateTask:` 删除紧跟的第二次重复 `setHostChromeSuppressed:YES`；0.35s 复查在
    已离开前台时直接返回，避免把退场后的抑制重新立起来。

## 3. 删除与合并
- 删除 `LCOSVirtualWindowCoordinator` 的 `hostingControllerOfDockManager` 反射及全部
  ivar 探测代码；Dock 视图改由窗口直接子视图扫描获得。
- 删除 `launchChromeSuppressed` 重复旗标，抑制状态只保留 `chromeSuppressed` +
  `LCOSForeground` 合成。
- 删除 `dockManagerStateString` 中 `isVisible.sel/isVisible/isDockHidden.sel/isDockHidden`
  假 selector 判据与日志字段；删除 `dockProbeStateString` 重复的 `dock.v` 追加。
- 删除 `.h` 中旧的“按绝对锚/同一面墙钟”时间基准注释，统一改为 handoff 后按
  presentation 反算 elapsed 重设。
- 删除 `activateTask:` 中重复的 `setHostChromeSuppressed:YES` 调用；删除 0.35s 复查里
  恒为 0 的 `changed` 旧算法，改为比较调用前后 `chromeSuppressed`。
- 删除 `captureHostDockViewIfNeededWithTag:` 的未使用 tag 参数，合并为
  `captureHostDockViewIfNeeded`。
- 旧实现中“`setupDecoratedView` 先 orig 再 apply”的 Dock 空窗顺序一并移除。

## 4. 判据日志
- 交接：`appearance handoff gap=.. ca=.. model=.. d=.. fromPresentation=1 rebased=1
  presentedElapsed=..ms elapsed=..ms t=..`；`rebased=1` 且 `handoff mismatch` 消失。
- Dock hook：`LCOS Window: host Dock hooks installed=showDock,hideDock,... absent=.. invalid=..`；
  必需项缺失时打 `host Dock hooks unavailable show.present=.. show.ok=.. hide.present=.. hide.ok=..`。
- Dock 视图：`LCOS Window: dock view captured class=.. frame=.. hidden=.. alpha=.. t=..`、
  `dock view captured tag=..`、`dock view superview hook installed class=..`。
- Dock 可见性：日志统一带 `dock.manager=.. dock.state=visible|hidden|unknown dock.v=..`
  `isCollapsed.sel=.. isCollapsed=.. dock.v.h=.. dock.v.a=.. dock.v.pa=.. dock.v.win=.. dock.v.anims=..`；
  不应再出现 `isVisible.sel=0 isDockHidden.sel=0`。
- 启动前隐藏：`LCOS Launch: host dock before creation hidden=.. absent=.. state=..
  visible=.. offscreen=.. dockView=.. t=.. ...`；视图确实不存在时 `absent=1`，
  不得再把 `dock.v.h=-1` 当作 hidden。
- 复查：`LCOS Window: chrome re-asserted after 0.35s dockVisible=.. changed=.. t=..`，
  离开 LCOS 前台后不应再出现把 `chromeSuppressed` 重新置 YES 的复查。

## 5. 待真机验证（本版未在真机验证）
- 冷启动：每个应用录屏至少 2 次，缩放全程只有一段连续放大；不出现“放大途中再缩一次/
  拉回再放大”。对照 `appearance handoff` 日志：`fromPresentation=1`、`rebased=1`，
  `d` 在容差内，无 `handoff mismatch`；下一帧 `elapsed` 只比 `presentedElapsed` 多一个
  帧间隔，不再出现按旧墙钟跳一段。
- Dock：从 LCOS 桌面和 LiveContainer 原生列表各冷启动首个应用，应用内不出现悬浮 Dock
  图标或窗口条；日志应看到 `host Dock hooks installed` 包含实际存在的入口，
  `dock view captured` / `dock view force hidden`，且无反复 `hideDock called`。
  返回原生界面后 Dock 恢复显示（若无其他抑制条件），可正常点击和切换应用。
- 导航条：应用内右缘导航条手势正常，与 Dock 抑制后不冲突；回到原生界面后原生列表
  功能正常。
- 本版未处理（日志里仍存在，需后续版本单独排查）：客场景首次 settings 仍先出现
  `{31,0,3,0}` 再纠正到 `{62,0,34,0}`；个别应用（抖音）首次启动约 2s 无首帧触发
  `appearance content timeout`；后台删除任务后出现 `host set guest corner radius=0.0`。
