# LCOS 1.0.122

## 修复

- **右滑返回 / 打开后台会让 LiveContainer 直接退出**：这不是退出，是崩溃。`-isDesktopFrontmost` 在 1.0.121 把边缘手势拆到 `+Edge.m` 时只留下了声明、实现搬丢了，`handleEdge:` 一进 Begin 就是 `unrecognized selector`，`showBackground` 同样被打中。实现已补回，两套 shell 一起恢复。
- **同类隐患：布局通知回调没有实现**：`layoutRadiusChanged` 从 1.0.117 起就注册成 `LCOSLayoutDidChangeNotification` 的回调，却一直没实现，通知发出同样崩溃。现在补上（重排系统层 + 刷新穿透区域）。
- **导航条消失后再也点不亮**：点亮反馈不再读任何转场状态。以前 `transitionActive` / `edgeGestureActive` 任一挂住，反馈就静默返回，条永远不亮；现在手指落到热区就点亮、1.5 秒后淡出，唯一例外是后台已打开。
- **一次误判就让边缘永久失效**：热区是否可接改成触摸时实时求值（`acceptsEdgeTouch`），不再依赖 `updateNavigation` 算一次、之后永久生效的 `hidden` 缓存。
- **手势可能被交给另一套 shell**：`navigationTouchZone` 不再回退到另一套 shell，只交出"此刻拥有前台、现在就能接"的那个热区，保证起手的手势和执行动作的 shell 是同一套。
- **"手势在飞"的标记会永久挂住**：Began 里不再用 `gesture.enabled = NO/YES` 重置识别器（那会吞掉 Ended）；热区新增触摸抬起／取消回调，标记自己解开。

## 诊断

- 新增边缘链路日志：`EDGE touch down`（每次触摸一行，带条透明度、热区 hidden/enabled/frame、转场与后台状态）、`edge arm enter`、`navigation flash`。下次"点了没反应"可直接分辨：没收到触摸、状态挡住、还是条没画出来。

## 已知未做

- 视觉导航条并入应用卡片、跟随卡片缩放消失（热区保持原位），本版没有做。
- 从桌面图标放大的完整缩放动画、应用列表增量刷新、后台卡片展开动效、导航条是否常驻。
