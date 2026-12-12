# LCOS 1.0.166

## 出场缩放：桌面页跟着缩放、起播即实心、客进程 scene settings 在起播前定死

- **"看不到打开应用时桌面页的缩放"**：以前 `-beginAppearancePresentationForTask:`
  一上来就给任务层铺一层全屏模糊（`installBackdropInHost` + alpha 1）。桌面页虽然还在
  任务层之下，但被模糊盖住，第一帧那条 `setDesktopPageScale:0.90 animated:YES` 播在
  模糊层下面，看不到。现在出场这一路不再铺模糊层：桌面页保持清晰、跟着 1.0→0.90
  缩小，和卡片同一时长、同一起点。
- **"感觉不到是从图标位置出来的"**：以前透明度是 `MIN(1, e*1.8)`，要到 61ms 才完全
  不透明，那时卡片已经从 0.164 长到 0.62（273×593），"从图标出来"的那一段全在透明度里。
  现在首帧门禁（contentReady=1）通过后起播就实心；只有等不到首帧的兜底路线继续淡入。
- **"缩放时应用上下边被重新调整"**：应用的大小与安全区来自客进程的 scene settings——
  LiveContainer 的 `updateVerticalConstraints` / `didUpdateFromSettings:` 会在窗口条
  显隐时把 `frame` 从 912 改成 956、顶部安全区从 0 改成 62，这些写入落进 0.26 秒动画，
  应用就当场重排一次。现在起播前用 `-settleSceneSettingsForTaskView:` 把 `frame`、
  `peripheryInsets`、`safeAreaInsetsPortrait` 一次写死，动画期间
  `-[AppSceneViewController updateSettingsWithBlock:]` 被挡掉（日志
  `appearance blocked scene settings`），落地后自动恢复。
- **圆角通知只发目标应用（1.0.165 没生效的那条）**：前台判据从
  `UIApplication.applicationState`（对 LiveContainer 的常驻客进程不可靠）改成
  `UIScene.activationState == ForegroundActive`，不匹配时记 `guest corner skipped`。
- **判据日志**：客进程 `guest window corner radius=… bounds=… insets=…`，0.4 秒后若
  尺寸/安全区变了会再记一条 `guest window changed …`；宿主
  `appearance scene settings settled frame=… insets=…`。
