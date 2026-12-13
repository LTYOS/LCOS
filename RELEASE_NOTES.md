# LCOS v1.0.173

## 打开应用：卡片就是桌面那个图标被拉伸
- 参考 iOS 26 逐帧实测（0.29 秒、ease-out 三次方、从点击起算）：卡片从图标的
  68.5×68.5 正方形**非等比**长到全屏矩形，37% 时卡片是 163×354（不是等比缩放的
  72×157 竖条），圆角同一条曲线从 20pt 长到屏幕的 62pt。占位卡改成 CA 关键帧
  同时驱动 bounds / position / cornerRadius，落点精确落在全屏矩形与 62。
- 卡片内容只剩图标（`scaleToFill` 拉伸铺满），不再是"有的应用一张启动图、
  有的应用一个大图标"；图标 2–3 帧淡掉、后面整段是黑底，接近全屏才淡入应用画面。
- 起播前把矩形的宽高各自插值，不再用任务的等比 transform 抄几何——v1.0.172
  真机上那个"72×157 的竖条 + 10pt 四角"就是抄 transform 抄出来的。

## 桌面背景：0.96 + 真模糊，不压暗
- 页面缩放从 0.90 改成 **0.96**（打开应用时的背景、后台页背景、边缘拖动三处统一）。
  参考录像拟合 s≈0.96–0.97，且亮度差正好等于页面缩小露出的那圈黑边——
  说明 iOS 根本不压暗桌面，掉的亮度全是黑边。
- 新增整页失焦层：点击那一刻起 0.10 秒到满，纯高斯模糊（UICustomBlurEffect，
  和 dock 同一个私有类），不再垫深色材质。这就是"背景发灰发闷、不够通透"的来源。

## 冷启动漏出宿主 Dock
- `isCollapsed` 是 Dock 的"展开/折叠形状"，不是可见性，冷启动时它恒为真，
  于是整段 hideDock 被跳过。现在读 `isVisible`（老写法退回 `isDockHidden`），
  并在派发前立刻收 Dock、等到确认不可见再派发；抑制旗标在启动请求一发出就立起来，
  宿主建窗口时自己调用的 showDock 会直接被挡掉。

## 一次打开只跑一次 activateTask
- `presentTaskIfReady` 已经激活过宿主窗口，`presentTask` 里又调了一次，
  一次打开跑两遍 activateTask（真机日志 46 条 fullscreen re-asserted /
  chrome re-asserted 就是这两遍各复查出来的）。现在第二条路只做登记。

## 回桌面
- 应用回桌面时缩回图标的那一段保留，落地后图标再加一下回弹（0.92 → 1.0 弹簧），
  对应参考录像里"图标变小一点点再回到正常"。

## 删除与合并
- 删除启动图子系统（`LCOSAppModel` 的 storyboard / UILaunchScreen / LaunchImage
  三种渲染、`cachedLaunchImage`、桌面的启动图预热队列）：卡片内容改为图标拉伸后，
  这套没有任何调用方，预热本身还在压主线程。
- 删除 `dockWindowHostingView` 死诊断：它按不带模块前缀的类名查找，永远返回 null，
  日志里那条 `dockHosting=null` 从来没有任何信息量。
- 删除 deferred 出场里的 `transform 0.92 / cornerRadius 26 / masksToBounds=YES`：
  收尾时没人撤，真机每条日志都是 `mask=1`，落地那一帧渲染服务器还在做离屏遮罩合成。
- 删除 `guest corner skipped` 日志：热启动一次刷 91 条，什么也没做。
- 删除 Dock 的 `toggleDockCollapse` / `savedHostCollapse` / `hostCollapsePrepared`：
  冷却那条路已经改成直接隐藏，这套"形状"状态没有读者了。
