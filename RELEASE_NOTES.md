# LCOS v1.0.184

主题：起播改成"最小卡片淡入 → 放大"两段（冷热共用），热启动从 alpha 0 起算；回桌面实心缩到最小卡片再淡出；揭示等宿主任务窗口真的全屏。

## 起播两段（冷热共用）
- 时间轴从"一条 0.24 秒"改成两段共 0.34 秒：前 0.10 秒卡**停在最小卡片**、alpha 0→1；后 0.24 秒 ease-out 放大到全屏。
- 新增 `LCOSLaunchTimelineFadeDuration`（0.10）、`LCOSLaunchTimelineTotalDuration`（0.34）、
  `LCOSLaunchTimelineMinCardScale`（0.25 = 110×239）。
- 新增 `LCOSLaunchTimelineScaleProgress(elapsed)`：淡入段恒 0，之后走 ease-out。
- `LCOSLaunchTimelineCardAlpha` 改成按**时间**：其中 0.10 秒线性 0→1，之后恒 1；
  不再挂在缩放进度上（挂在进度上就只能"边放大边淡入"）。
- 新增 `LCOSLaunchTimelineElapsedForScaleProgress(progress)`：接管一张已经在跑的卡时反算时间。

## 起点统一到最小卡片
- 协调器 `fromScale = MAX(0.25, 图标宽 / 屏宽)`：本机图标 0.156 → 起点 0.25（110×239），
  圆心仍是图标中心。卡片比例、圆角、缩放方式都不变。
- 壳的 `appearanceFromScale` 取同一个值，热启动的逐帧放大和冷启动的 CA 关键帧同一条曲线。
- 跟手缩放下限的两处 `0.25` 改成引用常量：起播、回桌面、拖拽三处在同一个尺寸上交接。

## 热启动不再"闪现成大卡"
- `appearanceSeedEased` 只喂几何；热启动恒 0（`hotCurtain` 判定），冷启动仍按卡的进度摆。
- 首帧 alpha 由 `CardAlpha(elapsed)` 从 0 起算：0.10 秒淡入期间卡停在最小卡片，
  不再一出现就是 0.65 大小的半透明大卡（真机上的"应用卡片直接闪现出来就是快到后台卡片大小"）。

## 回桌面：到最小卡片才淡出
- `LCOSHomeFadeStartFraction` 基准从 `LCOSSwitcherCardScale`（0.681）改成最小卡片 0.25，
  并去掉"最晚 55% 起步"的上限（0.878 会被它夹回 0.55，等于在后台卡片大小就开始淡）。
- 全屏 → 最小卡片这一段 alpha 恒 1，最后约 60ms 淡到 0，正好是起播 alpha 0→1 的反向。

## 揭示门禁
- 落地之后不再立刻换画面：先确认宿主任务窗口已经铺到宿主尺寸（`>=` 宿主尺寸就算落定，
  多出几 pt 也放行——那是"顶部有缝"那一类，不能拿它去等），没铺到就 16ms 重试，
  最多等 0.40 秒；过了照常换，黑卡绝不留到下一秒。
- 首帧戳只作判据、不作门禁：它是客进程**第一次**绘制的时刻，一次性写入，必然越等越旧；
  戳旧记一条 `appearance reveal with stale stamp age=…`。
- 新增 `appearanceRevealGateUntil`（撤卡、收尾、新一段出场时清零）。

## 首帧探针改到真事件上
- 删除 `probeLaunchFrames` / `logFrameProbeAtIndex:`：6 个定时器在主线程被占住时全堆到解卡后，
  读到的是同一帧，等于没测。
- 改在 `animationDidStart:` 记一条 `presented scale/base`：那一刻真正提交出去的呈现值。
- 删除 `LCOSLaunchTimelineCardMilestone`（0.62）以及全文所有 milestone 注释与日志字段。

## 判据
- `LCOS Launch: curtain up base=… min=0.25 fade=0.10s zoom=0.24s`
- `LCOS Launch: card animation started at +Nms presented scale=… base=…`
- `LCOS Launch: curtain adopted base=… progress=… scale=… elapsed=…ms`
- `appearance curtain adopted base=… progress=… scale=…`
- `appearance live card alpha elapsed=…ms e=… alpha=…`
- `appearance reveal gated (not fullscreen) frame=… bounds=…` / `gate timeout (not fullscreen)` /
  `with stale stamp age=…`

## 删除与合并
- 删除 `LCOSLaunchTimelineCardMilestone` 与三处引用（协调器 kickoff、壳的 live 日志、卡底注释）。
- 删除 `probeLaunchFrames` / `logFrameProbeAtIndex:` 与它们的类内声明。
- 桌面页 0.93 与模糊改用 `LCOSLaunchTimelineTotalDuration`，和卡同一段时间轴（以前是 0.24）。
- 把"0.24 秒 / 0.62 / 从图标宽 0.156 起"这些已经失效的注释全部改成当前事实。

## 待真机验证
- 冷启动：卡在最小卡片淡入后再放大；全屏后最上面不得有缝。
- 热启动：应用画面从最小卡片 alpha 0 起，不得"直接闪现成快后台卡片大小"。
- 回桌面：alpha 1 缩到最小卡片再淡出到 0。
- `card animation started … presented scale` 应 ≈0.25–0.35（第一帧就该在最小卡片，不是 0.6+）。
- `appearance reveal gated` 应偶尔出现；每趟都出现说明宿主几何一直没落定，要另查。
- 本版只做了静态核对，以上五条需真机日志确认。
