# LCOS v1.0.209

主题：**统一全屏圆角时序：冷启动、热启动、卡片返回应用、边缘手势取消回全屏四路一致——缩放/回弹全过程圆角保持显示安全半径不变，全屏落定那一拍直接写 0，不再做圆角动画；修 `fullscreen corner confirm` 写完同拍读回旧值导致 6/6 误报；删除全部圆角动画与 6 列协议死代码；修 scene settings 复核延后读回并记录实际值。**

## 1. 根因与需求

- **真机反馈（v1.0.208）**
  - 无容器数据应用启动点击不穿透，日志核实正常；局部文字阴影正常；Dock 正常。
  - 冷启动全屏后圆角约 0.5 秒延迟才变方。
  - 热启动和应用缩放返回能肉眼看到圆角在变化，没有全屏后再变弧度 0。
  - **主人明确要求**：冷/热启动全屏、卡片返回应用全屏一致——缩放过程不改变圆角，全屏后立马变 0。
- **主根因（四路各写各的圆角时序）**
  - 冷启动（`UI/LCOSLaunchCurtain.m:49-50`、`Background/LCOSShellController.m -revealAppearanceContentForTask:` / `-finishAppearanceZoomWithReason:`）：卡片缩放全程常驻 60，但归零只在揭盖前做；揭盖要等 `appearanceLanded && appearanceContentReady`，即客进程首帧。真机日志 i短剧冷启动卡片落地 `t=1707087.165`，客首帧 `t=1707087.378`，reveal `t=1707087.392` 才写 0，`cover destroyed` `t=1707087.538`；**从卡片满屏到变合约 0.37 秒**。
  - 热启动（`Background/LCOSShellController.m:662-671`、`Core/LCOSAppearanceBridge.m:385-456`）：缩放最后 0.12 秒请求客圆角 `duration=0.12 delay=remaining-0.12`，客侧用 `CABasicAnimation` 从 60 动画到 0；真机 i短剧 `t=1707089.817` 起动画、`t≈1707090.098` 到 0，缩放中可见圆角变化。
  - 卡片返回应用（`Background/LCOSShellController.m:1522-1525`、`Background/LCOSBackgroundView.m:1438`）：0.30 秒放大最后 0.12 秒动画客圆角 60→0；同时宿主任务层 `task.layer.cornerRadius` 在整段 0.30 秒内被动画到 0。
  - 边缘手势取消回全屏（`Background/LCOSShellController+Edge.m:764-770`）：0.20 秒回弹最后 0.12 秒动画客圆角，动画块里还写 `activeTask.layer.cornerRadius = 0`；完成后才立即写 0。
- **日志异常：`fullscreen corner confirm` 6/6 失败**
  - 位置：`Core/LCOSVirtualWindowCoordinator.m -confirmFullscreenSceneCornerRadiusForTaskView:reason:`。v1.0.208 在归零回执后同拍读 `fbScene.settings`，此时 `updateSettingsWithBlock:` 尚未提交，读到旧值；两份真机日志里 `fullscreen-hot`/`fullscreen-reveal` 共 6 次全部 `match=0 rewrite=1 fixed=0`，只有 `edge-cancel` 两次因 275ms 前 `fbscene-update` 已提交而 `match=1`。复核既不能证明 scene settings 已为 0，又每次多补写一次。
- **日志其他问题：客进程晚加载重走旧 delay**
  - 无容器数据首启（文析助手、怪兽聚合）客进程晚加载，宿主 `1707050.586`/`1707070.052` 写 `duration=0.120 delay=0.267/0.265`，客进程 `1707050.847`/`1707070.184` 收到后仍按整段 delay 起动画，随后被 `applyEarlyIfPossible` 立即写 0 覆盖（`t=1707050.883`/`1707070.251`）。依赖后一次覆盖，属同一圆角时序隐患。
- **日志核实正常项**
  - 无容器数据应用首启（文析助手 03:48:08、怪兽聚合 03:48:27）：只有一次 `app tapped`、一次 `LCOS Launch: request ... host remains launch owner`、一次 `deep link accepted=1`、一次宿主回调 `match=1`；启动后到用户主动边缘手势前无第二次 `icon tap`/`HIT`，无点击穿透。
  - 阴影：`TextShadow: grid built ... grid=110x239` 一次评估，54 个图标 `local shadow ... layer=0.70/0.00`，翻页后无新补算行。
  - Dock：`material=system-glass style=clear interactive=0 radius=34.0 trait=2 effective=2`，随后 `glass env style=clear trait=2 effective=2 window=1`。
  - 除 `fullscreen corner confirm` 外无 error、timeout、`animation-skipped`、`guest corner ack timeout`。

## 2. 改动清单

- **统一圆角契约**：缩放/过渡/回弹期间圆角保持显示安全半径 `LCOSDisplayCornerRadius()`（本机 60、回退 42）不变；全屏落定那一拍直接写 0，不做圆角动画。
- `Background/LCOSShellController.m`：
  - `-revealAppearanceContentForTask:` 删除 `fullscreen-reveal` 圆角请求与 `lcos.revealCorner` 的 `CABasicAnimation`，揭盖只保留 0.12s alpha 淡出。
  - `-finishAppearanceZoomWithReason:` 自然落地：热启动在第一拍（任何清理之前）请求客圆角 0（`fullscreen-hot`，timeout 0.04）；冷启动在 `disableActions` 事务内把 `curtain.layer.cornerRadius` 直接写 0，提交后请求客圆角 0（`fullscreen-cold`，timeout 0.04）。
  - `-startHotAppearanceIfSceneReadyForTask:` 删除放大最后 0.12s 的归零请求；缩放全程保持起播写下的安全半径。
  - `showBackground` 新增 `self.switcher.onTaskReachedFullscreen`：在卡片放大完成的 completion 里、`restoreTaskGeometry` 撤卡片遮罩之前请求客圆角 0（`switcher-return`，timeout 0.04）；`onTaskPresented` 不再写圆角，`onTaskWillPresent` 只保留 `switcher-present` 写 60。
  - 所有 `requestGuestCornerRadius` 调用去掉 `duration/delay/curve` 参数；`-requestGuestCornerRadius:forTask:reason:timeout:` 改为瞬时写值并等回执。
- `Background/LCOSShellController+Edge.m`：`finishTransitionHome:NO` 删除回弹前最后 0.12s 归零请求与动画块里的 `activeTask.layer.cornerRadius = 0`；回弹期间圆角保持 60；回弹完成回调第一行请求客圆角 0（`edge-cancel`，timeout 0.04），再 `cancelTransition`/条提示。其余调用点同步去掉动画参数。
- `Background/LCOSBackgroundView.h/.m`：新增 `onTaskReachedFullscreen` 完成点回调（在 `restoreTaskGeometry` 之前触发）；删除 0.30s 返回动画里的 `task.layer.cornerRadius = 0`，缩放期间卡片圆角半径保持不变，结束由 `restoreTaskGeometry` 归零/撤 `masksToBounds`。
- `UI/LCOSLaunchCurtain.m`：更新圆角注释（缩放期保持安全半径，落地由 Shell 写 0）；代码保持缩放期常驻 60。
- `Core/LCOSAppearanceBridge.h/.m`：
  - `LCOSHostSetGuestCornerRadius(radius, guest)` 收为两参数；共享文件回到 3 列 `<target> <radius> <stamp>`；客进程 `applyRadius:` 只做瞬时落值（去掉 `CABasicAnimation` 分支、动画参数与日志字段）并写回执。
  - 删除 `LCOSCornerAnimationCurve`、`LCOSCornerCurveName`、`LCOSCornerCurveFromName`、`LCOSCornerTimingFunctionName`、`applyRadius:duration:delay:curve:animated:` 声明与实现、`lcos.cornerRadius` 动画键、6 列解析。
- `Core/LCOSLaunchCoordinator.h/.m`：删除已无调用的 `+hotLaunchAnimationRemainingDuration`。
- `Core/LCOSVirtualWindowCoordinator.h/.m`：
  - `-confirmFullscreenSceneCornerRadiusForTaskView:reason:` 改为延后 0.05s 读 `fbScene.settings`，新增 `LCOSGuestSettingsCornerValueString` 记录 `current/expected`；一致记 `match=1`；不一致才补写一次并记 `match=0 rewrite=1 ... verify=+50ms`，再延后 0.05s 复读记 `fixed=1|0`；等待期间 `expectedSceneCornerRadius` 变了记 `skipped=expected-radius-changed` 并放弃。
  - 直接调用 `LCOSHostSetGuestCornerRadius` 的 `taskDidExit:` / `leaveLCOSForeground` 同步改为两参数。
- `UI/LCOSLauncherView.m`：点击预写圆角改为两参数调用。
- `RELEASE_VERSION`：`1.0.208` → `1.0.209`；`RELEASE_NOTES.md` 整文件替换为本正文。
- **文档同步**：`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。
- 共 13 个源码文件修改，无文件新增/删除；另有 `RELEASE_VERSION`、`RELEASE_NOTES.md` 与 `docs/` 同步。

### 删除清单

- 删除 `Core/LCOSAppearanceBridge.h/.m` 的 `LCOSCornerAnimationCurve`、`LCOSCornerCurveName`、`LCOSCornerCurveFromName`、`LCOSCornerTimingFunctionName`、`applyRadius:duration:delay:curve:animated:`、客侧 `CABasicAnimation` 圆角动画分支与 `lcos.cornerRadius` 动画键、共享文件 4–6 列解析。
- 删除 `Core/LCOSLaunchCoordinator.h/.m` 的 `+hotLaunchAnimationRemainingDuration`。
- 删除 `Background/LCOSShellController` 的 `fullscreen-reveal` 归零请求、`lcos.revealCorner` 动画、热启动最后 0.12s 归零请求、`switcher-return` 动画归零请求，以及 `requestGuestCornerRadius` 的 `duration/delay/curve` 参数。
- 删除 `Background/LCOSShellController+Edge.m` 的 `edge-cancel` 回弹前 0.12s 归零请求与动画块中的 `activeTask.layer.cornerRadius = 0`。
- 删除 `Background/LCOSBackgroundView.m` 卡片返回动画里的 `task.layer.cornerRadius = 0`。
- 更新失效注释：`UI/LCOSLaunchCurtain.m` 圆角注释、`Core/LCOSShellController.m` 收尾注释、`Core/LCOSShellController+Private.h` 圆角方法注释、`Core/LCOSVirtualWindowCoordinator.h` 复核说明、`Core/LCOSAppearanceBridge.h` 圆角接口说明。
- 无只写不读变量、死分支、无调用声明残留；无整文件删除。

### 未改项

- `LCOSDisplayCornerRadius()` 的 −2pt 余量（本机 60/回退 42）与安全区 `{62,0,34,0}`。
- 启动时间轴 0.34s、图标跟飞、冷/热启动动画、揭盖 0.12s 淡出与等客首帧门禁（首帧晚到时看到的是方形全屏卡等待，不再等圆角）。
- 卡片返回应用 0.30s、edge-cancel 0.20s 回弹时长；宿主任务层仍 `masksToBounds=NO`。
- 文字阴影、Dock、启动状态机、导航手势、宿主 LiveContainer 源码不改。

## 3. 判据日志

- **圆角写入/回执**：`LCOS Appearance: host set guest corner radius=60.0|0.0 guest=... stamp=... t=...`（3 列，无 duration/delay/curve）、`guest window corner radius=... windows=... bounds=... insets=... elapsed=...ms t=...`、`guest corner ack radius=... target=... stamp=... windows=1`。
- **落定/完成点**：
  - 冷启动：`appearance finish reason=animation-complete cold=1 ...` 前有 `host set guest corner radius=0.0 ...` 与 `host corner ack reason=fullscreen-cold ...`；随后 `appearance reveal seam` 只对应 alpha 淡出，不再出现圆角请求。
  - 热启动：`launch animation landed ... cold=0` 后第一拍 `host set guest corner radius=0.0 ...` 与 `host corner ack reason=fullscreen-hot ...`。
  - 卡片返回应用：`onTaskReachedFullscreen` 在 `restoreTaskGeometry` 之前写 `switcher-return` 的 0（`host corner ack reason=switcher-return`）。
  - edge-cancel：`edge cancel return to app ...` 后完成第一拍写 `edge-cancel` 的 0（`host corner ack reason=edge-cancel`）。
- **复核**：`LCOS Window: fullscreen corner confirm reason=... radius=0.0 match=1 current=0.0 expected=0.0`；需补写时 `match=0 rewrite=1 current=... expected=0.0 verify=+50ms`，随后 `fixed=1|0`；期间期望值变化见 `skipped=expected-radius-changed`。不再出现 `match=0 rewrite=1 fixed=0` 的 6/6 现象（目标）。
- **不再出现**：`duration=0.12` 圆角行、`lcos.revealCorner`、`duration/delay/curve`、`switcher-return` 动画收角。
- **不回归**：无容器数据应用启动仍单次启动、无穿透；阴影/Dock 日志同 v1.0.208；无 error/timeout/`animation-skipped`。

## 4. 真机验收点（`[待真机验证]`）

1. **冷启动**：对已有容器数据的应用（如 i短剧）做冷启动，录屏 60fps：卡片放大全程圆角随卡片整体缩放、无额外圆角动画；卡片满屏那一帧即变方（不再有约 0.37s 的圆角停留），随后方形黑卡等待客首帧再揭盖淡出。
2. **热启动**：从图标热启动，缩放期间圆角恒定，全屏落定后 1 帧内变方；不再出现最后 0.12s 的圆角动画。
3. **卡片返回应用**：进后台/切后台页后点卡片回应用，放大期间圆角恒定，全屏完成帧即方形。
4. **边缘手势取消回全屏**：应用内横滑成卡片后松手回应用，回弹期间圆角恒定，回弹完成帧即方形。
5. **其余**：无容器数据首启仍正常不穿透；阴影、Dock 不回归；冷/热启动、图标跟飞、无新 ips；`fullscreen corner confirm ... match=1 current=0.0 expected=0.0`。

## 5. 不改项与已知边界

- 本版只改圆角时序、落定写 0 与 scene settings 复核，不改客进程冷启动速度：即使圆角延迟消除，冷启动黑卡仍会等客首帧（i短剧日志落地到首帧约 0.21s、到揭盖完成约 0.37s）；若主人感知的“0.5 秒”主要是指黑卡等待，那属于另一问题域，需要另开版本处理。
- 不给卡片返回应用增加宿主层裁切新路径：客应用画面只在客窗口层可靠裁切；落定写 0 仍走客进程回执，实测等待 2–3ms，正常在 1 帧内。
- 延后复核依赖 `fbScene.settings` 在 0.05s 内提交；静态检查无法在本地编译，编译由 PR Checks 与 main push Actions 验证。
- 以上真机效果与日志判据均以主人真机复测为准，发布后回填 `docs/05-history.md`。
