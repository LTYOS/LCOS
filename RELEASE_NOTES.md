# LCOS 1.0.167

## 出场缩放：前台期间接管客进程几何、动画期间钉死安全区、圆角只发目标客进程

- **"上下边还是会被重新调整、应用内容跟着重排"**：LiveContainer 自己的窗口化/最大化
  状态机一直在写客进程的尺寸与安全区——`-appSceneVC:didUpdateFromSettings:…` 会写
  `settings.frame`（956 或 912）、`-updateMaximizedSafeAreaWithSettings:` 会写
  `peripheryInsets` / `safeAreaInsetsPortrait`（62 34 或 0），`-updateVerticalConstraints`
  还会把装饰视图缩成 894 并放回窗口条。1.0.166 只在 0.26 秒动画里挡，落地就放开，
  之后宿主任意一次 pass 都能把应用改成另一套几何，应用就重排一次。
  现在起播前定下的全屏 frame + 安全区成为"前台常驻几何"：宿主每次写 settings / 约束
  之后，同一个 runloop 内按锁定值校正回来（`geometry corrected after host scene settings
  write`）。进后台、退回原生界面、任务退出时解锁——后台那条路仍由宿主自己管。
- **动画期间客进程安全区被"62 ÷ 缩放比例"**：LiveContainer 的 `UIKitFixesInit` 用
  `superview.safeAreaInsets ÷ 场景视图 transform` 算客进程安全区，而出场动画正是在缩放
  这个 superview：0.164 时顶部安全区会被算成约 378pt，应用当场按错的安全区重排。
  现在动画期间直接走 UIKit 原始场景更新，把安全区钉成起播前定下的值
  （`appearance pinned guest safe area insets=…`）。落地后恢复正常。
- **圆角广播打到全部客进程**：`bundleIdentifier` 在 LiveContainer 的 8 个客进程里是
  同一个宿主 id，那条判据从来没挡住过（每次出场 8 个进程各写一次 62、1.5 秒后各写一次 0，
  等于 16 次整窗重渲染压在动画上）。现在共享文件写 `<LCDataUUID 或 pid> <radius> <stamp>`，
  客进程只认 HOME 最后一段等于 UUID、或 `getpid()` 等于 pid 的那一个；
  拿不到标识时宿主干脆不发（记 `corner skipped (no guest identifier)`）。
- **桌面页缩放的图标"闪现"**：`LCOSLauncherView -viewDidLayoutSubviews` 原来先把
  `pageContainer.transform` 归零、再写 frame、再把 pageScale 写回去；只要入场期间落进
  一轮布局，正在播的 1.0→0.90 动画就被掐掉。现在布局只用 bounds + center 落位，
  完全不碰 transform；动画期间若仍有布局会记一条判据日志。
- **判据**：客进程窗口探针改用场景自己的 key window，并在 0.1/0.2/0.4/0.8 秒各看一次
  （`guest window changed at …`）；宿主新增 `appearance scene settings settled … lock=1`、
  `geometry corrected …`、`appearance pinned guest safe area …`、
  `guest scene safe-area pin installed`。
