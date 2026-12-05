# LCOS 1.0.130

## 导航条：边缘层独立成窗口

- **根因**：1.0.128 把触摸面留在 overlay 窗口。应用稳定后系统不再把边缘触摸交给 overlay——真机日志里失败的触摸连 `HIT` 都没有，说明窗口根本没被询问，挂在里面的视图再好也收不到。
- **独立边缘窗口**：新增 `LCOSEdgeWindow`（透明，`windowLevel = UIWindowLevelAlert - 1`），只负责右边缘；绑定当前前台内容所在的 `UIWindowScene`，场景切换会重绑并刷新。系统弹窗（level 2000）仍在它之上。
- **视觉与触摸分离**：窗口里只装两样东西——`LCOSEdgeContainerView`（只装导航条，纯视觉）和 `LCOSEdgeZone`（32×238 触摸面，固定不动）。`hitTest` 只把条矩形内的触摸交给这块面，其余位置继续穿透。
- **为跟随动画留口**：`-setEdgeChromeTransform:` 只作用于"只装条"的容器。将来应用缩成后台卡片时，对容器做 transform，条跟随卡片；触摸面永远在原位。本版不实现跟随，transform 恒为 identity。
- **模态优先**：设置或弹窗出现时边缘窗口整体隐藏，触摸交给模态页面。
- **诊断**：`LCOS Edge: window created level=…`、`window moved to active scene`、`chrome ready mode=… strip=… level=…`，配合 `EDGE surface touch window=…` 可直接判断触摸有没有进来。

## 不变

- 一条导航条、一个模式枚举、一块触摸面；标准模式应用无条无返回无后台；后台页无条；桌面与 LiveContainer 界面只有后台没有返回；触摸面不穿透。
- 点按动画：0.85 → 左移 3pt → 弹簧回位 → 1.5 秒淡出。
- 后台页面自身的问题按用户要求本版不处理。

## 已知未做

- 应用进后台时导航条跟随卡片实时缩放（接口已留）；滑动距离控制卡片缩放；视觉条并入卡片；桌面图标放大动画；应用列表增量刷新；后台卡片展开动效；桌面双指编辑手势。
