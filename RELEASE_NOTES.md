# LCOS 1.0.168

## 出场缩放：把"有点掉帧"拆成可量的四件事，一件一件收

- **帧率只有 60、屏幕是 120Hz**：1.0.167 的 12 次出场是 `frames=14–19 / 0.263–0.279s`，
  也就是每帧 15–19ms，0.26 秒只有 16 帧左右。现在显示链接显式申请
  `CAFrameRateRangeMake(80, 120, 120)`，并把屏幕能力写进日志
  （`appearance start … maxFPS=…`）；收尾那条 `task appearance animated … fps=… worst=… slow=…`
  同时给出实测帧率、最差单帧间隔、超过 20ms 的帧数——只有它能把"系统把显示链接按在
  60Hz"和"主线程没跟上"分开。若实测仍是 60 fps，就是宿主 Info.plist 没开
  `CADisableMinimumFrameDurationOnPhone`，那不是 LCOS 能绕过的。
- **60Hz 下每帧步进太大**：缓出曲线 `1-(1-t)³` 起步那几帧一帧要长 0.12 倍（卡片宽度一帧
  跳 40–50pt），眼睛读成台阶。现在单帧进度封顶 0.055：60Hz 会自动多走几帧（约 0.33 秒），
  120Hz 下这段封顶够不着，仍然是 0.26 秒——两种刷新率都不会"一步一顿"。
- **起播第一帧挤了三件事**：出场交接（`hideLauncherForLaunchHandoff`）留下的布局原来会被排到
  下一个 runloop，正好落在起播第 1–2 帧（1.0.167 日志里每次出场都有一条
  `layout during page scale animation`）；同一帧还要起播桌面页 1.0→0.90。现在交接的布局在
  起播前用 `layoutIfNeeded` 同步跑完，桌面页收缩挪到**第二帧**起播，任务的第一次 transform
  提交独占第一帧。
- **桌面页布局整页重排**：`LCOSLauncherView -viewDidLayoutSubviews` 增加了尺寸短路——
  屏幕尺寸没变就直接返回，不再把 grid / dock 的 frame 整段重写。判据日志保留
  （`layout during page scale animation`），真机若还出现就说明还有别处在触发重排。
- **动画窗口里的主线程写入**：`-activateTask:` 的宿主 Dock/chrome 复查由 0.15 秒改到 0.30 秒
  （0.15 秒正好压在缩放中间）；出场后的交付确认（`APP live …` 与 `prepareAppIndex`）从 0.15/0.60
  秒推到动画结束后（0.40 秒起算）。
- **删掉一段冲突代码**：`-presentTask:` 里原来有一个 0.34 秒后"补写桌面页 0.90 animated:NO"的块，
  它检查的是**任务**的 transform（条件恒成立），等于在桌面动画快收尾时把动画取消、直接拍成 90%。
  冷启动把起播推后时，那一下就是"桌面页噗一下掉到 90%"。桌面页的 0.90 现在只由出场那条
  显示链接负责，第二帧起播、0.26 秒收尾正好落在 0.90。
- **客进程安全区不再只在动画里钉住**：宿主 `62 ÷ transform` 的算法在落地后（0.80 秒探针、
  1.5 秒自愈、回桌面收缩）仍会算错并让客进程重排。现在 `settleSceneSettingsForTaskView:` 会把
  该任务的 FBScene 登记下来，只要任务还在台上（出场动画或前台几何锁定期间），这个场景的安全区
  一律写起播前定下的值；其它后台客进程不受影响（不会被误钉成全屏安全区）。
  登记失败时退回"只在动画期间覆盖"的旧行为，并记
  `guest scene pin registration failed (appearance-only cover)`。
- **判据**：`appearance start … maxFPS=…`、`task appearance animated … fps=… worst=… slow=…`、
  `guest scene pin registration failed …`、`layout during page scale animation …`。
