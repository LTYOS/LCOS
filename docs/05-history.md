# 05 · 版本里程碑

> 只列影响当前源码结构的里程碑；未列版本与 v1.0.1–v1.0.126 的逐版记录，以 git tag `v*` 的 `RELEASE_NOTES.md` 为基线。
>
> 注：v1.0.198 已整体删除显示链接逐帧时间轴、呈现层标记与落地门禁；v1.0.199 又删除其 `finished=NO` 续接路径并改为 token 回调＋出口分类＋手势交接；v1.0.200 起 cover 空闲窗常驻上屏、落地 hold 收窄为只冻结卡底并保留桌面快照、客圆角改为 tap 预写＋客侧重试/通知、无图标回桌面改用同曲线同 alpha；v1.0.201 起起播卡先挂载再摆起点（transform-safe 几何）、宿主任务视图底色由结构式全屏唯一清空、删除揭盖后 0.4 秒延迟建索引；v1.0.189–v1.0.200 中涉及旧机制的条目仅作历史记录，不再代表当前源码。

- **v1.0.127** 导航条点亮改为 `LCOSEdgeZone` 直接接收触摸（32×238），overlay 只画导航条。
- **v1.0.130** 边缘层独立为 `LCOSEdgeWindow`（`UIWindowLevelAlert-1`）。
- **v1.0.133** 后台页拆分 `edgeSurfaceEnabled` / `edgeBarVisible`，后台可右滑回桌面。
- **v1.0.137** 边缘窗口用 32×150、alpha 0.004 的纯黑铺底来保活。
- **v1.0.153** 客进程 Darwin 心跳触摸门禁；滑动分档。
- **v1.0.154** `appearanceZoomActive` 跳过几何写入；卡片触摸桥；卡片等高。
- **v1.0.159** 出场缩放从第一帧计时、每帧封顶 50ms，作为流畅度基准。
- **v1.0.169** 进入后台后不解锁几何。
- **v1.0.170** 回桌面也不解锁几何，解锁只留 task-exit / native-exit；冷启动用应用启动图占位。
- **v1.0.172** 圆角只留客进程一个所有者（删掉起播遮罩和落地撤罩）。
- **v1.0.174** 卡片固定为 440×956、圆角恒为 62，只从图标中心等比放大到全屏。
- **v1.0.178** 启动熔断 `boot.state`/`boot.step`；卡内正方形图标；删除逐像素图标分析。
- **v1.0.179** 起播动画改为回桌面的严格反向，并收成一条时间轴。
- **v1.0.182** 统一时间轴 `LCOSLaunchTimeline`（0=图标位、0.62=后台焦点卡、1=全屏）。
- **v1.0.183** 卡内不放图标；后台背景只剩桌面页 26pt 纯高斯（删第二层材质、不额外压暗）。
- **v1.0.185** 起播从桌面图标 68.5、alpha 0.25 开始，时间基准为点击那一刻；回桌面落点改为精确图标矩形，删掉 0.94；后台缩放与模糊只发一次。
- **v1.0.186** 整段使用 easeInOutCubic 0.34s、alpha 跟随行程；首帧空档 0.05s；揭示 90% + 0.12s；回桌面恢复 0.94→1.0 回弹。
- **v1.0.187** 补回 v1.0.186 漏传的 `UI/LCOSLauncherView.m`，修复回桌面崩溃；此后统一走门禁脚本打包。
- **v1.0.188** 全屏安全区收成单一来源 `fullscreenSafeAreaInsetsForTaskView:controller:`（去掉 31/3 与 62/34 两套）。
- **v1.0.189** 交接时传递绝对时间锚点，卡片和外壳共用同一条时间轴。
- **v1.0.190** 导航条只在真正显示到屏幕上后淡入；落地→揭示加只读探针。
- **v1.0.191** 启动卡、任务、桌面挂到同一个宿主窗口；交接按 presentation 回写；Edge 上屏门禁；Dock 视图级抑制；客场景首拍 settings 一次写全。
- **v1.0.192** 交接按 presentation 反算并重设显示链接基准；Dock 三态可见性 + 多入口 hook。
- **v1.0.193** 冷启动独立开场覆盖层；桌面快照重播收缩/失焦；首帧和 content settled 双戳、94% 揭盖。
- **v1.0.194** 删除 settled 第二戳与 33ms 等待。
- **v1.0.195** 揭盖条件增加对 task presentationLayer 是否全屏的检查、揭盖前清宿主动画、`appearanceZoomActive` 延后到 cover 销毁；首拍 presenter 走 `appearanceLaunchPending`/zooming=1。代码：已合入 main（PR #147，merge `c8e5e30c7f7a`）；CI：`Build LCOS.dylib` success；真机：回退仍复现，随后由 v1.0.196 探针与 v1.0.197 门禁继续排查。
- **v1.0.196** 全程事务探针 `LCOSLaunchProbe`（`LCOS LaunchTx:` 时间轴 + 主线程停顿）；导航条呈现回退旧帧判据（v1.0.197 曾改名，v1.0.198 已删）；保留独立 cover 窗口，落地后只把内部画面切成静态纯黑止血（不改时长/门禁/揭盖时序，不撤 cover、不换宿主黑 hold）；建 `docs/` 知识库。代码：已合入 main（PR #148，merge `a0d7af8c713d`，2026-12-23）；CI：`Build LCOS.dylib` success；真机：复测仍复现。
- **v1.0.197** 冷启动回退修法：在 cover 上加透明呈现标记并以其呈现进度钳制任务/卡、加落地呈现门禁与 0.6s 兜底，揭盖仍需任务 presentationLayer 全屏（该整套机制已被 v1.0.198 删除）；`LCOSApplyFinalGuestSettings` 逐字段读回设置去重、`LCOSFBSceneConfigureParameters` 把首次 settings 合并为最终全屏值；客进程圆角改为窗口上屏当拍同步应用、hook `didMoveToWindow`/`makeKeyAndVisible`；日志收敛（旧帧判据改名、去掉 guest-settings Beat、dormant 只打一次）。代码：已合入 main（PR #149，merge `47950e0ee808cc31d6ec49da072690285058e5a8`，2026-12-23）；CI：PR run `51242684569` / job `158282720195`、merge 后 run `51243045197` 均 success；tag/Release：v1.0.197；真机：[待真机验证]。
- **v1.0.198** 启动出场根因修复：删除显示链接逐帧模型时间轴、交接回写、呈现标记层与落地/揭盖呈现门禁；冷卡与热 task.layer 只挂一组 `CAAnimationGroup`（0.34s easeInOutCubic、首帧空档 0.05s），模型直达全屏，落地唯一由动画组 `-animationDidStop:finished:` 回调触发；冷启动落地不撤卡，冻结卡底（v1.0.200 的 `freezeCurtainToStaticBlack`）后等有效首帧/安全区/几何就绪再 0.12s 揭盖，未就绪保持全屏静态；热启动不建卡，点击只记 anchor 并在 `presentTask` 给 task.layer 挂同一组动画，完成后恢复交互；`finished=NO` 未到终点仅按 presentationLayer 换剩余时长关键帧。客进程首帧只写单行，宿主直读并校验首帧戳晚于点击时刻；几何漂移探针等新首帧戳晚于圆角写入再取基准，并跳过早于本客进程启动的旧圆角戳；`LCOSLaunchProbe` 双口径心跳（8ms 主队列 + CADisplayLink，两者同时断 >20ms 才记 `main stall`）；出场探针改为只读症状（层值、display link gap、250ms 心跳、scene/activation/hidden），删除旧两条症状判据；cover scene 只在隐藏态绑定、launcher 换 scene 销毁重建，起播/揭盖/导航条淡入前确认 scene 前台激活并挂 `UISceneDidActivateNotification` 重试；导航条淡入改单条 CA opacity 0.18s，app index 启动路径 147ms 移出；删除旧版呈现相关属性、API 与只写不读状态。不改动画时长、层级、cover 契约；代码：已合入 main（PR #150，merge `2ad51aae394ae788ebedb62d0e9bd62c6f482cc3`，2026-12-23）；CI：`Build LCOS.dylib` success；tag/Release：v1.0.198；真机：首次真机验证失败（热启动拖动 presentation 恒 1.000、松手跳变、1.4s 不回位；冷启动 4s 兜底；Arcane 冷启动自然落地后返回桌面）。
- **v1.0.199** 出场回调身份与出口分类：动画组/关键帧 `removedOnCompletion=YES`，删除 `finished=NO` 按 presentationLayer 续接；每次安装生成 `LCOSLaunchAnimationToken`（身份/generation/cold），主动撤销先失效 token，只有 `finished=YES` 置 landed 并主队列通知壳；壳层出场收尾分三类：`animation-complete`（热露出；冷 freeze 后首帧/几何/安全区就绪 0.12s 揭盖）、`fallback-4s`/`timeout-8s`/`background` 露出式兜底（写规范全屏 alpha=1/交互开并撤卡撤 cover）、`return-home`/`task-exit`/`superseded`/`switcher` abort 不写 task 几何/alpha/可见性（`showBackground` 冷未揭盖先 abort 再 `returnHome`）；删除 `currentGroup`/`continued`/`installReplacement`、dwell 定时器（`scheduleDwellAtPoint:`/`cancelDwell`/`dwellTimer`/`dwellReached`）与旧 `weakAnimated` 无条件解锁；手势接管：热出场采样 presentation S0/C0/A0 写回模型并反解 p0，拖动/松手进度从 p0 续算、缩放封顶 S0，取消回应用同时写 center=规范全屏中心，回桌面收缩从当前 `transform.a` 继续；冷已揭盖只结束 appearance 逻辑，冷未揭盖 pending 不写任务/桌面/窗口/几何/alpha、抬手判回桌面走 `returnHome` 否则 `resetTransition`，绝不调 `finishTransitionHome:NO`；`prepareTaskStage` 无条件 `removeAllAnimations` 并记录规范全屏 `taskState`（不写 task 当前模型）；4s 兜底保留本代＋未落地判定；`revealAppearanceContentForTask:` 完成回调仅在仍 active 时 `ProbeEnd(@"reveal-complete")`。不改动画时长/层级/圆角归属/cover 契约与静态黑止血；代码：已合入 main（PR #151，merge `2e333113b067b854e2163ba5329ae22485dc1151`，2026-12-24）；CI：main run `51472636296` 第 7 次 attempt success（1–6 次排队 15 分钟后 cancelled/0 步）；tag/Release：v1.0.199；真机：失败（冷启动看不出缩放、像直接黑屏淡入；冷启动回桌面卡片无圆角、缩到一定程度才变圆；左划跟手无圆角；切后台再回来仍无圆角；热启动正常）。
- **v1.0.200** 冷启动 cover 常驻上屏、hold 保留桌面、客圆角提前落盘与无图标同曲线回桌面：
  - **cover 常驻上屏**（`UI/LCOSLaunchCoverWindow.m`、`Core/LCOSLaunchCoordinator.m`）：空闲预热窗改为 `hidden=NO` 上屏（rootView 隐藏、`accessibilityElementsHidden`、`clear`、不可交互、不能成为 key/focused）；`prewarmLaunchCoverWithLauncher:` 下一 runloop 建窗（每 0.05s 重试至多 6 次），0.30s 只保留启动图预热；同 scene 空闲窗复用、异 scene 销毁重建、`prepared` 期间不碰；`prepareWithLauncher:` 记 `alreadyOnScreen` 并显示 rootView 后置 `prepared=YES`；`coverForLaunchWithLauncher:` 删除旧 `isHidden` 判据，改为 prepared 残留或异 scene 销毁重建；`UIWindowDidBecomeVisibleNotification` 记 `cover became visible`；`destroyCover` 收尾及回前台 `UIApplicationDidBecomeActiveNotification` 在桌面可见、无 cover、无当前冷卡时重建空窗。
  - **落地 hold**（`Background/LCOSShellController.m`、`UI/LCOSLaunchCoverWindow.m`）：原静态黑冻结方法改名 `freezeCurtainToStaticBlack` 并收窄为只调 `LCOSLaunchCurtain -freezeBaseToStaticBlack` 冻结卡底启动图；不再清快照宿主、壁纸改黑、隐藏 pageHost/blur；卡后桌面快照/页面/模糊保留，日志 `cover hold curtain=... desktopBehind=1`；不改揭盖门禁/时长/层级。
  - **客圆角**（`UI/LCOSLauncherView.m`、`Core/LCOSAppearanceBridge.m`）：点击 tap 当下先 `LCOSHostSetGuestCornerRadius` 预写 62（`presentTask` 第二次写保留）；客进程安装时读盘并 `armApplyRetries` 在 0.05/0.10/0.20/0.40/0.80/1.20/1.60s 主队列重试，直到 `appliedToWindows`；新增窗口可见/成为 key/应用活跃通知补读盘；日志 `corner observer installed windows=... applied=...`；3 秒新鲜度、几何漂移探针与 `didMoveToWindow`/`makeKeyAndVisible` hook 不变。
  - **无图标回桌面**（`Background/LCOSShellController+Edge.m`）：无图标路径落点仍为屏幕中心，但缩放曲线改与有图标路径同一 `kLCOSHomeTotalDuration`（0.28s）`CurveEaseInOut`、同一 `LCOSInstallHomeAlphaFade` 与 `kLCOSHomeFadeKey` 起点/完成顺序（completion 先模型 alpha=0 再撤 key，再 `returnHome`）；终点 scale=`iconSize/taskWidth*kLCOSHomeLandingScale`（0.05 下限、不超过 currentScale；宽度<1 回退 `currentScale*0.86`），无图标回弹；日志 `LCOSShell: home shrink center scale=...`；取消回应用分支先清 fade key 再做 0.20s 复原。
  - 本版未改：动画时长/anchor、揭盖时序、几何常量、宿主 mask、presentTask 顺序、gate；代码：已合入 main（PR #152，merge `b5a60c423b621e4fb25724cfbdc8548030c29ada`，2026-12-24）；CI：PR run `51606100237` attempt 1、2 为平台排队（0 步 cancelled，不计失败），attempt 3 success（job `159525704853`，11 步，15:15:33–15:15:58Z），main push run `51613129256` success（job `159530100514`，11 步，15:18:09–15:18:43Z）；tag/Release：v1.0.200（published 15:18:39Z，资产 `LCOS.dylib` 1,230,744 bytes）；真机：失败（冷启动卡第一帧即全屏、看不出缩放；冷启回桌面/左划跟手/切后台再回无圆角，应用四角露黑色方角；热启动与热启动回桌面正常）。
- **v1.0.201** 起播卡挂载顺序与宿主任务底色根因修复：
  - **起播卡先挂载再摆起点**（`Core/LCOSLaunchCoordinator.m`、`UI/LCOSLaunchCurtain.m`）：`prepareLaunchCurtainForModel:` 改为 `frame=hostRect` → `layoutIfNeeded` → `attachCurtain:`/`mountInContainer:`（identity 状态）→ `prepareAtCenter:fromCenter scale:fromScale`，挂载后记 `LCOS Launch: curtain staged bounds=... center=... scale=...`；`LCOSLaunchCurtain` 新增私有 `-resizeToContainerBounds:`（identity 写 frame，非 identity 只写 `bounds.size`），`mountInContainer:` 与 `+reassertLayerOrder` 重挂分支改用该 helper，`autoresizingMask=UIViewAutoresizingNone`；协调器与壳的 `landed` 日志/探针 Mark 补 `bounds=...`。修掉带 transform 写 frame 反算 bounds（440×956 → 2820×6128）导致的“第一帧即全屏、无缩放、落地无 62 圆角”。
  - **宿主任务视图底色唯一清空**（`Core/LCOSVirtualWindowCoordinator.m`、`Background/LCOSShellController+Edge.m`）：`-reallyApplyStructuralFullscreen:allowLayout:` 在 `borderWidth=0` 后 `view.backgroundColor = UIColor.clearColor`（宿主任务视图是 LiveContainer `DecoratedAppSceneViewController.view`＝`UIStackView`，初始化时 `systemBackgroundColor`，深色=黑）；删除 `finishTransitionHome:YES` 两处 `activeTask.backgroundColor = UIColor.clearColor`；两处结构全屏日志补 `bg=%.2f`（任务视图底色 alpha，0.00 为已清）。修掉冷启回桌面/左划/切后台再回 62 圆角外侧露黑方角。
  - **删除揭盖后 0.4 秒延迟建索引**（`Background/LCOSShellController.m`）：删除 reveal completion 里的 `dispatch_after 0.4s → prepareAppIndex`（事件 212 `app index built count=49 cost=152ms` 就落在这里），保留进后台同步 `prepareAppIndex` 与 0.35 秒 `refreshCardBadges` 路径。
  - **日志**：`LCOS Launch: card/task animation started ...` 补 `late=%.0fms`（`now - beginTime`）；`page scale`、`app launch from icon`、`app launch centered`、`hideLauncher`、`hideLauncher (launch handoff)` 补 `t=%.3f`；`fullscreen structural applied`/`re-asserted` 补 `bg=%.2f`；`landed` 补 `bounds=%@`；新增 `curtain staged`。
  - 本版未改动画时长/anchor/揭盖时序/几何常量/宿主 mask/presentTask 顺序/gate/客圆角归属。代码：随本版 PR 合入；CI：随 PR；真机：[待真机验证]。
