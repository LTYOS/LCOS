# LCOS v1.0.185

主题：起播从**桌面图标大小、alpha 0.25** 起，缩到最小卡片时 alpha 到 1，再放大到全屏；
时间基准改成**点击那一刻**（热启动不再自己重播一遍）；回桌面同一条轴反过来，落点是
**精确的图标矩形**；揭示换画面压到 0.05 秒；后台背景的缩放与模糊只发一次、同一个时长。

## 起播：三段，起点是桌面图标
- `LCOSLaunchTimeline` 新增 `LCOSLaunchTimelineStartAlpha`（0.25），脚本改成
  `ScaleForElapsed` / `ProgressForElapsed` / `CardAlpha` 三个按**时间**取值的函数。
- 第一段 0 → 0.10s：`iconSide/屏宽 ≈ 0.156`（68.5pt）→ 最小卡片 0.25（110×239），
  alpha 0.25 → 1；第二段 0.10 → 0.34s：0.25 → 1.0，alpha 恒 1。
- 协调器 `fromScale` 去掉了 `MAX(MinCardScale, …)`：以前图标 0.156 被抬到 0.25，
  起播第一帧就是 110×239，真机上"卡先闪现一下"（最小卡片被当成了起点）。
- 出场卡的 CA 关键帧、壳的显示链接、接管时那一帧全部走同一组函数；中心与缩放共用
  同一个路径进度，卡面不会一边缩一边偏移。

## 时间基准 = 点击那一刻
- `LCOSLaunchCoordinator` 的 `takeLaunchCurtainWithProgress:` 改成
  `takeLaunchCurtainWithElapsed:`：把"点击到现在"的秒数一起交给壳。
- 壳的 `appearanceStartTime = now - appearanceTapElapsed`，`appearanceElapsed` 取绝对时间
  （墙钟）。v1.0.184 从壳的第一帧重新计时，热启动每次都要再播 0.34 秒——真机
  "热启动很慢才全屏"；冷启动接管时卡已到全屏，现在还直接落在全屏，不再补一遍缩放。
- 删除"单帧最多推进 50ms"的封顶：卡在 CA 里走墙钟，壳也必须走墙钟；封顶会让
  60Hz 把 0.34 秒拖长，冷（CA 真曲线）与热（显示链接）速度就不一致了。
- 接管时 `appearanceSeedEased` 整条删掉，起播态直接摆到"卡此刻走到的位置"，
  第一帧就和卡严丝合缝。

## 冷启动不再闪一下
- `-presentTask:` 进门就把任务压成 alpha 0，起播态摆好后按卡的类型给 alpha
  （不透明卡 0、透明卡 `CardAlpha(elapsed)`），中间不露任何一帧窗口底色。
- 揭示换画面 `0.12 → 0.05` 秒、`CurveLinear`：卡和任务此刻已在同一格，换的只是内容；
  拖到 0.12 秒，卡上的启动图会和活画面叠出一层半透明（真机"最后一个冷启动打开会闪屏"）。

## 回桌面：反向三段，落到图标本身
- 总 0.28 秒：`0 → 0.18s` ease-in 实心缩到最小卡片（alpha 恒 1）；
  `0.18 → 0.28s` ease-out 缩到图标大小、alpha 1 → 0.25；完成帧 `performWithoutAnimation`
  写 alpha 0 再撤任务层。松手时已比最小卡片小就跳过第一段。
- 落点改成**精确图标矩形**，删除 `kLCOSHomeLandingScale`（0.94）：以前卡落在 0.94 倍
  图标上、真图标再缩到 0.94 又长回 1.0，等于落地后又动一次（真机"卡没有淡进图标里"）。
  真图标全程 1.0，卡落在它身上时两者重合。
- 桌面页缩放与背景模糊改成同一条 0.28 秒，和卡同一帧到位。

## 后台背景只发一次
- `-showBackground:` 从 LCOS 起手时：桌面页 0.93 与模糊 1.0 各判一次目标值，
  **已在档位就不发**；需要补的时候两样都用 0.24 秒（以前 0.30 缩放 + 0.24 模糊
  两条曲线，屏幕上就是"背景动了两次"）。
- 新增判据 `switcher backdrop settle applied=%d scale=… blur=…`。

## 删除与合并
- 删除 `LCOSLaunchTimelineScaleProgress`、`LCOSLaunchTimelineElapsedForScaleProgress`（无人调用）。
- 删除 `LCOSHomeFadeStartFraction`、`LCOSEaseInTimeForProgress`、`LCOSInstallHomeFade`、
  `kLCOSHomeFadeKey`、`kLCOSHomeLandingScale` —— 回桌面拆成两段 UIView 动画后，
  透明度不再需要单独的 CA 关键帧。
- 删除 `bounceIconForAppModel:fromScale:` 与 `setIconScale:forAppModel:`（LCOSGrid /
  LCOSLauncherView）：落点精确到图标后真图标不再被缩放，两个方法已无调用者。
- 删除 `-presentTask:` 里只写不读的 `wasOffStage`。
- 删除 `appearanceSeedEased`，新增 `appearanceTapElapsed`（点击到接管的秒数）。

## 判据
- `LCOS Launch: curtain adopted started=… elapsed=…ms scale=… progress=…`
- `appearance curtain adopted base=… elapsed=…ms scale=…`
- `appearance first tick tap=…ms`
- `appearance hitch …s (timeline follows wall clock)`
- `LCOSShell: home shrink icon=… scale=… from=… pageScale=… model=…`
- `switcher backdrop settle applied=… scale=… blur=…`

## 待真机验证
- 冷启动：从图标大小 alpha 0.25 起，不闪；全屏后最上面不得有缝。
- 热启动：缩放速度与冷启动一致（不再慢一整段），起点是图标大小 0.25 透明。
- 回桌面：实心缩到最小卡片，再缩到图标、淡到 0.25 → 0，最后不弹、不闪。
- 后台：进后台背景不再动两次；`applied=0` 表示已在档位、整段跳过。
- 本版只做了静态核对，以上四条需真机日志确认。
