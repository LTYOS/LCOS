# LCOS 1.0.134

## 交互契约

应用内除右缘导航条触摸面外，其余区域 100% 归应用自身操作；桌面与 LiveContainer 界面各管自己的画面。一次手势只产生一个结果：进后台就停在后台，回桌面就是桌面。

## 进后台立刻被回桌面

- **根因**：`-edgeSurfacePanned:` 每个事件都重新解析 `edgeTargetShell`，`-handleEdge:` 的 Ended 又实时读 `isBackgroundVisible`。dwell 在同一个手势中途切到后台后，抬手那一下被当成"后台右滑回桌面"，同一段位移把刚打开的后台立刻关掉。
- **修复**：手势在 Began 时锁定所属 shell（`EDGE gesture bound shell=…`），Changed/Ended 一律交给它；`-handleEdge:` 记录 `edgeStartedInBackground`，后台分支只认这种手势；`showBackground` 置 `edgeGestureConsumed`，抬手只收尾（`edge gesture consumed`）。
- **后台页自身再兜一层**：展示后 0.3 秒内拒绝 tap/pan（`background input ignored (settling)`），覆盖历史上"松手回 LiveContainer 界面"的同一类尾巴输入。

## 应用内除导航条外全部归应用

- 桌面在任务台上期间 `userInteractionEnabled = NO`（视觉仍留在任务下面），回桌面时恢复。
- `LCOSDesktopMount -reassert` 在桌面不在前台时不再把桌面提到最前；找不到任务容器时也不重排。
- overlay 的三指及以上只在**后台页**返回窗口本身；应用内与 LiveContainer 界面的三指手势一律穿透。
- overlay 三指长按仅在后台页启用；设置仍从桌面三指长按进入。

## 诊断

- `PASS x=… y=…`：应用态下 overlay 把触摸交还下层窗口。
- `DESKTOP hit x=… y=… suspended=1`：挂起的桌面命中了一次触摸。
- 两条一起出现=桌面吃掉；只有 `PASS`=应用自己没接住。

## 不变

- 导航条几何、点按动画、淡到 0、边缘窗口 1% 黑底保活与纯几何 hitTest 均不改。
- 后台页面 UI 与动效仍推迟；标准模式无条无返回无后台；设置页等模态优先接收触摸。
