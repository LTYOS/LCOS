# 02 · 机制

## 1 启动与起播链路

1. **点击那一刻**：桌面把被点图标压暗并生成起播卡，`LCOSLaunchCoordinator` 记下点击卡与启动请求；卡和任务/桌面同挂宿主窗口 root 最上层 [契约；代码事实·v1.0.191/196；`UI/LCOSLaunchCurtain.m`、`Core/LCOSLaunchCoordinator.m`]。
2. **任务入场**：`LCOSShellController presentTask:` 计算 `appearing`；从桌面打开一律播出场（不靠 `hidden`/`alpha` 判断，避免回桌面后再点同一应用没有缩放），随后 `activateTask:`、按来源与图标矩形决定是否 `iconZoom` [代码事实·v1.0.196；`Background/LCOSShellController.m:200-330`]。
3. **几何与预落定**：`appearanceZoomActive` 先置位再激活；把任务全屏几何无动画归一，写客场景布局尺寸与安全区（`settleSceneSettingsForTaskView:`）；期间结构式全屏与 settings 写入被挡住。取桌面图标矩形（68.5pt）作为起点；取不到时退化为中心 0.92 放大 [契约·v1.0.185；代码事实·v1.0.196]。v1.0.197 起 `LCOSVirtualWindowCoordinator -LCOSFBSceneConfigureParameters` 用 capture 把宿主 settings block（多次 update 按序收集）与最终 apply 合并进同一个 `updateSettingsWithBlock:`，客进程第一次 settings 就是最终全屏值；`LCOSApplyFinalGuestSettings` 逐字段读回比较，只有变化才写 [代码事实·v1.0.197]。
4. **摆起播态**：接管点击卡或挂新卡（`attachAppearanceCurtainForTask:`/`adoptAppearanceCurtain:`）；`poseAppearanceForTask:` 把卡摆到图标位置与当前行程；可见的卡与透明任务之间不露空白。冷启动卡不透明（纯黑/启动图），热启动卡透明（底下是活画面）[代码事实·v1.0.196；`LCOSLaunchCurtain.h`]。
5. **首帧与时间轴**：客进程 reporter 写首帧戳与安全区；宿主只等首帧戳、安全区与几何，不再等第二行 settled（v1.0.194 删除）[代码事实·v1.0.194/196；`Core/LCOSAppearanceBridge.m`]。起播从点击时间轴 0 点起：总 0.34s、首帧空档 0.05s、easeInOutCubic；alpha 沿行程从 0 到最小卡片档（scale 0.25）变 1 [契约·v1.0.186；`UI/LCOSLaunchTimeline.m`]。
6. **交接**：第一帧按呈现层反算行程并重设显示链接基准（v1.0.192），卡和外壳共用同一条轴；v1.0.195 起首拍 presenter 走 `appearanceLaunchPending`/`zooming=1`，不重建窗口化约束 [代码事实·v1.0.192/195]。
7. **超时兜底**：首帧等待到 8s 清理卡并结束事务；出场缩放另有异常兜底（如 `fallback-4s`）[代码事实·v1.0.196；`pollAppearanceFirstFrameForTask:`、`appearanceTick:`]。

## 2 揭盖与落地门禁

- 揭盖只发生在 **出场缩放模型 ≥94% + 任务模型全屏 + 任务 presentationLayer 视觉全屏 + claim 呈现标记 ≥94%**（热启动透明卡/兜底卡无标记走旧三条件）同时满足时；门禁独立 0.40s 超时，每 16ms 重试、日志限频 50ms；超时后 `reveal anyway` 记为 `timeout` [代码事实·v1.0.195/197；`revealAppearanceContentForTask:`]。
- v1.0.197 呈现门禁：任务与卡在 `appearanceTick:` 里被钳在 cover 呈现标记的 `presentationLayer.opacity` 进度上，模型时间不能抢跑；落地要求连续 2 tick marker≥0.999，且导航条在按自身淡入时间轴应呈现到 ≥0.80 后其呈现层 alpha 也 ≥0.80（仍在合法淡入、未到该档时不阻挡），模型到终点后 0.6s 兜底超时强制落地；落地日志输出 `presentationLagMs`、`landingDelayMs`、`barPresented`、`gate` [代码事实·v1.0.197；`Background/LCOSShellController.m`]。
- v1.0.195 揭盖与落地前都会清掉任务及客场景宿主容器层上的 CA 动画，避免模型全屏但呈现层仍在缩放；不递归进客应用内部 [代码事实·v1.0.195]。
- 揭盖前先打印 `appearance seam card/task d=` 并把卡按任务几何再对齐一次；改画面用 0.12s easeIn 淡出，淡出期间显示链接仍同步抄几何 [契约·v1.0.186；代码事实·v1.0.196]。
- 落地 `finishAppearanceZoomWithReason:`：先于撤卡记录 `card/base/reason`；把任务几何无动画归一、清宿主遮罩/圆角/底色、`userInteractionEnabled=YES`。不透明冷启动卡保留到真画面接上；其他路径立即撤卡 [代码事实·v1.0.196]。
- `appearanceZoomActive` 延后到 cover 真正销毁后再清（v1.0.195），淡出期间新出场换卡时不碰新锁；`stopAppearanceFinishProbe` 在落地/收尾清理探测状态 [代码事实·v1.0.195/196]。
- 8s 首帧等待、进后台、任务退出、回桌面、切后台页、reveal 完成均有清理/结束路径；`removeAppearanceCurtain` 本身不写 End，由各入口写原因（`background`、`task-exit`、`timeout-8s`、`reveal-complete`、`return-home`、`background-page` 等）[代码事实·v1.0.196]。

## 3 v1.0.196 全程事务探针与旧帧判据

- **事务探针** `Core/LCOSLaunchProbe`：`presentTask:` 决定出场时 `Begin`；关键节点 `Mark`：`guest-first-frame-gate`、`reveal-pre`、`reveal-post`、`cover-static-black`、`landed`；收尾 `End` 带原因。日志前缀 `LCOS LaunchTx:`：`begin source=...`、`mark phase=...`、`end reason=... dur=...ms`；v1.0.197 起不再写 `guest-settings` Beat，若仍有 `beat kind=` 仅来自其它显式接入 [代码事实·v1.0.196/197；`Core/LCOSLaunchProbe.h/.m`、`LCOSShellController.m`]。
- **主线程停顿看门狗**：主线程 8ms 心跳；子线程串行队列 10ms watchdog；心跳超过 20ms 未更新打 `LCOS LaunchTx: main stall begin`，恢复时 `main stall end ... dur=`；事务最长 10s 自动 `End(@"auto-timeout")`，新 `Begin` 以 `superseded` 结束旧事务 [代码事实·v1.0.196]。
- **屏面旧帧判据**：落地后探针逐帧采样导航条 presentation 值。条模型 alpha≥0.8 时记录 presented 峰值；峰值≥0.5 后若当前 presented<0.5 且回落>0.25，打一次 `LCOS Probe: screen old frame detected reason=bar-presented-fell-back model=... presented=... peak=... anim=... key=... begin=... px=... marker=... lag=...ms`（v1.0.197 改名并补整屏呈现 lag）[代码事实·v1.0.196/197；`sampleAppearanceFinishProbe`]。旧 `window-jump` 判据保留，未删除。
- **止血清**：落地后若仍有不透明冷启动卡且 `coverContainingCurtain:` 命中，cover 内部切静态纯黑（`freezeToStaticBlack`：清快照宿主、壁纸层黑底、pageHost 隐藏、blur 隐藏置零、卡底固定纯黑并释放启动图）；幂等，仍走原揭盖门禁与 0.12s 淡出，不撤 cover、不改层级/时长 [代码事实·v1.0.196；`UI/LCOSLaunchCoverWindow.m:265`、`UI/LCOSLaunchCurtain.m`]。
- v1.0.196 只加探针/止血；v1.0.197 已落地呈现门禁与客进程首帧即最终几何（settings 去重），不再把几何当唯一根因；启动回退关键判据是呈现层时钟 [代码事实·v1.0.197]；[待真机验证]。

## 4 回桌面

- 多任务应用内右缘左滑可回桌面；从 LCOS 桌面启动的回 LCOS 桌面，从 LiveContainer 原生界面启动的回原生界面 [契约]。
- 回桌面是启动时间轴的严格反向（总 0.28s）：alpha 1 缩到最小卡，再缩到图标大小同时淡出；落点用精确图标矩形（v1.0.185 删 0.94），恢复时 0.94→1.0 回弹（v1.0.186）[契约；代码事实·v1.0.196；`Background/LCOSShellController+Edge.m`]。
- 回桌面只恢复/重排几何与层级，不解锁几何锁；任务真正退出才解锁 [契约·v1.0.170；代码事实·v1.0.196]。
- 标准模式应用（standardGuest）不提供导航条/返回/后台；桌面三指下滑回原生界面，由桌面手势处理 [契约；`navigationMode`]。

## 5 后台页与切换

- 后台页 `Background/LCOSBackgroundView` 用 **4 张活任务视图** 做卡片：1 号卡到 4 号卡；1 号卡画面 80%，2–4 号 100%；卡片无阴影、标签随卡片同步移动 [契约；代码事实·v1.0.196；`Background/LCOSBackgroundView.m`]。
- 后台背景只有桌面页自身一层 26pt 纯高斯模糊，全应用无第二层材质、不额外压暗；`LCOSLauncherView.m` 中 `kLCOSDesktopBlurRadius = 26.0` [代码事实·v1.0.183；v1.0.195 复核]。
- 桌面/应用起手横滑进入后台：从桌面起手时桌面页 1.0→0.93 并随距离 0→1 模糊（行程为屏宽 10.5%，440 宽约 46pt）；松手位移≥8（或≥4 且速度<-120）才进后台 [代码事实·v1.0.196；`LCOSShellController+Edge.m`]。
- 应用内横滑：起手左偏即连续缩小、不设 8pt 门槛；进度距离 `MAX(48, 屏宽*0.24)`；松手按缩放结果判定：p<0.2 回应用（约 26pt 内）、0.2≤p≤1.5 进后台、p>1.5 回桌面；快滑 `travel>24 && velocity<-120` 直接回桌面；同一次手势只产生一个结果，抬手尾巴不再反转 [契约；代码事实·v1.0.196；`LCOSShellController+Edge.m`]。
- 后台页没有导航条（`edgeBarVisible=NO`），但触摸面仍开（`edgeSurfaceEnabled=YES`）；右缘左滑（翻译量）≥40pt 回桌面，只做一次干净切换，不跟手缩放、不碰卡片 [契约·v1.0.133；代码事实·v1.0.196]。
- 卡片区与空白区手势一致：左右翻页、上滑退出应用、下滑松手回卡片位、点击回应用；按住当前卡时整排跟手左移、过半个卡位焦点进一张，未过弹回；上滑关闭不播宿主原生翻页动画 [契约；`Background/LCOSBackgroundView`、`LCOSShellController`]。
- 从后台点卡回应用时其他卡片随目标卡一起放大，左/右侧卡分别向左右滑出屏幕；右侧卡在应用卡上方右移出屏 [契约]。

## 6 导航条、边缘层与手势

- **模式**：`navigationMode` 分 Desktop、LiveContainer、MultitaskApp、StandardApp、Background。桌面、原生界面、多任务应用都有导航条；后台页与标准模式应用无导航条 [契约；代码事实·v1.0.196；`Core/LCOSCore+Edge.m:128-160`]。
- **边缘层**：独立 `LCOSEdgeWindow`（`UIWindowLevelAlert-1`），内含 `LCOSEdgeContainerView` 与固定 `LCOSEdgeZone`；`-setEdgeChromeTransform:` 只作用于导航条容器，当前恒为 identity；模态页面出现时整层退出 [代码事实·v1.0.130/196]。
- **触摸面**：右缘热区由 `LCOSEdgeZone` 直接接收触摸（不再依赖 overlay 的 `shouldReceiveTouch`）；宽度 `MAX(32, 屏宽*0.07)`，垂直范围 150+88=238（条高 150、上下各扩 44）；落在热区内的手指不穿透给应用，宁可靠边缘暂时收不到也不穿透 [契约；代码事实·v1.0.127/196]。
- **导航条**：23×150，靠右 2pt 垂直居中；平时空闲 alpha 0，手指落在触摸面立即点亮；淡入 0.18s，hold 后 1.5s 调度淡出（0.3s）[契约；代码事实·v1.0.196；`LCOSCore+Edge.m` 约 667–707、502–531 行]。
- **上屏门禁**：导航条只在 Edge 窗口真正合成到屏幕后淡入；未上屏时把 hold 记到 `LCOSEdgePendingFadeInHold`，上屏校验通过再起动画 [代码事实·v1.0.190/196]。
- **保活铺底**：32×150 纯黑 alpha 0.004；v1.0.137 起边缘窗口保活看绘制面积/内容，不看 alpha；铺底不接触摸，命中全给 `LCOSEdgeZone` [契约·v1.0.137；代码事实·v1.0.196]。
- **导航条手势**：手指按条滑动即连续缩小应用，不设门槛；最终由同一次手势决定回桌面还是进后台；一次手势只给一个结果 [契约]、[代码事实·v1.0.196]。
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
- **启动/回桌面视觉**：卡固定 440×956、圆角 62，全程只等比缩放；卡内不放图标，alpha 跟行程；起播图标位→最小卡→全屏，回桌面严格反向并回弹；无第二次缩放/圆角跳变 [契约·v1.0.174/183/186]。冷启动可显示应用启动图，热启动不插占位卡 [契约]。
- **后台视觉**：卡片不透明只缩放；1 号 80%、其余 100%，无阴影；背景只有 26pt 纯高斯、无压暗；卡片从当前卡直接移动到后台位，不用透明淡出 [契约]。
- **时序铁律**：建卡、起播、发启动请求必须在同一次点击里完成，不押后到动画块；起播路径不得跑图标逐像素分析；坏掉最多没有动画，不能影响应用能否打开 [契约]。起播末尾需 `[CATransaction flush]` 把第 0 帧交给渲染服务器 [契约]。
- **未验证声明**：v1.0.195 的揭盖门禁、v1.0.196 的探针/判据/止血与 v1.0.197 的门禁/几何/设置去重目前均为 `[代码事实]`，效果 `[待真机验证]`；没有主人真机回报不写 `[已真机验证]`。
