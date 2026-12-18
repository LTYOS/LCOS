# LCOS v1.0.190

主题：**导航条只在真的上屏后才淡入；落地后到揭示完成加只读探针，给"旧帧重放"一个实证。**

## 冷启动白条整条硬亮（修复确定项）
- 现象（录屏逐帧）：冷启动第一个应用，f36 首次出现导航条时整条已经是 0.85 亮度、
  没有淡入；f36 在落地（finish）后约 0.1 秒，与客进程 `+load` / `init` / `dormant`、
  宿主 `geometry merged into host scene update` 同一时段。f1–f35 无白条，f37 起纯黑到揭示。
- 根因：`Background/LCOSShellController.m -presentTask:` 收尾先 `refreshInteractionState`
  再无条件调 `fadeInEdgeBarThenHold:`；而 `Core/LCOSCore+Edge.m -fadeInEdgeBarThenHold:`
  只查 `edgeBarVisible`（模式允许），不查边缘窗口是否已上屏（`hidden` / `windowScene` /
  条是否在窗内），直接 `removeAllAnimations` 后把 `bar.alpha` 写成 0.85 并挂 0.18 秒动画。
  窗口还没呈现时动画就跑完了，上屏第一帧就是整条 0.85。
- 修法：
  - `Core/LCOSCore+Edge.m` 新增 `-edgeBarOnScreen`：模式可见 **且** 边缘窗口非空、
    `hidden == NO`、已有 `windowScene`、条不隐藏且在窗内。
  - `-fadeInEdgeBarThenHold:` 首行改为判 `edgeBarOnScreen`，不满足时只记下 hold 并返回
    `LCOS Edge: bar fade-in deferred (window not on screen) hold=...`；之后哪次
    `refreshEdgeSurface` 确认条已在屏上就补起一次（`bar fade-in resumed ...`）。动画
    completion 里再判一次，窗口被撤下就不再挂 1.5 秒淡出；hold 从真正上屏后的淡入起算。
    被模式切换、模态或触摸打断时，待办淡入清除，不会延迟补亮。
  - `presentTask:` 收尾删掉重复的 `[self updateNavigation]`（`refreshInteractionState`
    内部已刷两个 shell 并重排系统层级），刷新后交给 `fadeInEdgeBarThenHold:` 判在屏。
  - `Core/LCOSCore+Private.h` 声明 `-edgeBarOnScreen` 与探针用的 `-edgeProbeStateString`。

## 旧帧判据探针（只读，不改行为）
- `LCOSShellController.m`：`finishAppearanceZoomWithReason:` 落地后（仅保留占位卡的那条路）
  挂一个主线程 `CFRunLoopObserver`，每次进 runloop 休息前采样，**值变化才写一行**
  `LCOS Probe: finish t=... el=...ms since=...ms ...`，直到揭示淡出完成 / 占位卡撤掉 /
  1.5 秒超时。记录：占位卡模型与 presentation 的 transform/center/alpha、动画 key 数与
  `beginTime`；任务 transform/alpha/hidden/window.hidden/superview.alpha；宿主窗口与
  overlay 的 hidden/windowScene；边缘窗口 hidden/scene/条 alpha 与 presentation alpha/
  `edgeBarOnScreen`；桌面 pageScale/backdropBlurProgress/隐藏。用于验证 f36 是否来自
  客场景首次激活/几何合并时系统按旧快照重放（本版**不下定论**，v1.0.191 按证据二选一）。

## 判据日志（补统一时刻 `t=%.3f`）
- 统一用 `CACurrentMediaTime()` 的 `t=`，与已有的 `anchor=`（卡的 CA 0 点）直接相减：
  - 启动：`curtain up` / `card committed` / `curtain adopted`（coordinator 与 shell 各一条，
    shell 带 `anchor`）/ `desktop handoff`。
  - 出场：`appearance start`、`curtain fallback`、`appearance first tick`、`appearance handoff`、
    `task appearance animated`（带 `anchor`）、`appearance content overlaid`、`task active`、
    `APP live`。
  - 宿主：`appearance scene settings settled`、`geometry merged into host scene update`、
    `chrome re-asserted`、`fullscreen re-asserted`、`app index built`。
  - 客进程/圆角：`LCOS load: +load invoked`、`LCOSCore: init`、`virtual-window guest dormant`、
    `initialize START/COMPLETE`、`guest first frame`、`guest window corner radius`、
    `guest geometry drift`；新增宿主侧 `LCOS Appearance: host set guest corner radius=... guest=... t=...`。
  - 边界层：`refreshEdgeSurface` 两个出口各打一次"值变化才记"的
    `LCOS Edge: surface changed mode=... available=... modal=... hidden=... bar=... scene=... retract=... t=...`；
    `bar fade-in start/deferred/resumed/abandoned` 与 `chrome ready` 也带 `t=`。

## 删除与合并
- 删掉 `presentTask:` 尾部单独的 `[self updateNavigation]`：同一次收尾里原本刷两遍边缘层，
  现在只剩 `refreshInteractionState` 这一条路。
- `Core/LCOSCore+Edge.m` 的 `chrome ready` 日志复用开头取出的 `mode`，不再重复求值。
- 本版**不动**：curtain 与 task 的缩放/交接/揭示结构、0.90 门槛、0.18 首帧门禁、
  几何锁与安全区来源、后台/回桌面路径、导航条样式与手势。

## 待真机验证（本版未在真机验证）
- 冷启动 4 个应用各录屏：首个应用 f36 附近不再出现整条 0.85 硬亮；条从上屏后开始淡入。
- 日志出现/不出现 `LCOS Edge: bar fade-in deferred` / `resumed` 与对应的
  `LCOS Edge: surface changed` 时序，能对上 f36 时刻；若 deferred 后条该亮时仍不亮，
  回滚这一行门控即可定位。
- `LCOS Probe: finish ...` 行把落地到揭示完成的值变化全记下来；与 `geometry merged`、
  `host set guest corner radius`、`guest first frame` 的 `t=` 对照，判断 f36 是否旧帧重放。
- 连开 4 应用（冷/热各 2 次），同时回归单段缩放、圆角 62、首帧门禁与揭示门槛、
  回桌面与后台路径不受影响。
