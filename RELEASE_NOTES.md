# LCOS v1.0.177

本版只做一件事：**从桌面打开应用不再把 LiveContainer 打回桌面**。

## 启动与动画彻底拆开
- 顺序固定为三道：① 建卡（不显示）→ ② **点击那一刻就发启动请求**（冷热一律不押后）
  → ③ 70ms 后卡才出现并起播，桌面页同时收缩、整页失焦。
- v1.0.176 把热启动的 `launch` 放进了起播块里，热启动还要压在块尾：等于"动画路径一坏，
  应用就打不开"。真机上每次从桌面点图标，宿主进程都直接没了。
- 起播块现在只负责"看得见的部分"。它失败、被跳过、或者被安全模式关掉，
  最多是没有动画——应用照样打开。

## 占位卡：建卡与起播分成两步
- `-startLaunchCurtainForModel:iconFrame:opaqueBase:` 拆成
  `-prepareLaunchCurtainForModel:…`（建好、摆到图标位、`alpha=0`）和
  `-kickoffLaunchVisualsForModel:`（出现 + CA 关键帧起播 + 桌面页 0.93/失焦）。
- 按压反馈那 70ms 里屏幕上就是桌面自己的图标，卡是看不见的；到起播那一刻才出现。
- 起播前就被壳接管（热启动常见：请求 35–72ms 就被接管）：卡摆回图标位、`alpha` 打开，
  交给壳从进度 0 播完整 0.29 秒，不重播、不跳。
- 宿主已经把桌面让给应用（`isLauncherVisible == NO`）时，起播块整段跳过并撤卡：
  不会再出现"一张卡盖在全屏应用上"的孤儿。

## 图标分析：移出起播路径，并按"任何一步不对就用原图"加固
- 逐像素分析（裁白描边 + 取主色）改由 `LCOSCurtainPrewarmIcon()` 在后台串行队列里预热：
  桌面建网格时对每个图标算一次，结果按 `UIImage` 缓存。起播只读缓存（一次字典查找），
  没算好就用原图——最多"没铺满"，不会崩。
- 加固：色彩空间 / 数据 provider / 字节指针逐个判空；读像素前校验
  "行距 ≥ 一行像素"且"数据长度 ≥ 行距 × 高度"；整段包在 `@try` 里，任何异常退回原图。
  以前 `CGColorSpaceRelease(NULL)`、越界读、`CGDataProviderCopyData(NULL)` 任何一条
  都能让进程直接没。

## 崩溃阶段标记 + 安全模式
- 起播的几段同步代码前写一个落盘标记（1 建卡 / 2 卡上屏 / 3 起播 / 4 桌面缩放），
  每段走完立刻删掉；下次启动读到没删掉的标记，日志直接写明
  `previous session died in launch visuals at step=N`。
- 读到标记就进安全模式：本进程不建占位卡、不动桌面页缩放与模糊，先保证应用能打开。

## 删除与合并
- 删除 `+[LCOSLaunchCoordinator startLaunchCurtainForModel:iconFrame:opaqueBase:]`
  （被 prepare + kickoff 两步取代，没有第二条建卡路径留在桌面点击这边）。
- 删除 `LCOSLaunchCurtainDriver -startWithCurtain:…`：改为 `-prepareWithCurtain:…` +
  `-start`，`startedAt == 0` 表示"卡建好了但还没起播"。
- 删除点击回调里押后 `launch` 的分支（`if (!hotStart) [appModel launch];` 与块尾的
  `if (hotStart) [appModel launch];`）。
- 删除 `+[LCOSLaunchCoordinator previousLaunchStep]` 与 `+launchVisualsDisabled`：
  只写不读、没有调用方。
- 删除点击回调里已经搬到协调器的 `setDesktopPageScale` / `setDesktopBackdropBlurProgress`。
- 仍存在两条建卡路径：桌面点击（协调器）与原生列表启动
  （`LCOSShellController -attachAppearanceCurtainForTask:model:`）。本版不合并，
  下一版把它们收到一个入口。
