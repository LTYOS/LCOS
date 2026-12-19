# LCOS v1.0.191

主题：**启动卡与任务/桌面挂在同一个宿主窗口；交接按 presentation 回写；Edge 只在真的上屏后淡入；Dock 做视图级抑制；客场景首拍 settings 一次写全；配全程只读探针抓旧帧。**

## 1. 启动卡挂到宿主窗口（跨窗层级与坐标差）
- 现象：冷启点击卡先在 overlay、任务/桌面在宿主主窗口；宿主窗口一抬前，卡可能掉到应用后面，
  产生一帧"卡不见/闪一下"，回桌面时也会出现跨窗坐标差。
- `UI/LCOSLaunchCurtain.{h,m}`：新增 `+hostWindowMountEnabled`（`lcos_curtain_host_window`
  默认开启）、`+preferredContainerForOverlay:`、`-mountInContainer:`、`+reassertLayerOrder`；
  `didMoveToSuperview` 在卡被摘下时清掉静态挂载指针，避免布局收尾把僵尸卡重新挂回来；
  重挂到新容器前按旧父视图换算中心，动画中途换容器不跳位。
- `Core/LCOSLaunchCoordinator.m -prepareLaunchCurtainForModel:iconFrame:opaqueBase:`：容器
  bounds 与起点中心都按首选容器算；图标中心从 launcher 实际所在 window 换算到容器，宿主
  窗口或 overlay 两种起点都覆盖。已有任务激活失败分支补 `+restoreHostChromeAfterFailedLaunch`，
  不会把宿主 Dock 留在隐藏态。
- `Background/LCOSShellController.m -attachAppearanceCurtainForTask:model:`、
  `-adoptAppearanceCurtain:forTask:`：都挂首选容器，并按卡当前父视图换算任务中心；
  `-finishAppearanceZoomWithReason:` 有卡重启探针、无卡停止。
- `Core/LCOSCore+Lifecycle.m -reassertDesktopLayerOrder` 与 `Core/LCOSCore+Window.m -layoutSystemLayers` 收尾
  调用 `+reassertLayerOrder`，宿主重排后卡仍在最上层。

## 2. handoff 按 presentation 回写（单段缩放）
- 现象：冷启接管时若按模型值摆位，卡在"模型已是全屏、呈现层还小"的交界会先跳回终点，
  画面看起来全屏后又缩一次。
- `UI/LCOSLaunchCurtain.m -handOverFromAnimationWithScale:center:` 在同一事务里读取
  `presentationLayer.transform.m11` / `position`，随即撤掉 transform/position 关键帧并把
  同一组呈现值写回模型，再提交；同时暴露 `handedOverCenter`、`handedOverFromPresentation`。
- `Background/LCOSShellController.m -appearanceTick:` 用呈现层几何反推基准进度 `e` 与起点
  中心，写入 `appearanceLastEased`，`appearance handoff` 日志带 `fromPresentation=`。

## 3. Edge 真上屏门禁
- `Core/LCOSCore+Edge.m`：`refreshEdgeSurface` 在改 windowScene / hidden / 子视图之前先判断
  本次是否真的换场或揭窗，并在显式 `CATransaction` 里提交；需要门禁时挂 completion，再用
  1/60 秒节奏校验边缘层 presentation 与窗口状态。新增 `-beginEdgeCompositeGateWithReason:`、
  `-scheduleEdgeWindowCompositeValidationWithAttempt:`、`-validateEdgeWindowCompositeWithAttempt:`、
  `-resumePendingEdgeFadeInIfReady`、`-edgeWindowStateString`；淡入只认"真的上屏"的戳。
- 删除旧的 `LCOSEdgeCompositeAttempt` 对象式重试；改监听 `UISceneDidConnect/DidDisconnect`
  兜底场景切换。

## 4. Dock 视图级抑制
- `Core/LCOSVirtualWindowCoordinator.{h,m}`：通过 `MultitaskDockManager` 的 hostingController
  拿到真实 Dock 视图并缓存（`cachedHostDockView`），抑制期间直接强制 `hidden`、清动画，
  记录 `weHidHostDockView` 只在真是我们藏的时候才恢复；给 Dock 视图的父类链挂
  `didMoveToSuperview` 钩子，宿主把 Dock 换层/放回来时当场复检。
- `Core/LCOSTaskRegistry.m` 在任务初始化完成前调 `-handleGuestInitializationCallback`：
  安装钩子、记录 keyWindow 手势并在必要时把 LCOS 长按手势补挂回 keyWindow；
  后续第 0/1/2 个主队列 runloop 各复检一次。
- `LCOSShowDock` 抑制时直接不显示并复检隐藏；`LCOSHideDock` 抑制时也走隐藏；抑制结束或
  失败回滚时恢复视图。`setHostChromeSuppressed:` 的"已经未抑制"分支补恢复视图；重复的
  `set YES` 不再无条件调 `hideDock`，只在宿主确实又把 Dock 摆出来时才再收一次。

## 5. 多应用首拍 settings 最终化
- `Core/LCOSVirtualWindowCoordinator.m` 新增统一写入函数 `LCOSApplyFinalGuestSettings`：
  frame `440×956`、periphery/safeArea `{62,0,34,0}`、圆角 `62`、`statusBarDisabled=YES`，
  每个字段单独 `respondsToSelector` 并返回实际写入字段串，任何 iOS 版本少 setter 只少写
  该字段，不会打断首拍。
- 四个入口都走同一组最终值：`-setUpAppPresenter`、`-[FBScene configureParameters:]`
  （新钩子 `LCOSFBSceneConfigureParameters`）、`-LCOSAppSceneUpdateSettings`、
  `-LCOSFBSceneUpdate`；`LCOSSetUpAppPresenter` 用 `@try/@finally` 维护
  `LCOSSetUpAppPresenterInProgress`，内部 configure 钩子也能在首拍写入最终 settings。
- 起播前先装 safe area hook、非全屏任务在出场期间装全屏约束；只对登记的客 scene
  （或尚未登记时的出场兜底）改写，后台其他应用 scene 不被误写。`configureParameters:`
  外层异常记录后原样抛出，不吞异常也不重试 orig；settings 写入异常记录日志后继续。

## 6. 全程只读探针
- `Background/LCOSShellController.m`：从 `-startAppearanceLinkForTask:` 起用独立
  CADisplayLink 每帧采样，改为 `LCOS Probe: state` 行，值变化才写；覆盖整个出场、落地
  与揭示淡出，1.5 秒自动停，`dealloc` 停止探针；`finishAppearanceZoomWithReason:` 有卡
  重启、无卡停止。
- 探针记录卡模型/presentation 的 transform、center、alpha、动画 key 与 beginTime；任务、
  宿主窗口、overlay、Edge 窗口、Dock 视图与 manager 状态、桌面 pageScale/backdrop。
- `old frame detected` 只在卡的 transform/position 关键帧已经不在、模型 scale ≥0.99
  而呈现仍明显更小时触发；揭示淡出的 opacity 动画不再把这段窗口误判成"仍在起播"。
  `LCOSShellController+Private.h` 删掉旧的 `appearanceProbeObserver`，改为
  `appearanceProbeLink`、`appearanceProbeLastWindowState`、`appearanceProbeOldFrameLogged`。

## 删除与合并
- 删掉旧 CFRunLoopObserver 的"只有落地后才开始"的探针路径和 `appearanceProbeObserver`，
  统一为一条 CADisplayLink 探针。
- 删掉 `LCOSEdgeCompositeAttempt` 对象及其异步重试，改成门禁 + 1/60 秒校验。
- 删掉 `LCOSFBSceneUpdate` / `LCOSAppSceneUpdateSettings` / `reapplyLockedSettingsForSceneController:`
  里各自手写的 settings 字段写入和静默 `@try/@catch {}`，合并到 `LCOSApplyFinalGuestSettings`。
- 删掉旧的 `LCOS Window: appearance pinned guest safe area insets=` 单句日志，改为逐来源
  `LCOS Window: guest settings beat ... applied=... t=...`。
- 删掉旧的 `host-init` / `handleHostAppDidInitialize` 初始化回调路径，改由
  `LCOSTaskRegistry` 调 `-handleGuestInitializationCallback` 统一做 Dock/手势检查。
- 删掉 `setHostChromeSuppressed:` 已抑制分支里无条件的 `hideDock` 重收。

## 判据日志
- 客场景最终值：`LCOS Window: guest settings beat source=setUpAppPresenter|configureParameters|appscene-update|fbscene-update|settle|lock-reapply frame={{0, 0}, {440, 956}} insets={62, 0, 34, 0} radius=62.0 applied=frame,periphery,safeAreaPortrait,safeAreaEdge,cornerRadius,statusBar t=...`；各来源整段值不漂移，不再出现早期 `{31,0,3,0}`。
- 卡挂载：`LCOS Launch: curtain mounted container=... hostWindow=1 t=...`、
  `LCOS Launch: curtain remounted container=... t=...`、
  `LCOS Desktop: appearance curtain adopted ... container=<宿主 root 类>`、
  `LCOS Desktop: appearance curtain fallback ... container=...`。
- 交接：`appearance handoff gap=.. ca=.. model=.. d=.. fromPresentation=1 t=..`；
  `fromPresentation` 应为 1，`ca` 与 `model` 差在容差内；出现 `handoff mismatch` 即回查。
- Edge：`LCOS Edge: window composite gate armed ...`、
  `LCOS Edge: edgeWindowFirstComposite windowScene=.. hidden=.. alpha=.. presented=1 ...`、
  `LCOS Edge: bar fade-in deferred/resumed/start/completed ...`、`composite not ready attempt=..`。
- Dock：`LCOS Launch: host dock hidden before creation ... visible=0 offscreen=1 ...`、
  `LCOS Window: dock showDock/hideDock called suppressed=..`、
  `dock view force hidden / suppressed / restored ...`、`dock view superview hook installed class=..`、
  `dockProbeStateString`（`dock.manager=.. isVisible=.. ...`）、
  `LCOS Window: keyWindow gestures tag=.. window=.. count=.. reattached=..`。
- 探针：`LCOS Probe: state t=.. el=..ms since=..ms ...` 值变化才打印；
  `LCOS Probe: old frame detected reason=presented-smaller|window-jump ...`。

## 待真机验证（本版未在真机验证）
- 冷启动 4 个应用各录屏 2 次：每次只有一段连续缩放，从桌面图标起跑，落地全屏不再回缩；
  首个应用与后续应用表现一致，回桌面无跨窗闪卡。
- 对照 `appearance handoff` 与探针：`fromPresentation=1`，`old frame detected` 只在接管后
  "模型 ≥0.99、呈现仍偏小"时出现或完全不出现；若仍出现，用同一 `t=` 对齐
  `guest settings beat` / `geometry merged` / `configure hook` 判断来源。
- 客场景圆角、frame、安全区日志左值全程保持最终值；每个 `applied=` 含 `frame,periphery,
  safeAreaPortrait,safeAreaEdge,cornerRadius,statusBar`（以设备实际 setter 为准）。
- Dock：应用内不再出现悬浮 Dock 图标或窗口条；`dock view suppressed` 后没有反复
  `hideDock called`；`keyWindow gestures` 计数正常、LCOS 右缘手势与返回桌面可用。
- Edge：`bar fade-in` 只在真正上屏后开始，若出现 `deferred` 应能看到之后的 `resumed`；
  导航条不整条硬亮、不丢失。
- 若本版仍闪，请提供：抖音冷启录屏（Launch4 anchor `793659.519` 那次的日志）、上一个
  不闪的版本号及当时的录屏/日志，以及 LiveContainer 版本与 `LCMaxOneAppOnStage`/多任务
  设置是否改过，便于按同一时间轴比对。
