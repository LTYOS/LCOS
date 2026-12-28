# LCOS v1.0.206

主题：**修复 v1.0.205 冷启首次打开应用时 `LCOSLaunchCoverWindow setHandoffBackdropHidden:` 自递归崩溃；把崩溃后的“整进程安全模式”收窄为一次性只跳过下一次占位卡，热任务动画、图标跟飞、桌面页收缩与预热照常；无动画 token 的热出场立即按 `animation-skipped` 收尾并在 0.5 秒后归零圆角，不再空等 4 秒兜底；局部文字阴影改为单一 `CGBitmapContext`、约 1/4 点尺寸的等比例网格、壁纸本地坐标采样、sRGB→线性一次转换与 image+视图尺寸缓存，并补网格/采样自检日志。**

## 1. 根因与需求

- **A 冷启首个应用崩溃（LiveContainer 退出）**
  - v1.0.205 真机 ips（pid 41672，`EXC_BAD_ACCESS`/SIGSEGV/`KERN_PROTECTION_FAILURE at 0x000000016b963fff`，`Thread stack size exceeded due to excessive recursion`）栈顶：`-[LCOSLaunchCoverWindow setHandoffBackdropHidden:]` → `+[LCOSLaunchCoordinator(Timeline) kickoffLaunchVisuals] +1572` → `-[LCOSLauncherView viewDidLoad]_block_invoke` → `-[LCOSGrid gridTapGestureRecognized:]`。
  - 源码根因（`UI/LCOSLaunchCoverWindow.m`）：`-setHandoffBackdropHidden:` 里写的是 `self.handoffBackdropHidden = hidden`，再次进入同一 setter，形成无限递归；`kickoffLaunchVisuals` 冷启动 `cold-kickoff` 图标跟飞首次隐藏 cover 快照层时把宿主栈打爆。崩溃后 `launch.step` 残留值为 3。
  - 修复：setter 内改为直接写 ivar `_handoffBackdropHidden`，保留 `prepared` 与幂等 guard；`prepareWithLauncher:` 与 `destroyCover` 的复位也直接写 ivar，不回调 setter。日志仍为 `cover backdrop hidden=%d reason=launch-icon-follow t=...`。
- **B 崩溃后再打开：冷/热启动无动画**
  - v1.0.205 `auditPreviousLaunch` 读到残留 `launch.step=3` 后把 `LCOSLaunchVisualsDisabled` 置为整进程 YES（日志 `previous session died in launch visuals at step=3; placeholder curtain disabled for this session`、`curtain skipped (safe mode)`、`kickoff without a curtain`）。安全模式把热任务动画、图标跟飞、桌面页收缩和预热一起禁掉，所以应用能打开但没有启动动画。
  - 修复（`Core/LCOSLaunchCoordinator.m/.h`）：删除 `LCOSLaunchVisualsDisabled` 与所有整进程 safe-mode 分支，改为一次性静态标记 `LCOSLaunchPlaceholderSkipPending`。命中时只在 `prepareLaunchCurtainForModel:` 跳过这一张冷启动占位卡，仍调用 `noteLaunchTapForModel:` 与 `beginDesktopHandoffVisuals`，随后由 `presentTask:` 走无卡热出场路径，给 task 装同一组 0.34s 动画；下一次启动若先走热动画，`startHotLaunchAnimationForTask:` 成功装组后清掉标记并打 `placeholder curtain skip cleared`。`holdHotLaunchStartForTask:` 与 `prewarmLaunchImages:` 不再受安全模式限制。`startHotAnimation` 和 `startHotLaunchAnimationForTask:` 改为返回 `BOOL`（组构建失败先失效 token、撤 hold、返回 NO）。
- **C 冷/热启动圆角延迟时间过慢**
  - v1.0.205 真机 old.json：pid 41700 冷启在 `launch icon follow start reason=cold-kickoff` 后无日志即死；pid 41701 读出 step=3 进入 safe mode，全程无 `task animation armed`、无 `animation token installed`、无 `launch animation landed`、无 `appearance finish`，只有 `fallback-4s` 与 4 秒后收尾，再叠加 0.5 秒圆角延迟；热启动同样没有装动画，只能等 4s 兜底。日志中圆角从 `host set guest corner radius=62.0` 一直保持 62，4 秒后才归零。因此“圆角等得慢”直接由 B 的无动画路径导致，不是 0.5 秒延迟本身计算错。
  - 修复（`Background/LCOSShellController.m`）：热出场 `startHotAppearanceIfSceneReadyForTask:` 检查 `armed`，无 token 时立即打 `hot appearance animation unavailable (no token installed) -> animation-skipped` 并调用 `finishAppearanceZoomWithReason:@"animation-skipped"`（露出式收尾，任务直接全屏可交互），随后同样延迟 0.5s 归零，不再空等 4s。`presentTask:` 先设落地观察者再启动热出场，且只有 `appearanceActive` 仍为 YES 才起出场探针。所有 `finishAppearanceZoomWithReason:` 出口统一 +0.5s：热自然落地 `fullscreen-hot`、露出式 `expose-<reason>`（含 `animation-skipped`）；冷揭盖仍为 0.12s 淡出后 0.5s；`switcher-return` 0.5s；`edge-cancel` 0.20s 回弹后 0.5s；`gesture-handoff` 不走该收尾、不归零（Edge 写回 62 并清出场状态）。
  - 保留：`edge-rejected` 立即写 0；任何新圆角写入/手势/新出场/回桌面/切后台/任务退出取消旧 pending，到点复核条件。
- **D 局部文字阴影未生效**
  - 现象：v1.0.205 真机 old.json 48 条 `local shadow` 全部 `shadow=0`，luma 0.011–0.066；LCOS 桌面截图中 24 个标签矩形离线线性 luma 0.101–0.922、均值约 0.5、15/24 ≥0.30；离线模拟旧算法与真机日志相关系数最高 0.63。**v1.0.205 阴影全 0 的直接原因尚未坐实，不能写成定论。**
  - 代码排查发现（`UI/LCOSLocalTextShadow.m`）：旧实现先用 `UIGraphicsImageRenderer` 渲染 64×64 小图，再建 `CGBitmapContext` 并翻转 CTM 二次绘制后读回；第二次翻转疑似把网格上下镜像，且 64×64 网格与手机壁纸视图宽高比不一致，缓存只按 image 指针、不随视图尺寸变化；真机还缺少网格与采样值日志，无法证实。
  - 修复：整文件重写 `UI/LCOSLocalTextShadow.m`，保持公开 API 与阈值 0.30 不变。改为单一 `CGBitmapContext`（sRGB、8bpc、`kCGImageAlphaPremultipliedLast|kCGBitmapByteOrder32Big`），按壁纸视图尺寸每 4pt 约一格（440×956→110×239），先铺黑底，再把壁纸按 ScaleAspectFill 用 UIKit 坐标绘入（缓冲第 0 行对应视觉顶部，不再二次翻转）；读回 sRGB 后经 256 项 LUT 一次转线性并按 Rec.709 求 luma。采样改为 `[wallpaperView convertRect:screenRect fromView:window]` 的壁纸本地坐标，外扩 2pt、裁到视图 bounds 后取格平均；缓存键改为 image+视图尺寸，失效时释放网格并打日志；前 8 个有效查询打采样日志。`.h` 注释与 `LCOSLauncherView.m` 换壁纸注释同步更新。**是否真机生效仍待日志与照片确认，本版不写 `[已真机验证]`。**

## 2. 改动清单

- `UI/LCOSLaunchCoverWindow.m`：`-prepareWithLauncher:` 与 `-destroyCover` 直接复位 `_handoffBackdropHidden`；`-setHandoffBackdropHidden:` 直接写 ivar，删除递归写法。
- `Core/LCOSLaunchCoordinator.h/.m`：删除 `LCOSLaunchVisualsDisabled`；新增 `LCOSLaunchPlaceholderSkipPending`、`LCOSClearPlaceholderSkipIfPending:`；`startHotAnimation`/`startHotLaunchAnimationForTask:` 返回 `BOOL`；`prepareLaunchCurtainForModel:` 一次性降级分支；`noteLaunchTapForModel:`/`holdHotLaunchStartForTask:`/`prewarmLaunchImages:` 去掉安全模式拦截；`auditPreviousLaunch` 改为只置一次性标记；日志改为 `placeholder curtain skipped one-shot ...` 与 `placeholder curtain skip cleared reason=...`，删除旧 safe-mode 文案。
- `Background/LCOSShellController.m`：`presentTask:` 调整落地观察者/探针顺序与条件；`startHotAppearanceIfSceneReadyForTask:` 处理 `!armed` 并立即 `animation-skipped`；`finishAppearanceZoomWithReason:` 出口分类与注释补入 `animation-skipped`，圆角归零 0.5s 统一；不新增其他状态变量。
- `Core/LCOSCore.m`：两处旧“安全模式”注释改成一次性占位卡降级描述。
- `UI/LCOSLocalTextShadow.h/.m`：整体重写（单 context、等比例网格、sRGB LUT、本地坐标、image+尺寸缓存、自检日志）；公开 API 与阈值不变。
- `UI/LCOSLauncherView.m`：仅换壁纸处注释更新为“清掉局部亮度网格缓存并打日志”。
- `RELEASE_VERSION`：`1.0.205` → `1.0.206`；`RELEASE_NOTES.md` 整文件替换为本正文。
- **文档同步**：`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。

### 删除清单

- 删除 `LCOSLaunchVisualsDisabled` 静态变量及全部安全模式分支/拦截（`noteLaunchTapForModel:`、`startHotLaunchAnimationForTask:`、`holdHotLaunchStartForTask:`、`prewarmLaunchImages:`、`prepareLaunchCurtainForModel:`、`kickoffLaunchVisuals` 旧分支）。
- 删除旧 safe-mode 日志文案：`placeholder curtain disabled for this session`、`curtain skipped (safe mode)`、`kickoff without a curtain`。
- 删除旧 `LCOSLocalTextShadow.m` 的 64×64 双 context/二次翻转实现与旧静态数组缓存。
- 无整文件删除；无死代码/无调用声明残留（新增私有方法已在类扩展前置声明）。

### 未改项

- 启动时间轴仍为 0.34s easeInOutCubic、首帧空档 0.05s、`removedOnCompletion=YES`、token 身份/generation/cold 校验；卡片/过渡圆角 62、全屏落定 0 的契约与 0.5s 延迟不变；冷揭盖 0.12s 淡出；回桌面 0.28s 跟飞+0.13s 回弹；图标跟飞键与窗口层级；`edge-cancel`/`edge-rejected` 既有行为；阴影阈值 0.30 与黑 alpha 0.6/blur 2.5/offset(0,1) 参数。
- 主线程卡顿不纳入本版。

## 3. 判据日志

- **冷启首应用**：应见 `animation token installed gen=1 cold=1`、`LCOS Launch: launch icon follow start reason=cold-kickoff ...`、`LCOS Launch: cover backdrop hidden=1 reason=launch-icon-follow ...`；其后有 `card animation started`。不应再出现 `previous session died in launch visuals`、`curtain skipped (safe mode)`、`kickoff without a curtain`；无新 ips。
- **正常重开/热启动**：`animation token installed gen=1 cold=0`、`task animation armed from=... scale=... to=... begin=... total=0.34s gen=1`、`task animation started ...`、`landed reason=animation-complete finished=1 cold=0 ...`、`appearance finish reason=animation-complete cold=0 natural=1 ...`；落地后 `guest corner zero scheduled radius=0 delay=0.50s reason=fullscreen-hot ...`，0.50s 后 `guest corner zero apply radius=0 reason=fullscreen-hot delay=0.50s ...`。
- **无 token 热出场**：`hot appearance animation unavailable (no token installed) -> animation-skipped cold=0 ...`，紧接 `appearance finish reason=animation-skipped cold=0 natural=0 expose=1 ...` 与 `guest corner zero scheduled radius=0 delay=0.50s reason=expose-animation-skipped ...`，不再等 `fallback-4s`。
- **冷启揭盖**：冷落地后等首帧，`appearance finish reason=animation-complete cold=1 natural=1 holding card=...`；首帧就绪后 0.12s 淡出，`fullscreen-reveal` 调度 0.5s 后归零。
- **一次性降级**：若上次确实死在起播：`previous session died in launch visuals at step=...; next placeholder curtain skipped once (...)`，随后 `placeholder curtain skipped one-shot after previous launch crash; icon follow and task animation stay on`、`timeline armed cold=0 ...`、`task animation armed ...`；下次热动画成功装组出现 `placeholder curtain skip cleared reason=hot-animation-armed`。不应再整进程禁动画。
- **阴影自检**：网格建成应见 `LCOS TextShadow: grid built image=... orient=... view=... grid=... mean=... min=... max=... top=... bottom=... cost=...ms t=...`；标签采样前 8 条 `LCOS TextShadow: sample #N rect=... local=... luma=... cells=x[..] y[..] count=... t=...`；换壁纸先见 `cache invalidated hadGrid=1 grid=...`，随后重建网格并重新打采样；每个图标仍见 `LCOS AppIcon: local shadow app=... luma=... shadow=%d rect=...`。
- **阴影效果判定不能只看日志**：需真机照片/截图对照亮壁纸、暗壁纸与深浅混合壁纸，确认标签出现黑柔边阴影且深色区不出现。

## 4. 真机验收点（`[待真机验证]`）

1. **A 冷启稳定性**：连续 3 次冷启进入桌面并打开首个应用，LiveContainer 不退出、无新 ips；日志有 `cover backdrop hidden=1` 且无递归栈；`launch.step` 正常删除无残留。
2. **B 启动动画**：冷启动应看到起播卡与真实图标随卡片放大（`cold-kickoff`），热启动应看到 task 从图标位放大到全屏（`task animation armed`/`landed`）；重开应用不再因上次崩溃而全程无动画；图标跟飞不缩小、不回弹、不飞回，卡片不透明后复位。
3. **C 圆角延迟观感**：热启动自然落地后约 0.5s 归零（日志 `scheduled` 后 ≤0.55s `apply ... radius=0`）；冷启动揭盖后约 0.5s 归零（从 0.12s 淡出完成起算，≤0.70s）；缩放返回应用的 `edge-cancel` 回弹后 0.5s 保持正常；`gesture-handoff` 接管时圆角保持 62 不提前归零；等待不应再长到 4s 以上。
4. **D 局部文字阴影**：换壁纸后日志出现 `grid built ... mean=0.3–0.6`、底部/浅色区 `shadow=1`、深色区 `shadow=0`；照片上亮处标签有黑色柔边阴影、暗处没有；换壁纸触发 `cache invalidated hadGrid=1` 并重建，切页/页缩放回 1.0 刷新当前页。
5. **不回归**：回桌面图标跟飞与回弹、后台卡片、边缘手势取消/拒绝、无启动图冷启动、覆盖层销毁重建、现有圆角漏光修复均保持既有表现；若阴影仍不生效，以新日志的 `grid` 与 `sample` 数值为准继续排查，不把推测当定论。
