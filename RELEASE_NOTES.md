# LCOS 1.0.135

## 应用内点不动、点击穿透到桌面

- **边缘窗口不再整屏铺底**：根视图恢复完全透明，保活改成一颗 **1×1 锚点**（白 alpha 0.01、不接收触摸），钉在热区正中心。1.0.132–1.0.134 压在应用之上的唯一整屏层就是这层 1% 黑底，这版把它彻底拿掉；条的空闲 alpha 回到 0，条真正消失。
- **桌面门禁只看事实**：`LCOSLauncherContainerView.hitTest` 不再读 `isLauncherVisible`，改成读"屏幕上有没有任务视图真的可见"（`anyTaskViewOnScreen`）。有任务在台上，桌面一律让路并记 `DESKTOP probe`。
- **`isLauncherVisible` 每个写入点加 reason**：`visible=0/1 reason=resume|mount|launch-handoff|teardown|dock-cancel|dock-abort|dock-finish`，下次状态再被写错，日志直接指出是谁。

## 交付确认

- `presentTask` 完成 0.15 秒后读一次真实视图状态并记录：`APP live task=… super=… interaction=… hidden=… alpha=… window=… superInteraction=…`。
- 发现 task 或宿主多任务容器被隐藏/透明/不可交互时修复一次，记 `APP repaired`；只修宿主容器，不碰应用自己的视图。

## 诊断

- `HIT win=overlay … launcher=%d task=%d`：每次右缘/中部触摸都能看到当时的状态判定。
- 判据：`DESKTOP probe` 出现=桌面确实挡在触摸路径上；只有 `HIT`、没有 `APP live` 异常=触摸没送到任务视图。

## 不变

- 手势归属冻结、`edge gesture consumed`、后台 0.3 秒收尾窗口、三指只在后台页生效、标准模式与模态优先均不改。
- 条几何、点按动画、纯几何 hitTest 不改。若这版条摸不出来，只调 `kLCOSEdgeAnchorAlpha`（0.01 → 0.05）。
