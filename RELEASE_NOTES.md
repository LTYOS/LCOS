# LCOS v1.0.178

本版只做一件事：**卡内的图标不再拉伸，改成"正方形图标 + 图标主色底"**；同时把上一版
把 LiveContainer 自己打回桌面的那条代码整段删掉，并加上启动熔断，保证"打不开"不会再发生。

## 卡内图标：正方形、不拉伸、桌面弧度
- 卡里正中是一个**正方形图标**：宽度 = 卡宽、上下居中、圆角按桌面图标的同一个比例遮罩
  （桌面图标 68.5 宽 / 圆角 20 → 0.292）。起播第一帧它是 68.5×68.5 + 圆角 20，就是
  桌面图标本人；落地那一帧还是同一个形状；回桌面缩到图标位时正好叠在桌面图标上。
- 卡底 = **图标主色**（冷启动）。白描边被拉成方框、四角冒出黑楔子这两样，本来就是
  "纵向拉伸"造成的——不拉伸就不会有，不需要再裁边、也不需要给四角垫色去盖。
- 热启动保持透明卡（底下就是应用活画面），只多了这个居中图标。
- 图标全程留着：客应用首帧到了跟整张卡一起淡掉；有启动图的冷启动在启动图补进来那一刻
  淡掉（和以前一样）。

## 主色：一次 16×16 降采样
- 把图标画进 16×16 的 RGBA 缓冲（栈上 1KB），取不透明像素的平均色。缓冲大小是编译期
  常量，不存在行距/长度推算、不建 CGImage、不拷 CFData、不在后台队列上批量跑。
- 只在点击那一刻、主线程、对**这一张**图标算一次，结果按图标缓存；算不出来就是
  `fill=none`，卡底退回黑/深色，卡片照常工作。

## 启动熔断：崩一次也不会被锁在外面
- `boot.state` 记 `<编译进 dylib 的版本> <连续失败次数>`：版本变了重新计数；连续两次
  启动没走到"初始化结束后 3 秒"就跳闸——本进程 LCOS 完全惰性（不建 overlay、不建桌面、
  不装钩子），只剩 LiveContainer 原生界面，用户一定能进来导出日志或更新。
- 跳闸那一轮把次数写回 0，下一次启动会重新尝试，不会永久锁死。
- `boot.step` 记这次走到第几步（1 overlay / 2 桌面 / 3 等启动结束），下次启动读到残留
  就写 `previous boot died at step=N`。

## 删除与合并
- 删除 `LCOSCurtainAnalyzeIcon` / `LCOSCurtainAnalyzeIconUnsafe` / 图标缓存 /
  `LCOSCurtainPrewarmIcon`：整段"逐像素扫描原图 + 重绘 + 拷 CFData 再按行距读"。
  它在 v1.0.176 每次打开应用、v1.0.177 每次建桌面（53 张批量）都把宿主带走。
- 删除 `UI/LCOSGrid.m -setApps:` 里的预热循环与 `LCOSLaunchCurtain.h` 的导出声明。
- 删除三段拉伸：`kLCOSCurtainIconMiddleFraction`、`iconStretchView` 的三个
  `contentsRect` layer、`layoutIconBands`、`iconContentAspect`。
- 删除白描边检测：`kLCOSCurtainRingScanLimit`、`kLCOSCurtainRingMaxThickness`、
  `LCOSCurtainPixelIsWhitish`。
- 删除"图标收成正方形"那一整套：`iconSquareView`、`iconSquareFrame`、
  `animateIconToSquareWithDuration:`、`iconSettledToSquare`，以及
  `LCOSShellController+Edge.m` 里 0.21 秒后调它的那个 `dispatch_after`。
- 删除冷启动"没有启动图就把图标淡掉"的分支：没有启动图时图标就是卡里的主角。
- `iconDiagnostics` 从 `core=/inset=` 改成 `fill=#RRGGBB src=WxH`，日志不再说假话。
