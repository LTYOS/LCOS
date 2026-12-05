# LCOS 1.0.128

## 导航条：触摸面固定 overlay，hitTest 直接交出视图

- **根因一**：1.0.127 把触摸面挂到"内容所在窗口"。桌面从 overlay 迁进宿主窗口时没有刷新边缘层，面留在旧窗口——摸右边缘被桌面网格吃掉；条也要等打开应用才跟着换过去。
- **根因二**：面挂在宿主窗口根视图时，宿主的应用容器（`VirtualWindowsHostView`）会被 `LCOSHostingViewLift` / `LCOSDesktopMount.reassert` 反复提到最前，面被盖住，应用把手势全接走。
- **修法**：触摸面固定挂 overlay 窗口根视图——它是唯一始终在所有内容之上的窗口，每次边缘触摸都会进它的 `hitTest`。`LCOSPassThroughWindow.hitTest:` 在条矩形内直接返回这块视图，不再返回窗口、也不再依赖宿主窗口层级。
- **单指才抢**：多指一律穿透，三指退出桌面与以后的桌面双指编辑不受影响。
- **进桌面立即就绪**：桌面挂载成功与每次层级重排后都刷新一次边缘层，回桌面当场有条、能摸，不用等打开应用。
- **统一容器**：导航条与触摸面现在放在同一层容器 `LCOSEdgeContainerView` 里（`-edgeContainerView`），容器本身不接收触摸，只把命中交给子视图。预留 `-setEdgeChromeTransform:`：将来应用进后台按卡片实时缩放时，对这一个容器做 transform，条与触摸面就会一起跟随应用窗口。本版不做跟随动画，transform 恒为 identity。
- **诊断**：`HIT win=overlay` → `EDGE surface touch window=…` → `EDGE pan began` → `edge armed` 四段可以判断触摸走到哪一步；`LCOS Edge: chrome ready` 记录容器挂到哪个窗口。

## 不变

- 一条导航条、一个模式枚举、一块触摸面；标准模式应用无条无返回无后台；后台页无条；桌面与 LiveContainer 界面只有后台没有返回；触摸面不穿透。
- 点按动画：0.85 → 左移 3pt → 弹簧回位 → 1.5 秒淡出。
- 后台页面自身的问题按用户要求本版不处理。

## 已知未做

- 视觉导航条并入应用卡片、跟随卡片缩放消失；从桌面图标放大的完整缩放动画；应用列表增量刷新；后台卡片展开动效；桌面双指编辑手势。
