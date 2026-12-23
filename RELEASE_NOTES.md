# LCOS v1.0.198

主题：**出场动画回归 CoreAnimation 单一时间轴——删除显示链接逐帧写模型、交接回写与呈现门禁；冷卡/热 task 共用一组 CAAnimationGroup，落地只认动画完成回调。** 保留 0.34s easeInOutCubic、首帧空档 0.05s、0.18s 导航条淡入、0.12s 揭盖、440×956/圆角 62、独立 cover 与静态黑止血；不改动画时长、不改窗口层级。

## 1. 根因与问题
- 旧实现由显示链接按模型时间逐帧写任务/卡几何，外壳按同一模型时间决定落地/揭盖；主线程首合或首帧阻塞时模型先到终点，屏幕仍在缩放，外壳撤卡/揭盖就出现“全屏无导航条→缩小→再放大”。v1.0.197 的呈现标记与门禁只能观测落后，不能消除两套时钟。
- 冷启动卡与热启动路径不统一（热启动要建/接管透明卡）；`finished=NO` 时存在继续逐帧写模型的风险；首帧戳可能读到上一轮旧文件；几何探针可能在客进程正常安全区重排时误报；主线程停顿探针只有单一口径，把主队列心跳饿死误判为真 stall；cover 在可见态重设 scene、Edge 淡入在窗口未上屏时白跑。

## 2. 方案
- **冷启动**（`UI/LCOSLaunchCurtain.{h,m}`、`Core/LCOSLaunchCoordinator.{h,m}`、`Background/LCOSShellController.m`）：卡只挂一组 `CAAnimationGroup`，模型直接到终点；删除显示链接逐帧时间轴与交接回写；冷启动 task 模型恒全屏 identity、alpha=0、交互关；落地仅由动画组 delegate `-animationDidStop:finished:` 通知壳（reason=`animation-complete`）；冷卡落地不撤卡，`freezeToStaticBlack` 后等有效首帧/安全区/几何就绪再 0.12s 揭盖，未就绪保持全屏静态；4s `fallback-4s` 与 8s `timeout-8s` 保留。
- **热启动**：不建透明卡，点击只记 anchor；`presentTask` 给 task.layer 挂同一组 CA 动画，task 模型恒全屏 identity/alpha=1、交互关，delegate 完成后打开；删除热启动透明卡创建/接管路径。
- **落地与异常收尾**（`Core/LCOSLaunchCoordinator.m`、`Background/LCOSShellController.m`）：不使用 `completionBlock` 当落地信号；`finished=NO` 且未到终点仅按 presentationLayer 换剩余时长 CA 关键帧（beginTime=now），绝不逐帧写模型；动画期间禁止其他代码写 task.layer 几何/position/opacity 或 `removeAllAnimations`；兜底收尾在 CATransaction 内关隐式动画、模型全屏 identity/alpha=1、撤卡与 task 动画后 flush；回桌面/进后台/任务退出/切后台页先结束出场。
- **首帧与几何**（`Core/LCOSAppearanceBridge.{h,m}`、`Background/LCOSShellController.m`）：客进程首帧只写单行（时刻+安全区）即撤显示链接；宿主每次直读，首帧戳须晚于本次点击时刻（20ms 容差）且不晚于 now+1s，拿不到点击时刻退回 3s 新鲜度；2s 无有效首帧只告警、5s 标记 ready、8s 超时。几何漂移探针要求圆角戳晚于本客进程启动、并等新首帧戳晚于本次圆角写入后才取 key window bounds/insets 基准，再按 0.05/0.20/0.40/0.80/1.50s 采样。
- **scene 与 Edge**（`UI/LCOSLaunchCoverWindow.{h,m}`、`Background/LCOSShellController.m`、`Core/LCOSLaunchCoordinator.m`、`Core/LCOSCore+Edge.m`）：cover 只在隐藏态绑定 scene；`prepareWithLauncher:` 绝不对可见窗口重设 scene；launcher/cover scene 不同时销毁旧 cover 重建；起播、揭盖、条淡入前确认目标 scene `foregroundActive`，不满足挂起并监听 `UISceneDidActivateNotification` 重试；`edgeActiveScene` 优先宿主主窗口/overlay/launcher；`fadeInEdgeBarThenHold:` 改单条 CA layer opacity 0→0.85、0.18s easeOut，未上屏/scene 非前台时记 hold、清动画、alpha=0 并挂 scene 激活 observer，合成校验通过后补起；条淡入不是呈现门禁。
- **探针与索引**（`Core/LCOSLaunchProbe.{h,m}`、`Background/LCOSShellController.m`、`Core/LCOSTaskRegistry.m`）：`LCOSLaunchProbe` 双口径心跳（主队列 8ms + CADisplayLink），两者同时断 >20ms 才记 `main stall`，否则 `heartbeat starved (display link alive)`；`sampleAppearanceFinishProbe` 无动画标 `(model)`、有动画读 presentationLayer 并带 key/beginTime/duration，display link 间隔 >40ms 即使值不变也打，每 250ms 心跳，每行带 cover/edge/task 的 windowScene/activationState/hidden；`content ready`/`landed` 退出判据日志只留信息；app index 从启动路径移出，仅揭盖完成 +0.4s、`showBackground` 同步及 +0.35s 兜底调用。

## 3. 删除清单
- 删除 `handOverFromAnimationWithScale:center:`、`stopScaleAnimation`、`prepareForTapReveal`、`fadeBaseInAlongScaleCurve`、`LCOSCurtainBaseFadeKey`、`takeLaunchCurtainWithElapsed`。
- 删除壳内显示链接状态与逐帧方法（`appearanceLink`、`appearanceTick:`、`startAppearanceLinkForTask:`）及交接/揭盖挂起状态（`appearanceHandoff*`、`appearancePendingReveal`、`appearancePresentation*`、`appearanceFastFallback`、`appearanceRevealPresentation` 等）。
- 删除 cover 呈现标记层、标记进度读取、落地/揭盖呈现门禁与 bar gate 分支（`presentationMarker*`、`appearanceCurtainPresentationProgress`、`appearanceBarPresentedAlpha`、`appearanceBarPresentationCaughtAt:`、`appearanceMorphSettledForTask`、`appearanceTaskPresentationIsFullscreen`、`appearanceTaskPresentationProbeForTask:`）。
- 删除 `LCOSHostAppearanceFirstFrameStamp`（带缓存旧接口）及 host 侧 settled 读取接口 `LCOSHostAppearanceContentSettledStamp`/`LCOSHostAppearanceContentSettledStampFresh`；只保留每次直读的 `LCOSHostAppearanceFirstFrameStampFresh`。
- 删除 `appearanceCurtainTask`、`appearanceCurtainShownAt` 与对应死分支；删除只写不读的 `dwellPoint`、`lastTaskIsBackground`、`startX` 与未实现的 `navigationZone` 属性。
- 删除冷启动热卡接管路径（`attachAppearanceCurtainForTask:`、`adoptAppearanceCurtain:`、`poseAppearanceForTask:`、`beginAppearancePresentationForTask:`）；删除旧症状判据 `window-jump`、`bar-presented-fell-back` 与失效注释。

## 4. 判据日志
- 起播/落地：`LCOS Launch: curtain up base=... from=... min=... total=0.34s fill=50ms begin=...`；`LCOS Launch: kickoff pending scene activation state=...` / `kickoff resumed after scene activated`；`launch animation landed finished=... cold=... scale=... center=... alpha=...`；`appearance finish reason=animation-complete cold=1 holding card=... contentReady=...`；`appearance reveal seam ...`；`appearance reveal complete card removed task=...`。
- 首帧/几何：`LCOS Appearance: guest first frame stamp=... insets=... t=...`（客进程单行）；`LCOS Probe: display link gap=...ms`；`heartbeat t=...`；`state ... cover[scene=.. act=.. hidden=..] host[...] overlay[...] edge[...] task[scene=.. act=.. winHidden=.. viewHidden=..]`；`LCOS Appearance: guest geometry drift at 0.05s ...`。
- 探针/Edge：`LCOS LaunchTx: main stall begin/end` 与 `heartbeat starved (display link alive)`；`LCOS LaunchTx: begin/mark/end ...`；`LCOS Edge: bar fade-in start hold=.. layer=opacity duration=0.19`（实际 0.18）；`bar fade-in deferred (window/scene not ready) ...`；`bar fade-in resumed (window on screen)`；`bar fade-in scene activated retry`；`bar fade-in completed hold=...`；`bar fade-in abandoned (window/scene off screen)`。

## 5. 未真机验证
- 本版代码已实现，视觉与手感 `[待真机验证]`。真机验收：3 次冷启动 + 1 次热启动，同时导出 `runtime.old.json` 与 `runtime.json`，并做 240fps 慢动作拍屏。
- 成功标准：从图标到全屏仅一段连续缩放，无第二遍/回缩/跳变，冷热一致；导航条 0.18s 准时淡入；无真 `main stall`（只有 heartbeat starved 行不算）；无 handoff mismatch；无 `anim=0` 被当 presentation；无 `.991–.323` 空白；无 geometry drift；app index 不落在揭盖窗口；landed 只来自 CA 回调；`window-jump`/`bar-presented-fell-back` 不再出现；单帧 `.892` 不复现。真机结果待主人回报，回报前不写 `[已真机验证]`。
