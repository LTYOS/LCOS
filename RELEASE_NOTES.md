# LCOS 1.0.133

## 后台恢复应用：桌面必须真正退场

- **根因**：`switcher.onTaskPresented` 从后台点卡片恢复应用时，没有让桌面退场，`isLauncherVisible` 一直停在 YES。后果一：右滑被 `-armEdgeTransition` 判成"桌面进后台"，回不到桌面；后果二：全屏桌面仍然可交互并压住应用，应用点了没反应。
- **修复**：恢复路径补 `[LCOSCore hideLauncherForLaunchHandoff]`，和"从桌面启动应用"完全同一套语义——不动画、不闪、保留 shell 归属、桌面沉到任务下面。
- **防御一**：`-armEdgeTransition` 的桌面分支加 `!hasActiveTask`，舞台上有任务就不按"桌面进后台"处理。
- **防御二**：`-navigationMode` 用"舞台上有任务"兜住桌面判定：桌面只有在其上没有任务时才算桌面，避免可见状态滞后一次事件时把应用判成桌面。

## 后台页面：没有导航条，但右滑能回桌面

- **判据拆成两个**：`edgeSurfaceEnabled`（触摸面是否工作：桌面、LiveContainer 界面、多任务应用、后台）与 `edgeBarVisible`（导航条是否显示：前三种，不含后台）。
- 后台页窗口保持可见、触摸面可用，但条恒为 0，摸到也不点亮。
- 在后台页右缘向左滑一次（位移 ≥ 40pt）直接回桌面；后台本身已是卡片态，**不做跟手缩放**。
- `-edgeTargetShell` 增加后台分支，指向正在显示后台的那个 shell。
- 诊断：`background edge armed`、`background edge travel=… -> home=…`。

## 不变

- 后台页面其他 UI 与动效仍推迟到后续版本；标准模式应用无条无返回无后台；设置页等模态优先接收触摸；触摸面不穿透、不扩展高度。
- 边缘窗口 1% 黑底保活、纯几何 `hitTest`、点按动画（0.85 → 左移 3pt → 弹簧回位 → 淡到 0）均不变。
