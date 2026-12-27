# LCOS v1.0.205

主题：**全屏落定与 `edge-cancel` 回弹后延迟 0.5 秒再把客窗口圆角写 0（`edge-rejected` 仍立即写 0）；冷/热/控制中心 pending 三路启动均由真实桌面图标在卡片下层与卡片同时间轴直接放大，不缩小、不回弹、不飞回，卡片 alpha 到 1 即撤；桌面页缩放、模糊与 cover handoff 对齐卡片 `beginTime`；图标名称按标签局部壁纸亮度（64×64 线性亮度网格，阈值 0.30）只在亮处加黑色文字阴影；整体删除回桌面高清图标链。** 保留冷热启动 0.34s 时间轴、卡片 440×956、桌面页 0.93→1.0 与模糊、0.12s 揭盖淡出、窗口层级、presentTask 顺序、回桌面 0.28s 跟飞＋0.13s 回弹与无图标路径。

## 1. 根因与需求

- **A 全屏圆角归零太突然**
  - v1.0.204 已做到“卡片与过渡期 62、全屏落定 0”，但 `fullscreen-reveal`、`fullscreen-hot`、`expose-<reason>`、`switcher-return` 落地时立即写 0，`edge-cancel` 取消回桌面时也立即写 0 再回弹。全屏刚完成或手势松手回弹刚开始，客窗口四角就变方角，观感生硬；主人要求全屏落定及回弹后延迟 0.5 秒再归零。
  - 修复（`Background/LCOSShellController.m`、`Background/LCOSShellController+Private.h`、`Background/LCOSShellController+Edge.m`）：新增带代次与任务身份的延迟归零 pending，全屏落定统一 0.5s；`edge-cancel` 先完成 0.20s 回弹，再从回弹完成起等 0.5s；`edge-rejected` 拒绝分支仍立即写 0。任一新的圆角写入、手势、出场、回桌面、切后台或任务退出都会取消旧 pending，到点还要复核任务仍在运行、当前 active、可见、非出场/非手势/非后台页且桌面不可见，不满足则只记 `skipped`。
- **B 启动时真实桌面图标没有随卡片放大**
  - v1.0.204 只有卡片自身从图标位放大，真实桌面图标仍静止在桌面；冷启动交接时桌面隐藏/cover 快照盖住真实图标，热启动交接又会清掉回桌面图标动画。主人要求启动时真实图标随卡片直接放大，全程不缩小、不回弹、不飞回，且不再需要高清。
  - 修复（`Core/LCOSLaunchCoordinator.h/.m`、`UI/LCOSAppIconView.h/.m`、`UI/LCOSGrid.h/.m`、`UI/LCOSLauncherView.h/.m`、`UI/LCOSLaunchCoverWindow.h/.m`、`Core/LCOSCore+Lifecycle.m`、`Core/LCOSCore+Window.m`、`Core/LCOSCore.h`）：时间轴记录本轮启动目标 `followModel`/`pendingResume`；在 `hot-tap`（点击即起）、`cold-kickoff`（冷启动起播）和 `hot-start`/`hot-resume`（热启动落地/恢复）调用 `startLaunchIconFollowForModel:animatePage:reason:`。以当前页真实图标的 `fromCenter/fromScale` 和 `timeline.beginTime` 生成 61 个值/keyTimes（60 段、0.34s、线性插值、`fillMode=Both`、`removedOnCompletion=YES`）的 `transform` 关键帧，逐帧反算桌面页缩放后的缩放与位移，使图标视觉中心=卡片中心、视觉宽度=卡片宽度。冷/热启动同时按 `beginTime` 延迟推送页面 0.93 缩放、模糊与 cover handoff。图标挂 `lcos.launch.icon.follow` key，名称标签插到图标本体层下、图标阴影隐藏；卡片 alpha 到 1 时 `resetLaunchIconFollowWithReason:@"card-opaque"` 撤动画并恢复标签/阴影/层级及 cover 快照层。冷启动 `desktopInHostWindow` 时临时隐藏 cover 快照露出真实桌面；隐藏桌面只清回桌面动画、保留启动跟飞；找不到 launcher window 或当前页图标时记 `skipped` 并走原卡片路径。
- **C 图标名称没有按局部背景判断阴影**
  - v1.0.204 名称标签无阴影（`shadowColor=nil`、layer 阴影 0），亮壁纸上白字发虚；按整张壁纸平均亮度判断又不适用于深浅混合壁纸。主人要求按名称标签所在的局部区域判断，暗处不加阴影。
  - 修复（新增 `UI/LCOSLocalTextShadow.h/.m`，改 `UI/LCOSAppIconView.h/.m`、`UI/LCOSGrid.h/.m`、`UI/LCOSLauncherView.h/.m`）：壁纸按 `ScaleAspectFill` 画进 64×64 sRGB 网格并缓存，逐格做 sRGB 反伽马后按 Rec.709 求线性亮度；标签屏幕矩形外扩 2pt 映射到壁纸当前 bounds 求网格平均亮度，阈值 0.30。亮处用 `NSAttributedString` 的 `NSShadowAttributeName`（黑色 alpha 0.6、blur 2.5pt、offset (0,1)），同时关闭 `label.shadowColor` 与 layer 阴影，只保留一种阴影实现；暗处恢复普通 `text`。只在状态变化/首次求值时写属性；当前页布局、切页结束、换壁纸（并失效缓存）、页缩放回到 1.0 时刷新，离屏页翻到后再算。
- **D 回桌面高清图标链未生效且不再需要**
  - v1.0.204 新增的 `LCOSHighResIcon` 在真机日志中被最小像素门槛拒绝（`source=180px result=180px min=480px ready=0`，回桌面 `highRes=0`），主人反馈仍模糊且不再需要高清。本版整体删除回桌面高清图标链，回桌面只用真实桌面图标 `appModel.icon`。

## 2. 改动与删除清单

- **A 圆角延迟**
  - `Background/LCOSShellController.m`：新增 `-scheduleGuestCornerRadiusZeroForTask:reason:delay:`、`-cancelScheduledGuestCornerZero`、`cornerZeroGeneration`/弱引用；`-requestGuestCornerRadius:forTask:reason:timeout:` 每次写入先取消旧 pending；全屏落定（`fullscreen-reveal`、`fullscreen-hot`、`expose-<reason>`、`switcher-return`）统一 `delay:0.5`；`edge-cancel` 在 0.20s 回弹完成后 `delay:0.5`；`edge-rejected` 立即写 0。
  - 新增日志：`guest corner zero scheduled radius=0 delay=%.2fs reason=%@`、`guest corner zero skipped reason=%@ (%@)`、`guest corner zero apply radius=0 reason=%@ delay=%.2fs`。
- **B 启动真实图标跟飞**
  - `Core/LCOSLaunchCoordinator.m`：新增 `startLaunchIconFollowForModel:animatePage:reason:` 与 `resetLaunchIconFollowWithReason:`，接入 `hot-tap`、`cold-kickoff`、`hot-start`、`hot-resume`；`beginDesktopHandoffVisuals` 以 `delay=MAX(0, beginTime-now)` 推迟桌面页缩放、模糊和 cover handoff；冷启动 `desktopInHostWindow` 时调用 `setHandoffBackdropHidden:YES`，reset 时恢复。
  - `UI/LCOSLaunchCoverWindow.h/.m`：新增 `startHandoffVisualsIfNeededWithDelay:` 与 `setHandoffBackdropHidden:`；封面快照层的桌面页缩放/模糊延后到卡片 `beginTime`；删除旧无延迟 `startHandoffVisualsIfNeeded` 入口，统一只保留延迟版本。
  - `UI/LCOSAppIconView.h/.m`：新增启动图标跟飞播放/复位接口，记录浮起状态、代次与 key `lcos.launch.icon.follow`；`restoreHomeIconChrome` 改为回桌面/启动共用的 `restoreFollowChromeIfNeeded`。
  - `UI/LCOSGrid.h/.m`、`UI/LCOSLauncherView.h/.m`：新增按应用定位当前页图标、播放启动跟飞与复位接口；在隐藏桌面时保留启动跟飞、只清回桌面动画。
  - `Core/LCOSCore.h`、`Core/LCOSCore+Lifecycle.m`、`Core/LCOSCore+Window.m`：`resetLaunchIconFollowWithReason:` 接入启动跟飞复位点（回桌面/后台/新出场/失败/隐藏桌面），隐藏桌面改用保留启动跟飞的复位路径。
  - 新增日志：`LCOS Launch: launch icon follow start reason=... pageStart=... animatePage=... iconSide=... from=... to=1.000 alphaDone=... delayToOpaque=... begin=...`、`launch icon follow reset reason=... active=... coverHidden=...`、`launch icon follow skipped reason=... (no launcher window|icon not on current page)`、`LCOS Launcher: launch icon follow landing=... total=... found=%d pageScale=...`、`LCOS Launch: cover backdrop hidden=%d reason=launch-icon-follow`、`LCOS Launch: desktop handoff ... delay=...ms`、`LCOS Launch: cover handoff ... delay=...ms`。
- **C 局部文字阴影**
  - 新增 `UI/LCOSLocalTextShadow.h/.m`（64×64 亮度网格、`ScaleAspectFill` 裁切、sRGB 反伽马、Rec.709 线性亮度、标签外扩 2pt、阈值 0.30）。
  - `UI/LCOSAppIconView.h/.m`：新增 `updateLocalTextShadowForLuma:screenRect:`，用 `NSShadowAttributeName` 实现亮处阴影，并关闭 UILabel/layer 阴影；新增日志 `LCOS AppIcon: local shadow app=%@ luma=%.3f shadow=%d rect=%@`。
  - `UI/LCOSGrid.h/.m`、`UI/LCOSLauncherView.h/.m`：新增局部阴影刷新触发点，覆盖网格布局、布局设置、切页结束、换壁纸与页缩放回到 1.0。
- **D 删除高清图标链**
  - 删除 `Core/LCOSHighResIcon.h`、`Core/LCOSHighResIcon.m`。
  - 删除 `LCOSLaunchCoordinator` 对 `LCOSHighResIcon` 的 import、启动后 `prepareForAppModel:` 与桌面空闲 1s `warmUpWithBundlePath:` 预热。
  - 删除 `UI/LCOSAppIconView` 的高清取图分支与 `restoreHomeIconChrome`；删除 `UI/LCOSGrid`、`Background/LCOSShellController+Edge` 的高清缓存查询与 `highRes=%d` 日志。
  - 删除清单：`Core/LCOSHighResIcon.h/.m`、`LCOSHighResIcon` 全部调用与预热、`UI/LCOSAppIconView` 高清取缓存图分支、`restoreHomeIconChrome`、`UI/LCOSLaunchCoverWindow` 旧无延迟 `startHandoffVisualsIfNeeded` 入口、`LCOS Launcher: home follow ... highRes=%d` 字段、`LCOS Icon: high-res ...` / `LCOS HighRes ...` 日志；`LCOSShell: home follow icon=...` 不再有 `highRes` 字段。
- **未改项**：冷/热启动 0.34s 时间轴、卡片 440×956、0.12s 揭盖淡出、落地 hold、桌面页 0.93→1.0、后台卡片/页面曲线、无图标中心收缩、回桌面 0.28s 跟飞＋0.13s 回弹、`edge-rejected` 立即 0；不提前揭盖、不建占位卡。
- **文档同步**：`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`；`docs/03-lessons.md` 压缩为 14,292 bytes（不超过上一版 14,327 bytes）。
- 版本：`RELEASE_VERSION` 更新为 1.0.205；`RELEASE_NOTES.md` 整文件替换为本正文。改动文件：`RELEASE_VERSION`、`RELEASE_NOTES.md`、`Background/LCOSShellController+Edge.m`、`Background/LCOSShellController+Private.h`、`Background/LCOSShellController.m`、`Core/LCOSCore+Lifecycle.m`、`Core/LCOSCore+Window.m`、`Core/LCOSCore.h`、`Core/LCOSLaunchCoordinator.h`、`Core/LCOSLaunchCoordinator.m`、`UI/LCOSAppIconView.h`、`UI/LCOSAppIconView.m`、`UI/LCOSGrid.h`、`UI/LCOSGrid.m`、`UI/LCOSLaunchCoverWindow.h`、`UI/LCOSLaunchCoverWindow.m`、`UI/LCOSLauncherView.h`、`UI/LCOSLauncherView.m`、`UI/LCOSLocalTextShadow.h`（新增）、`UI/LCOSLocalTextShadow.m`（新增）；删除 `Core/LCOSHighResIcon.h`、`Core/LCOSHighResIcon.m`。

## 3. 判据日志

- **A 圆角**：正常全屏落定先见 `guest corner zero scheduled radius=0 delay=0.50s reason=fullscreen-...`，0.5s 后见 `guest corner zero apply radius=0 reason=fullscreen-... delay=0.50s`，随后才是 `host corner ack ... radius=0.0`；落地后 0.5s 内客窗口应保持 62。`edge-cancel` 应看到 0.20s 回弹期间不再立即归零，回弹完成后 0.5s 才 apply；`edge-rejected` 仍立即写 0。若中途新手势/新出场/回桌面/切后台/任务退出，应只看到旧 pending 被取消或 `guest corner zero skipped reason=... (...)`，不出现迟到的 0 覆盖当前契约。
- **B 启动跟飞**：三段路径分别应见 `launch icon follow start reason=hot-tap`（点击即起）、`cold-kickoff`（冷启动起播）、`hot-start` 或 `hot-resume`（热启动落地/恢复）；日志带 `pageStart`、`animatePage`、`iconSide`、`from`、`to=1.000`、`alphaDone`、`delayToOpaque`、`begin`。卡片 alpha 到 1 时应见 `launch icon follow reset reason=card-opaque`，随后 `LCOS Launcher: launch icon follow landing=...`。冷启动交接应有 `LCOS Launch: cover backdrop hidden=1 reason=launch-icon-follow`，reset 时 `hidden=0`。`desktop handoff ... delay=...ms` 与 `cover handoff ... delay=...ms` 的 delay 应与 `beginTime-now` 一致（不再固定 0）；当前页无图标/找不到窗口应有 `skipped`。
- **C 局部阴影**：每个图标应有 `LCOS AppIcon: local shadow app=... luma=... shadow=%d rect=...`；`luma≥0.30` 时 `shadow=1`，否则 `shadow=0`。换壁纸、切页、页缩放回到 1.0 应重新打印该行；换壁纸前会先失效亮度网格缓存，不应沿用上一张壁纸值。
- **D 高清清理**：源码与日志中不再出现 `LCOSHighResIcon`、`high-res`、`highRes=`；`LCOSShell: home follow` 只保留 `icon/from/landing/fadeStart/pageScale/duration/bounce/samples/maxCenterErr/maxWidthErr/model`。

## 4. 真机验收点（`[待真机验证]`）

1. **A 全屏落定**：冷启动、热启动、露出式兜底落地后，全屏应用四角先保持 62 圆角约 0.5s，再归零只留物理屏弧线，切换不生硬、无漏光；日志能看到 `scheduled ... delay=0.50s` 与 0.5s 后的 `apply ... radius=0`，且 `host corner ack` 的 0 恰好出现在 apply 之后。
2. **A 手势回弹与拒绝**：边缘滑出后取消回弹，回弹期间四角保持 62，回弹结束后再延迟 0.5s 归零；`edge-rejected` 仍立即 0，不残留 62。回弹中切后台/回桌面/再次点击应用，不出现迟到归零把当前卡片或新任务写方。
3. **B 启动真实图标**：冷启动、普通热启动、控制中心返回 pending 热启动三种路径，真实桌面图标从点击/恢复开始就在卡片下层随卡片同时间轴放大，全程不缩小、不回弹、不飞回；卡片变不透明后图标复位、名称标签与阴影恢复、无残留缩放/置顶。冷启动交接时不再看到 cover 快照盖住真实图标；桌面页 0.93、模糊、cover handoff 与卡片同一 `beginTime`，不提前也不拖后。
4. **B 边界**：当前页找不到该应用图标时仍走原卡片路径（有 `skipped` 日志）；启动跟飞期间切页、隐藏桌面、回桌面、再点其他应用，图标动画与层级能复位；重置后 `cover backdrop hidden=0`。
5. **C 局部文字阴影**：在浅色/亮壁纸上的图标名称出现黑色柔边阴影，暗色壁纸不加阴影；同一张深浅混合壁纸上，亮处图标有阴影、暗处没有。换壁纸、切页、页缩放回 1.0 后阴影随局部亮度刷新；空白壁纸/无效区域不加阴影；文字仍单行截断、布局与字号不变。
6. **D 高清删除无回归**：回桌面只用真实桌面图标，跟飞与 0.13s 回弹表现不回归；代码不再引用 `LCOSHighResIcon`，启动路径不再异步预热或查询高清缓存，日志无 `highRes` 字段。
7. **不回归**：冷启动带/不带启动图、普通热启动（无 pending）、后台卡片、应用内横滑、回桌面后再次打开、无图标回桌面路径均保持既有表现；圆角延迟不造成手势起点发涩或新任务被旧 pending 写 0。真机回报前统一标记 `[待真机验证]`，不写 `[已真机验证]`。
