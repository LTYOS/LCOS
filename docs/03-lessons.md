# 03 · 规则、教训与已否决

> 上限约 12KB / 30 条；已否决最多 10 条。只留仍约束当前源码的规则、仍影响判断的已证实结论、已否决方案与分析方法。被推翻或代码已删的条目当版删除，不并存。

## A. 仍约束当前源码的规则与不变量

1. **旧帧重放是已观察到的现象，触发源尚未证实。** 现象：落地/揭盖期间整屏（含独立边缘窗口）回退成旧帧；直达证据为真机日志与录屏逐帧。触发源目前只标 `[推测]`，不得在分析中当成已证实根因 [日志/录屏证实（现象）；推测（触发源）；v1.0.195/196]。
2. **导航条 0.18s 淡入的呈现层可能被重启。** 日志可见 `bar asc=1 model=… presented=…` 的呈现回退；新增 `bar-presentation-replay` 判据专抓同类回退 [日志/录屏证实；v1.0.196]。
3. **v1.0.137 起边缘窗口保活看绘制面积，不看 alpha。** 1×1/alpha 0.01 的锚点实测无效；当前用 32×150、纯黑 alpha 0.004 的铺底提供绘制面积，铺底不接收触摸 [契约·v1.0.137；代码事实·v1.0.196；`Core/LCOSCore+Edge.m` 注释与 `kLCOSEdgeVeilHeight`]。
4. **后台只剩一层 26pt 纯高斯，无第二层材质、无额外压暗。** 桌面页自身承担背景模糊（`UI/LCOSLauncherView.m` 的 `kLCOSDesktopBlurRadius = 26.0`）；全应用只此一层 [代码事实·v1.0.183；v1.0.195 复核]。
5. **揭盖不再等待 settled 第二行。** v1.0.194 删除 settled 双戳与 33ms 等待；宿主只认首帧戳＋安全区＋几何，settled 仅保留为观察日志 [代码事实·v1.0.194；`Core/LCOSAppearanceBridge.m`、`LCOSShellController.m`]。
6. **揭盖三条件与清宿主动画。** v1.0.195 起揭盖/落地前要求任务模型全屏、出场缩放≥94%、task presentationLayer 全屏；揭盖与落地前清任务/客场景宿主容器层 CA 动画；`appearanceZoomActive` 延后到 cover 销毁后再清；首拍 presenter 通过 `appearanceLaunchPending` 走 `zooming=1` [代码事实·v1.0.195；修复效果待真机验证]。
7. **客进程初始化不跑宿主初始化。** 宿主 UI/hook 只在 LiveContainer 宿主进程；客进程只装首帧 reporter、圆角 observer、门禁/盾与触摸桥 [代码事实·v1.0.196；`Core/LCOSCore.m:360-378`、`LCOSCore+Window.m`]。
8. **跨进程快照只拿到黑图。** 宿主 `drawViewHierarchyInRect:`/`snapshotViewAfterScreenUpdates:` 对客应用只能得黑图；后台卡片必须用真实任务视图 transform 出画面 [代码事实；`Background/LCOSBackgroundView.m`]。
9. **几何锁只有 task-exit / native-exit 两个出口。** 进后台、回桌面、点卡回应用都不解锁；v1.0.169 后台不解锁，v1.0.170 回桌面也不解锁；全屏安全区唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:`（v1.0.188）[代码事实·v1.0.196；`LCOSVirtualWindowCoordinator.m:754-920`]。
10. **圆角只归客进程一个所有者。** v1.0.172 删掉起播遮罩和落地撤罩；宿主下发半径（62，读不到回退 44），客窗口裁切 [契约·v1.0.172；代码事实·v1.0.196；`LCOSAppearanceBridge.m`]。
11. **起播与回桌面共用绝对时间锚点。** 点击、卡、壳的显示链接、交接反算共用同一时间轴；交接按 presentation 反算并重设基准，不重播、不按墙钟追帧 [契约·v1.0.191/192；`UI/LCOSLaunchTimeline.h`]。
12. **后台/任务卡视觉不可回退。** 卡固定 440×956、圆角 62、只等比缩放；卡内不放图标；1 号卡 80%、2–4 号 100%、无阴影；背景单层 26pt [契约·v1.0.174/183；代码事实·v1.0.196]。
13. **v1.0.196 只加探针、判据与止血，不修根因。** 新增 `LCOSLaunchProbe`、导航条呈现回退判据、落地后 `freezeToStaticBlack`/`freezeBaseToStaticBlack`；不改层级、不撤 cover、不改时长/门禁；根因修法（客进程首帧即最终几何）留待 v1.0.197 [契约；代码事实·v1.0.196；效果待真机验证]。
14. **v1.0.196 探针常量与兜底。** 主线程心跳 8ms、watchdog 10ms、停顿阈值 20ms；Beat/Mark 只在事务中记录；新 Begin 以 `superseded` 结束旧事务；最长 10s 自动 `auto-timeout` [代码事实·v1.0.196；`Core/LCOSLaunchProbe.m`]。
15. **v1.0.196 导航条旧帧判据只读、只打一次。** 条模型 alpha≥0.8，presented 峰值≥0.5 后现值<0.5 且回落>0.25 时打 `reason=bar-presentation-replay`；旧 `window-jump` 判据未删，两者并存 [代码事实·v1.0.196；`sampleAppearanceFinishProbe`]。
16. **起播路径不得押后、不得跑图标逐像素分析。** 建卡/起播/发请求在同一次点击完成；坏掉最多没有动画，不能影响应用打开；起播末尾 `[CATransaction flush]` 交第 0 帧 [契约；代码事实·v1.0.196]。
17. **后台页与标准模式应用无导航条，但后台触摸面仍可用。** `edgeSurfaceEnabled` 与 `edgeBarVisible` 分离（v1.0.133）；后台页右缘左滑≥40pt 回桌面，不跟手缩放 [契约；代码事实·v1.0.196；`LCOSCore+Edge.m:146-160`、`LCOSShellController+Edge.m:258`]。
18. **收尾清查要核对声明↔实现。** 分类文件里的方法声明与 `.m` 实现逐项核对，无调用声明、旧实现、只写不读变量、死分支、失效注释同批清掉；删除文件要同步删除清单与门禁校验 [契约·流程；v1.0.196 复核]。
19. **CI 环境的编译限制。** GitHub Actions macOS clang++ 编译时 `UIWindow` 不暴露 `windowNumber`，相关写法改用 `window.windowScene`/层级等可用成员；`@变量` 在 clang 中需写成 `@(变量)`；编译范围只有 `Core/*.m UI/*.m Gestures/*.m Settings/*.m Background/*.m`，不编译 `tools/` 与 `docs/` [代码事实·CI 环境；v1.0.196]。
20. **hitTest 里不能靠 `phase==Began` 打点。** 真机日志在该时机打不出 `phase=Began` 记录，命中分析要用其它判据；不要把“没有 Began 日志”当成没有命中 [代码事实·历史日志；v1.0.196 复核]。
21. **日志分析顺序。** 先分宿主/客进程，再对齐 `LCOS LaunchTx:` 事务（Begin/Mark/Beat/End）；启动 `LCOS LaunchTx` 只记在宿主进程；客首帧以共享文件时间戳为准；屏面现象优先看 finish probe 的模型/呈现对比行 [代码事实·v1.0.196]。
22. **录屏逐帧核对。** 对每个需要判定的视觉点（起播、揭盖、回桌面、后台入/出），先读取探针日志时间点，再在录屏中找到同帧核对；不能只以日志替代画面判断 [契约·流程；v1.0.196]。
23. **后台/任务页进入不抬出宿主原生动画。** 上滑退出后台应用不得播放 LiveContainer 原生翻页动画；从应用内进后台再退出与桌面路径一致；卡片触摸区域不得漏进应用内容 [契约；`LCOSShellController`/`LCOSBackgroundView`]。

## B. 已否决方案（不得再提）

1. **落地即撤掉独立 cover 窗口、改在宿主窗口挂黑 hold。** 否决理由：旧帧重放覆盖整屏，连独立 edge 窗口也一起回退；换宿主窗口黑 hold 不能消除触发源，且属于窗口结构改动。重提条件：新判据证明触发源或重放与 cover 窗口归属有关。**注：保留 cover 窗口，只在落地后把其内部画面切成静态纯黑，不属于本否决项；那是止血，不是根因修复（v1.0.196）。**
2. **只做圆角前置 + 缩 gate 超时。** 根因未消除，已否决。
3. **缩放全程取消独立 cover 窗口。** 已否决。
4. **改动画时长 / 提前揭盖 / 热启动占位卡。** 已否决；会违反视觉契约或重复“占位卡”旧路。
5. **客进程 LCOS init 瘦身。** 已否决；不是当前问题的根因路径。
6. **`settled` 双戳 + 33ms 等待。** 已删除（v1.0.194），不得再以“等内容稳定”为由恢复。
