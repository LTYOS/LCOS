# LCOS 1.0.164

## 出场缩放：圆角改由客进程裁，起播前一次定好，动画里不再改

- **"还是没有弧度"**：v1.0.159–1.0.163 四个版本都在宿主侧写 `cornerRadius` + `masksToBounds`
  （1.0.163 还逐帧把 scene 的 `cornerRadiusConfiguration` 推给客进程），日志里 `mask` 一直 = 1、
  半径一直 = 98.4，真机画面却始终方角。原因：应用画面是独立进程里的跨进程托管图层，
  宿主 view 的遮罩裁不到它。
  现在改由**客进程自己**裁：`LCOSAppearanceBridge` 增加一条 App Group + Darwin 通知的通道
  （`LCOSHostSetGuestCornerRadius` / `LCOSGuestInstallCornerRadiusObserver`），
  客进程收到后给本进程所有 `UIWindow` 和根视图设 `cornerRadius` + `masksToBounds`。
  应用自己窗口上的遮罩能裁住应用画出来的所有层。
- **"能看到弧度变化 / 又调整了一次"**：圆角以前逐帧从 98.4 收到 0（每帧都在改半径），
  1.0.163 还每秒向客进程推 10 次 scene 设置——每次都是一次窗口重新配置，正好落在 0.26 秒里。
  现在圆角在**起播前一次定好**（= 图标视觉半径 ÷ 起始 scale = 98.4），整段缩放一个像素都不改，
  收尾时和全屏落位同一帧归零；动画里只写 transform / center / alpha 三项。
- **第一轮起播更快**：首帧轮询从 50ms 一次改成 16ms 一次，最多省下 0.25 秒的干等（门禁保留）。
- **修"点了没动画"**：4 秒兜底和 1.2 秒看门狗现在都带代次，只收掉自己那一段动画。
  上一版 Guoguo 出现过 `frames=0 / reason=fallback-4s`——上一次出场挂的定时器把刚起播的
  动画当场收掉了。
- **判据日志**：`task appearance animated … corner=guest reason=…`、`APP live … scene=… content=…`、
  客进程 `LCOS Appearance: guest window corner radius=… windows=…`。
