# LCOS v1.0.186

主题：打开应用**整段一条曲线**（easeInOutCubic，0.34 秒），alpha 挂在**行程**上（起点 0，
缩到最小卡片那一档正好 1）；起播前留 0.05 秒首帧空档，第一个可见帧才真的是"从图标大小
起跑"；揭示回到 90% + 0.12 秒淡出；回桌面也是一条 0.28 秒曲线，落地接回 184 的
图标 0.94 → 1.0 回弹。

## 一条曲线，alpha 跟着行程走
- `LCOSLaunchTimeline` 只留四个常量：`StartAlpha=0`、`MinCardScale=0.25`、
  `TotalDuration=0.34`、`FirstFrameDelay=0.05`；函数收敛成
  `Eased` / `ScaleForProgress` / `ScaleForElapsed` / `ProgressForElapsed` /
  `CardAlphaForProgress` / `CardAlphaForElapsed` / `ReturnAlphaForScale`。
- 曲线从 `1-(1-t)³`（先快后慢）换成 **easeInOutCubic**：起播时桌面图标刚从按压缩回来，
  卡接上去要同速起步，两端速度为 0 才不"猛一冲"。
- alpha 不再按时间线性走（旧：0.10 秒一到就实心，那时 scale 才走到 0.24）：
  现在 `progressMin = (0.25-fromScale)/(1-fromScale)`，`alpha = progress/progressMin`，
  到最小卡片正好 1，之后恒 1。冷启动黑卡/启动图、热启动活画面、壳的任务视图共用这一条。
- 中心与缩放共用同一个 `ProgressForElapsed`，卡面不会一边缩一边偏。

## 首帧空档 0.05 秒
- 出场卡的三组 CA 关键帧（transform / position / 卡底 opacity）`beginTime` 统一推到
  提交后 `FirstFrameDelay`，`fillMode = both`：空档里顶着第 0 帧（图标大小、alpha 0），
  不会再"一露面就是半路"。
- 协调器 `takeLaunchCurtainWithElapsed:` 交出去的是**时间轴时间**
  （`now - 起播 - FirstFrameDelay`，≥0）：卡的动画晚 0.05 秒起跑，壳从同一个时刻接着走，
  接管那一帧写回去的几何和卡自己所在的位置仍然一致。
- 新判据 `card animation started at +Nms fill=Nms presented scale=… base=…`：
  `fill≈50ms`、`presented scale≈0.156`、`base≈0.00` 才算首帧正确。

## 揭示：回到 90%
- v1.0.183–185 一律"等落地"再换画面，卡都全屏了才换（真机"最后一个冷启动会闪"）。
  现在 `e < 0.90` 才延后（`appearancePendingReveal`），到 90% 由 `-appearanceTick:`
  当场换——那时卡离全屏只差 4%，缝已经看不见，画面上屏还赶得上缩放尾巴。
- 换画面淡出 `0.05 → 0.12` 秒、`CurveLinear → CurveEaseIn`：0.05 秒在真机上是硬切，
  线性起手就是全速，和缩放收尾的减速对不上。
- 184 的"任务窗口必须真的全屏"门禁保留。

## 回桌面：一条曲线 + 图标回弹
- 总 0.28 秒一条动画（`CurveEaseInOut`）：`currentScale → homeIconScale × 0.94`，
  中心同步收到图标中心，`navigationBar.alpha = 0`。
- alpha 单独一条 CA 关键帧（1 → 1 → 0），淡出起点按行程扫出来
  （`LCOSHomeFadeStartFraction`，不写死常数）；落地那一帧正好 alpha 0。
- 真图标跟着同一个动画块缩到 0.94（`setIconScale:forAppModel:`），完成帧
  `bounceIconForAppModel:fromScale:` 从 0.94 单向长回 1.0（0.20 秒 ease-out）。
- 桌面页缩放与背景模糊仍用同一个 `kLCOSHomeTotalDuration`，落地那一帧三者同时到位。

## 删除与合并
- 删除 `LCOSLaunchTimelineFadeDuration`、`LCOSLaunchTimelineDuration` 与旧
  `LCOSLaunchTimelineCardAlpha`：两段拼接与"按时间算 alpha"一起退场。
- 删除回桌面的两段 UIView 拆法（`kLCOSHomeShrinkDuration` + `0.10` 收尾、
  第一段 ease-in 从当前缩放缩到 0.25、第二段 ease-out 到图标、完成帧拍 alpha 0）：
  两段速度在接缝差 4 倍，最后 0.10 秒卡几乎不动 —— 真机"卡在图标大小停一下"。
- 恢复 `kLCOSHomeLandingScale`（0.94）、`kLCOSHomeFadeKey`、`LCOSHomeFadeStartFraction`、
  `LCOSInstallHomeAlphaFade`，以及 `setIconScale:forAppModel:` /
  `bounceIconForAppModel:fromScale:`（LCOSGrid / LCOSLauncherView）——
  185 删掉它们的前提是"落点精确到图标、真图标全程 1.0"，本版落地改回 0.94，
  图标必须跟着缩、跟着回弹。
- `kickoffLaunchVisuals` 的日志字段从 `fade=/zoom=` 改成 `total=/fill=`（旧常量已删）。

## 判据
- `LCOS Launch: curtain up base=… start=…/0.00 min=0.25 total=0.34s fill=50ms`
- `LCOS Launch: card animation started at +Nms fill=Nms presented scale=… base=…`
- `LCOS Launch: curtain adopted started=… elapsed=…ms(tap=…ms) scale=… progress=…`
- `appearance first tick tap=…ms`
- `appearance reveal deferred to 90% (e=…)` / `appearance content overlaid …ms at 0.9x`
- `LCOSShell: home shrink icon=… scale=… landing=… from=… pageScale=… model=…`

## 待真机验证
- 冷启动：第一个可见帧的 `presented scale ≈ 0.156`、`base ≈ 0.00`（不再是 0.24 起跑），
  从图标大小一路长到全屏，全程无闪。
- 冷启动有启动图的应用：卡底是启动图，不是黑卡；启动图晚到仍会补进来换掉黑底。
- 热启动：与冷启动同一速度、同一起点，画面从 0 淡入到最小卡片为止。
- 揭示：`overlaid` 那一行应出现在 `at 0.90–0.95`，不是 1.00。
- 回桌面：一条曲线缩到图标，不再在图标大小停一下；图标从 0.94 长回 1.0，落地不跳。
- 本版只做了静态核对，以上五条需真机日志确认。
