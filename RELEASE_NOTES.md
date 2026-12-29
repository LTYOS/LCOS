# LCOS v1.0.210

主题：**无容器数据应用首次打开恢复完整缩放动画（所有未运行点击都走冷启动卡）；新建任务 `fullscreen corner confirm` 改用当前 presenter 的 FBScene 直接更新并补登记 guest scene；冷启动落地不再白等 40ms 客回执；按主人确认的 B 方案，过渡/卡片安全圆角改用设备默认圆角（本机 62、回退 44），全屏落定仍瞬间 0。**

## 1. 根因与需求

- **无容器数据应用首开没有缩放动画**
  - 真机日志：无容器数据应用首次打开（Porthole 08:42:32、黄果短剧 08:42:54、百度网盘 08:42:57）均为 `cachedUUID=none`、`running=0`、`host remains launch owner`。
  - 根因（`UI/LCOSLauncherView.m:133`）：视觉准备条件为 `(cachedUUID.length > 0 || running)`，对无容器数据首开为 false，跳过 `prepareLaunchCurtainForModel:` / `kickoffLaunchVisuals` / `noteLaunchTapForModel:`，不建冷启动卡也不记时间轴 anchor。
  - `Background/LCOSShellController.m:374` 的 `BOOL cold = tapCurtain != nil` 因此为 false，`presentTask:` 按热启动走 `startHotAppearanceIfSceneReadyForTask:`，由 `Core/LCOSLaunchCoordinator.m:1403-1416` 在 `task.layer` 上挂 0.34s 缩放动画；但这张新任务视图还没有客首帧（`task appearance deferred until ready` / `appearance blocked host presenter rebuild`），动画实际播在空任务层上。
  - 真机时间线：Porthole 动画 begin `1724714.668`、landing `1724715.011`，客首帧 `1724715.034`（落地后 23ms）；黄果短剧首帧 `1724736.807`，动画已进行 230/340ms；百度网盘 landing `1724739.826`，首帧 `1724741.441`（晚 1.615s）。用户只看到应用直接全屏出现，没有缩放。
  - 需求：无容器数据应用首次打开也必须走与普通冷启动一致的图标→启动卡→等客首帧→揭盖淡出动画。
- **新建任务 `fullscreen corner confirm` 仍失败（日志其他问题）**
  - 真机旧日志 4 次新建/首建任务启动全部 `match=0 rewrite=1 current=62.0 expected=0.0 verify=+50ms` → `match=0 rewrite=1 fixed=0 current=62.0 expected=0.0`；新日志已运行任务 i短剧热启动为 `match=1 current=0.0 expected=0.0`。
  - 主人在 v1.0.209 真机确认圆角视觉正常。已证实新建任务伴随 `LCOS Window: appearance blocked host presenter rebuild`，`radius-confirm` 写 0 被调用但读回仍 62；［推测］新建任务在 `setUpAppPresenter` 重建 presenter/scene 后未重新登记到 `pinnedGuestScenes`，且 `confirm` 通过 `orig_appSceneUpdateSettings` 补写没有落到当前 presenter 的 FBScene，或 `fbScene.settings` 快照未刷新。
- **首建任务落地时客进程尚未启动，白等 40ms**
  - 百度网盘 landing `1724739.826` 时 guest 还没 `+load`（`1724740.322`），落地 `requestGuestCornerRadius:0 timeout:0.04` 产生 `host corner ack timeout reason=fullscreen-hot timeout=40ms polls=19` 并阻塞主线程约 40ms。
- **B 方案：过渡圆角改用设备默认值**
  - 主人确认：把 `LCOSDisplayCornerRadius()` 的 −2pt 安全余量去掉，过渡/卡片直接用设备默认圆角（系统 `_displayCornerRadius`，本机 62、回退 44）；全屏落定瞬间 0 的契约不变，需真机确认四角无细缝漏光。
- **圆角视觉反馈**：主人确认 v1.0.209 圆角目前正常，未发现问题；本版只按 B 方案改过渡数值并修复核/首开，不改全屏 0 契约。

## 2. 改动清单

- `Core/LCOSAppearanceBridge.h/.m`：`LCOSDisplayCornerRadius()` 直接返回系统 `_displayCornerRadius`（本机 62），读不到回退 44，不再减 2pt；更新圆角契约注释。
- `UI/LCOSLauncherView.m`：`onAppTapped` 去掉 `(cachedUUID.length > 0 || running)` 对视觉准备的拦截，所有未运行点击（含 `cachedUUID=none`）都走 `prepareLaunchCurtainForModel:` + `kickoffLaunchVisuals`；`LCOSHostSetGuestCornerRadius` 预写仍只在 `cornerTarget.length > 0` 时执行，不向所有客进程广播。
- `Background/LCOSShellController.m`：
  - 冷启动自然落地 `fullscreen-cold` 改为 `timeout:0.0` 瞬时写 0，不再等待客回执；
  - `revealAppearanceContentForTask:` 在首帧就绪、揭盖淡出前调用 `confirmFullscreenSceneCornerRadiusForTaskView:reason:@"fullscreen-cold"` 复核 scene settings；
  - 更新“第一次打开应用没有缩放”旧注释。
- `Core/LCOSVirtualWindowCoordinator.m`：
  - 新增 `-registerGuestSceneForController:`，统一由 `settleSceneSettingsForTaskView:` 和 `LCOSSetUpAppPresenter`（`zooming`/`locked` 分支）调用，确保 presenter 重建后的当前 guestScene 在 `pinnedGuestScenes` 中；`guestSceneForController:` 在控制器本身即 AppSceneViewController 时也能直接取 presenter.scene；
  - `confirmFullscreenSceneCornerRadiusForTaskView:reason:` 的补写优先直接对当前 presenter 的 `FBScene` 调 `updateSettingsWithBlock:`（不响应时才回退 `orig_appSceneUpdateSettings`）；复核时如发现当前 FBScene 未登记会自动补登记并记 `guest scene re-registered during corner confirm`。
- 更新过期圆角注释（60/42/−2pt → 设备默认 62/回退 44）：`Background/LCOSShellController.m`、`+Edge.m`、`Background/LCOSBackgroundView.h/.m`、`Core/LCOSLaunchCoordinator.h/.m`、`UI/LCOSLaunchCurtain.h/.m`。
- `RELEASE_VERSION`：`1.0.209` → `1.0.210`；`RELEASE_NOTES.md` 整文件替换为本正文。
- **文档同步**：`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。
- 共 12 个源码文件修改，无文件新增/删除；另有 `RELEASE_VERSION`、`RELEASE_NOTES.md` 与 `docs/` 同步（合计 19 个文件）。

### 删除清单

- 无方法/文件删除。
- 删除 `LCOSDisplayCornerRadius()` 中 `radius - 2.0` 的安全余量（`Core/LCOSAppearanceBridge.m`）。
- 删除 `LCOSLauncherView.m` 中 `(cachedUUID.length > 0 || running)` 对冷启动视觉准备的门槛。
- 删除冷启动落地 `fullscreen-cold` 的客回执等待（`timeout:0.04` → `timeout:0.0`）。
- 无只写不读变量、死分支、无调用声明残留。

### 未改项

- 安全区 `{62,0,34,0}`；启动时间轴 0.34s、图标跟飞、冷/热启动动画、揭盖 0.12s 淡出与等首帧门禁。
- 全屏落定瞬间 0（v1.0.209 契约）；卡片返回应用/edge-cancel/热启动清理路径不变。
- 宿主任务层 `masksToBounds=NO`；阴影、Dock、启动状态机、导航手势、宿主 LiveContainer 源码不改。

## 3. 判据日志

- **无容器数据首开**：应出现 `LCOS Launch: curtain prepared base=... from=... cover=1`、`curtain up base=... from=0.156 ... total=0.34s fill=50ms`、`card committed`、`animation token installed ... cold=1`、`cover hold base=...`，客首帧后才是 `appearance reveal seam`；不再出现 `appearance start cold=0 ... anchor=0.000` 与 `desktop handoff ... active=0`。
- **圆角写入**：过渡/卡片 `host set guest corner radius=62.0 ...`（本机设备默认，回退 44）；全屏落定 `host set guest corner radius=0.0 ...`；客回执 `guest corner ack radius=...`。
- **冷启动复核**：落地只有 `host set guest corner radius=0.0 ...`（`reason=fullscreen-cold` 不在落地同步等回执），揭盖前 `LCOS Window: fullscreen corner confirm reason=fullscreen-cold radius=0.0 match=1 current=0.0 expected=0.0`。
- **新建任务复核**：不再出现 `match=0 rewrite=1 fixed=0 current=62.0 expected=0.0`；必要补写时 `match=0 rewrite=1 ... verify=+50ms` → `fixed=1`；未登记场景补登记见 `guest scene re-registered during corner confirm`。
- **首建任务落地**：不再出现 `host corner ack timeout reason=fullscreen-hot radius=0.0 ... timeout=40ms`（无容器首开不再走热启动落地；其他路径保持）。
- **不回归**：热启动落地第一拍写 0；edge-cancel/卡片返回/露出式兜底写 0 与复核正常；阴影/Dock/启动状态机不改动。

## 4. 真机验收点（`[待真机验证]`）

1. **无容器数据应用首开**：卸载/清空一个应用的容器数据后从 LCOS 桌面首次点击，60fps 录屏应看到完整“图标→启动卡放大→（黑卡/启动图 hold）→客首帧→0.12s 淡出揭盖”，覆盖 Porthole、黄果短剧、百度网盘这类场景；无容器应用仍不得出现二次点击/点击穿透。
2. **B 方案圆角**：iPhone 17 Pro Max 及其他形态设备上启用高对比壁纸，检查冷启动卡、进入后台、回桌面、edge 跟手、卡片返回放大时四角无细缝/漏光；过渡圆角为设备默认（本机 62、回退 44），全屏落定仍立刻无软件圆角。
3. **scene settings 复核**：新建任务启动（无容器首开与有容器冷启）与已运行任务热启动都应见到 `fullscreen corner confirm ... radius=0.0 match=1 current=0.0 expected=0.0`；不再出现 `current=62.0`/`fixed=0`。
4. **首建任务落地等待**：无容器首开、客进程慢启动时不再出现 `host corner ack timeout ... timeout=40ms`；落地到揭盖期间无额外 40ms 主线程停顿。
5. **不回归**：有容器冷/热启动、启动图标跟飞、返回桌面动画、阴影、Dock、无新 ips；无 `animation-skipped`/`fallback-4s`/`timeout-8s` 误触发。

## 5. 不改项与已知边界

- B 方案把过渡圆角从 60 改回设备默认 62（回退 44），若真机四角出现细缝或漏光，需回退 −2pt 余量；全屏终态 0 不因此改变。
- 新建任务 `confirm` 若排查发现只是 `fbScene.settings` 快照未刷新而客窗口/scene 实际已为 0，本版补写与补登记仍保留，日志会给出 `current`/`fixed` 实测值，不改变圆角视觉。
- 无容器数据首开仍受宿主创建任务/客进程启动耗时影响：本版只保证冷启动卡覆盖这段等待，不缩短宿主/客进程启动耗时。
- 以上真机效果与日志判据均以主人真机复测为准，发布后回填 `docs/05-history.md`。
