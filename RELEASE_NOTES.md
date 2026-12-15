# LCOS v1.0.181

本版只做两处"第一帧 / 最后一帧"：**起播的卡片真正从第 0 帧开始播**，**回桌面落地不再弹**。
其余（回桌面缩小、桌面页缩放与失焦、卡片形状）一行未改。

## 起播：点击那一刻强制提交一帧
- 点击之后同一个 runloop 里紧接着就是 `[appModel launch]`，它会同步建窗口并占住主线程
  **143–167ms**。UIKit 只在 runloop 结束提交一次，所以卡片的第一个可见帧一直是 **93–97%**
  （v1.0.180 真机日志：`curtain adopted progress=0.935–0.968`）——屏幕四周留着一圈桌面，
  这就是"冷启动画面边缘闪一下"，也是冷启动一直"看不出从图标长出来"的原因。
- `+kickoffLaunchVisualsForModel:` 末尾加 `[CATransaction flush]`：卡片在图标位、图标的
  30% 暗、桌面页 0.93 与整页失焦，在阻塞之前就交给渲染服务器。之后 CA 关键帧在阻塞期间
  自己往前走，被占住的只是主线程。
- 热启动同一个问题（接管在 38–52ms、进度 0.40–0.52），同一处修复一起生效。

## 卡底不透明的时间点：卡片长成后台卡片那么大
- 卡底淡入时长不再写死 0.12 秒，改成"卡片长到后台焦点卡大小（`LCOSSwitcherCardScale`
  = 0.681）的那一刻"：0.24 秒 ease-out 曲线上 e = 0.62 → t = 0.277 → **≈0.066 秒**。
- 这之前是"图标放大淡出 + 黑卡从透明淡入"，这之后到全屏只剩纯缩放，不再改透明度。
- 图标淡出从 0.09 秒压到 **0.04 秒**（0.02 秒起、0.06 秒没）：必须在卡底不透明之前消失，
  否则会在已经变黑的卡上再闪一下。

## 回桌面落地：单向长回图标大小
- 卡片与任务的落点从 `图标比例` 改成 `图标比例 × 0.94`（`kLCOSHomeLandingScale`），
  图标从同一个 0.94 起步、0.20 秒 ease-out 长回 1.0，全程单调。
- v1.0.180 及以前是 1.0 → 1.06 → 1.0：落地后 0.2 秒全在"缩回来"，看起来像弹一下。

## 判据
- `curtain up ... iconFade=0.04@0.02 baseFade=0.067@0.62`（卡底不透明的时间点与进度）。
- `card committed at +Xms`：flush 那一刻距离起播多少毫秒。
- `card animation started at +Xms`：CA 关键帧真正开始的时间；v1.0.180 是 140–170ms，
  本版应该是个位数。
- `home shrink ... landing=0.147`：落地比例（0.156 × 0.94）。

## 删除与合并
- 删除 `UI/LCOSGrid.m -bounceIconForAppModel:` 里的 1.0 → 1.06 → 1.0 关键帧回弹
  （`animateKeyframesWithDuration:0.30` 整块），换成 `fromScale → 1.0` 的单向 0.20 秒。
- `bounceIconForAppModel:` 改名为 `bounceIconForAppModel:fromScale:`，`LCOSGrid`、
  `LCOSLauncherView`、`LCOSShellController+Edge` 三处声明/实现/调用一起改。
- 删除 `kLCOSCurtainBaseFadeIn` 常量（被"卡片大小里程碑"推导出的时长取代）。
