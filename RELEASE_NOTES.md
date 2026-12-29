# LCOS v1.0.208

主题：**一次修复四项：①启动/点击改为 LCOS 状态机优先（点击先刷新容器 UUID 并按 UUID/bundle 找已运行任务，命中直接热激活；宿主回调只负责首次创建回填，15 秒超时前再复核一次）；②局部文字阴影改为全页静止坐标预评估，翻页前所有页一次算完；③Dock 在 iOS 26+ 改用系统 `.clear` 玻璃并补 trait/window 日志；④全屏终态不画软件圆角（客窗口 layer 与 scene settings 统一取单一期望值 0，删除 0.5 秒延迟，热启动/回弹/卡片放大在动画最后一段收圆角）。**

## 1. 根因与需求

- **A 新装应用二次点击打不开、疑似穿透到 LiveContainer 原生界面**
  - 真机反馈：新装应用还没生成容器数据时，从 LCOS 桌面首次打开成功；回桌面后再点图标打不开，像穿透到了 LiveContainer 原生界面。
  - 根因（`Core/LCOSAppModel.m`、`Core/LCOSTaskRegistry.m`、`Core/LCOSLaunchCoordinator.m`）：模型只在 `-initWithBundlePath:` 读一次 `LCAppInfo.dataUUID` / `LCAppInfo.plist` 的 `LCDataUUID`，之后从不刷新也不回填；二次点击时缓存 UUID 仍为空，`launchApp:` 的热激活分支只按 UUID 查运行任务，于是又走新虚拟启动并发出不带容器名的深链。宿主侧新装首次 `runApp` 会 `addRunningApp` 并回调，第二次容器已存在，`bringExistingMultitaskWindowIfNeeded` 直接把已有窗口置前返回，不再回调；LCOS 无回调可等，15 秒后超时并保持桌面，期间宿主窗口已在前台，就是“打不开/穿透”。
  - 需求：点击解析以 LCOS 自己的状态机为主，宿主回调只作为首次创建容器的 UUID 来源；不改宿主源码，不做短间隔扫描。
- **B 翻页后第 2 页标签阴影迟现**
  - 真机反馈：翻页时肉眼能看到第 2 页原本无阴影的标签在落地后补上阴影。
  - 根因（`UI/LCOSGrid.m`）：旧的 `-refreshLocalTextShadows` 只遍历 `self.currentPage` 一页；`scrollViewDidScroll:` 只更新页码，直到 `scrollViewDidEndDecelerating:` 才采样当前页并写阴影，翻页过程中第 2/3 页图标从未评估，`shadowOpacity` 仍为 0。
  - 需求：阴影属于桌面静止态，必须在翻页前按静止页坐标一次评估全部页，翻页全程不再变化。
- **C Dock 偏灰**
  - 真机反馈：LCOS Dock 明显比 iOS Dock 偏灰；截图量测 LCOS Dock 中心约为周边的 56%，iOS Dock 约为 88–91%。
  - 根因（`UI/LCOSDock.m -setupGlass`）：iOS 26+ 只使用 `UIGlassEffectStyleRegular`、`interactive=NO`、无 tint；`.regular` 在真机壁纸下输出深灰材质。此前日志没有 trait/window 信息，无法判断是否宿主暗色 trait 影响。
  - 需求：改用系统 `.clear` 玻璃，补一次 trait/effective/window 日志；不盲目加 tint 或 `overrideUserInterfaceStyle`。
- **D 全屏圆角漏光**
  - 真机反馈：v1.0.207 的 60 圆角在 iPhone 17 Pro Max 上四角仍漏光/露底色，与物理屏圆角不匹配。
  - 根因（`Core/LCOSVirtualWindowCoordinator.m`、`Core/LCOSAppearanceBridge.m`）：圆角有两套来源——客窗口 `UIWindow.layer` 与客 scene 的 `cornerRadiusConfiguration`。v1.0.207 只归零了窗口 layer；`settleSceneSettingsForTaskView:`、`LCOSAppSceneUpdateSettings` hook、`reapplyLockedSettingsForSceneController:` 等入口仍直接写 `LCOSDisplayCornerRadius()`（本机 60），`sceneSettingsAlreadyMatch:` 又不比较 radius，所以全屏后 scene 仍保持 60pt 圆角。同时全屏落定后等 0.5 秒再归零的过渡本身也不是真机状态。
  - 需求：全屏终态不画软件圆角，交给物理屏遮罩；不调 60/62，不做机型表。引入单一期望圆角状态（全屏终态 0；卡片/过渡/手势沿用 `LCOSDisplayCornerRadius()`），删除 0.5 秒延迟，让全屏过程本身把圆角连续收到 0。
- **日志其他问题**
  - 二次点击失败之后出现 `LCOS Edge: host scene notification=UISceneWillConnectNotification scene=_UIKeyboardWindowScene state=0 windows=0`，疑似宿主原生界面/键盘场景被唤起；本版随 A 修复复验，若仍出现再加场景类名与激活来源日志，本版不盲改。
  - 15 秒失败路径原来只有 `no verified virtual task after 15 seconds; desktop retained` 和少量恢复日志；本版补齐刷新前后 UUID、UUID/bundle 命中、pending、最近 8 条宿主回调历史和失败弹窗日志，便于定位。

## 2. 改动清单

- `Core/LCOSAppModel.h/.m`：新增 `-refreshContainerFolderNameFromHostInfo`（从 `LCAppInfo` / `LCAppInfo.plist` 重读 `LCDataUUID`）、`-noteResolvedContainerFolderName:`（回调/任务场景确认真实 UUID 后回填模型）、`-hotLaunchAnimationRemainingDuration`。
- `Core/LCOSLaunchBridge.h/.m`：新增 `LCOSNormalizedBundleName`、`LCOSBundleNamesEqual`（去空白、只取最后一段、空值不等）；删除 `LCOSRecordLaunchSource`、`LCOSPeekLaunchRequest`。
- `Core/LCOSDataStore.h/.m`：删除 `LCOSPeekLaunchRequest` 实现。
- `UI/LCOSLauncherView.m`：`onAppTapped` 每次点击先刷新容器 UUID，再按 UUID 精确查、未命中按 bundle 查运行任务，命中即回填模型；点击日志输出 `bundle/cachedUUID/runningUUID/running/launching/match=uuid|bundle|none`。
- `Core/LCOSTaskRegistry.h/.m` + `+Private.h` + `+Records.m`：`beginVirtualLaunchForBundleName:uuid:` 使用归一化 bundle；新增 `hasPendingVirtualLaunchForBundleName:`、`runningTaskUUIDForBundleName:`（候选为 `controller.appSceneVC.bundleId` 与 `appModel.bundlePath.lastPathComponent`，不匹配 `bundleIdentifier`）；`claimPendingVirtualLaunchForBundleName:uuid:controller:resolvedUUID:` 从 scene 取 `bundleId`/`dataUUID`，按 bundle 或 UUID 认领并返回真实 UUID，`LCOSAddRunningApp` 用返回的 UUID 回填；保留最近 8 条宿主回调记录。
- `Core/LCOSLaunchCoordinator.h/.m`：`launchApp:` 刷新 UUID 后先查运行任务，命中走 `resolvePendingVirtualLaunchForRunningApp:bundleName:runningUUID:` 并直接激活，不发深链、不等回调；只有无运行任务才发深链，同 bundle 已有 pending 时合并重复点击；15 秒兜底在弹失败前重新读 plist 并按 bundle 复查，命中就热激活并撤销提示；`completeLaunchIfTaskReady:` 改为按“挂到任务上的模型是否就是本次 pending 模型”判断，不再比较点击时缓存 UUID；`showLaunchFailure:reason:` 返回是否展示并记录失败原因，桌面还原拆到 `restoreDesktopForFailedLaunch`。
- `UI/LCOSGrid.h/.m`：`-refreshLocalTextShadows` 替换为 `-refreshLocalTextShadowsForAllPages`，遍历所有页，每页标签取窗口矩形后按 `pageContainer` 当前缩放反变换回静止尺寸，再去掉当前页索引与 `contentOffset` 还原到静止页窗口坐标采样；调用点为应用重建、`applyLayoutSettings`、`layoutSubviews`、`didMoveToWindow`、换壁纸、页缩放回到 1.0；删除 `scrollViewDidEndDecelerating:` 的当前页补算。
- `UI/LCOSDock.m`：iOS 26+ 改用 `UIGlassEffectStyleClear`（`interactive=NO`），保留外层圆角 34、阴影与旧系统回退；新增 `didMoveToWindow` 与一次性 trait/effective/window 日志。
- `Core/LCOSVirtualWindowCoordinator.h/.m`：新增 `expectedSceneCornerRadius`（默认 `LCOSDisplayCornerRadius()`），所有 scene settings 写入入口统一取该值；`sceneSettingsAlreadyMatch:` 纳入 radius；新增 `confirmFullscreenSceneCornerRadiusForTaskView:reason:`，全屏归零回执后复核 scene settings，不一致补写一次并记日志。
- `Core/LCOSAppearanceBridge.h/.m`：`LCOSHostSetGuestCornerRadius` 改为五参数（radius、guest、duration、delay、curve），共享文件扩为 6 列 `<target> <radius> <stamp> <duration> <delay> <curve>` 并兼容旧 3 列；客进程 `LCOSGuestCornerApplier` 在 duration>0 时用 `CABasicAnimation` 对 window 与 root view layer 做圆角动画，duration<=0 立即落值并写回执；`LCOSHostSetGuestCornerRadius(...)` 内同步 `expectedSceneCornerRadius`。
- `Background/LCOSShellController.h/.m`（含 `+Private.h`、`+Edge.m`）：`requestGuestCornerRadius` 扩为五参数；删除 0.5 秒延迟调度及 generation/task 字段；冷启动揭盖前写 0 并用 0.12 秒幕布圆角动画遮住；热启动在剩余放大动画的最后 0.12 秒收圆角、落地立即 `timeout=0.04` 复核；`switcher-return` 在 0.30 秒放大最后 0.12 秒收圆角、落定立即复核；`edge-cancel` 在 0.20 秒回弹最后 0.12 秒收圆角、完成立即复核；`edge-rejected` 与露出式兜底立即写 0 并复核；abort 恢复显示安全半径；`LCOSShellController+Edge.m` 中“圆角只有客进程一个 owner”等失效注释更新为“LCOS 单一期望值，窗口 layer 与 scene 两处同步写”。
- `RELEASE_VERSION`：`1.0.207` → `1.0.208`；`RELEASE_NOTES.md` 整文件替换为本正文。
- **文档同步**：`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。
- 共 23 个源码文件修改，无文件新增/删除；另有 `RELEASE_VERSION`、`RELEASE_NOTES.md` 与 `docs/` 同步。

### 删除清单

- 删除 `Core/LCOSDataStore.h/.m` 的 `LCOSPeekLaunchRequest` 与 `Core/LCOSLaunchBridge.h/.m` 的 `LCOSRecordLaunchSource` 旧启动请求查询/写入包装。
- 删除 `Core/LCOSTaskRegistry+Private.h` 的 `pendingVirtualLaunchDate` 属性与旧 `claimPendingVirtualLaunchForUUID:controller:` 方法。
- 删除 `Background/LCOSShellController` 的 `scheduleGuestCornerRadiusZeroForTask:reason:delay:`、`cancelScheduledGuestCornerZero`、`cornerZeroGeneration`、`cornerZeroTask`，以及 `fullscreen-reveal`、`fullscreen-hot`、`expose-*`、`switcher-return`、`edge-cancel` 五处 0.5 秒延迟调用与相关注释。
- 删除 `UI/LCOSGrid` 的旧当前页专用 `-refreshLocalTextShadows` 方法，以及 `scrollViewDidEndDecelerating:`/`scrollViewDidEndScrollingAnimation:` 里的当前页补算调用。
- 删除 `LCOSTaskRegistry+Records.m` 的 `runningTaskUUIDForBundleName:` 中 `bundleIdentifier` 候选。
- 删除 `LCOSLaunchCoordinator.m` 回调日志中的重复字段；参数 `callbackBundleName` 改名 `callbackName`（调用处同步）。
- 删除 `completeLaunchIfTaskReady:` 中按点击缓存 UUID 比较的旧检查。
- 更新过期圆角注释：`LCOSShellController+Edge.m`、`LCOSVirtualWindowCoordinator.m`（“圆角只有客进程一个 owner/固定显示安全半径”改为单一期望值）。
- 无整文件删除；无只写不读变量、死分支、无调用声明残留。

### 未改项

- 不改 `LCOSDisplayCornerRadius()` 的 −2pt 余量（卡片/过渡/手势仍为本机 60、回退 42），不做机型表。
- 不改 15 秒超时上限；不加 0.3/0.8/1.5 秒短扫描或 generation 定时器。
- 不改宿主 LiveContainer 源码、不直接调用 Swift `LCAppModel.runApp`、不改宿主 `windowMode`。
- 不改旧系统（iOS 15–25）Dock 高斯回退；Dock 不补图标、不加 tint、不设 `overrideUserInterfaceStyle`；Dock 的 frame、高度 110、侧距 16、圆角 34、外层阴影与 `pageContainer` 层级不变。
- 文字阴影阈值 0.30、网格与 LUT、缓存键和写入方式（`nameLabel.layer`）不变。
- 安全区 `{62,0,34,0}`、启动时间轴、冷/热启动动画、图标跟飞、预热与 v1.0.206/207 的稳定性修复保持原样。

## 3. 判据日志

- **启动/点击**：
  - 点击：`LCOS Launcher: app tapped - ... bundle=... cachedUUID=... runningUUID=... running=1 launching=0 match=uuid|bundle|none`；若 launch 已在进行：`LCOS Launcher: tap ignored, launch already pending app=...`。
  - 发起：`LCOS Launch: request mode multitask=1 windowMode=... bundle=... cachedUUID=... runningUUID=... uuidHit=... bundleHit=... pendingSameBundle=... fromLCOS=...`；命中已有任务：`LCOS Launch: existing task hit bundle=... UUID=... match=uuid|bundle` → `existing task handoff`。
  - 首次创建回调：`LCOS Launch: callback claim sceneBundle=... callbackName=... pendingBundle=... cachedUUID=... callbackUUID=... sceneUUID=... resolvedUUID=... match=1` → `verified host task identity ... bundleMatch=... uuidMatch=...`。
  - 15 秒兜底：`LCOS Launch: timeout check bundle=... cachedUUID=... refreshedUUID=... uuidHit=... bundleHit=... runningUUID=... pending=... callbacks=...`；命中见 `timeout recovered existing task UUID=... foreground=1 alert=suppressed`；仍未命中见 `no verified virtual task after 15 seconds; desktop retained ...` 及 `failure alert presented=1 reason=timeout-no-callback` 或 `failure alert skipped ...`。
- **文字阴影**：应用加载完成/换壁纸/页缩放回 1.0 时应一次性看到所有页图标的 `LCOS AppIcon: local shadow app=... luma=... shadow=... layer=... rect=...`；第 2/3 页的 `rect` 不再只落在第 1 页范围，翻页滚动过程中不再新增补算行。`LCOS TextShadow: grid built ...` 与 `sample #N` 仍照常输出。
- **Dock**：iOS 26+ 应见 `LCOS Dock: material=system-glass style=clear interactive=0 radius=34.0 trait=... effective=... window=...`，首次挂窗后见一条 `LCOS Dock: glass env style=clear trait=... effective=... window=1`；不再出现 `style=regular`。iOS 15–25 见 `LCOS Dock: material=legacy-blur radius=34.0`。
- **圆角**：
  - 写入：`LCOS Appearance: host set guest corner radius=60.0 guest=... stamp=... duration=... delay=... curve=...`（卡片/过渡）与 `radius=0.0 ... duration=0.12 delay=... curve=...`（动画最后一段）；回执 `LCOS Appearance: guest corner ack radius=... target=... windows=1`。
  - 复核：`LCOS Window: fullscreen corner confirm reason=fullscreen-reveal|fullscreen-hot|switcher-return|edge-cancel|... radius=0.0 match=1`；若补写见 `match=0 rewrite=1 fixed=1`，不可读/不可写见对应 `readable=0`/`update=unavailable`/`geometry=unavailable`。
  - 不再出现 `guest corner zero scheduled`、`scheduleGuestCornerRadiusZero`、`scene settings beat ... radius=60.0` 且 `applied` 含 `cornerRadius` 的全屏记录。
- **不回归判据**：冷/热启动仍走完 `animation token installed` → `task animation armed`/`landed` → `appearance finish`；无 `fallback-4s`、无新 ips、无真实 error。

## 4. 真机验收点（`[待真机验证]`）

1. **A 启动与点击**：卸载/新装一个尚未生成容器数据的应用 → 从 LCOS 桌面首次打开 → 返回桌面 → 再次点击。第二次应直接热激活已运行任务（`match=bundle` 或 `match=uuid`、`existing task handoff`），不再出现 15 秒等待或穿透到 LiveContainer 原生界面；首次启动日志应有 `callback claim ... match=1` 且模型 UUID 被回填。另测同 bundle 连续快速点击只发一次深链（`duplicate tap merged into pending launch`）、已有运行任务时点击不发深链、冷启动失败 15 秒后弹窗且桌面还原。
2. **B 局部文字阴影**：亮/暗/混合壁纸下翻到第 2、3 页，标签阴影在翻页前就应存在且翻页全程不变化；换壁纸后全页刷新；日志中三页图标的 `rect` 均被评估。
3. **C Dock**：iOS 26+ 见 `style=clear` 与 `glass env ... window=1`，同壁纸截图 Dock 亮度比例接近 iOS（目标约 0.91）；确认桌面页缩放、返回手势帧率与启动快照中 Dock 显示正常；若仍偏灰或偏亮，按 `trait/effective/window` 日志再判断，不叠加 tint。iOS 15–25 旧外观不回归。
4. **D 全屏圆角**：在 iPhone 17 Pro Max 和至少一台其他形态设备上，检查冷启动、热启动、切后台返回、边缘手势回弹、三指设置返回：到达全屏后立即没有 60/62 软件圆角，四角由物理屏裁切，不露灰底/桌面/壁纸，也没有 0.5 秒后的跳方；卡片、切换、跟手期间圆角仍连续。确认 `fullscreen corner confirm ... radius=0.0 match=1`，全屏期间无 `radius=60.0` 的 scene 写入；冷启动揭盖 0.12 秒幕布圆角动画与热启动最后 0.12 秒收角平滑。
5. **不回归**：冷/热启动、启动图标动画、圆角收尾时间、无启动图冷启、覆盖层销毁重建、后台卡片切换、`_UIKeyboardWindowScene` 是否仍出现、无新 ips。

## 5. 不改项与已知边界

- 本版不保证“物理屏圆角弧线与软件圆角完全一致”：方案是把全屏环境软件圆角归零，完全交给物理屏遮罩；卡片/过渡半径仍用 `LCOSDisplayCornerRadius()`，不按机型建表。
- 不改宿主 LiveContainer 的启动回调时机与 `bringExistingMultitaskWindowIfNeeded` 早退逻辑；若将来宿主原生方式启动的任务没有 `fromLCOS` 标记，按 bundle 查询已兼容 `appSceneVC.bundleId`，仍找不到时以 15 秒兜底与日志为准。
- `_UIKeyboardWindowScene` 仅观察；若仍出现，后续版本再加场景类名与激活来源日志。
- 以上真机效果与日志判据均以主人真机复测为准，发布后回填 `docs/05-history.md`。
