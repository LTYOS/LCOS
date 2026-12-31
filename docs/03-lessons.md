# 03 · 规则、教训与已否决

> 上限约 12KB / 30 条；已否决最多 10 条。只留仍约束当前源码的规则、已证实结论、已否决方案与分析方法；被推翻或代码已删的条目当版删除。

## A. 仍约束当前源码的规则与不变量

1. **启动回退的根因是手工逐帧模型时间轴与呈现落后，不是圆角/安全区。** 首合/首帧阻塞时模型先到终点、外壳撤卡/揭盖而屏幕仍在缩放；现行只挂一条 `CAAnimationGroup`（模型直达终点、落地只认完成回调），不得恢复显示链接、交接反算或呈现门禁 [日志/录屏证实；代码事实·v1.0.198；待真机验证（根因定论）]。

2. **导航条淡入只由单条 CA opacity 驱动。** 上屏且目标 scene 前台激活后，`fadeInEdgeBarThenHold:` 加 CABasicAnimation（0→0.85、0.18s easeOut）并立即写模型 0.85；未就绪只记 `LCOSEdgePendingFadeInHold`、清动画并 alpha=0，就绪后补起；不是出场呈现门禁 [契约；代码事实·v1.0.198]。

3. **v1.0.137 起边缘窗口保活看绘制面积，不看 alpha。** 1×1/alpha 0.01 的锚点实测无效；当前用 32×150、纯黑 alpha 0.004 的铺底提供绘制面积，铺底不接收触摸 [契约·v1.0.137；代码事实·v1.0.196]。

4. **后台只剩一层 26pt 纯高斯，无第二层材质、无额外压暗。** 桌面页自身承担背景模糊（`UI/LCOSLauncherView.m` 的 `kLCOSDesktopBlurRadius = 26.0`）；全应用只此一层 [代码事实·v1.0.183；v1.0.195 复核]。

5. **首帧只写单行，且必须属于本次点击。** 客 reporter 写完首帧时刻+安全区即撤显示链接；宿主直读共享文件，首帧戳须晚于本次点击（20ms 容差）且不晚于 now+1s，否则作废；无点击时刻退回 3s 新鲜度 [代码事实·v1.0.198]。

6. **落地只认当前 token 的 `finished=YES`，`finished=NO` 只丢弃；揭盖另等首帧。** 新 token（身份/generation/cold）作废旧 token；`finished=NO` 交 4s 兜底。动画期间禁写 task.layer 几何/position/opacity 或 `removeAllAnimations`。冷落地 hold 只动卡底并保留卡后桌面/启动图（无则纯黑），task 全屏静态/alpha=0/交互关，等首帧/安全区/几何 ready 才 0.12s 揭盖；热落地恢复交互并清理 [日志/录屏证实（现象）；代码事实·v1.0.199/200/202]；[待真机验证]。

7. **客进程不跑宿主初始化，跨进程快照只拿到黑图。** 宿主 UI/hook 只在 LiveContainer 宿主进程；客进程只装首帧 reporter、圆角 observer、门禁/盾与触摸桥。宿主 `drawViewHierarchyInRect:`/`snapshotViewAfterScreenUpdates:` 对客应用只能得黑图，后台卡片必须用真实任务视图 transform [代码事实·v1.0.196；`LCOSCore.m:360-378`、`LCOSCore+Window.m`、`LCOSBackgroundView.m`]。

8. **几何锁只有 task-exit / native-exit 两个出口。** 进后台、回桌面、点卡回应用都不解锁（v1.0.169/170 已定）；全屏安全区唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:`（v1.0.188）[代码事实·v1.0.196；`LCOSVirtualWindowCoordinator.m`]。

9. **圆角走单一期望值（客窗口 layer 与客 scene 同步），缩放期恒定、全屏落定瞬间 0。** `expectedSceneCornerRadius` 默认 `LCOSDisplayCornerRadius()`（v1.0.210 B 方案起为设备默认圆角，本机 62/回退 44；v1.0.207–209 曾减 2pt 为 60/42），scene settings 各入口与客窗口 layer 同步取值；v1.0.209 起 `LCOSHostSetGuestCornerRadius` 只传 radius/guest、共享文件 3 列 `<target> <radius> <stamp>`，客侧 `applyRadius:` 一律瞬时落值并写 `cornerack`，圆角动画路径（6 列/curve/CABasicAnimation）整批删除。冷启动、热启动、卡片返回应用、edge-cancel 四路统一：缩放/回弹期间圆角保持显示安全半径不变，全屏落定那一拍直接写 0（冷启动落地时幕布与客窗口同拍 0；热启动落地第一拍 0；卡片返回在完成点先写客 0 再撤卡片遮罩；edge-cancel 回弹完成第一拍 0）；离开全屏写安全半径等 `cornerack` 回执，`present` 只写不等，`edge-rejected` 与露出式兜底立即 0，`gesture-handoff` 不归零；归零回执后延后 0.05s 复核 scene settings（不一致补写一次，再延后 0.05s 复读），等待期间期望值变了就放弃；v1.0.210 起冷启动落地只瞬时写 0（不等客回执），揭盖前再复核，`setUpAppPresenter` 重建后重新登记 guestScene，`confirm` 直接写当前 presenter 的 FBScene。顶部安全区 62 不变，宿主任务层不裁切 [契约·v1.0.204–210；待真机验证]。

10. **点击锚点只用于首帧资格判定，动画时间轴归 CoreAnimation。** 冷启动卡与热启动 task 共用 0.34s easeInOutCubic、首帧空档 0.05s；无显示链接/呈现层反算/交接重设；`millisecondsSinceLaunchRequest` 供壳校验首帧，`appearanceAnchor` 只供探针；v1.0.203 起热启动 pending 恢复可重锚 `tapTime`/`beginTime`（A27）[代码事实·v1.0.198/203]。

11. **后台/任务卡视觉不可回退。** 卡 440×956、卡片/过渡圆为安全半径、全屏落定瞬间 0（v1.0.209，缩放过程不改圆角）、等比缩放、卡内不放图标；1 号卡 80%、2–4 号 100%、无阴影；Dock iOS 26+ 用系统 `UIGlassEffect`（v1.0.208 `.clear`、`interactive=NO`），iOS 15–25 高斯回退，互斥且不叠 tint/edge/sheen；无图标回桌面同曲线、落屏幕中心不回弹；挂载/重挂只写 `bounds.size`（identity 才写 frame）[契约·v1.0.174–209；待真机验证]。

12. **出场收尾只按三类出口走。** `animation-complete` 自然落地；`fallback-4s`/`timeout-8s`/`background`/`animation-skipped` 露出式兜底（写全屏 alpha=1/交互开再撤卡）；`return-home`/`task-exit`/`superseded`/`switcher` abort 不碰 task 几何/alpha/可见性、不 commit/flush；v1.0.206 热无 token 立即 `animation-skipped`。`LCOSApplyFinalGuestSettings` 逐字段读回去重；`prepareTaskStage` 无条件 `removeAllAnimations` 并记规范 `taskState` [代码事实·v1.0.199/202/204/206；待真机验证]。

13. **诊断规则：双口径心跳判真停顿，只读探针记录症状不参与决策。** 主队列 8ms 心跳 + CADisplayLink；两者同断 >20ms 才记 `main stall`，仅主队列饿死记 `heartbeat starved (display link alive)`；新 Begin 以 `superseded` 结束旧事务，最长 10s `auto-timeout`。`sampleAppearanceFinishProbe` 每帧采样（变化即打、间隔 >40ms 也打、250ms 心跳），每行带 cover/host/overlay/edge/task 的 scene/activationState/hidden；无动画标 `(model)`，有动画读 presentationLayer 并带 key/beginTime/duration [代码事实·v1.0.198]。

14. **起播路径不得押后、不得跑图标逐像素分析。** 建卡/起播/发请求在同一次点击完成；坏掉最多没有动画，不能影响应用打开；起播末尾 `[CATransaction flush]` 交第 0 帧。v1.0.210 起无容器数据应用首次打开（cachedUUID=none、running=0）也必须建冷启动卡；否则任务动画只能播在尚无客首帧的空任务层上，用户看不到缩放。v1.0.208 起点击/启动状态机优先：刷新容器 UUID 后按 UUID→bundle 查运行任务，命中直接热激活（不发深链、不等回调）；同 bundle pending 合并；宿主回调只负责首次创建认领与 `resolvedUUID` 回填；15 秒兜底复查，命中热激活撤销提示，仍无任务才失败弹窗并还原桌面 [契约；代码事实·v1.0.196/208]。

15. **后台页与标准模式应用无导航条，但后台触摸面仍可用。** `edgeSurfaceEnabled` 与 `edgeBarVisible` 分离（v1.0.133）；后台页右缘左滑≥40pt 回桌面，不跟手缩放 [契约；代码事实·v1.0.196]。

16. **源码内声明与实现必须一一对应。** 分类声明与 `.m` 逐项核对；无调用声明、旧实现、只写不读变量、死分支、失效注释同批清掉，删文件同步清单与门禁（v1.0.205 删 `LCOSHighResIcon`、v1.0.206 删进程安全模式与旧阴影、v1.0.207 删 attributed/NSShadow 与 `dockItems`、v1.0.208 删 `LCOSRecordLaunchSource`/`LCOSPeekLaunchRequest`、0.5s 调度与旧阴影刷新；v1.0.209 删 `LCOSCornerAnimationCurve`/`LCOSCornerCurveName`/`LCOSCornerCurveFromName`/`LCOSCornerTimingFunctionName`、客侧 `applyRadius:duration:delay:curve:animated:` 与 `CABasicAnimation` 分支、`hotLaunchAnimationRemainingDuration`、`lcos.revealCorner` 与 6 列格式）[代码事实·v1.0.205–209]。

17. **CI 环境的编译限制。** GitHub Actions macOS clang++：`UIWindow` 不暴露 `windowNumber`（用 `windowScene`/层级）；`@变量` 须写 `@(变量)`；只编译 `Core/*.m UI/*.m Gestures/*.m Settings/*.m Background/*.m` [代码事实·CI 环境；v1.0.196]。

18. **日志分析注意 hitTest 时机与顺序。** `hitTest` 里不能靠 `phase==Began` 打点（该时机真机日志打不出）；不要把“没有 Began 日志”当作没有命中。分析先分宿主/客进程，再对齐 `LCOS LaunchTx:` 事务；启动事务只记宿主；客首帧以共享文件时间戳为准；屏面优先看 finish probe 的模型/呈现对比 [代码事实·v1.0.196 复核]。

19. **录屏逐帧核对，可见段按卡片透明度核对。** 每个视觉点先读探针日志时间点，再在录屏找同帧；判据要回答卡片透明帧的图标状态，`pop=1/found=1` 不算生效（v1.0.202 的 1.05→0.94 全被卡片挡住）。回桌面图标跟飞逐帧量视觉中心/宽度与卡片误差（≤2pt）、t=0.28s 落 0.94 倍图标位并 0.13s 回弹 [契约；代码事实·v1.0.198/202→204；待真机验证]。

20. **后台/任务页进入不抬出宿主原生动画。** 上滑退出后台应用不得播放 LiveContainer 原生翻页；从应用内进后台再退出与桌面路径一致；卡片触摸区不得漏进应用内容 [契约；`LCOSShellController`/`LCOSBackgroundView`]。

21. **出场中途起手手势先交接再跟手，冷未揭盖只置 pending。** 起手写回安全半径等回执（上限 0.06s；`edge-rejected` 写 0）；热出场采样 presentation 反解 p0，同事务写模型、`cancelLaunchCurtain` 再 `prepareTaskStage`；进度按 `p0+travel/距离`、缩放封顶 S0；取消回应用的回弹期间保持圆角不变、回弹完成第一拍写 0 并复核（v1.0.209），回桌面从当前 `transform.a` 续缩；冷未揭盖只置 `coldLaunchSwipePending`（不碰 task/几何/alpha/appearance/probe/token），抬手判回桌面走 `returnHome`，否则 `resetTransition` [代码事实·v1.0.199/204/205/207/208/209；待真机验证]。

22. **真实桌面图标跟飞规则（启动与回桌面）。** `tileView` 只装图标+高亮、`clipsToBounds=NO`，几何读未变换 `iconBodyFrame`。启动：`followModel` 让卡片层下真实图标按卡片当期中心/宽度缩放，不缩小、不回弹、不飞回，卡片 alpha 到 1 即撤；冷启动隐藏 cover 快照层；异常/回桌面/新出场复位。回桌面：0–0.28s 96 段关键帧使每帧视觉中心=卡片中心、宽度=卡片宽度，t=0.28 到 0.94 倍图标位，0.28–0.41s easeOut 回弹；卡片淡出起点=图标完整落入桌面可见区；`nameLabel` 不缩放、飞行中插到 `tileView` 下并隐藏阴影；目标图标临时置顶并 0.41s 后插回；无图标仍中心收缩、不回弹 [契约·v1.0.204/205；代码事实·v1.0.204/205；待真机验证]。

23. **延迟起播不能沿用点击时的固定时间锚。** 热启动 pending（scene 未激活）时 task 挂 `lcos.launch.task.hold` 首帧（远未来 `beginTime`、无 token/delegate、不动模型）；恢复先 `rebaseHotLaunchTimelineForPendingResume`（`tapTime=now`、`beginTime=now`，保留 active/observer），再同一禁隐式事务撤 hold、写全屏模型、装正式组；否则 `fillMode=Both` 从已推进帧起播。正常热启动不 hold/rebase，清理走 `beginTap`/`cancelLaunchCurtain` [代码事实·v1.0.203/204；待真机验证]。

24. **局部文字阴影按壁纸亮度逐标签决定，全页静止坐标一次预评估。** 壁纸每 4pt 一格绘入单一 sRGB `CGBitmapContext` 并 LUT 转线性 luma；标签矩形转壁纸坐标、外扩 2pt 取平均：<0.30 无阴影、≥0.30 给 `nameLabel.layer` 加黑色柔边阴影（opacity 0.7/radius 2.0/offset (0,1)，普通 text，不写 attributed/NSShadow），暗处 opacity 0 清 shadowColor，日志记 `layer=`；缓存键 image+尺寸。v1.0.208 起 `refreshLocalTextShadowsForAllPages` 翻页前遍历所有页，标签按 `pageContainer` 缩放反变换回静止尺寸、去掉页索引与 `contentOffset`；应用重建/布局/换壁纸/页缩放回 1.0 触发，翻页不再补算，旧 `refreshLocalTextShadows` 与滚动补算已删 [契约·v1.0.205/207/208；代码事实·v1.0.205–208]；[待真机验证]。

25. **setter 内写 self 同名属性会无限递归；崩溃保护只降级出问题的那一步。** v1.0.205 setter 递归致冷启崩溃留 `launch.step=3`；下次安全模式禁掉热动画/跟飞、圆角靠 4s 兜底。v1.0.206 直写 ivar；audit 只置一次性 `LCOSLaunchPlaceholderSkipPending` 跳过下一张占位卡，`startHotAnimation` 返回 BOOL，无 token 立即 `animation-skipped`；不得整进程掩盖单步 [代码事实·v1.0.205/206；待真机验证]。

27. **后台交互层单一驱动＋保序环＋layer 直写（v1.0.215）。** 后台页唯一 `CADisplayLink` 常驻：每帧 `LCOSBackgroundTouchBridgeHostDrain` 读保序环（64B 头＋64 槽×64B 槽头＋16×64B 环，客盾按 `(session,hash)` 领专属槽，先写环后推进槽头，宿主按 seq 消费全部事件），宿主输入为裸 `touchesBegan/Moved/Ended/Cancelled`（不再用 Tap/Pan 识别器）；两条来源进同一个 `ingestTouchPhase:` 状态机。卡片/标签/shield 几何动画只写 layer（`CATransaction disableActions`），不得每帧写 `task.transform/center/frame`、`label.frame`、`shield.center/transform`；`LCOSLogGuestSettingsBeat` 同掩码 0.5s 内只留一条。触摸门禁五层（同/跨进程门禁、客盾、触摸幕、冻结识别器、0.5s 心跳）保持不变；无任务在台上时桌面必须在宿主任务容器之上，桌面入口退后台走 `restoreDesktopFromSwitcher` 完整恢复；边缘手势整段 `beginHostTransformHold` [代码事实·v1.0.215；待真机验证]。

28. **桥手势按帧批处理＋帧级跟踪器；横向均匀 page＋整排 1:1 平移，禁用槽位反解（v1.0.217）。** 一帧 drain 的桥记录必须一起处理：批内用同一份帧初几何算门限/锁轴，只取最后一条 local，拖动每帧只提交一次；速度只用每帧跟踪器样本（80–120ms 窗），不得用“实时卡片中心+local”的 `fingerPoint`（v1.0.216 因此出现 v/trans 反号、trans 326 超屏、coast 6 页）。跟踪器以 `err=(local−anchor)×卡片宽/高` 为传感器，每帧一次 `step=clamp(0.4×err+0.3×(err−lastErr), ±30pt)`（0.5pt 死区，对帧级延迟 0–3 帧稳定）；竖向 `dragOffsetY=trackFingerY`。横向 `page=clamp(pageStart−trackFingerX/233.72,0,maxU)` 均匀推进，拖动期间整排按起手 `dragBaseRect` 快照 + `dragTranslationX=trackFingerX` 1:1 平移，抓到的卡中心=起手中心+trackFingerX；不得用抓卡中心反解 u（非均匀槽位+钉住会让一页 0–545pt 不等、普通槽位进越界）。越界端 `dragTranslationX=boundaryFingerX`、`dragOverX=0.45×excess`（右端收缩态槽 5 `dragFixedIndex` 不叠），并用“当前卡实际位移+锚点误差”直接估手指，避免进入越界时突然缩回。未配对 Ended 绝不当点击 [代码事实·v1.0.217；`Background/LCOSBackgroundView.m`；待真机验证]。

29. **后台槽位、越界与松手目标（v1.0.217 契约）。** 普通 1,2,3,4＝d −2,−1,0,+1（x 0/26/106/335.2）；收缩 5,6,7（0/13/70.18）；两张态 `count==2` 锚点 `anchors[2]=13`（6）、`anchors[3]=center`（8=0=7）、`anchors[4]=center+229.2`（9）：应用进入 8,9；桌面进入/收缩删卡剩 2 卡 6,7；1 卡居中。越界视觉由 `dragOverX` 施加、`deckOverscrollX` 只作逻辑/日志量；右端收缩态起手时 `dragFixedIndex=maxPos−2`（槽 5）固定不叠，槽 6/7 叠 0.45×越界位移；左端（含 8,9）回端点。惯性 T=0.30s：`targetFloat=page−v.x×0.30/233.72`，`|v|≥300` 左右对称至少 1 页；count≥4 普通落点只允许 0…maxPos−1（4 槽填满），count=3 允许 0…maxPos；普通左滑末卡且 v.x≤0 进收缩 maxU；收缩右滑慢拖过半页或快甩才离开收缩（小抖动回弹回收缩），count≥4 落 ≤maxPos−1；右端收缩越界松手回普通（count≥4 `deckPos=maxPos−1,compactness=0`；count≤3 普通末页）；左端越界回 0。松手用 `dragSettleFromRect/Alpha` 快照 0.35s easeOutCubic 混合到目标槽位，不用 `settleActive` 指数逼近。删卡补位仍用每卡 `reflowFromRect/Alpha` 0.40s 混合，reflow 期间不硬切 [契约+代码事实·v1.0.217；待真机验证]。

## B. 已否决方案（不得再提）

1. **只做圆角前置 + 缩 gate 超时。** 根因未消除，已否决。

2. **缩放全程取消独立 cover 窗口。** 已否决。

3. **改动画时长 / 提前揭盖 / 热启动占位卡。** 已否决；会违反视觉契约或重复“占位卡”旧路。

4. **客进程 LCOS init 瘦身。** 已否决；不是当前问题的根因路径。

5. **用 `finished=NO` 按 presentationLayer 续接旧路径（已删，不得重提）。** 旧组/关键帧仍在图层上且 delegate 未失效，presentation 已停在终点，续接从终点到终点；主动撤组又触发迟到回调占住任务层 [日志/录屏证实（现象）；代码事实·v1.0.199]。现行规则见 A6；[待真机验证]。

6. **在放大/回弹最后一段连续收圆角（v1.0.208）。** 真机可见圆角在缩放中变化，且冷启动只在揭盖时才归零、全屏后约 0.35s 才变方；主人明确要求“缩放过程不改变圆角，全屏后立马变 0”，已否决。现行规则见 A9：缩放期保持显示安全半径，落定那一拍瞬时写 0 [日志/录屏证实（现象）；契约·v1.0.209]。

26. **无容器数据首开必须走冷启动卡，新建任务必须重新登记当前 scene。** v1.0.209 真机反馈：无容器数据应用第一次打开没有缩放动画；日志显示 `onAppTapped` 因 `cachedUUID=none && running=0` 跳过建卡，`presentTask` 按热启动在空任务层上播 0.34s 动画，而客首帧在 Porthole 晚 23ms、黄果短剧晚 0.11s、百度网盘晚 1.615s，动画结束时仍无内容。v1.0.210 改为所有未运行点击都建冷启动卡/图标跟飞/时间轴，由既有首帧门禁等客就绪再揭盖；同时 `setUpAppPresenter` 重建后重新登记 `pinnedGuestScenes`、`confirm` 直接写当前 presenter 的 FBScene，冷启动落地只瞬时写 0（不等客回执）、揭盖前复核。v1.0.210 另按主人确认的 B 方案把过渡安全半径从 60 改回设备默认 62（回退 44），全屏仍落定瞬间 0 [日志/录屏证实（现象）；契约·v1.0.210；待真机验证]。
