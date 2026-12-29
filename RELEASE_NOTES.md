# LCOS v1.0.211

主题：**后台动效统一为单一 CADisplayLink 驱动，修复后台五项问题：卡片偶发左上角极小、桌面进后台点空白回桌面后操作被屏蔽、滑导航条进卡片按住闪回全屏、滑卡片位置来回跳、进场标签从左上角闪现；并清除永久 `edgeBarRetractPending`。**

## 1. 根因与需求

- **卡片偶尔很小在左上角**
  - `Background/LCOSBackgroundView.m -applyCardRect:delta:toPlacement:` 用活的 `task.bounds` 求卡片 scale/center，没有合法性门禁、也不归一 task（历史 transform/frame 混写可把 bounds 反算成 2820×6128 一类）；`-animateEntryForTask:fromRect:cornerRadius:` 提前 return 时不清 `entryTask`，而旧 `layoutCards` 会永久跳过该卡，停在手势里的小尺寸位置。
  - 修复：全屏参考尺寸改取 `task.superview.bounds`（`-fullscreenSizeForTask:`），`setLiveTaskViews` 归一 `task.bounds`、仅 `entryTask` 保留手势 transform；尺寸非法不写 transform/center；新增限量 `BG card rect` 判据日志。本 4 份日志未抓到该次现象，真机按新日志确认。
- **桌面进后台→点空白回桌面→操作被屏蔽**
  - `finishHideBackground` 调 `restoreLCOShomeRefreshingInteraction:NO` → `showLauncher`；桌面入口时 `isLauncherVisible` 本就为 YES，`showLauncher` 早退，跳过完整桌面恢复。日志：退出后只有 `restoring LCOS home`/`background closed`，无 `presentation resumed`；随后点击只到 overlay（`HIT win=overlay … launcher=1 task=0`）、无 `icon tap`；进后台→回应用→回桌面出现 `presentation resumed` 后恢复。
  - `LCOSDesktopMount -reassert` 原先把宿主任务容器永远置在桌面上方；无任务在台上时该容器会吞桌面点击。
  - 修复：新增 `LCOSCore -restoreDesktopFromSwitcher` 完整恢复桌面；`LCOSDesktopMount -reassert` 按 `anyTaskViewOnScreen` 定层序，无任务且桌面可见时桌面置前。
- **滑动右边导航条进卡片不放手，卡片闪回全屏，再拖又变回卡片**
  - `LCOSShellController+Edge.m` 只用 `noteInteractiveTransition` 留 0.35s 宽限；手指按住不动超过后，`LCOSVirtualWindowCoordinator -hostTransformWatchdogTick:` 看到任务非 identity 就写回全屏。日志：`host transform cancelled scale=0.771/0.365/0.327 (native bounce)` 均发生在 `EDGE pan ended` 之前。
  - 修复：`armEdgeTransition`（有任务在台上）`beginHostTransformHold`，`resetTransition`/切后台/dealloc `endHostTransformHold` 并保留 0.35s 宽限；日志 `edge transform hold begin/end`。
- **后台界面上下左右滑卡片位置来回跳，滑卡片下方空白不会**
  - 空白走宿主 UIPan，卡片走客盾 relay，两条输入都进 `-handleDragState:`；旧 `Began` 只停 deck 显示链接，未取消卡片/标签在途 UIView/CA 动画（进场、垂直回弹、删卡重排），旧动画按旧终点写 presentation、手势写 model 互相拉扯。
  - 修复：`LCOSBackgroundView` 新增唯一 `CADisplayLink`（`motionLink`/`-motionTick:`），进场、整排吸附、垂直 0.45s ease-out 回弹全部逐帧写 model；拖动起手先 `finishEntryImmediately`、`cancelCardSpring` 并撤掉所有卡/标签/shield 在途动画；relay 每帧只留最后一点（`relayMovePending`）在 `motionTick` 消费，起手按 hash 锁定 placement（`relayPlacement`），不再按点二次命中。
- **进入后台卡片标签从左上角闪现到卡片上方**
  - 旧 `animateEntryForTask:` 只动画 task，label 停在手势时的 liveRect，0.40s completion 后 `layoutCards` 才跳位。修复：label 与卡片按同一进场进度位移并淡入；`badgeForTask` 初始 alpha=0 等首次布局后再显示。
- **日志其他问题：`edgeBarRetractPending` 永不清**
  - `showBackground` 置 YES 后全仓无清除点（`retract=1` 整份日志不恢复）。修复：后台退场与点卡回应用时清零。
- **圆角/无容器冷启动**：这 4 份日志全是热启动（无 `cold=1`），日志只能确认圆角正常（`fullscreen corner confirm` 首次 `match=0 rewrite=1` → `fixed=1 current=0.0`，回执 2–3ms，无 timeout）；冷启动由主人真机反馈正常。

## 2. 改动清单

- `Background/LCOSBackgroundView.h/.m`：唯一显示链接驱动（进场/吸附/回弹）；`entryActive/entryStart*`、`cardSpring*`、`dragOffsetY`、`labelLifted`、`relayPlacement/relayMovePending*`；`-fullscreenSizeForTask:`；`setLiveTaskViews` 归一 `task.bounds`；`-prepareSlideInForPlacement:index:atTime:`；`-finishEntryImmediately`/`-cancelCardSpring`/`-applyPendingRelayMove`；`BG card rect` 判据日志。
- `Background/LCOSShellController.m`：`finishHideBackground` 改走 `restoreDesktopFromSwitcher` 并清 `edgeBarRetractPending`；`onTaskPresented` 清 `edgeBarRetractPending`；新增 `beginEdgeTransformHold/endEdgeTransformHold`，`resetTransition`/切后台/dealloc 释放。
- `Background/LCOSShellController+Private.h`：`edgeTransformHeld` 与 hold 方法声明。
- `Background/LCOSShellController+Edge.m`：`armEdgeTransition` 有任务起手 `beginEdgeTransformHold`；删除旧的 `noteInteractiveTransition` 起手宽限。
- `Core/LCOSCore+Private.h`、`Core/LCOSCore+Lifecycle.m`：新增 `restoreDesktopFromSwitcher`。
- `UI/LCOSDesktopMount.m`：`reassert` 按真实任务可见性定层序，日志补 `tasks=%d`。
- `RELEASE_VERSION`=1.0.211；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步。

## 3. 删除清单

- `LCOSBackgroundView.m`：删除 `stopDeckAnimation`/`animateDeckTo:`/`deckTick:`/`deckLink`、`animateCardsInFromLeftExcluding:`、`draggedBaseCenter`、`layoutCards` 的 `entryTask` 特判分支、`restoreOtherCardsForActivation:`（无调用）；`layoutLabelForPlacement:` 不再给 `label.alpha` 叠 0.18s UIView 动画。
- `LCOSBackgroundView.h/.m`：删除无调用声明/实现 `focusCardScale`、`cardRectForTask:`、`cardScaleForTask:`。
- 更新 `layoutLabel` 标签淡入与桌面层序过期注释。

## 4. 判据日志

- `BG card rect=… scale=… taskBounds=… stage=… window=… entry=…`（稳定布局限量 24 条）。
- `LCOSShell: edge transform hold begin/end t=…`。
- `LCOS Launcher: presentation resumed reason=switcher`。
- `LCOS Desktop: mount re-asserted index=… hosting=… tasks=…`。
- 保留 `BG drag axis=…`、`BG card drag y=… v=… remove=…`、`BG deck settle pos=…`、`BG relay touch …`。

## 5. 未改项与真机验收

- 未改：后台门禁（同/跨进程门禁、客盾、触摸幕、冻结识别器、0.12s 输入拒绝、0.5s 心跳/2s 超时）；卡片视觉规格（440×956 基准、0.681、1 号 80%、26pt 高斯）；点卡回应用/点空白退场/上滑关闭/删卡 0.45s 重排既有动画；启动/圆角/图标跟飞/导航条淡入/原生后台；`fullscreen corner confirm` 首次 mismatch、热启动 main stall。
- 真机待验：导航条按住 1–2 秒不松卡片不闪回、无 `host transform cancelled`；桌面→后台→点空白→连点图标 5 次全出 `icon tap` 且有 `presentation resumed reason=switcher`；卡片区/空白区上下左右滑动同手感、位置单调、松手只吸附一次；进场标签与卡片同曲线落位；`BG card rect` 无异常小 scale；旧穿透回归场景（卡片区点/滑不触发应用内容、空白正常、退出后台后应用立刻可操作、桌面/应用两个入口都测、上滑关闭不播宿主翻页）；关最后一个任务回桌面、圆角/冷启动不回归。
