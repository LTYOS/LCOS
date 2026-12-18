# LCOS v1.0.188

主题：**冷启动落地不再"全屏 → 缩一下 → 全屏"。** 全场安全区原来有两个来源，起播前
写进客进程的是 `{31,0,3,0}`，几何锁里存的是 `{62,0,34,0}`；落地那一帧动画门一撤，
合并通道把 62/34 补写进去，客进程按新安全区重排一次，屏幕上就是卡片铺满后又缩一下。
本版把安全区收成一个来源；顺带把回桌面图标回弹的尾巴砍掉。

## 冷启动落地二次几何
- 现象：逐帧看，卡片放大到全屏之后又缩了一下、再回到全屏。热启动同样有。
- 根因：`Core/LCOSVirtualWindowCoordinator.m`
  - `-settleSceneSettingsForTaskView:` 原来读 `view.window.safeAreaInsets`。起播前那一刻
    任务窗口还在宿主"窗口条"尺寸里，读到的是 `{31,0,3,0}`——这个值既写进了客进程
    scene settings，又存成了 `pinnedSafeAreaInsets`。
  - `-lockGeometryForTaskView:` 隔了一会儿又读同一个窗口，那时宿主已把窗口抬到全屏，
    读到 `{62,0,34,0}`，存成 `lockedInsets`。两个值从一开始就不相等。
  - 出场期间客进程被 pin 钉在 31/3；落地 0.322 秒 `appearanceZoomActive` 置 NO，
    `LCOSAppSceneUpdateSettings` 的合并通道立刻写入 locked 的 62/34 → 客进程重排一次
    → 协调器再把几何拉回 956 → 第二次运动。
  - v1.0.187 真机日志：`geometry merged into host scene update insets={62,0,34,0}` 紧接
    `guest geometry drift at 0.05s ... (was {{0,0},{440,956}} {31,0,3,0})`。
- 修法：新增 `-fullscreenSafeAreaInsetsForTaskView:controller:` 作为**唯一来源**——
  已 pin 住时沿用 pin 值，否则取 overlay 窗口的安全区（它永远铺满整屏，与任务窗口此刻
  是否已放大无关）。`-settleSceneSettingsForTaskView:`、`-lockGeometryForTaskView:` 与
  客进程 pin 三处从此读同一份数，落地那一帧合并写入的值与客进程已有值相同，不再重排。

## 回桌面图标
- `UI/LCOSGrid.m -bounceIconForAppModel:fromScale:` 回弹时长 0.20 → 0.13 秒。
  卡片落到图标位那一帧回弹就开始，以前 0.20 秒的尾巴在真机上是"卡片早没了，
  图标还在慢慢长"，就是反馈里"图标缩放动画时机慢"。
- 起点仍是 0.94（卡片落点），单向长回 1.0，不回缩、不过冲；入口守卫与
  "同一件事只留一条路径"未动。

## 删除与合并
- 删掉 `-lockGeometryForTaskView:` 里对 `view.window` 的第二遍安全区读取：同一份
  几何不再有两个来源，也不需要"先写错的、再补对的"。
- 本版无其他删除项；上一版遗留（出场 50ms 冻结、两套时间基准、热启动活画面 alpha 从 0 起、
  `base=-1.00`、`+load` 二次出现、`ReturningToHost` 过期、`desktop blur=-1` 脏初值、
  热启动观感）按"一个版本一个问题域"留给下一版。

## 判据
- `LCOS Window: appearance scene settings settled ... insets={62, 0, 34, 0}` —— 起播前
  写进客进程的就是最终全屏安全区。
- `LCOS Appearance: guest geometry drift` —— 本次出场**一条都不该出现**。出现就说明
  还有别的路径在改客进程几何（原样贴出来定位）。
- `LCOS Window: geometry merged into host scene update` —— 落地后 1 秒内应为 0。
- `LCOS Launcher: home icon bounce from=0.940 found=1` —— 回桌面照常打到。

## 待真机验证
- 冷启动、热启动各 3 次：卡片一次放大到全屏，落地后不再有"缩一下"。
- 回桌面：卡片缩到图标位，图标 0.94 → 1.0 在 0.13 秒内长回，不拖尾。
- 落地后客进程内容不重新排版（应用内没有一次"内容跳一下"）。
- 本版未动出场时间轴（50ms 冻结、两套时间基准）与热启动曲线，观感问题按约定下一版处理。
- "回到桌面 LiveContainer 退出"：本轮两份日志里没有任何崩溃标记，最后一条是 74 秒的
  `LCOS Settings viewDidLoad`，需要崩溃日志或 iOS 控制台日志才能定位，未在本版猜测修改。
