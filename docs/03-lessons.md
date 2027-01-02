# 03 · 规则、教训与已否决

> 上限约 12KB / 30 条；已否决最多 10 条。只留仍约束当前源码的规则、已证实结论、已否决方案与分析方法；被推翻或已删条目当版删除。

## A. 仍约束当前源码的规则与不变量

1. **启动回退根因是手工逐帧时间轴与呈现落后。** 只挂一条 `CAAnimationGroup`（模型直达终点、落地只认完成回调），不得恢复显示链接、交接反算或呈现门禁 [日志/代码·v1.0.198；待真机验证]。
2. **导航条淡入只由单条 CA opacity 驱动。** 就绪后 0→0.85/0.18s easeOut 并立即写模型 0.85；未就绪只记 `LCOSEdgePendingFadeInHold`、清动画 alpha=0 [契约；代码·v1.0.198]。
3. **边缘窗口保活看绘制面积不看 alpha。** 1×1/alpha 0.01 无效；用 32×150、纯黑 alpha 0.004 铺底，不接触摸 [契约·v1.0.137；代码·v1.0.196]。
4. **后台只一层 26pt 纯高斯。** 桌面页自扛 `kLCOSDesktopBlurRadius=26.0`；无第二层材质/额外压暗 [代码·v1.0.183/195]。
5. **首帧只写单行且属于本次点击。** 客 reporter 写完即撤显示链接；宿主读共享文件，首帧戳须晚于本次点击（20ms 容差）、不晚于 now+1s；无点击时刻退回 3s 新鲜度 [代码·v1.0.198]。
6. **落地只认当前 token 的 `finished=YES`，`finished=NO` 丢弃（4s 兜底）；揭盖另等首帧。** 新 token 作废旧 token；动画期间禁写 task.layer 几何/position/opacity 或 `removeAllAnimations`；冷落地 hold 只动卡底，等首帧/安全区/几何 ready 再 0.12s 揭盖，热落地恢复交互 [日志/代码·v1.0.199–202；待真机验证]。
7. **客进程不跑宿主初始化，跨进程快照只拿到黑图。** 宿主 UI/hook 只在 LiveContainer 宿主进程；客进程只装首帧 reporter、圆角 observer、门禁/客盾与触摸桥；卡片必须用真实任务视图 transform [代码·v1.0.196]。
8. **几何锁只有 task-exit / native-exit 两个出口。** 进后台、回桌面、点卡回应用都不解锁；全屏安全区唯一来源 `fullscreenSafeAreaInsetsForTaskView:controller:` [代码·v1.0.196]。
9. **圆角单一期望值 `expectedSceneCornerRadius`：缩放期恒定、全屏落定瞬间 0。** 默认 `LCOSDisplayCornerRadius()`（本机 62/回退 44）；命令文件 3 列、客侧瞬时落值写 `cornerack`；缩放/回弹期保持安全半径，全屏落定那拍写 0（各出口落定瞬间写 0，gesture-handoff 不归零）；归零回执后 0.05s 复核补写；冷启动揭盖前复核；`setUpAppPresenter` 重建后重登记 guestScene [契约·v1.0.204–210；待真机验证]。
10. **点击锚点只用于首帧资格，动画时间轴归 CoreAnimation。** 冷/热启动共用 0.34s easeInOutCubic、首帧空档 0.05s；`appearanceAnchor` 只供探针；pending 恢复可重锚 `tapTime`/`beginTime` [代码·v1.0.198/203]。
11. **后台/任务卡视觉不可回退。** 卡 440×956、安全半径→0、等比缩放、卡内无图标；1 号 80%、2–4 号 100%、无阴影；Dock iOS 26+ 用 `UIGlassEffect`（`.clear`、interactive=NO），旧系统高斯回退、不叠 tint；无图标回桌面同曲线；挂载/重挂只写 `bounds.size` [契约·v1.0.174–209；待真机验证]。
12. **出场收尾只按三类出口走。** `animation-complete` 自然落地；`fallback-4s`/`timeout-8s`/`background`/`animation-skipped` 露出式兜底（写全屏 alpha=1/交互开再撤卡）；`return-home`/`task-exit`/`superseded`/`switcher` abort 不碰 task 几何/alpha/可见性；`prepareTaskStage` 无条件 `removeAllAnimations` [代码·v1.0.199–206；待真机验证]。
13. **诊断：双口径心跳判真停顿，只读探针不参与决策。** 主队列 8ms 心跳+CADisplayLink 同断 >20ms 才记 `main stall`；新 Begin 以 `superseded` 结束旧事务，最长 10s `auto-timeout`；probe 每帧采样，无动画标 `(model)`、有动画读 presentationLayer [代码·v1.0.198]。
14. **起播不押后/不做逐像素；启动状态机优先。** 建卡/起播/发请求同一次点击完成，末尾 `[CATransaction flush]`；点击先刷容器 UUID 再按 UUID→bundle 查运行任务，命中热激活；同 bundle pending 合并；15s 兜底复查，仍无任务才失败弹窗并还原桌面 [契约；代码·v1.0.196/208/210]。
15. **后台页与标准模式应用无导航条，但后台触摸面仍可用。** `edgeSurfaceEnabled` 与 `edgeBarVisible` 分离；后台右缘左滑≥40pt 回桌面，不跟手缩放 [契约·v1.0.133；代码·v1.0.196]。
16. **声明与实现必须一一对应。** 无调用声明、旧实现、只写不读变量、死分支、失效注释同批清掉；删文件同步清单与门禁 [代码·v1.0.205–209]。
17. **CI 编译限制。** `UIWindow` 不暴露 `windowNumber`；`@变量` 写 `@(变量)`；只编译 `Core/*.m UI/*.m Gestures/*.m Settings/*.m Background/*.m` [代码·v1.0.196]。
18. **日志分析注意 hitTest 时机与顺序。** `hitTest` 不能靠 `phase==Began` 打点；无 Began 不等于未命中；先分宿主/客进程、对齐 `LCOS LaunchTx:`；客首帧以共享文件戳为准 [代码·v1.0.196]。
19. **录屏逐帧核对，可见段按卡片透明度核对。** `pop=1/found=1` 不算生效；回桌面图标跟飞逐帧量中心/宽度与卡片误差≤2pt [契约；代码·v1.0.198/202→204；待真机验证]。
20. **后台/任务页进入不抬出宿主原生动画。** 上滑退出不得播 LiveContainer 原生翻页；卡片触摸区不得漏进应用内容 [契约]。
21. **出场中途起手先交接再跟手；冷未揭盖只置 pending。** 起手写回安全半径等回执（≤0.06s）；热出场采样 presentation 反解 p0，同事务写模型、`cancelLaunchCurtain` 再 `prepareTaskStage`；进度 `p0+travel/距离`、缩放封顶 S0；取消回应用回弹期保持圆角、完成第一拍写 0；回桌面从当前 `transform.a` 续缩；冷未揭盖只置 `coldLaunchSwipePending` [代码·v1.0.199–209；待真机验证]。
22. **桌面图标跟飞（启动与回桌面）。** `tileView` 只装图标+高亮、`clipsToBounds=NO`，读未变换 `iconBodyFrame`；启动真实图标按卡片当期中心/宽度缩放、不缩小/不回弹；回桌面 0–0.28s 96 段关键帧使中心=卡片、宽度=卡片，0.28s 到 0.94 倍图标位、0.28–0.41s easeOut 回弹；`nameLabel` 不缩放 [契约；代码·v1.0.204/205；待真机验证]。
23. **延迟起播不能沿用点击时的固定时间锚。** 热启动 pending 挂 `lcos.launch.task.hold` 首帧（远未来 `beginTime`、无 token/delegate）；恢复先 `rebaseHotLaunchTimelineForPendingResume`（tapTime=now、beginTime=now）再撤 hold/写全屏模型/装正式组 [代码·v1.0.203/204；待真机验证]。
24. **文字阴影按壁纸亮度逐标签决定，全页静止坐标一次预评估。** 壁纸 4pt 格绘入 sRGB `CGBitmapContext` 并 LUT 转 luma；标签矩形转壁纸坐标外扩 2pt 取平均：<0.30 无阴影、≥0.30 加黑色柔边（0.7/2.0/(0,1)，不写 attributed/NSShadow）；翻页前预评估全页 [契约·v1.0.205–208；待真机验证]。
25. **setter 内写 self 同名属性会无限递归；崩溃保护只降级出问题的那一步。** 直写 ivar；audit 只置一次性 `LCOSLaunchPlaceholderSkipPending`；`startHotAnimation` 返回 BOOL，无 token 立即 `animation-skipped` [代码·v1.0.205/206；待真机验证]。
27. **后台页唯一驱动＋layer 直写（v1.0.215；桥已删）。** 后台页唯一 `CADisplayLink`；卡片/标签/shield 几何动画只写 layer（`CATransaction disableActions`），不得写 `task.transform/center/frame`、`label.frame`、`shield.center/transform`；`LCOSLogGuestSettingsBeat` 同掩码 0.5s 一条；五层门禁不变；无任务在台上时桌面在任务容器之上，桌面入口退后台走 `restoreDesktopFromSwitcher`；边缘手势整段 `beginHostTransformHold` [代码·v1.0.215/220；待真机验证]。

28. **后台输入只认宿主原始触摸；必须先关托管场景层命中（v1.0.220）。** LiveContainer 托管场景的 `CALayerHost` 在 Core Animation 命中层截走卡片触摸，宿主窗口层级（v1.0.219 升 overlay 到 1998 已证伪）和 UIKit 窗口/容器/识别器/触摸幕都挡不住；后台门禁必须递归保存并把 `task.layer` 整棵子树的 `allowsHitTesting` 设 NO（`NSSelectorFromString`、`NSHashTable` 去重、0.12s 巡检补新层），退出在 `restoreBlockedWindows` 恢复原值——参考 `ref/LC-SS-widget-export/LCOrbit/Core/LCOrbitTaskSwitcher.m:123-131`。关闭后 `LCOSPassThroughWindow`（`Normal+100`）`hitTest` 把整页触摸交给 `LCOSBackgroundView` 的宿主触摸（`trackFingerX/Y=point−touchOrigin` 1:1，无桥/预测/客盾 local 闭环，客盾只吸收）；日志 `BG layer hit disabled/restored`、`BG touch begin source=host card=0|1` [代码·v1.0.220；待真机验证]。

29. **后台布局/进场/折叠/弹簧/松手契约（v1.0.221）。** 静止槽位不改：普通 1–4＝d −2,−1,0,+1（0/26/106/335.2）；收缩 5,6,7（0/13/70.18）；两张 6,7/8,9。进场：`setLiveTaskViews` 在首个 `renderCards` 前写 pending 起点（`entryStartTime=0`，桌面全卡/应用非 entryTask 卡），`animateDeckEntryFromLeft` 不预渲染终点，设 `entryStartTime=now` 后渲染起点帧并记 `BG entry start`。横向 `p=clamp(起手页−trackFingerX/233.72,0,maxDeckU)`；普通/收缩/折叠拖动全部只走 `cardRectForIndex:` 槽位布局，无单卡 1:1 抬升。左端弹簧（仅 p<0）：锚点卡（抓卡可见用该卡，否则 page0 可见卡按按压点覆盖/最近）=`cardRect(0)+(trackFingerX−touchStartU×pageDistance)` 1:1；其余卡=`cardRect(0)+deckOverscrollX`，`deckOverscrollX=160×(1−1/(1+excess/355.56))`；右端叠槽后 `rawPage>maxU` 时 `stackShrink=0.05×(1−exp(−excess/80))`。折叠（compactness 1…2）：`cardRectForIndex:` 以 `t=compactness−1` 从收缩槽位插到槽 5 叠堆（x=0、高−20、宽等比）；alpha/标签用 `delta=index−deckPos−t`（终点 5 alpha0 标签淡出、6 alpha0.8、7 alpha1，z 7>6>5，只露 7）。松手：`settleDeckWithVelocity:` T=0.30s、`|v|≥300` 对称至少 1 页；普通落点 0…maxPos−1（count=3 maxPos）、末卡左滑进收缩、收缩右滑过半页/快甩离开；折叠 ≥0.5 页或 v≤−300 落普通 4 槽（count≥4 `deckPos=maxPos−1,compact=0`；count=3 末页）否则回弹收缩；count=2 仅 page0/1；左端越界回 0。回原位用 0.50s 临界阻尼 `LCOSSpringEase(t)=1−(1+8.5t)e^(−8.5t)`（`spring=1`），普通换页 0.35s easeOutCubic（`spring=0`）。拖动 `touchesMoved` 只置 `needsRender`，`motionTick` 先存后清、每显示帧渲染一次。空白竖向锁轴未命中卡绑焦点卡（上滑>100pt 或 v<−800 关闭否则 0.45s 回弹）；锁轴 6pt 且主轴占优（≥1.3×）；删卡补位 0.40s `reflowFromRect/Alpha` [契约+代码·v1.0.221；待真机验证]。

## B. 已否决方案（不得再提）

1. **只做圆角前置/缩 gate 超时/缩放全程取消 cover/改动画时长/提前揭盖/热启占位卡/客进程 init 瘦身。** 根因未消除、违反视觉契约或重复旧路。
5. **用 `finished=NO` 按 presentationLayer 续接旧路径。** 旧组仍在层上、presentation 已停终点；现行见 A6 [日志/代码·v1.0.199]。
6. **放大/回弹最后一段连续收圆角（v1.0.208）。** 违背契约；现行见 A9 [日志/契约·v1.0.209]。
7. **用实时/历史 layer transform 反算客盾 local 屏幕点或逐条锚点积分（v1.0.214–216）。** 桥 local 与宿主渲染几何不同帧（inside=0 176/216、local 夹 0/956、trans 超屏）；桥已删除，现行见 A28。
8. **用抓卡中心反解非均匀槽位 `u`（v1.0.216 `uForIndex`）。** 抓不同卡一页 0–545pt、钉住卡跳状态进越界；现行见 A29。
9. **对客盾 local 误差做帧级 PD 积分（v1.0.217，kp=0.4/kd=0.3）。** 稳态滞后 20–40%（横滑中位只走 79.1%），停手无新 Moved 不收敛、导数项反向；桥已删除，现行见 A28。
10. **对客盾 local 做绝对位移历史参考+有界预测（v1.0.218）。** 参考帧与系统换算帧不对齐会发散（仿真 1600–4700pt），预测放大成 X ±2454、page 6↔1.3、err 夹 +96/−204；桥已删，现行见 A28。
11. **把宿主 overlay 窗口提到客卡窗口之上接卡片触摸（v1.0.219，Alert−2=1998）。** 37 次卡片触摸仍由客进程 UIWindow 命中、宿主只收空白；CALayerHost 在 CA 命中层截走触摸，窗口层级无效；现行见 A28。
12. **恢复客盾触摸桥 + 控制器重做卡片拖动。** 桥 local 反馈在 v1.0.214–218 反复跳/发散；已有宿主原始触摸方案；现行见 A28。
