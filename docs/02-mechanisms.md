# 02 · 机制

## 1 启动与起播链路

1. **点击那一刻**：桌面把被点图标压暗并记下点击锚点与启动请求；v1.0.200 起桌面空闲时 cover 空窗已提前上屏（`hidden=NO`，rootView 隐藏、clear、不可交互、不能成为 key/focused），点击时只需拍快照/挂卡；点击当下先 `LCOSHostSetGuestCornerRadius` 预写本轮出场圆角（`presentTask` 再写一次）。冷启动由 `LCOSLaunchCoordinator` 建起播卡，卡与任务/桌面同挂宿主窗口 root 最上层；热启动不建卡，只在点击时记 anchor [契约；代码事实·v1.0.198/200；`UI/LCOSLaunchCurtain.m`、`UI/LCOSLaunchCoverWindow.m`、`Core/LCOSLaunchCoordinator.m`、`UI/LCOSLauncherView.m`]。
2. **任务入场**：`LCOSShellController presentTask:` 计算 `appearing`；从桌面打开一律播出场（不靠 `hidden`/`alpha` 判断，避免回桌面后再点同一应用没有缩放），随后 `activateTask:`、按来源与图标矩形决定是否 `iconZoom` [代码事实·v1.0.196/198；`Background/LCOSShellController.m`]。v1.0.198 起冷热启动的视觉起点统一由协调器记录；热启动不再创建或接管透明卡。
3. **几何与预落定**：`appearanceZoomActive` 先置位再激活；把任务全屏几何无动画归一，写客场景布局尺寸与安全区（`settleSceneSettingsForTaskView:`）；期间结构式全屏与 settings 写入被挡住。取桌面图标矩形（68.5pt）作为起点；取不到时退化为中心 0.92 放大 [契约·v1.0.185；代码事实·v1.0.196]。`LCOSVirtualWindowCoordinator -LCOSFBSceneConfigureParameters` 把宿主 settings block（多次 update 按序收集）与最终 apply 合并进同一个 `updateSettingsWithBlock:`；`LCOSApplyFinalGuestSettings` 逐字段读回比较，只有变化才写 [代码事实·v1.0.197]。
4. **起播态**：冷启动卡负责画面，task 模型恒全屏 identity、alpha=0、交互关；热启动 task 模型恒全屏 identity、alpha=1、交互关，由 task.layer 直接从图标位缩放到全屏。卡与 task.layer 只挂一组 `CAAnimationGroup`（0.34s easeInOutCubic、首帧空档 0.05s）；组与三个关键帧都 `removedOnCompletion=YES`（保留 `fillMode=Both`），模型直接设到终点，alpha 恒由 `LCOSLaunchTimelineCardAlphaForElapsed` 计算。每次安装生成新 `LCOSLaunchAnimationToken`（身份＋generation＋cold）作废旧 token；主动撤销（remove/reset/cancel/reveal）前先 `invalidateLaunchAnimationWithReason:`；不再有显示链接逐帧写几何或第二条时间轴。v1.0.200 起冷启动 cover 来自空闲上屏态：`prepareWithLauncher:` 记录 `alreadyOnScreen`、显示 rootView 并置 `prepared=YES`；`prepared` 的 cover 不被空闲预热复用/改写，残留 `prepared` 或异 scene 由 `coverForLaunchWithLauncher:` 销毁重建 [契约·v1.0.186]；`[代码事实·v1.0.199/200]`。
5. **首帧与揭盖**：客进程 reporter 写单行首帧戳与安全区；宿主只等有效首帧戳（晚于本次点击时刻）、安全区与几何，不等待第二行 [代码事实·v1.0.194/198；`Core/LCOSAppearanceBridge.m`、`Background/LCOSShellController.m -pollAppearanceFirstFrameForTask:deadline:polls:`]。冷启动落地不撤卡，先 `cover freezeCurtainToStaticBlack` 只冻结卡底启动图；卡后桌面快照/页面/模糊层保留原样，不改窗口层级/时长/揭盖。首帧/安全区/几何就绪后再 0.12s 淡出揭盖；未就绪时保持全屏静态。热启动动画完成即结束出场并恢复交互 [代码事实·v1.0.200]。
6. **回调身份与落地**：`-animationDidStart:`/`-animationDidStop:finished:` 只认安装时发的 token（weak timeline、generation、cold）：timeline 已释放、active=NO、token 非当前或 generation 不符时记 `animation token discarded event=start|stop ... reason=inactive|identity|generation|invalidated` 并丢弃；通过校验记 started/landed。只有 `finished=YES` 才清 token、读 presentationLayer、置 `landed=YES` 并在主队列通知壳 `launchAnimationDidLand:`；`finished=NO` 只记 `animation finished=0 discarded ... (fallback waits)` 后返回，不再按 presentationLayer 续接关键帧，未落地时由冷启动 4s 露出式兜底收尾。不使用 `completionBlock` 作落地信号 [代码事实·v1.0.199；`Core/LCOSLaunchCoordinator.m`、`Background/LCOSShellController.m`]。
7. **超时兜底与出口分类**：冷启动 4s `fallback-4s`、8s `timeout-8s` 走露出式兜底（取消动画组、task 写规范全屏 identity/alpha=1/交互开、撤卡撤 cover）；首帧等待 2s 只告警、5s 无有效首帧标记 ready（仍等落地）；回桌面（`return-home`）、任务退出（`task-exit`）、新任务顶替（`superseded`）、后台页（`switcher`）走 abort 不露任务；`showBackground` 撞上冷启动未揭盖时先 abort 再 `returnHome` 回桌面；应用切后台（`background`）走露出式兜底 [代码事实·v1.0.199；`LCOSShellController.m`]。
8. **cover 空闲上屏与 scene 约束**：v1.0.200 起空闲预热窗口已上屏（`hidden=NO`；rootView 隐藏、`accessibilityElementsHidden`、clear、不可交互、window 不能成为 key 或 focused），渲染表面随窗口常驻；windowScene 在空闲态绑定。`prewarmForLauncher:` 对同 scene 空闲窗复用，对异 scene 或 `prepared` 的 cover 不碰（异 scene 销毁重建）；`prepareWithLauncher:` 绝不对可见窗口重设 scene。`prewarmLaunchCoverWithLauncher:` 下一 runloop 建窗上屏（每 0.05s 重试至多 6 次），0.30s 只保留启动图预热；`destroyCover` 收尾及回前台 `UIApplicationDidBecomeActiveNotification` 在桌面可见、无 cover、无当前冷卡时重建空窗。起播、揭盖、导航条淡入前仍确认目标 `UIWindowScene.activationState == ForegroundActive`，不满足则挂起并监听 `UISceneDidActivateNotification` 重试 [代码事实·v1.0.198/200；`UI/LCOSLaunchCoverWindow.m`、`Core/LCOSLaunchCoordinator.m`、`Background/LCOSShellController.m`、`Core/LCOSCore+Edge.m`]。

## 2 揭盖与出场收尾

- 冷启动揭盖条件：`appearanceActive && appearanceCold`、动画组已落地、`appearanceContentReady` 为真；`revealAppearanceContentForTask:` 启动 0.12s 淡出，完成时先记 `BOOL stillActive = strongSelf.appearanceActive`，只有仍 active 才 `LCOSLaunchProbeEnd(@"reveal-complete")`，再 `removeAppearanceCurtain`、`resetAppearanceState`、清 `appearanceZoomActive`。若目标 scene 非前台激活，挂起等 `UISceneDidActivateNotification` 再重试 [代码事实·v1.0.199；`Background/LCOSShellController.m`]。
- 动画落地动作（`finishAppearanceZoomWithReason:@"animation-complete"`，自然出口）：冷启动在 CATransaction 内关隐式动画、归一 task 全屏 identity、alpha=0/交互关；cover `freezeCurtainToStaticBlack`（只冻结卡底启动图，卡后桌面快照/模糊保持）；不撤卡、不取消协调器，`appearanceContentReady` 已为真则立即 `revealAppearanceContentForTask:`。热启动归一 task 全屏 identity、alpha=1/交互开，取消协调器、撤卡、停探针、清 `appearanceZoomActive`、清出场状态并 `ProbeEnd`。
- 露出式兜底（`fallback-4s`/`timeout-8s`/`background`）：先失效回调 token，再在 `disableActions` 事务里写 task 规范全屏 identity/frame、alpha=1、交互开，撤销协调器/摘卡/撤 cover，`flush` 后清出场状态与 `appearanceZoomActive`，`ProbeEnd(reason)`；日志带 `natural=0 expose=1` [代码事实·v1.0.199]。
- abort 出口（`return-home`/`task-exit`/`superseded`/`switcher`）：`abortAppearanceWithoutExposingTaskWithReason:` 只清 scene 重试、失效 token、停探针、`cancelLaunchCurtain`、撤 curtain/cover、清 `appearanceZoomActive`、`resetAppearanceState`；绝不写 task 的几何/alpha/可见性、不 commit/flush；`returnHome` 首行调用它，`hostTaskDidExit`/`presentTask` 顶替也改走它；`showBackground` 撞上出场先 abort，冷未揭盖则记日志后 `returnHome`；日志带 `appearance abort reason=... (task untouched)` [代码事实·v1.0.199]。
- 动画期间禁止其他代码写 `task.layer` 几何/position/opacity 或 `removeAllAnimations`；起手手势交接完成后，`prepareTaskStage` 无条件 `[task.layer removeAllAnimations]`，并把规范全屏几何/Identity/alpha=1/hidden/圆角/交互写入 `taskState`（不写 task 当前模型，task 交互先关）；几何锁只读恒全屏模型 [代码事实·v1.0.199]。
- 手势交接（热出场 `handoffHotAppearanceForGesture`）：采样 task 的 presentationLayer 得 S0/C0/A0（S0≤0.02 回退 1.0，C0 非 finite 回退 task.center，A0 clamp[0,1]），按两段缩放曲线反解 `p0=LCOSGestureProgressForScale(S0, LCOSSwitcherCardScale)`；失效 token、停探针后，在同一 `disableActions + performWithoutAnimation` 事务里把 task 模型写回 S0/C0/A0 并 `cancelLaunchCurtain`，`flush` 后清 `appearanceZoomActive`、`resetAppearanceState`、`ProbeEnd(@"gesture-handoff")`。拖动与松手进度统一为 `p=p0+travel/距离`，缩放 `LCOSGestureScaleForProgress(p)` 且封顶 S0；取消回应用 0.20s 动画同时写回 transform/center（`taskState` 记录的规范全屏中心）/alpha/圆角；回桌面收缩从当前 `activeTask.transform.a` 继续缩；`gestureBaseScale` 初值 1.0，`initWithOverlay:fromLCOS:` 与 `resetTransition` 都会复位 [代码事实·v1.0.199]。
- 手势交接（冷启动）：已揭盖时只失效 token、停探针、清 `appearanceZoomActive`、`resetAppearanceState` 并 `ProbeEnd(@"gesture-handoff")`，不动 task、不撤正在淡出的 curtain（由 0.12s completion 检查 `appearanceCurtainView == curtain` 自清理）；未揭盖时只置 `coldLaunchSwipePending=YES`/`transitionActive=YES` 并记日志，不 `prepareTaskStage`、不写 task/桌面/窗口/导航条/几何/alpha、不碰 appearance/probe/token；Changed 只记 travel；Ended/Cancelled/Failed 单独分支：`home` 调 `returnHome`（内部 abort 不露任务、不播 shrink），否则 `resetTransition`，绝不调 `finishTransitionHome:NO` [代码事实·v1.0.199]。
- 删除旧收尾混用：`return-home`/`task-exit`/`superseded`/`switcher` 不再走 `finishAppearanceZoomWithReason:`；只有自然落地、露出式兜底、abort 三类出口（见上）[代码事实·v1.0.199]。
- `appearanceZoomActive` 由出场状态机置位；v1.0.199 清除入口为揭盖完成、露出式兜底、abort 收尾、手势交接（热/冷已揭盖）；淡出期间新出场换卡时不碰新锁 [代码事实·v1.0.199]。

## 3 探针与判据（v1.0.198 起，v1.0.200 增补）

- **全程事务探针** `Core/LCOSLaunchProbe`：`presentTask:` 决定出场时 `Begin`；关键节点 `Mark`：`reveal-pre`、`landed`、`content ready` 等；收尾 `End` 带原因。日志前缀 `LCOS LaunchTx:`：`begin source=...`、`mark phase=...`、`end reason=... dur=...ms`；事务最长 10s 自动 `End(@"auto-timeout")`，新 `Begin` 以 `superseded` 结束旧事务 [代码事实·v1.0.198]。
- **双口径心跳**：主队列 8ms 心跳 + CADisplayLink 心跳；两者都断 >20ms 才记 `LCOS LaunchTx: main stall begin/end`（保留真 stall 判据）；仅主队列断而 display link 仍在，记 `heartbeat starved (display link alive)`，不当作主线程停顿 [代码事实·v1.0.198；`Core/LCOSLaunchProbe.m`]。
- **出场只读探针** `sampleAppearanceFinishProbe`：每帧采样有动画层走 presentationLayer，无动画标 `(model)`；display link 间隔 >40ms 即使 state 不变也打一行；每 250ms 一条心跳；每行带 cover/host/overlay/edge/task 的 windowScene、activationState、hidden 信息；`content ready`/`landed` 日志只作信息，不再阻塞揭盖 [代码事实·v1.0.198；`Background/LCOSShellController.m`]。
- **首帧戳时效**：宿主直读共享文件；首帧戳 `<= now+1s`、且不早于本次点击时刻（20ms 容差）才有效；拿不到点击时刻时退回 3s 新鲜度；2s 无有效首帧只告警，5s 才 fallback ready [代码事实·v1.0.198；`pollAppearanceFirstFrameForTask:deadline:polls:`]。
- **落地 hold（原止血清收窄）**：冷启动正常落地后，若仍有不透明卡且 `coverContainingCurtain:` 命中，只调 `LCOSLaunchCurtain -freezeBaseToStaticBlack` 把卡底启动图冻成纯黑并释放启动图；不再清快照宿主、不把壁纸改黑、不隐藏 pageHost/blur，卡后桌面快照/模糊保持；幂等，仍等首帧就绪后 0.12s 揭盖，日志 `cover hold curtain=... desktopBehind=1` [代码事实·v1.0.200；`UI/LCOSLaunchCoverWindow.m -freezeCurtainToStaticBlack`、`UI/LCOSLaunchCurtain.m`]。
- **v1.0.199 判据日志**：`animation token installed ... gen=... cold=...`、`animation token invalidated reason=...`、`animation token discarded event=start|stop ... reason=inactive|identity|generation|invalidated`、`animation finished=0 discarded ... (fallback waits)`、`animation started/landed ...`；`appearance finish reason=... cold=... natural=... expose=...`、`appearance abort reason=... (task untouched)`、`appearance active YES->NO ...`；`hot appearance handoff to gesture S0=... C0={...} A0=... p0=... task=...`、`cold launch swipe pending arm/changed/ended ...`、`cold launch swipe handoff (revealed fade) task=...`、`cold launch swipe ended ... home=...`、`edge cancel return to app center={...} transform=... alpha=...`、`edge release travel=... progress=... scale=... v=... -> app|background|home`；`LCOS Launch: animation group finished=1 ...` 与壳 `launchAnimationDidLand` 的 landed 行 [代码事实·v1.0.199]。
- **v1.0.200 判据日志**：`LCOS Launch: cover prewarmed onscreen=1 reused=0|1 ...`、`cover became visible`、`cover prepared ... alreadyOnScreen=...`、`cover hold curtain=... desktopBehind=1`、`cover destroyed`；`LCOS Appearance: host set guest corner radius=... guest=...`、`corner observer installed windows=... applied=...`、`guest window corner radius=...`；`LCOSShell: home shrink center scale=... from=... iconSide=... center={...}`。验收看：点击前后 `cover prewarmed onscreen=1` 与 `cover became visible` 已出现，点击时 `cover prepared ... alreadyOnScreen=1` 且不再新建窗口；落地 hold 后 `desktopBehind=1` 且页面/模糊仍可见；冷/热回桌面首帧卡片圆角为 62（客人日志有 `guest window corner radius`）；无图标回桌面出现 `home shrink center` 且曲线/淡出与有图标路径同源 [代码事实·v1.0.200]。
- 真机状态：v1.0.198 首次真机验证失败 [日志/录屏证实（现象）]：热启动拖动时任务 presentation 恒 1.000、松手跳变、约 1.4s 不回位；冷启动等不到落地由 4s 兜底露出；Arcane 冷启动自然落地后返回桌面。v1.0.199 真机验证失败 [日志/录屏证实（现象）]：冷启动看不出缩放（卡出现时已接近全屏，像直接黑屏后应用淡入）；冷启动回桌面卡片无圆角、缩到一定程度才变圆；左划跟手无圆角；切后台再回来仍无圆角；热启动与热启动回桌面正常。v1.0.200 效果 `[待真机验证]`；本版不再用模型时间戳与呈现层比较决定落地/揭盖，落地只认当前 token 的 `finished=YES` 回调。

## 4 回桌面

- 多任务应用内右缘左滑可回桌面；从 LCOS 桌面启动的回 LCOS 桌面，从 LiveContainer 原生界面启动的回原生界面 [契约]。
- 回桌面是启动时间轴的严格反向（总 0.28s）：alpha 1 缩到最小卡，再缩到图标大小同时淡出；落点用精确图标矩形（v1.0.185 删 0.94），恢复时 0.94→1.0 回弹（v1.0.186）[契约；代码事实·v1.0.196；`Background/LCOSShellController+Edge.m`]。
- 回桌面只恢复/重排几何与层级，不解锁几何锁；任务真正退出才解锁 [契约·v1.0.170；代码事实·v1.0.196]。
- 无图标回桌面（当前页找不到该应用图标）：v1.0.200 起落点仍为屏幕中心，但缩放/淡出与有图标路径共用 `kLCOSHomeTotalDuration`（0.28s）、`CurveEaseInOut`、`LCOSInstallHomeAlphaFade` 与 `LCOSHomeFadeKey` 起点/完成顺序（completion 先模型 alpha=0 再撤 key，再 `returnHome`）；终点 scale=`[LCOSLayout value:@"iconSize"] / activeTask.bounds.size.width * kLCOSHomeLandingScale`（下限 0.05、不超过 currentScale；宽度<1 回退旧 `currentScale*0.86`），落点 `overlay.bounds` 中心，不播图标回弹；日志 `LCOSShell: home shrink center scale=... from=... iconSide=... center={...}`；取消回应用分支先清 `LCOSHomeFadeKey` 再做 0.20s 复原 [代码事实·v1.0.200；`Background/LCOSShellController+Edge.m`]。
- 标准模式应用（standardGuest）不提供导航条/返回/后台；桌面三指下滑回原生界面，由桌面手势处理 [契约；`navigationMode`]。

## 5 后台页与切换

- 后台页 `Background/LCOSBackgroundView` 用 **4 张活任务视图** 做卡片：1 号卡到 4 号卡；1 号卡画面 80%，2–4 号 100%；卡片无阴影、标签随卡片同步移动 [契约；代码事实·v1.0.196；`Background/LCOSBackgroundView.m`]。
- 后台背景只有桌面页自身一层 26pt 纯高斯模糊，全应用无第二层材质、不额外压暗；`LCOSLauncherView.m` 中 `kLCOSDesktopBlurRadius = 26.0` [代码事实·v1.0.183；v1.0.195 复核]。
- 桌面/应用起手横滑进入后台：从桌面起手时桌面页 1.0→0.93 并随距离 0→1 模糊（行程为屏宽 10.5%，440 宽约 46pt）；松手位移≥8（或≥4 且速度<-120）才进后台 [代码事实·v1.0.196；`LCOSShellController+Edge.m`]。
- 应用内横滑：起手左偏即连续缩小、不设 8pt 门槛；进度距离 `MAX(48, 屏宽*0.24)`；v1.0.199 松手按缩放档位判定：`band=(1-cardScale)*0.5`，`appliedScale > 1-band` 回应用（`finishTransitionHome:NO`），`appliedScale < cardScale-band` 回桌面，其余进后台；快滑 `travel>24 && velocity<-120` 直接回桌面；热启动出场中途起手时 `progress=gestureBaseProgress+travel/距离`，`appliedScale` 封顶 `gestureBaseScale`（S0）；同一次手势只产生一个结果，抬手尾巴不再反转 [契约；代码事实·v1.0.199；`LCOSShellController+Edge.m`]。
- 后台页没有导航条（`edgeBarVisible=NO`），但触摸面仍开（`edgeSurfaceEnabled=YES`）；右缘左滑（翻译量）≥40pt 回桌面，只做一次干净切换，不跟手缩放、不碰卡片 [契约·v1.0.133；代码事实·v1.0.196]。
- 卡片区与空白区手势一致：左右翻页、上滑退出应用、下滑松手回卡片位、点击回应用；按住当前卡时整排跟手左移、过半个卡位焦点进一张，未过弹回；上滑关闭不播宿主原生翻页动画 [契约；`Background/LCOSBackgroundView`、`LCOSShellController`]。
- 从后台点卡回应用时其他卡片随目标卡一起放大，左/右侧卡分别向左右滑出屏幕；右侧卡在应用卡上方右移出屏 [契约]。

## 6 导航条、边缘层与手势

- **模式**：`navigationMode` 分 Desktop、LiveContainer、MultitaskApp、StandardApp、Background。桌面、原生界面、多任务应用都有导航条；后台页与标准模式应用无导航条 [契约；代码事实·v1.0.196；`Core/LCOSCore+Edge.m:128-160`]。
- **边缘层**：独立 `LCOSEdgeWindow`（`UIWindowLevelAlert-1`），内含 `LCOSEdgeContainerView` 与固定 `LCOSEdgeZone`；`-setEdgeChromeTransform:` 只作用于导航条容器，当前恒为 identity；模态页面出现时整层退出 [代码事实·v1.0.130/196]。
- **触摸面**：右缘热区由 `LCOSEdgeZone` 直接接收触摸（不再依赖 overlay 的 `shouldReceiveTouch`）；宽度 `MAX(32, 屏宽*0.07)`，垂直范围 150+88=238（条高 150、上下各扩 44）；落在热区内的手指不穿透给应用，宁可靠边缘暂时收不到也不穿透 [契约；代码事实·v1.0.127/196]。
- **导航条**：23×150，靠右 2pt 垂直居中；平时空闲 alpha 0，手指落在触摸面立即点亮；淡入 0.18s CA opacity，hold 后 1.5s 调度淡出（0.3s）[契约；代码事实·v1.0.198；`LCOSCore+Edge.m` `fadeInEdgeBarThenHold:`、`fadeEdgeBar`]。
- **上屏与淡入**：导航条只在 Edge 窗口真正合成且目标 scene 前台激活后淡入；未就绪时把 hold 记到 `LCOSEdgePendingFadeInHold`、清掉 layer 动画并置 alpha=0，注册 `UISceneDidActivateNotification`，等 scene 激活与合成校验通过再补起。淡入为单条 CABasicAnimation layer opacity 0→0.85、0.18s easeOut，模型立刻为 0.85；不是出场呈现门禁 [代码事实·v1.0.198；`Core/LCOSCore+Edge.m -fadeInEdgeBarThenHold:`、`resumePendingEdgeFadeInIfReady`]。
- **保活铺底**：32×150 纯黑 alpha 0.004；v1.0.137 起边缘窗口保活看绘制面积/内容，不看 alpha；铺底不接触摸，命中全给 `LCOSEdgeZone` [契约·v1.0.137；代码事实·v1.0.196]。
- **导航条手势**：手指按条滑动即连续缩小应用，不设门槛；最终由同一次手势决定回应用/进后台/回桌面，一次手势只给一个结果 [契约]、[代码事实·v1.0.196]。v1.0.199 起若起手时热出场仍在播，先把 presentation 的 S0/C0/A0 写回模型并从反解 p0 续算，交接后由 `prepareTaskStage` 记录规范全屏 `taskState`（不改写 task 当前模型）；若冷启动未揭盖，只置 pending、不碰任务/桌面/窗口，抬手判回桌面走 `returnHome`，否则 `resetTransition`，不调用 `finishTransitionHome:NO` [代码事实·v1.0.199；`LCOSShellController+Edge.m`]。
- **其它手势**：三指长按 1.0s 打开设置（只从 LCOS 自己的界面，`isGuestNavigation` 时直接返回）；LiveContainer Dock 单指上滑超过屏高 0.18 进桌面；桌面三指下滑超过屏高 0.18 回原生界面 [契约；`Core/LCOSCore+Gesture.m:20-30,115-150`]。

## 7 触摸门禁

- **同进程门禁**：后台页在台上时 `LCOSBackgroundGateActive=YES`；hook 的 `UIWindow hitTest/sendEvent` 对非 LCOS 窗口（类名不以 LCOS 开头且 level < `UIWindowLevelAlert-0.5`）不放行，避免应用/宿主偷吃事件 [代码事实·v1.0.196；`Core/LCOSCore+Window.m:290-380`]。
- **跨进程门禁**：宿主进后台时 `LCOSBackgroundGateHeartbeatBegin()` 每 0.5s 发 Darwin 通知 `com.ltyos.lcos.background.gate.on`；退场发 `.off`；客进程收到 on 置远程门禁，2s 收不到心跳自动解除，防止宿主崩溃锁死客应用 [代码事实·v1.0.153/196；`Core/LCOSCore+Window.m:294-380,607-640`]。
- **客盾**：客进程门禁期间给非 LCOS 窗口挂 `LCOSGuestTouchShield`，接住卡片区触摸并把归一化坐标写成共享文件＋Darwin 通知 `com.ltyos.lcos.guest.touch.bridge`；宿主读取后驱动后台页同一套手势，应用内容收不到手指 [代码事实·v1.0.153/196；`Core/LCOSCore+Window.m:435-640`]。
- 宿主自己会收到自己发的 Darwin 通知，回调里用心跳计时器与结束 1s 窗口过滤，避免把客进程刚打开的应用多锁两秒 [代码事实·v1.0.196]。
- 后台门禁只关应用窗口输入，不关 LCOS 自己的边缘层与后台页；后台页空白与卡片区触摸由 LCOS 接管 [契约]。

## 8 几何锁与原生 presenter

- `LCOSVirtualWindowCoordinator` 为任务锁几何（`lockGeometryForTaskView:`）：锁定时固定全屏 frame/安全区，跳过结构式重写；`unlockGeometryForTaskView:` 只允许 task-exit / native-exit；进后台、回桌面都不解锁（v1.0.169/170）[契约；代码事实·v1.0.196；`LCOSVirtualWindowCoordinator.m:891-920`]。
- 全屏安全区唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:`（v1.0.188 统一 31/3 与 62/34 两套旧值）；`expectedFullscreenFrame`/`expectedFullscreenInsets` 给宿主与客场景共用 [契约；代码事实·v1.0.188/196]。
- `appearanceZoomActive` 出场期间阻止几何/设置合并写；`appearanceLaunchPending` 让首拍 presenter 的 `zooming=1`（v1.0.195）；`hostTransformHold` 与 `switcherActive` 分别让宿主回弹看门狗与任务几何写入让路 [代码事实·v1.0.195/196；`LCOSVirtualWindowCoordinator.m:1666`]。
- `LCOSSetUpAppPresenter` hook 在 owner 首拍/复用窗口时按 locked/expected 全屏值重写宿主 presenter 与客场景；原生界面打开、重复打开应用走同一套锁，不重新布局、不放大 [契约；代码事实·v1.0.196；`LCOSVirtualWindowCoordinator.m` 约 1800 行]。

## 9 交互契约与视觉规格

- **应用内容边界**：多任务应用内除右缘导航条触摸面外，其余区域 100% 归应用自身操作（含三指及以上手势）；标准模式应用没有导航条、返回、后台 [契约；`LCOSCore+Edge.m` 模式判定]。
- **导航条一致性**：桌面、LiveContainer 原生界面、多任务应用共用同一个导航条实例与同一块触摸面；表现不依赖启动来源；后台页与标准模式应用完全隐去 [契约]。
- **启动/回桌面视觉**：卡固定 440×956、圆角 62，全程只等比缩放；卡内不放图标，alpha 跟行程；起播图标位→最小卡→全屏，回桌面严格反向并回弹；无第二次缩放/圆角跳变 [契约·v1.0.174/183/186]。冷启动可显示应用启动图，热启动不插占位卡 [契约]。无图标回桌面同样使用这条 0.28s 曲线与同一条 alpha 关键帧，只是落点为屏幕中心且不播图标回弹 [契约·v1.0.200]。
- **后台视觉**：卡片不透明只缩放；1 号 80%、其余 100%，无阴影；背景只有 26pt 纯高斯、无压暗；卡片从当前卡直接移动到后台位，不用透明淡出 [契约]。
- **时序铁律**：建卡、起播、发启动请求必须在同一次点击里完成，不押后到动画块；起播路径不得跑图标逐像素分析；坏掉最多没有动画，不能影响应用能否打开 [契约]。起播末尾需 `[CATransaction flush]` 把第 0 帧交给渲染服务器 [契约]。
- **未验证声明**：v1.0.200 的 cover 空闲上屏/prepared、`freezeCurtainToStaticBlack` 保留桌面快照、tap 预写圆角＋客侧重试/窗口通知、无图标回中心同曲线同 alpha，以及 v1.0.199 的 token 回调身份、`removedOnCompletion=YES`、出口分类（露出式兜底/abort）、手势交接与冷启动 pending、旧续接路径删除，以及 v1.0.198 的单 CA 时间轴、首帧/几何校验、Edge 0.18s CA 淡入、双口径探针和 v1.0.197 的 settings 去重目前均为 `[代码事实]`，效果 `[待真机验证]`；v1.0.199 真机失败现象见 §3；没有主人真机回报不写 `[已真机验证]`。
