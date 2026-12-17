# LCOS v1.0.187

主题：**回桌面不再把宿主带走。** 186 的 ZIP 漏传了 `UI/LCOSLauncherView.m`，main 上那份
仍是 185 版——头文件声明着 `-setIconScale:forAppModel:` 与
`-bounceIconForAppModel:fromScale:`，实现却不存在，回桌面第一帧就 unrecognized selector
→ abort，宿主进程连同 LiveContainer 一起消失。本版只做这一件事：把实现补回去。

## 漏传与崩溃
- 现象：点应用正常，**一回到桌面 LiveContainer 直接退出**；日志里 5 次 pid 立刻更换，
  `returned home, tasks hidden` 一次都没打印过。
- 崩溃日志：`EXC_CRASH` / `SIGABRT`、`NSInvalidArgumentException`，栈顶
  `finishTransitionHome:cancelled:_block_invoke.49` → `UIView animateWithDuration:` →
  `_CF_forwarding_prep_0` → `doesNotRecognizeSelector`。
- 调用方 `Background/LCOSShellController+Edge.m:463` 在动画块里调
  `setIconScale:kLCOSHomeLandingScale`，`:471` 的 completion 里调
  `bounceIconForAppModel:fromScale:`；`UI/LCOSLauncherView.h:30,32` 声明齐全，`.m` 里没有。
- 186 的工作副本其实补过这两个方法，但打包清单是手写的 14 条，漏了 `.m` 只传了 `.h`；
  Objective-C 只要头文件有声明就编译合法，CI 也不检查"声明了没实现"，于是 Checks 全绿、
  merge 进 main，运行时 abort。本版把这条实现随包带上。

## 修法
- `UI/LCOSLauncherView.m` 补两条实现，**只做路由**：真正的动作在 `LCOSGrid`
  （图标视图归它持有，只有它知道图标在哪一页）——`setIconScale:` 直接写图标 transform，
  `bounceIconForAppModel:` 从 fromScale 用 0.20 秒 ease-out 单向长回 1.0。
  不在 launcher 里再遍历一遍页面，同一件事只留一条路径。
- 调用点与时序**一行未动**：落地前缩到图标位、完成帧回弹，`+Edge.m` 本来就是对的。
- 入口守卫：`appModel` 为空或 `grid` 未就绪直接返回，不产生第二次动作。

## 删除与合并
- 本版无删除项：186 的删除清单（`LCOSLaunchTimelineFadeDuration`、
  `LCOSLaunchTimelineDuration`、旧 `LCOSLaunchTimelineCardAlpha`、回桌面两段 UIView 拆法）
  已在上版清完。
- 186 在 `RELEASE_NOTES.md` 里已经声明"恢复 LCOSLauncherView 的这两个方法"，但文件没传上去；
  本版把它补齐，等于把 186 没落地的那一半收尾。

## 判据
- `LCOS Launcher: home icon scale=<0.94> found=1` —— 回桌面必须打到这一行，
  以前打不到是因为进程已经 abort 了。
- `LCOS Launcher: home icon bounce from=<0.94> found=1`
- `LCOSShell: returned home, tasks hidden` —— 这一次要真的出现，pid 不许变。

## 待真机验证
- 从应用回桌面：LiveContainer 不退出、桌面正常出现，pid 保持不变。
- 回桌面动画：卡片缩到图标位，真图标 0.94 → 1.0 回弹，不跳、不停一下。
- 反复进出 3 次以上仍稳定（185 起这条路从没跑完过，要确认不是偶发）。
- 本版只改了这一个文件，出场时间轴（50ms 空档、落地二次几何写入）与闪屏问题未动，
  按约定留给下一版。
