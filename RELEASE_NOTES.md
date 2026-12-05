# LCOS 1.0.126

## 导航条手势修复：识别器互相取消

- **根因**：1.0.124 为"摸到就亮"新增了一个 0 秒长按识别器（`minimumPressDuration = 0`）。它和横滑、点击挂在同一个窗口上，而 `shouldRecognizeSimultaneouslyWithGestureRecognizer` 返回 NO——长按在手指落下的瞬间进入 Began，横滑和点击当场被取消。结果是条能亮，但横滑没有动作、点按没有动画，`handleEdge:` 一次都没被调用。
- **删除 0 秒长按**："摸到就亮"改到 `gestureRecognizer:shouldReceiveTouch:` 里执行：手指落进条矩形就点亮，不占用任何识别器，也不再取消 pan / tap。
- **恢复点按动画**：亮到 0.85 → 左移 3pt → 弹簧回位 → 1.5 秒淡出，与 1.0.118 一致；不再硬切 alpha。拖动开始时自动停掉回弹，交给跟手进度。
- **诊断**：新增 `EDGE pan began`、`EDGE pan ended state=… t=… v=…`、`EDGE tap`。配合已有的 `EDGE surface touch` 与 `edge armed`，可直接判断"没收到触摸 / 收到但 pan 没起手 / 起手但动作逻辑没走"。

## 不变

- 一条导航条、一个模式枚举、一块触摸面；标准模式应用无条无返回无后台；后台页无条；桌面与 LiveContainer 界面只有后台没有返回；触摸面不穿透、不挂第二份。
- 后台页面自身的问题按用户要求本版不处理。

## 已知未做

- 视觉导航条并入应用卡片、跟随卡片缩放消失；从桌面图标放大的完整缩放动画；应用列表增量刷新；后台卡片展开动效；桌面双指编辑手势。
