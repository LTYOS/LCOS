# LCOS v1.0.197

主题：**启动回退的根因修法——呈现门禁替代按模型时间揭盖，客进程首帧即最终几何，设置写入去重降噪。** 保留 0.34s easeInOutCubic、0.18s 导航条淡入、0.12s 揭盖、94% 门禁、440×956/圆角 62 与 cover 契约；不改窗口层级，不撤 cover，不改动画时长。

## 1. 根因与缺口
- 冷启动时客进程首帧提交的呈现时钟会被卡住约 0.2–0.3s（渲染器/窗口服务器首合阶段 `[推测]`）。宿主 `Background/LCOSShellController.m` 按 display-link 模型时间推进，到 0.34s 就调用 `finishAppearanceZoomWithReason:`，同时 `UI/LCOSLaunchCoverWindow.m -freezeToStaticBlack` 切黑；屏幕实际画面还停在缩放中，于是出现“全屏无导航条→缩小→再放大”的回退。`Core/LCOSCore+Edge.m -fadeInEdgeBarThenHold:` 0.18s 淡入只是同一时钟卡顿的症状。
- 放大因素有二：`Core/LCOSVirtualWindowCoordinator.m -LCOSFBSceneUpdate` 对每次 FBScene update 全字段重写 frame/insets/圆角/状态栏，单次启动约 42–53 次；客首帧 insets 仍为 `{31,0,3,0}` 而宿主为 `{62,0,34,0}`，落地后仍出现几何漂移。L2 热启动也见旧 insets 但无落地后回退，说明几何不是唯一根因。
- 关键判据由此改为**呈现时钟**：主线程模型时间到终点不等于画面已经呈现到全屏；圆角/安全区只是首帧几何减载项。

## 2. 方案
- **呈现门禁**（`UI/LCOSLaunchCoverWindow.{h,m}`、`Background/LCOSShellController+Private.h`、`Background/LCOSShellController.m`）：在 cover 上挂 1×1 透明呈现标记层，与出场动画同起点、同 0.34s easeInOutCubic 曲线动画 opacity；`appearanceCurtainPresentationProgress` 读其 `presentationLayer.opacity`，显示链接把任务与卡钳在**实际呈现进度**上，不让模型抢跑到全屏。落地需连续 2 tick 标记 ≥0.999，且导航条在应呈现到 ≥0.80 后其呈现层 alpha 也 ≥0.80（仍在合法淡入、未到该档时不阻挡）；模型到终点后 0.6s 兜底超时也强制落地，避免黑卡长留。`revealAppearanceContentForTask:` 在标记未到 94% 前不启动 0.40s 揭盖超时，到 94% 只是放行揭盖检查，真正揭盖仍需任务 presentationLayer 视觉全屏；`appearancePendingReveal` 从只清不置恢复为标记未到 94% 时置位、到点重放揭盖检查。落地日志带 `presentationLagMs`、`landingDelayMs`、`barPresented`、`gate`。
- **首帧即最终几何 + 设置去重**（`Core/LCOSVirtualWindowCoordinator.m`）：`LCOSApplyFinalGuestSettings` 每个字段先读回当前值，只有确实不同才写并返回实际字段清单；`LCOSLogGuestSettingsBeat` 对 `applied=none` 静默并移除 guest-settings 的 `LCOS LaunchTx` Beat；`LCOSFBSceneConfigureParameters` 用 capture 接住宿主 block 的两个 update 入口（多次调用按序收集、全部回放），把宿主 settings block 与最终 apply 合并进同一个 `updateSettingsWithBlock:`，让客进程第一次 settings 就是最终全屏值；`reapplyLockedSettingsForSceneController:` 值一致时静默跳过。删除 `lastGeometryCorrectionLog` 与 `geometry merged`/`geometry settled noop` 日志。
- **圆角与日志收敛**（`Core/LCOSAppearanceBridge.m`、`Core/LCOSCore.m`）：`LCOSGuestCornerApplier` 改为保存目标半径并逐窗逐 layer 比较后写入，消除“无窗口时提前返回却标已应用”的漏洞；hook `UIWindow -didMoveToWindow` / `-makeKeyAndVisible`，窗口出现/上屏当拍同步应用圆角，移除圆角对 `UIApplicationDidBecomeActiveNotification` 的依赖；客进程 dormant 日志只打一次。

## 3. 删除清单
- 删除 `LCOSVirtualWindowCoordinator` 的 `lastGeometryCorrectionLog` 属性与 `geometry merged into host scene update`、`geometry settled noop` 日志。
- 删除 `applied=none` 时的 `guest settings beat` 日志（`LCOSLogGuestSettingsBeat` 提前返回）与 `guest-settings` 的 `LCOSLaunchProbeBeat` 调用；`LCOSLaunchProbeBeat` 接口保留。
- 删除 `LCOSAppearanceBridge` 圆角安装里对 `UIApplicationDidBecomeActiveNotification` 的 observer（首帧 reporter 的 observer 保留）；删除 `currentRadius` 早退字段，改为 `targetRadius`/`hasTargetRadius`。

## 4. 判据日志
- 呈现门禁：`cover presentation marker armed begin=.. duration=.. t=..`；`appearance presentation gate deferred ... marker=..`；`appearance presentation gate hold marker=.. barBlocked=.. barPresented=.. lag=..ms`；`appearance presentation gate timeout marker=.. barPresented=.. lag=..ms waited=..ms, fallback`；落地行 `presentationLagMs=.. landingDelayMs=.. barPresented=.. gate=pass|timeout|none`；旧帧判据改名 `LCOS Probe: screen old frame detected reason=bar-presented-fell-back ... marker=.. lag=..ms`。
- 设置与圆角：`guest settings beat source=.. frame=.. insets=.. radius=62.0 applied=frame,periphery,safeAreaPortrait,safeAreaEdge,cornerRadius,statusBar t=..`（只在真有字段写入时出现）；`guest window corner radius=62.0 windows=.. bounds=.. insets=.. elapsed=..ms t=..`；`virtual-window guest dormant` 每进程只出现一次。

## 5. 未真机验证
- 本版代码已实现，视觉与手感 `[待真机验证]`。复测点：3 次冷启动 + 1 次热启动，同时导出 `runtime.old.json` 与 `runtime.json`；落地日志 `barPresented` 应为 0.85、无 `bar-presented-fell-back`、`presentationLagMs` 接近 0、`landingDelayMs` 约 1–2 帧；`guest settings beat` 启动期应从此前每次启动数十条降到约 1 条且 `applied` 含最终字段；客进程首帧 settings 与落地后 insets 均为 `{62,0,34,0}`；真机肉眼确认无“全屏无导航条→缩小→再放大”。仍建议做 240fps 慢动作拍屏与系统录屏对照，作为后续版本的判据样本。
