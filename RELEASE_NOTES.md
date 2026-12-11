# LCOS 1.0.161

## 出场缩放：把 v1.0.159 第一轮第 2–4 个那种"内容从图标长大"拿回来，并修掉白卡与闪白

- **图标位置白色小卡片、整屏闪白**：首帧信号原来是"全局一条时间戳"——`LCOSAppearanceFirstFrameStamp()` 只读最后一次写入，`-pollAppearanceFirstFrameForTask:` 只判断"3 秒内"。上一个应用 2 秒前写过的戳会被当成本次的，所以第一轮第 2、3、4、6 个都是 `after 0 polls`（根本没等）；第 6 个是 Flutter 应用，起播时还是白屏，整屏闪白；第 5 个等到的是"进程第一帧"，画面仍是白的，图标位置一张白色小卡片。现在启动请求一发出就先清掉旧戳（`LCOS Launch: appearance stamp reset=N`），宿主只可能读到这次启动写下的；客进程的上报也从"第 2 帧"改成"至少 3 帧、活跃后 0.12 秒、且应用自己的根视图已经建出来"，最多等到 1.5 秒必报。
- **等不到首帧时不再放大白纸**：0.6 秒没有信号就从居中 0.92 用 0.18 秒线性淡入，屏幕上出现的是应用本身；不再把白纸从图标位置放大。
- **上下边被拉伸、全屏后又调一次（"像做了两次缩放"）**：v1.0.160 让结构式全屏在出场期间继续执行，于是 `updateVerticalConstraints` / `setUpAppPresenter` / `windowDidLayoutSubviews` 三个宿主回调都会在 0.26 秒里重装一次约束、清一次 content transform——内容在"44pt 窗口条那套"和"全屏那套"之间反复重排。现在出场期间恢复整段返回，44pt 的修正在**起播前**一次性做完（`appearance pre-settle`），动画结束再落定一次；0.26 秒里屏幕上只有 transform/center/alpha/圆角在变。
- **卡片没有圆角**：两条独立的问题。`masksToBounds` 只在"空白窗口"路径设置，第二轮（已有画面）整段不裁切；而且圆角写的是图层坐标里的 16pt，起播 scale 0.164 时视觉半径只有 2.6pt。现在第一轮、第二轮一律裁切，圆角按 `图标视觉半径 / 起始 scale` 换算（起播时视觉半径约 16pt），逐帧收到 0，卡片一路都是有弧度的。
- **判据日志**：`appearance pre-settle`、`appearance content … age=…`、`appearance start … radius0=… contentReady=N fast=N`、`guest first frame … frames=… elapsed=…`，下一份日志能直接看出走的是哪条路径、等没等到首帧、圆角起点是多少。
