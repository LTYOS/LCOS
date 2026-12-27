# LCOS v1.0.203

主题：**回桌面图标收尾改为一条 settle 时间线——图标在卡片不透明段保持 1.05，卡片淡出到中段（alpha≈0.5）才开始可见地 0.10s 缩到 0.94 并回中心，0.13s 回弹到 1.0，跨过任务 0.28s 落地继续播；热启动目标 scene 未激活时在 task 上挂首帧 hold，scene 激活恢复时重锚时间轴（tapTime=now，beginTime=now+0.05s）再装正式动画组。** 保留冷热启动 0.34s 时间轴与 440×956/圆角 62 卡片、桌面页 0.93 与模糊、0.28s 回桌面曲线、0.12s 揭盖淡出、揭盖门禁、窗口层级、presentTask 顺序与客进程圆角归属；不改冷启动、正常热启动（目标 scene 已激活）和后台卡片既有路径。

## 1. 根因（具体文件/方法）

- **回桌面图标仍像“放大”，看不到 v1.0.202 设计的 1.05→0.94 收缩**
  - v1.0.202 的 `UI/LCOSAppIconView.m -playHomeShrinkWithLandingScale:shrinkStartFraction:duration:allowPop:` 把图标从 1.05 缩到 0.94 的整段动画压在任务 0.28s 动画之内，并在 `Background/LCOSShellController+Edge.m -finishTransitionHome:cancelled:` 的 completion（t=0.28s）才单独调 `-playHomeBounceForAppModel:fromScale:` 起 0.94→1.0 回弹。
  - 同一时间，task 卡片虽然从 `shrinkStartFraction`（约 0.68×0.28≈0.19s）开始 alpha 1→0，但卡片几何直到末尾（scale 接近图标比例 ≈0.15）仍覆盖在图标上方。图标 1.05→0.94 的收缩大部分发生在卡片不透明/半透明遮挡期间；等卡片透明时图标已经缩完到 0.94，用户真正看见的只剩 t=0.28s 后的 0.94→1.0 回弹，观感就是“图标又被放大”，而不是“可见收缩再回弹”。
  - v1.0.202 的 `LCOS Launcher: home icon anim ...` 与 `home icon bounce ...` 只证明两条动画都装了、起播了，没有验证“收缩段是否真的在卡片透明之后可见”，所以判据通过但观感不成立。
  - 修复：删除 shrink/bounce 两条动画与 completion 回弹；`LCOSAppIconView` 只挂一条 `lcos.home.icon.settle` 关键帧，从 1.0（或被盖住的 1.05）保持到 `LCOSHomeIconSettleHoldEnd(fadeStart, cardDuration)`（卡片 alpha≈0.5 的时刻），再 0.10s easeInOut 缩到 0.94 并回中心，最后 0.13s easeOut 回弹到 1.0。模型层恒写 identity，动画 `fillMode=Both`、`removedOnCompletion=YES`，总时长超出任务 0.28s 落地后继续播。
- **从控制中心返回后快速热启动应用没有缩放**
  - `Background/LCOSShellController.m -startHotAppearanceIfSceneReadyForTask:` 在目标 `task.window.windowScene.activationState != ForegroundActive` 时只登记 `UISceneDidActivateNotification` 并直接 return，`task` 上没有挂任何首帧状态；scene 激活后的 observer 直接调用 `-[LCOSLaunchCoordinator startHotLaunchAnimationForTask:fromCenter:fromScale:toCenter:]`。
  - `Core/LCOSLaunchCoordinator.m` 的该方法沿用点击时写下的 `timeline.beginTime = tapTime + 0.05s`（`LCOSLaunchTimelineState -beginTap`），只有 `now - timeline.tapTime > 0.8s` 才会兜底 `[timeline beginTap]`。从控制中心返回时 scene 激活晚于点击，pending 时间一长，正式动画组的 `beginTime` 已经落在过去；`fillMode=Both` 会直接从已经推进的进度装上去，起播时 `presented scale` 接近 1.0，用户看到的就是“没有缩放、要等一会才正常”。超过 0.8s 的兜底虽然会重起锚，但 pending 期间没有任何 hold，也没有“先固定图标首帧”的语义。
  - 修复：`LCOSShellController` pending 分支每次调用 `+holdHotLaunchStartForTask:...`，在 task 上挂独立 key `lcos.launch.task.hold` 的动画组首帧（远未来 `beginTime`、`fillMode=Both`、无 token/delegate，模型保持全屏）；scene 激活恢复时先 `+rebaseHotLaunchTimelineForPendingResume`（保留 active/observer，`tapTime=now`、`beginTime=now+FirstFrameDelay`），再由 `startHotLaunchAnimationForTask` 在同一个禁隐式事务里撤 hold、写全屏模型、挂正式组。正常热启动（目标 scene 已激活）不 hold、不 rebase。

## 2. 日志其他问题（本版判据）

- 回桌面图标收尾：
  - 新判据行 `LCOS Launcher: home icon settle landing=%.3f fadeStart=%.3f holdEnd=%.0fms shrink=100ms bounce=130ms total=%.0fms pop=%d found=%d t=%.3f`。`landing` 是图标本体落点比例（0.94），`fadeStart` 是卡片淡出起点比例，`holdEnd` 是图标保持到淡出中段的时刻，`total = holdEnd + 0.10 + 0.13`（通常 > 0.28s）；`found=1` 表示图标在当前页被找到。
  - 删除旧 `LCOS Launcher: home icon anim ...` 与 `LCOS Launcher: home icon bounce ...`；旧 key `lcos.home.icon.shrink`、`lcos.home.icon.bounce` 同步删除，只保留 `lcos.home.icon.settle`。
  - 壳的 `LCOSShell: home shrink icon=... scale=... landing=... from=... pageScale=... pop=%d model=%d t=...` 保留不变；无图标路径的 `LCOSShell: home shrink center ...` 保留不变。
- 热启动 pending/恢复：
  - `LCOS Launch: hot launch hold installed from=... scale=... to=... begin=... t=...`：目标 scene 未激活时首帧 hold 已装上；`begin` 是远未来时刻（仅用于固定首帧）。
  - `LCOS Launch: hot launch hold timeline without anchor begin=... t=...`：pending 时没有可用点击锚（正常点击不会走到），现场起热启动时间轴。
  - `LCOS Launch: hot launch hold build failed from=... scale=... t=...`：动画组构造失败，不装 hold。
  - `LCOS Launch: hot launch hold discarded t=...`：新点击/兜底重起时撤掉旧 task 上的 hold。
  - `LCOS Launch: hot appearance timeline rebased pending=%.0fms oldBegin=%.3f newBegin=%.3f t=%.3f`：scene 激活恢复后时间轴已重锚；`pending` 是 from oldBegin 到恢复时刻的延迟。
  - 已有 `%@: hot appearance pending scene activation state=... t=...`、`%@: hot appearance resumed after scene activated`、`LCOS Launch: task animation armed ... begin=... t=...`、`LCOS Launch: task animation started ... late=... presented scale=... alpha=...` 全部保留。恢复后应看到 `late≈0–100ms`、`presented scale` 非 1.000；hold 没有 token/delegate，不会产生 `animation token installed/started/stopped` 或落地回调，也不能触发重复 finish。
- 正常热启动（无 pending）日志不应出现 `hot launch hold installed` 与 `hot appearance timeline rebased`；冷启动不应出现 `hot launch hold` 行。

## 3. 方案

- **B：回桌面图标单一 settle 时间线**
  - `UI/LCOSAppIconView.h/.m`：保留 `LCOSHomeIconPopScale=1.05`、`LCOSHomeIconPopDuration=0.04`、`LCOSHomeIconBounceDuration=0.13`；新增 `LCOSHomeIconShrinkDuration=0.10`、`LCOSHomeIconShrinkStartOfFade=0.5`；导出 `LCOSHomeIconSettleHoldEnd(fadeStartFraction, cardDuration)` 与 `LCOSHomeIconSettleTotalDuration(...)`。
  - 删除 `-playHomeShrinkWithLandingScale:shrinkStartFraction:duration:allowPop:`、`-playHomeBounceFromScale:` 与旧 key；新增 `-playHomeSettleWithLandingScale:fadeStartFraction:cardDuration:allowPop:`（key `lcos.home.icon.settle`）：`allowPop` 仍需 `popFraction < 0.999 && popFraction <= fadeStart`；允许时 5 点关键帧 `0→pop/total` 远边 1.0→1.05 easeOut、`pop/total→holdEnd/total` 保持 1.05 linear、`holdEnd/total→shrinkEnd/total` 缩到 0.94 并回中心 easeInOut、`shrinkEnd/total→1` 0.94→identity easeOut；不允许时 4 点关键帧保持 1.0 到 `holdEnd/total`，再缩到 0.94、再回弹。`anchor` 只计算一次；删动画旧 key 后模型恒写 identity，再挂新动画。
  - `UI/LCOSGrid.h/.m`：删除 shrink/bounce 两个路由，新增 `-playHomeSettleForAppModel:landingScale:fadeStartFraction:cardDuration:allowPop:` 转调图标视图；`resetHomeIconAnimations` 保留。
  - `UI/LCOSLauncherView.h/.m`：删除两路由与旧 `home icon anim`/`home icon bounce` 日志，新增同一 `playHomeSettle...` 路由与单一 `home icon settle` 判据日志；`resetHomeIconAnimations` 保留。
  - `Background/LCOSShellController+Edge.m -finishTransitionHome:cancelled:`：有图标路径改为调 `playHomeSettleForAppModel:... cardDuration:kLCOSHomeTotalDuration allowPop:...`；completion 只保留 alpha 清零、撤 fade key、`endHostTransformHold`、`returnHome`，删除 `playHomeBounceForAppModel:fromScale:`；顶部时间轴注释与 `LCOSHomeFadeStartFraction` 注释按实际 UIView bezier 与 settle 时间线改写。
  - `Core/LCOSCore+Lifecycle.m`：核对 `hideLauncher` 与 `hideLauncherForLaunchHandoff` 已在开始退桌面时调用 `resetHomeIconAnimations`，本版无需改代码。
- **C：热启动 pending 首帧 hold + 恢复重锚**
  - `Core/LCOSLaunchCoordinator.h/.m`：新增 key `lcos.launch.task.hold`；声明并实现 `+holdHotLaunchStartForTask:fromCenter:fromScale:toCenter:` 与 `+rebaseHotLaunchTimelineForPendingResume`。hold 用与正式组相同的 `LCOSLaunchAnimationGroup` 构造首帧，`beginTime=now+1e7`、无 delegate/token，只 add 到 task.layer，不动模型；`timeline.task/landed/几何` 同步写入。rebase 仅对 active 且非 cold 的时间轴生效，保留 observer，重写 `tapTime=now`、`beginTime=now+FirstFrameDelay` 并记日志。
  - `LCOSLaunchCoordinator.m -startHotAnimation`：构造失败时同时撤 hold；正式安装时在禁隐式事务内先撤 hold、再写全屏模型、再 `addAnimation` 正式组；`-beginTap` 开头先撤旧 task 上的 hold 再 `reset`；`-cancelLaunchCurtain` 撤 task 上的 hold 与正式组；`-startHotLaunchAnimationForTask` 的 0.8s 门槛注释明确只是非 pending 兜底。
  - `Background/LCOSShellController+Private.h`：方法签名改为 `-startHotAppearanceIfSceneReadyForTask:resumedFromPending:`。
  - `Background/LCOSShellController.m`：`presentTask` 调用传 `NO`；`startHotAppearanceIfSceneReadyForTask:resumedFromPending:` 的 pending 分支先调用协调器 hold，再按原逻辑只注册一次 `UISceneDidActivateNotification` 并 return；scene 激活 observer 调用传 `YES`。就绪分支先 `clearAppearanceSceneRetry`，`resumedFromPending=YES` 时先 rebase，再调 `startHotLaunchAnimationForTask`；正常热启动不 hold、不 rebase。冷启动 pending/reveal 路径与桌面 handoff 不动。
  - 注释同步：`UI/LCOSLaunchTimeline.h` 顶部补 v1.0.203 热启动 pending 重锚说明；`Core/LCOSLaunchCoordinator.h` 点击说明补 pending hold；`Core/LCOSLaunchCoordinator.m` 顶部架构说明补 hold/rebase。
- **清理与文档**：删除 B 的旧 shrink/bounce 方法、旧 key 与旧日志，删除 `home icon bounce` 的 completion 回弹路径；删除 C 的旧无 hold 恢复隐式路径（由显式 hold + rebase 替代）；同步 `docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`（回填 v1.0.202 PR/CI/tag/Release 与真机结果，追加 v1.0.203 事实；本版真机状态 `[待真机验证]`）。

## 4. 建议：有没有更好替代方案

- B 不保留两段 shrink+bounce：两段动画天然把“收缩”绑在任务 0.28s 内，而卡片对图标的几何遮挡要到末尾才解除，结果只能在落地后看到回弹。把可见收缩起点系在卡片淡出中段（alpha≈0.5），并让一条关键帧跨过落地继续到回弹结束，方向与时长都可从日志直接核对；保持图标模型层恒 identity、只给 `tile.layer` 挂动画，既不影响布局与命中，也不让名称标签参与缩放。
- B 不直接把收缩起点提前到淡出开始：那样仍会在卡片半透明覆盖时完成大部分收缩，可见段不够；也不把回弹并回任务 completion：那会再次产生“落地后才回弹”的延迟。保留 `allowPop` 的几何覆盖检查与“淡出不早于 0.04s”门槛，覆盖不住就 1.0 保持到中段再缩，不为了放大而放大。
- C 不在恢复时调 `beginTap` 重起整条时间轴：`reset` 会清掉 active/observer 等状态，还要靠后续重新 `setLandingObserver` 补回，容易漏掉 observer、让落地通知丢失；显式 rebase 只改 tapTime/beginTime 并保留 active/observer/task/几何，日志还能记录 pending 毫秒数。
- C 不“只等 scene 激活再直接起播”：without hold 时 pending 期间 task 模型是全屏 identity，scene 一旦显示就会先闪一帧全屏；hold 用动画组第 0 帧把 task 固定为图标位/alpha 0，既遮住 pending 期间的模型全屏，也保证恢复后从首帧起播。也不靠扩大 0.8s 兜底窗口解决：它只覆盖“重锚”，覆盖不了 pending 期间的首帧与主动清理。

## 5. 其他建议与真机验证

- 版本：v1.0.203。改动文件：`RELEASE_VERSION`、`RELEASE_NOTES.md`、`Background/LCOSShellController+Edge.m`、`Background/LCOSShellController+Private.h`、`Background/LCOSShellController.m`、`Core/LCOSLaunchCoordinator.h`、`Core/LCOSLaunchCoordinator.m`、`UI/LCOSAppIconView.h`、`UI/LCOSAppIconView.m`、`UI/LCOSGrid.h`、`UI/LCOSGrid.m`、`UI/LCOSLaunchTimeline.h`、`UI/LCOSLauncherView.h`、`UI/LCOSLauncherView.m`、`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。
- 真机验收点：
  1. **B 回桌面有图标**：日志出现 `home icon settle ... pop=1 found=1`，且**不再出现** `home icon anim` / `home icon bounce`；卡片 alpha≈0.5 时图标≈1.05；卡片透明帧（任务 t=0.28s 落地）图标仍 >0.98；随后能看到图标可见地缩到 0.94 并回中心，再 0.13s 回弹到 1.0。名称标签全程不动。
  2. **B 收尾期间操作**：settle 尾段（任务落地后的回弹期间）快速点应用、换页、按 Home 隐藏桌面，再次回桌面图标是正常 1.0，不残留缩放/动画；无图标（当前页无该应用）仍走 `home shrink center`，不播图标回弹。
  3. **B 边缘/起手已很小**：日志 `pop=0`，图标 1.0 保持到淡出中段，再缩到 0.94 并回弹，不应看到 1.0→1.05。
  4. **C 控制中心返回快速热启动**：日志顺序应为 `hot appearance pending scene activation state=...` → `hot launch hold installed ...` → `hot appearance resumed after scene activated` → `hot appearance timeline rebased pending=...ms oldBegin=... newBegin=...` → `task animation armed ... begin=...` → `task animation started ... late≈0–100ms presented scale=... alpha=...`，`presented scale` 不是 1.000，应用正常从图标位置放大；随后约 0.34s 落地并出现 `appearance finish ... cold=0` / `appearance active YES->NO`。不应出现重复 finish/落地。
  5. **C 正常热启动**：目标 scene 已激活时直接 `task animation armed` → `started`，无 `hot launch hold installed`、无 `hot appearance timeline rebased`、无 `hot launch hold discarded`。
  6. **C pending 期间清理**：pending 时按 Home、切到其他任务、重复点击应用、或等 4s 兜底，不应残留 hold（task 上不再有 `lcos.launch.task.hold`），不出现旧 task 额外落地/重复 finish；重复点击时可见 `hot launch hold discarded`，随后新启动正常。
  7. 冷启动带/不带启动图、正常热启动、后台卡片、左划回桌面与回桌面再打开的既有表现不回归；冷启动日志无 `hot launch hold` 行。
- 本版代码已完成、静态检查与 CI 随 PR；B/C 真机观感与日志以真机回报为准，回报前不写 `[已真机验证]`，统一标记 `[待真机验证]`。
