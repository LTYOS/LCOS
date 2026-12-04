## 本次更新（v1.0.118）

- 全屏接管改为"在宿主机呈现之前生效"：挂钩 `AppSceneViewController -setUpAppPresenter`、`DecoratedAppSceneViewController -setupDecoratedView` 与 `-updateVerticalConstraints`，在 guest 画面出现前就把窗口改成全屏，不再像以前那样等窗口上屏之后再补写 frame。
- 全屏改写改为结构式：停用宿主自己的 `activatedVerticalConstraints`，换成"内容上下贴满窗口 + 窗口栏高度 0"，并同时把 `isMaximized`、`scaleRatio`、窗口栏与缩放手柄的 `alpha`/`hidden`、圆角与边框一次摆正。宿主后续任何一次重排都会被按住，不会再出现栏或手柄。
- 去掉"悬浮 Dock"：把宿主的 `VirtualWindowsHostView` 从 SwiftUI 子视图抬到窗口根视图并铺满整窗，这个容器不再被底栏挤压。这是关闭应用后看不到 LiveContainer 悬浮 Dock、打开即满屏的原因；应用退出时按记住的父视图、位置和 autoresizing 还原。
- 接管范围扩大：不再以"是否由 LCOS 桌面发起"为条件，凡是宿主的多任务窗口都由 LCOS 接管呈现。因此从 LiveContainer 原生列表打开应用，与从 LCOS 桌面打开应用，行为一致。
- 启动交接等待真实首帧：撤桌面改为轮询"结构式全屏已落地 + 窗口完成过布局 + guest 内容有尺寸"，最多 0.5 秒；桌面一直盖着，用户看不到等待，也不会再露出宿主空帧。
- 回到桌面改用一次 `CATransaction` 完成翻面：先恢复桌面，再在同一事务里隐藏任务，中间不再重算穿透区域；减少回桌面时闪一下 LiveContainer 的情况。
- 边缘手势收归单一所有者：LCOS 自己的桌面与从桌面启动的任务，右边缘触摸区扩展到整条右边，不再只认导航条旁边那一段；导航条淡出后仍然可触发，桌面有后台应用时也能进入后台。
- 桌面进后台的门槛放宽为"左滑 12pt 或带左向速度"，斜滑只在明显更偏纵向时才放弃；所有取消路径都会打印位移与速度，便于下次日志定位。
- 穿透窗口补一条兜底：只要桌面还在挂载（未退出 LCOS），右边缘就路由到 LCOS 自己的手势区，不再返回被隐藏的原生手势区导致手势被静默丢弃；并对右边缘未命中的触摸前 5 次打印日志。
- 后台卡片展开、回桌面缩放动效本版未做，留待后续单独更新。等待 GitHub Actions 编译与真机验证，不宣称问题已经通过测试。
