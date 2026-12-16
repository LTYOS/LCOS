# LCOS v1.0.183

主题：卡内不再有任何图标（冷启动透明黑卡 / 热启动透明应用卡），后台背景只剩桌面页那一层模糊。

## 卡内不再有图标
- 冷启动：透明黑卡从最小卡片位以 alpha 0→1 淡入，再放大到全屏。
- 热启动：透明应用卡同样 alpha 0→1、从最小卡片位放大；应用画面直接铺在卡里。
- 回桌面：卡片 alpha 保持 1 缩到最小卡片位，再 alpha 1→0 淡出。
- 卡里那颗图标、按压层、以及"起播后图标淡出 / 回桌面图标淡入"两条时间轴整段删除。

## 一条 alpha 曲线
- `LCOSLaunchTimelineCardAlpha(eased)`：`eased / 0.62` 钳在 0…1（0.62 = 后台焦点卡）。
  冷启动卡底、热启动卡内画面共用这一条。
- 删除 `LCOSLaunchTimelineBaseAlpha`、`LCOSLaunchTimelineLiveAlpha(eased,seed)`、
  `kLCOSLaunchTimelineBaseStart`：热启动不再拿"接管那一刻的 seed"另算一条亮度。

## 热启动不再先空一帧桌面
- 热启动卡的 alpha 也从这条曲线起步（首帧可见时 e≈0.43 → alpha≈0.69），
  不再出现"卡还没上屏、先看到一帧桌面"。
- 判据改成 `appearance live card alpha e=… alpha=… milestone=…`。

## 回桌面：先实心缩小，到最小卡片才淡
- 新增 `LCOSInstallHomeFade(view, startScale, endScale, duration)`：一条 opacity 关键帧，
  前段恒 1.0（这一段还在缩），缩到 `LCOSSwitcherCardScale`（0.681）那一刻才开始淡到 0。
  起点按 ease-in（cubic-bezier 0.42,0,1,1）把"行程比例"反解成 keyTime。
- 以前直接在 UIView 块里写 `alpha = 0`，等于从第一帧就淡——卡片还没缩到卡片位就已半透明。
- 模型 alpha 同步写 0，动画收尾后落到 0；取消时（completion）先移除这条关键帧。

## 后台背景只剩一层
- 后台背景就是桌面页自己那层模糊：桌面页 0.93 + 26pt 纯高斯，不再额外压暗。
- 删除任务宿主里的第二层材质（`installBackdropInHost:` / `setBackdropAlpha:inHost:duration:` /
  `removeBackdropFromHost:` / `installBackdropForTasks:`）与它的边界常量、`LCOS BG: backdrop` 日志。
  从应用起手时四周露出来的就是这一层，进后台不换层。
- 从应用起手：把桌面页摆到 0.93 + 模糊 1.0（此刻应用整屏盖着，看不见），拖动过程中不再"缩一下"。
- 从桌面起手：模糊随滑动距离涨到满，`showBackground` 只补满（低于 0.998 才发 0.24 秒动画），
  绝不再清零——清零等于把后台背景变回清晰桌面。
- `showBackground` 和 `finishTransitionHome` 都不再"撤掉一层背景"，所以删除
  "0.12 秒淡出材质 + 0.16 秒后清理"那条尾巴。
- `resetTransition` 不再在 `!isBackgroundVisible` 时清背景（材质已删）。

## 冷启动落地统一换画面
- `revealAppearanceContentForTask:` 的门槛从"进度 ≥ 0.90"改成"出场链路还在（`appearanceLink`）"：
  链路还在就先记 pending，落地（`finishAppearanceZoomWithReason:`）那一刻统一换画面。
- 换画面之前先按任务"当前缩放"把卡片几何对上去（`applyScale:center:`），并记判据
  `appearance seam card=… task=… d=…`；差得多就是换画面会跳一格。
- 逐帧判据日志去掉 icon 字段：`LCOS Launch: frame i=%ld scale=%.3f base=%.2f`。

## 判据
- `LCOS Launch: frame i=0..5 scale=… base=…`。
- `LCOS Launch: curtain prepared base=… from=… scale=…` / `curtain up base=… alpha=0->1@…`。
- `LCOS BG: desktop blur=26 custom=1`（custom=0 = 私有类拿不到、退回 material）。
- `appearance seam card=… task=… d=…`、`appearance live card alpha e=… alpha=… milestone=…`。
- `home shrink … landing=0.146 model=1`。

## 删除与合并
- 删除 `LCOSLaunchCurtain` 的图标层与按压层：`iconView` / `pressView` / `iconFadeStarted`、
  3 个图标常量、`LCOSCurtainIconCornerRatio()`、`-recoverIconPressAfter:duration:`、`-fadeIconOutIn:delay:`。
- `+curtainWithBaseImage:icon:opaqueBase:` → `+curtainWithBaseImage:opaqueBase:`（四处调用同步）。
- 删除协调器 `kLCOSCurtainPressRecover` / `kLCOSCurtainIconFadeOutDelay` / `kLCOSCurtainIconFadeOut`。
- `+kickoffLaunchVisualsForModel:` → `+kickoffLaunchVisuals`（model 参数已无用途）。
- 删除 `LCOSLaunchTimelineBaseAlpha`、`LCOSLaunchTimelineLiveAlpha`、`kLCOSLaunchTimelineBaseStart`。
- 删除壳里的 `appearanceLiveSeed`（这个 seed 只喂几何，不再喂透明度）。
- 删除 `appearancePendingReveal` 的"0.90 门槛"分支（改成落地统一换画面）。
- 删除 `edgeBackdropHost`、`-clearEdgeBackdrop` 与任务宿主里的整层后台材质。
- 删除 `SystemThinMaterialDark` 与 10% 压暗常量。

## 待真机验证
- 冷启动落地那一帧 `appearance seam` 的 card 与 task 的 scale/center 必须完全相等，否则换画面跳一格。
- 冷热启动首帧不得先看到一帧桌面 / LiveContainer 原生界面。
- 回桌面尾段：卡片先实心缩到最小卡片，再淡出；不得"没缩完就淡掉"。
- 全应用 `LCOS BG:` 只剩 desktop 一条（`custom=1`；退回时`custom=0` 且无压暗）。
- 本版只做了静态核对，以上四条需真机日志确认。
