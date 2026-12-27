# 03 · 规则、教训与已否决

> 上限约 14KB / 30 条；已否决最多 10 条。只留仍约束当前源码的规则、仍影响判断的已证实结论、已否决方案与分析方法。被推翻或代码已删的条目当版删除，不并存。

## A. 仍约束当前源码的规则与不变量

1. **启动回退的根因是手工逐帧模型时间轴与呈现落后，不是圆角/安全区。** 首合或首帧阻塞时模型先到终点、外壳撤卡/揭盖，屏幕仍在缩放；呈现层门禁只观测，不能消除两套时钟。现行只挂一条 `CAAnimationGroup`（模型直达终点、落地只认完成回调），不得恢复显示链接、交接反算或呈现门禁 [日志/录屏证实（现象）；代码事实·v1.0.198；待真机验证（根因定论）]。
2. **导航条淡入只由单条 CA opacity 驱动。** 上屏且目标 scene 前台激活后，`fadeInEdgeBarThenHold:` 加 CABasicAnimation（0→0.85、0.18s easeOut），模型立即 0.85；未就绪只记 `LCOSEdgePendingFadeInHold`、清动画并 alpha=0，就绪后补起；不是出场呈现门禁 [契约；代码事实·v1.0.198；`Core/LCOSCore+Edge.m`]。
3. **v1.0.137 起边缘窗口保活看绘制面积，不看 alpha。** 1×1/alpha 0.01 的锚点实测无效；当前用 32×150、纯黑 alpha 0.004 的铺底提供绘制面积，铺底不接收触摸 [契约·v1.0.137；代码事实·v1.0.196；`Core/LCOSCore+Edge.m` 注释与 `kLCOSEdgeVeilHeight`]。
4. **后台只剩一层 26pt 纯高斯，无第二层材质、无额外压暗。** 桌面页自身承担背景模糊（`UI/LCOSLauncherView.m` 的 `kLCOSDesktopBlurRadius = 26.0`）；全应用只此一层 [代码事实·v1.0.183；v1.0.195 复核]。
5. **首帧只写单行，且必须属于本次点击。** 客 reporter 写完首帧时刻+安全区即撤显示链接；宿主直读共享文件，首帧戳须晚于本次点击（20ms 容差）且不晚于 now+1s，否则作废；无点击时刻退回 3s 新鲜度 [代码事实·v1.0.198；`Core/LCOSAppearanceBridge.m`、`LCOSShellController.m`]。
6. **落地只认当前 token 的 `finished=YES`，`finished=NO` 只丢弃；揭盖另等首帧。** 每次安装发新 token（身份/generation/cold），主动撤销先失效 token；`finished=YES` 才置 landed，`finished=NO` 丢弃交 4s 兜底。动画期间禁其他代码写 task.layer 几何/position/opacity 或 `removeAllAnimations`。冷落地 hold 只动卡底并保留卡后桌面/启动图（无则纯黑），task 全屏静态/alpha=0/交互关，等首帧/安全区/几何 ready 才 0.12s 揭盖；热落地即恢复交互并清理 [日志/录屏证实（现象）；代码事实·v1.0.199/200/202；待真机验证]。
7. **客进程初始化不跑宿主初始化。** 宿主 UI/hook 只在 LiveContainer 宿主进程；客进程只装首帧 reporter、圆角 observer、门禁/盾与触摸桥 [代码事实·v1.0.196；`Core/LCOSCore.m:360-378`、`LCOSCore+Window.m`]。
8. **跨进程快照只拿到黑图。** 宿主 `drawViewHierarchyInRect:`/`snapshotViewAfterScreenUpdates:` 对客应用只能得黑图；后台卡片必须用真实任务视图 transform 出画面 [代码事实；`Background/LCOSBackgroundView.m`]。
9. **几何锁只有 task-exit / native-exit 两个出口。** 进后台、回桌面、点卡回应用都不解锁（v1.0.169/170 已定）；全屏安全区唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:`（v1.0.188）[代码事实·v1.0.196；`LCOSVirtualWindowCoordinator.m`]。
10. **圆角只归客进程一个所有者。** v1.0.204 契约：卡片及过渡期 62、全屏落定 0（只留物理屏裁切）。宿主 `requestGuestCornerRadius:forTask:reason:timeout:` 下发；客窗口落半径后写 `appearance.cornerack`（`<target> <radius> <stamp> <now>`），宿主 `LCOSHostWaitForGuestCornerAck` 每 2ms 校验 target/radius/stamp，上限 40/60ms，超时记日志后继续；离开全屏入口（起手前手势/后台点卡/点击）写 62 等回执，全屏落定/手势取消/`edge-rejected` 写 0；`taskState` 不记 radius，宿主任务层恒不裁切。历史：客窗口裁切、tap 预写+客侧重试/窗口补读（3s 新鲜度）、任务视图底色由结构式全屏唯一清空 [契约·v1.0.204；代码事实·v1.0.172/196/200/201/204；`LCOSAppearanceBridge.m`、`LCOSShellController.m`、`LCOSShellController+Edge.m`]；[待真机验证]。
11. **点击锚点只用于首帧资格判定，动画时间轴归 CoreAnimation。** 冷启动卡与热启动 task 共用 0.34s easeInOutCubic、首帧空档 0.05s；无显示链接/呈现层反算/交接重设；`millisecondsSinceLaunchRequest` 供壳校验首帧，`appearanceAnchor` 只供探针；v1.0.203 起热启动 pending 恢复可重锚 `tapTime`/`beginTime`（A27）[代码事实·v1.0.198/203；`Core/LCOSLaunchCoordinator.m`]。
12. **后台/任务卡视觉不可回退。** 卡固定 440×956、卡片与过渡圆角 62、等比缩放、卡内不放图标；1 号卡 80%、2–4 号 100%、无阴影；背景单层 26pt；无图标回桌面同 0.28s 曲线/alpha、落点屏幕中心且不回弹。冷启卡先 identity 挂载再 `prepareAtCenter:` 写起点；带 transform 写 frame 会按反变换重算 bounds，挂载/重挂统一 transform-safe（仅 identity 写 frame，否则只写 `bounds.size`）、`autoresizingMask=None` [契约·v1.0.174/183/204；代码事实·v1.0.196/200/201]；[待真机验证]。
13. **首帧最终几何与 settings 去重保留，出场收尾只按三类出口走。** `LCOSApplyFinalGuestSettings` 逐字段读回去重、`LCOSFBSceneConfigureParameters` 首合为最终全屏值、`settleSceneSettingsForTaskView:` 出场前预落定。出口：`animation-complete` 自然落地；`fallback-4s`/`timeout-8s`/`background` 露出式兜底（写全屏 alpha=1/交互开再撤卡撤 cover）；`return-home`/`task-exit`/`superseded`/`switcher` abort 不写 task 几何/alpha/可见性、不 commit/flush（`showBackground` 冷未揭盖先 abort 再 `returnHome`）；`prepareTaskStage` 无条件 `removeAllAnimations` 并记规范全屏 `taskState`（不含 radius）[代码事实·v1.0.199/202/204；待真机验证]。
14. **双口径心跳才判真主线程停顿。** 主队列 8ms 心跳 + CADisplayLink 心跳；两者同时断 >20ms 才记 `main stall`，仅主队列饿死记 `heartbeat starved (display link alive)`；Beat/Mark 只在事务中记录；新 Begin 以 `superseded` 结束旧事务；最长 10s 自动 `auto-timeout` [代码事实·v1.0.198；`Core/LCOSLaunchProbe.m`]。
15. **出场只读探针记录症状、不参与决策。** `sampleAppearanceFinishProbe` 每帧采样（变化即打、间隔 >40ms 也打、250ms 心跳），每行带 cover/host/overlay/edge/task 的 scene/activationState/hidden；无动画标 `(model)`，有动画读 presentationLayer 并带 key/beginTime/duration；已删模型/呈现比较判据 [代码事实·v1.0.198；`LCOSShellController.m`]。
16. **起播路径不得押后、不得跑图标逐像素分析。** 建卡/起播/发请求在同一次点击完成；坏掉最多没有动画，不能影响应用打开；起播末尾 `[CATransaction flush]` 交第 0 帧 [契约；代码事实·v1.0.196]。
17. **后台页与标准模式应用无导航条，但后台触摸面仍可用。** `edgeSurfaceEnabled` 与 `edgeBarVisible` 分离（v1.0.133）；后台页右缘左滑≥40pt 回桌面，不跟手缩放 [契约；代码事实·v1.0.196；`LCOSCore+Edge.m`、`LCOSShellController+Edge.m`]。
18. **源码内声明与实现必须一一对应。** 分类文件声明与 `.m` 实现逐项核对；无调用声明、旧实现、只写不读变量、死分支、失效注释同批清掉（v1.0.204 删 `LCOSHighResIcon.m` 五个死类/形状即例），删文件同步删清单与门禁校验 [代码事实·v1.0.197/204 复核]。
19. **CI 环境的编译限制。** GitHub Actions macOS clang++：`UIWindow` 不暴露 `windowNumber`（改用 `window.windowScene`/层级等）；`@变量` 须写 `@(变量)`；只编译 `Core/*.m UI/*.m Gestures/*.m Settings/*.m Background/*.m`，不编译 `tools/`、`docs/` [代码事实·CI 环境；v1.0.196]。
20. **hitTest 里不能靠 `phase==Began` 打点。** 真机日志在该时机打不出 `phase=Began` 记录，命中分析要用其它判据；不要把“没有 Began 日志”当成没有命中 [代码事实·历史日志；v1.0.196 复核]。
21. **日志分析顺序。** 先分宿主/客进程，再对齐 `LCOS LaunchTx:` 事务（Begin/Mark/Beat/End）；启动事务只记在宿主；客首帧以共享文件时间戳为准；屏面现象优先看 finish probe 的模型/呈现对比行 [代码事实·v1.0.196]。
22. **录屏逐帧核对。** 对每个要判定的视觉点（起播、揭盖、回桌面、后台入/出），先读探针日志时间点，再在录屏中找同帧核对；不能只以日志替代画面判断。回桌面图标跟飞须逐帧量图标视觉中心/宽度与卡片误差（≤2pt）、t=0.28s 落在 0.94 倍图标位并 0.13s 回弹 [契约；代码事实·v1.0.198/204]。
23. **后台/任务页进入不抬出宿主原生动画。** 上滑退出后台应用不得播放 LiveContainer 原生翻页动画；从应用内进后台再退出与桌面路径一致；卡片触摸区域不得漏进应用内容 [契约；`LCOSShellController`/`LCOSBackgroundView`]。

24. **出场中途起手手势先交接再跟手，冷未揭盖只置 pending。** 起手先写回客圆角 62 等回执（`edge-begin-hot`/`edge-begin-revealed`，上限 0.06s；拒绝分支 `edge-rejected` 写 0）。热出场采样 presentation 反解 p0，同一 `disableActions` 事务写回模型并 `cancelLaunchCurtain`，再 `prepareTaskStage`；进度 `p=p0+travel/距离`、缩放封顶 S0；取消回应用先写客圆角 0 等回执（`edge-cancel`，上限 0.04s）再 0.20s 写 transform/center/alpha，回桌面从当前 `transform.a` 继续缩。冷未揭盖只置 `coldLaunchSwipePending`（不碰 task/几何/alpha/appearance/probe/token），抬手判回桌面走 `returnHome`，否则 `resetTransition` [代码事实·v1.0.199/204]；[待真机验证]。

25. **回桌面由真实桌面图标跟随卡片飞回图标位再回弹。** 不建副本、不缩整格：`LCOSAppIconView` 私有 `tileView` 只装 `iconImageView`+`highlightView`，`layoutSubviews` 只写 `tile.bounds/center`，几何用未变换的 `iconBodyFrame`；`tileView.clipsToBounds=NO`。key 为 `lcos.home.icon.follow`：0–0.28s 96 段采样关键帧使图标每帧视觉中心=卡片中心、宽度=卡片宽度，t=0.28 到 0.94 倍图标位，0.28–0.41s 0.13s easeOut 回弹到 identity；`holdEnd`/预放大/远边锚定/`allowPop` 已删。卡片淡出起点=图标完整落入桌面可见区（容差 0.25pt，未满足取 0.98）。`nameLabel` 不缩放且在飞行中插到 `tileView` 下，阴影飞行中隐藏、落地恢复；目标图标临时置顶、按代次 0.41s 后插回原 index；换页/隐藏桌面/回桌面前复位。取缓存高清图，未就绪回退原图；无图标路径仍中心收缩、不回弹 [契约·v1.0.204；代码事实·v1.0.204；`LCOSAppIconView.m`、`LCOSGrid.m`、`LCOSLauncherView.m`、`LCOSShellController+Edge.m`]；[待真机验证]。

26. **可见段必须按卡片透明度逐帧核对，不能只看动画标志/起播日志。** v1.0.202 的 1.05→0.94 全被卡片挡住，用户只看见 0.94→1.0 放大；判据要回答卡片透明帧的图标状态，`pop=1/found=1` 不算生效。v1.0.204 因此改为真实图标跟飞，且淡出起点与图标完整落入可见区对齐 [日志/录屏证实（现象）；代码事实·v1.0.202→204；待真机验证]。

27. **延迟起播不能沿用点击时的固定时间锚。** 热启动 pending（scene 未激活）恢复时若直接装正式组，`beginTime=点击+0.05s` 已在过去，`fillMode=Both` 从已推进帧起播（presented scale≈1.0），用户看到“没有缩放”。规则：pending 时 task 挂 `lcos.launch.task.hold` 首帧（远未来 `beginTime`、无 token/delegate、不动模型）；恢复先 `rebaseHotLaunchTimelineForPendingResume`（v1.0.204 起 `tapTime=now`、`beginTime=now`，去掉额外 50ms；保留 active/observer），再同一禁隐式事务撤 hold、写全屏模型、装正式组；正常热启动不 hold/rebase，清理走 `beginTap`/`cancelLaunchCurtain` [代码事实·v1.0.203/204；待真机验证]。
28. **高清桌面图标异步预生成，失败回退原图。** `LCOSHighResIcon` 只调 LiveContainer 已装的 IconServices 入口 `+[UIImage generateIconForBundleURL:style:hasBorder:]` 触发 swizzle，按 HomeScreen 描述符、`scale=UIScreen.scale×5` 请求；结果须 ≥max(480px, 原图宽px×1.5) 才收，NSCache countLimit=2，同 bundle 不并发；启动后（非起播路径）`prepareForAppModel:` 异步生成不阻塞起播，桌面空闲 1s `warmUpWithBundlePath:` 只预热一次；入口缺失/未装上记一次 unavailable 不再试；失败回退原图 [代码事实·v1.0.204；`Core/LCOSHighResIcon.h/.m`]；[待真机验证]。


## B. 已否决方案（不得再提）

1. **落地即撤掉独立 cover 窗口、改在宿主窗口挂黑 hold。** 否决理由：旧帧重放覆盖整屏，连独立 edge 窗口也一起回退；换宿主窗口黑 hold 不能消除触发源，且属于窗口结构改动。重提条件：新判据证明触发源或重放与 cover 窗口归属有关。**注：保留 cover 窗口并在落地后 hold 保持卡底静态（v1.0.200 卡后桌面，v1.0.202 起保留启动图）不属于本否决项。**
2. **只做圆角前置 + 缩 gate 超时。** 根因未消除，已否决。
3. **缩放全程取消独立 cover 窗口。** 已否决。
4. **改动画时长 / 提前揭盖 / 热启动占位卡。** 已否决；会违反视觉契约或重复“占位卡”旧路。
5. **客进程 LCOS init 瘦身。** 已否决；不是当前问题的根因路径。
6. **用 `finished=NO` 按 presentationLayer 续接旧路径（已删，不得重提）。** 旧组/关键帧仍在图层上且 delegate 未失效，presentation 已停在终点，续接从终点到终点；主动撤组又触发迟到回调占住任务层 [日志/录屏证实（现象）；代码事实·v1.0.199]。现行规则见 A6；[待真机验证]。
