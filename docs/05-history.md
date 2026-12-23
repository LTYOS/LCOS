# 05 · 版本里程碑

> 只列影响当前源码结构的里程碑；未列版本与 v1.0.1–v1.0.126 的逐版记录，以 git tag `v*` 的 `RELEASE_NOTES.md` 为基线。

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
- **v1.0.187** 补回 v1.0.186 漏传的 `UI/LCOSLauncherView.m`，修复回桌面崩溃；此后打包改门禁脚本（流程变更，无版本号）。
- **v1.0.188** 全屏安全区收成单一来源 `fullscreenSafeAreaInsetsForTaskView:controller:`（去掉 31/3 与 62/34 两套）。
- **v1.0.189** 交接时传递绝对时间锚点，卡片和外壳共用同一条时间轴。
- **v1.0.190** 导航条只在真正显示到屏幕上后淡入；落地→揭示加只读探针。
- **v1.0.191** 启动卡、任务、桌面挂到同一个宿主窗口；交接按 presentation 回写；Edge 上屏门禁；Dock 视图级抑制；客场景首拍 settings 一次写全。
- **v1.0.192** 交接按 presentation 反算并重设显示链接基准；Dock 三态可见性 + 多入口 hook。
- **v1.0.193** 冷启动独立开场覆盖层；桌面快照重播收缩/失焦；首帧和 content settled 双戳、94% 揭盖。
- **v1.0.194** 删除 settled 第二戳与 33ms 等待。
- **v1.0.195** 揭盖条件增加对 task presentationLayer 是否全屏的检查、揭盖前清宿主动画、`appearanceZoomActive` 延后到 cover 销毁；首拍 presenter 走 `appearanceLaunchPending`/zooming=1。代码：已合入 main（PR #147，merge `c8e5e30c7f7a`）；CI：`Build LCOS.dylib` success；真机：[待真机验证]。
- **v1.0.196** 全程事务探针 `LCOSLaunchProbe`（`LCOS LaunchTx:` 时间轴 + 主线程停顿）；导航条呈现回退旧帧判据（v1.0.197 改名 `bar-presented-fell-back`）；保留独立 cover 窗口，落地后只把内部画面切成静态纯黑止血（不改时长/门禁/揭盖时序，不撤 cover、不换宿主黑 hold）；建 `docs/` 知识库。代码：已合入 main（PR #148，merge `a0d7af8c713d`，2026-12-23）；CI：`Build LCOS.dylib` success；真机：[待真机验证]。
- **v1.0.197** 冷启动回退修法：cover 1×1 透明呈现标记层 + 落地呈现门禁（marker≥0.999 连续 2 tick，且导航条到应呈现≥0.80 后其呈现层也≥0.80，0.6s 兜底），标记 94% 只放行揭盖检查、真正揭盖仍需任务 presentationLayer 全屏；`LCOSApplyFinalGuestSettings` 逐字段读回设置去重、`LCOSFBSceneConfigureParameters` 把首次 settings 合并为最终全屏值；客进程圆角改为窗口上屏当拍同步应用、hook `didMoveToWindow`/`makeKeyAndVisible`；日志收敛（旧帧判据改名 `bar-presented-fell-back`、去掉 guest-settings Beat、dormant 只打一次）。不改时长/层级/cover 契约；代码：随本版 PR 合入；CI：随 PR；真机：[待真机验证]。
