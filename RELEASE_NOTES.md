# LCOS 1.0.131

## 验证：导航条淡出后保留一点透明度

- 导航条不再淡到完全透明：点亮后 1.5 秒淡出，停在 **alpha 0.15**（原来到 0）。主人反馈 1.0.118 保留一点透明度时，应用内的边缘触摸一直是好的；这一版把"条完全隐藏"这个变量单独拿掉，用来确认它是不是应用内触发不了的真正原因。
- 判据就是现成的日志：条失焦后再摸右边缘，`EDGE touch down … bar=0.15` 出现并且条亮起 → 问题出在"完全透明"；仍然一条日志都没有 → 说明断在窗口层，下一版再回到窗口生命周期的方案。这一版不预设结论。
- 条本来就不该出现的模式（后台页、标准模式应用）仍然完全隐去（`alpha = 0`），边缘窗口也照旧隐藏，不做改动。

## 删除「LiveContainer 交互」开关

- 设置里「LiveContainer 交互」整段删除，设置从 3 段变 2 段：桌面 / 功能与维护。
- 删除 `LCOSNativeInteractionEnabled`、`LCOSSetNativeInteractionEnabled`、`LCOSNativeInteractionPreferenceKey`，以及只服务于它们的 `LCOSPreferences()`、`LCOSGroupFile()`。
- 删除已无调用者的 `-acceptsEdgeTouch` 及两处头文件声明：1.0.130 起边缘判据归 LCOSCore，它已经是死代码。
- `-showBackground` 只保留 `self.standardGuest` 判断。原来关掉开关后，手势照常起手、卡片照常跟手，到 `showBackground` 才被丢弃并回弹，表现成"手势动了但什么也没发生"；这条路径一并消失。
- 设备上旧的 `LCOSPreferences.plist` 键不再被读取，留在原处不影响任何功能。

## 不变

- 一条导航条、一个模式枚举、一块触摸面，热区几何不变（32 × (150+88)），条淡出不移动热区。
- 桌面、LiveContainer 界面、多任务应用都有条、有后台入口；标准模式应用无条无返回无后台；后台页无条；触摸面不穿透。
- 点按动画不变：0.85 → 左移 3pt → 弹簧回位 → 1.5 秒淡出。
- 后台页面自身的问题按主人要求继续不处理。
