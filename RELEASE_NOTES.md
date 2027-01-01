# LCOS v1.0.219

主题：**后台卡片改用宿主原始屏幕触摸（后台期间把宿主 overlay 临时提到客卡窗口之上，整条客盾触摸桥/预测/参考帧删除）；左端弹簧改抓卡跟手＋其余卡阻尼拉开；收缩态左滑按普通翻页 delta 折叠（5 淡出、6 缩到 5、7 缩到 6）并可贴边再缩。**

## 1. 根因

v1.0.218 真机反馈：左右/上下滑动卡片跳动；空白背景处滑动正常不跳；最左端右滑弹簧两张卡同步滑；收缩态左滑不像普通翻页（5 不淡出、6/7 不缩小）。三份日志（5 张卡）确认：

- **卡片跳动根因**：v1.0.218 用“事件时刻自己的渲染位移历史 ref + 客盾 local 误差”做绝对测量，再加 `v×lat` 预测。客盾 local 是系统按卡片当时的屏幕 transform 换算的，闭环仍然存在；日志 log1#70（page 5 收缩态向左拖 1.13s）`BG track` n=1..67 的显示位移 X 从 −11 一路放大到 −2454/+865，`page` 在 6.00/1.30/1.89/2.56 间跳，`err` 反复夹在 +96/−204（锚点 u0=0.68，正好是 local u=1/0，卡片离手指太远被系统夹取），最终 `trans=(-743,60) v=(-3000,73)`；log1#155 `D=(297,80)` 但 `v=(-362,28)` 反号。量化：按 2 帧延迟，只要 ref 比真实换算帧旧 1 帧，递推 `X_n=X_ref+e` 特征根就在单位圆外（仿真 300/1000pt/s 误差涨到 1600–4700pt），预测再把前导喂回几何，增长更快。客盾 local 作为位置反馈本身不可靠（帧不对齐 + 0/1 夹取）。
- **空白为何正常**：空白触摸走宿主 `LCOSPassThroughWindow` 的裸触摸，坐标就是屏幕坐标，开环 1:1、不依赖卡片几何；log2 的 23 次空白手势全部稳定（`trans=D`，无 `BG track`）。卡片触摸则落在客应用自己的 UIWindow（日志卡片触摸的 `Gate: hit bridged win=UIWindow level=0` 来自客进程，空白触摸走宿主 `LCOSPassThroughWindow`）：宿主 overlay（level 100）在客卡窗口下面，所以卡片只能靠客盾写 local 再反算，闭环由此产生。宿主 `LCOSEdgeWindow` 在 level Alert−1=1999 能在全屏应用上接右缘触摸，证明更高层级的宿主窗口可以盖过客卡窗口——把后台 overlay 临时提到 Alert−2=1998 就能让卡片触摸直接进宿主，与空白同路径。
- **最左端“同步滑动”**：`-applyDeckProgressFromFinger` 在 `rawPage<0` 只算 `deckOverscrollX=0.45×excess`，`-displayRectForIndex:` 越界时对包括抓卡在内的所有卡叠同一个量并跳过 `anchorLiftActive`；log3 page 0 右拖 `D=138/209/206/166/235/274`→`over=62/94/93/75/106/123`，两张可见卡位移完全相同，抓卡不跟手也没有相对拉伸。
- **收缩态左滑不对**：v1.0.218 折叠段（`compactness 1→2`）只改 x（6:13→0、7:70.18→13），`-cardRectForIndex:` 高度与 `renderCards` 的 alpha/标签 delta 仍按固定 `index−deckPos`；所以 5 不淡出、6/7 不缩到前一张大小。log1#40/#55 只看到 page 5→6.00 的少量位移。

## 2. 改动清单

- **`Core/LCOSCore+Window.m`、`Core/LCOSCore+Private.h`、`Background/LCOSShellController.m`**
  - 新增 `-[LCOSCore setBackgroundTouchCaptureActive:]`：后台展示时 `overlayWindow.windowLevel = UIWindowLevelAlert - 2`（1998，高于客卡窗口、低于 `LCOSEdgeWindow` 1999 与系统弹窗 2000），关闭时恢复 `UIWindowLevelNormal + 100`；日志 `BG touch capture active=1|0 level=… previous=…`。调用点：`presentBackground`（`isBackgroundVisible=YES`）、`onTaskPresented`、`finishHideBackground`、`applicationDidEnterBackground`、`dealloc`。
  - `LCOSPassThroughWindow.hitTest` 后台分支（`isBackgroundVisible`→返回 switcher）现在同时覆盖卡片区与空白区；更新注释。
  - 删除跨进程触摸桥 `Core/LCOSBackgroundTouchBridge.{h,m}`；`LCOSBackgroundGateHeartbeatBegin/End` 不再开/关桥文件；`LCOSGuestTouchShield` 改为纯吸收层（`hitTest` 返回自己，不再跟踪手指、不再写文件）；删除客盾里的 FNV hash/桥写逻辑。
- **`Background/LCOSBackgroundView.{h,m}`**
  - 删除整条桥输入：`motionTick` 的 `LCOSBackgroundTouchBridgeHostDrain`/batch、`ingestBridgeBatch:`、`commitBridgeDragForFrameWithLocalU:localV:eventTime:predict:`、`bridgeLocalDisplacementU:v:`、`lookupDragGeometryAtTime:outX:outY:`、`recordDragGeometryAtTime:`、`dragGeomTimes/X/Y`、`bridgePending*`、`touchFromBridge`、`anchorLocalU/V`、预测常量/状态、`BG track` 日志、卡片哈希表（`appHash`/`placementForHash`/`appHashForTask`/`LCOSBackgroundBridgeHashString`）与 `batchingInput`。
  - 统一输入为宿主原始触摸：`ingestTouchPhase:point:time:` 只收屏幕坐标；`trackFingerX/Y = point − touchOrigin` 直接 1:1；速度样本用相对屏幕位移+触摸时间戳（80–120ms 窗、±30ms 最小跨度、±3000）；点击用按下点 `placementAtPoint:`；卡片与空白都走同一套轴锁/拖动/落点。`BG touch begin source=host card=0|1`、`BG gesture end source=host trans=… samples=… v=… page=… over=… squeeze=… cancelled=…`、`BG tap … source=host`。
  - 左端弹簧：`displayRectForIndex:` 对抓卡保留 `anchorLiftActive`（`anchorStartRect+trackFingerX` 1:1，不再被 `deckOverscrollX` 分支覆盖），其余卡 `cardRectForIndex(p=0)+deckOverscrollX`（0.45×excess，上限 200pt）；空白起手（无抓卡）仍整排阻尼平移；松手 `leftOverscroll` 回 page 0，0.35s settle。
  - 收缩态折叠：`deckSlotXForDelta:compactness:` 在 `compactness>1` 用 `shifted = delta − (compactness−1)` 的收缩锚点（`compactSlotXForAnchoredDelta:`）；`cardRectForIndex:` 高度与 `renderCards` 的 alpha/z/标签 delta 也按 `d = index − deckPos − (compactness−1)`；`compactness=2` 时 5 号 d=−3（x=0、alpha 0、标签淡出）、6 号 d=−2（x=0、高 −20=旧 5 号大小、alpha 0.8）、7 号 d=−1（x=13、高 −10=旧 6 号大小、alpha 1）。
  - 折叠段抓卡不再直接 1:1：`displayRectForIndex:` 用 `LCOSRectLerp(lifted, foldLayout, compactness−1)` 从抬起位置连续混到折叠布局，`renderCards` 的抓卡 delta 同步从 `anchorStartDelta` 混到 `d`；到 `compactness=2` 完全按折叠槽位/尺寸/透明度。
  - 贴边再缩：`applyDeckProgressFromFinger` 在 `rawPage>maxU`（count≥3）算 `stackShrink=clamp(excess×0.45/60,0,1)`，`-stackShrunkenRect:` 以左缘、垂直中心缩最多 5%；`BG deck settle` 日志增 `squeeze=`；松手重置。
  - `settleDeckWithVelocity:` 目标规则保持：普通落点 0…maxPos−1（count=3 为 maxPos）、收缩 maxPos+1、折叠 ≥0.5 页或 v≤−300 落普通 4 槽、否则回弹收缩 5,6,7；惯性 T=0.30s、`|v|≥300` 对称至少 1 页；左端越界回 0。
  - 其它状态清理：`resetDragVisualState` 统一清 `deckDragging/anchorLiftActive/anchorStartRect/anchorStartDelta/deckOverscrollX/overscrollActive/stackShrink`；`batchingInput` 删除后 `requestRender`/`layoutSubviews`/`scheduleLabelRestore` 直接渲染。
- **`RELEASE_VERSION`=1.0.219；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.218 真机反馈并新增 v1.0.219 条目）。

## 3. 删除清单

- 删除文件：`Core/LCOSBackgroundTouchBridge.h`、`Core/LCOSBackgroundTouchBridge.m`。
- `Core/LCOSCore+Window.m`：删除 `#import "LCOSBackgroundTouchBridge.h"`、`LCOSBackgroundTouchBridgeHostBegin/End` 调用、`LCOSGuestBridgeHashString`/`LCOSGuestBridgeAppHash`、客盾 `trackedTouch`/`forwardTouches:phase:`/四个 touches 方法、`LCOSGuestShieldForWindow` 里对 `trackedTouch` 的判断。
- `Background/LCOSBackgroundView.m`：删除 `#import "LCOSBackgroundTouchBridge.h"`、预测 6 个常量、`kLCOSDragGeomHistorySize`、`overscrollActive` 之外的两端越界数值旧逻辑（左端上限改 200 保留）、`anchorWidth/anchorHeight/anchorLocalU/anchorLocalV/measuredFingerX/Y/lastMeasuredX/Y/Time/predictedExtraX/Y/lastBridgeCommitTime/dragGeomTimes/X/Y/bridgePendingMove/U/V/Time/touchFromBridge/trackLogCount/gestureTrackLogCount/sourceMismatchLogCount`、方法 `ingestBridgeBatch:`、`commitBridgeDragForFrameWithLocalU:localV:eventTime:predict:`、`bridgeLocalDisplacementU:v:`、`lookupDragGeometryAtTime:outX:outY:`、`recordDragGeometryAtTime:`、`clearDragGeometryHistory`、`placementForHash:`、`appHashForTask:`、`LCOSBackgroundBridgeHashString`、`performTapOnPlacement:atPoint:bridge:` 的 bridge 参数；`batchingInput` 属性与所有使用点。
- `Background/LCOSBackgroundView.h`：双输入/桥注释、`touchFromBridge` 说明删除，改为宿主原始触摸单一路径。
- **`docs/`**：`01-architecture.md` 触摸桥/源码地图、`02-mechanisms.md` 后台交互契约与机制、`03-lessons.md` 第 28/29 条与已否决 7–10、`05-history.md`、`INDEX.md` 同步。
- 未改：后台五层门禁（同/跨进程门禁、客盾吸收、触摸幕、冻结识别器、0.5s 心跳）、卡片静止槽位布局与视觉规格（普通 1–4、收缩 5,6,7、两张 6,7/8,9）、删卡 `reflowFromRect` 0.40s 补位、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序、惯性 T=0.30s 与 `|v|≥300` 规则；冷启动 `fullscreen corner confirm` 首次 mismatch、热启动 `main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG touch capture active=1 level=1998 previous=100 t=…`（后台展示）；`active=0 level=100 previous=1998`（退出后台）
- `BG touch begin source=host x=… y=… card=0|1 page=… t=…`（卡片触摸现在也应是 `source=host card=1`）
- `BG gesture lock axis=deck|card trans=… delay=… page=…`
- `BG gesture end source=host trans=(…) samples=… v=(…) page=… over=… squeeze=… cancelled=…`
- `BG overscroll begin over=… page=…` / `BG overscroll end page=…`（只在最左端 p=0 右拉时出现）
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… fold=… squeeze=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=…`
- `BG deck settle end pos=… compact=…`；保留 `BG card drag y=… v=… samples=… remove=…`、`BG tap … source=host`、`BG reflow end`、`BG remove card animated`；不再有 `BG track`、`BG bridge *`、`Gate: hit bridged`（后台卡片触摸时）。

## 5. 待真机验证

- 后台卡片与空白触摸都显示 `BG touch begin source=host card=1/0`，日志出现 `BG touch capture active=1 level=1998`，客进程不再有卡片 `Gate: hit bridged`；退出后台后出现 `BG touch capture active=0 level=100`。
- 横向/竖向慢拖、快拖、停住再松手：`BG gesture end trans` 与手指位移一致、无反向步、无页面来回跳；抓卡在普通态 1:1 跟手（中心误差 ≤2pt）；松手只吸附一次。
- 最左端抓卡右拉：抓卡 1:1 跟手、其余卡 0.45×excess（±2pt），两卡间距被拉开，松手 0.35s 回 page 0；空白起手拖动仍整排 0.45×阻尼。
- 收缩态左滑：5 号 alpha 0.8→0 且标签淡出；6 号 x 13→0、height 641→631（宽按比例）、alpha 1→0.8；7 号 x 70.18→13、height 651→641；三张叠在左侧后继续左拖整体再缩最多约 5%，松手 ≥0.5 页或左甩落普通 4 槽（count≥4 `targetPage=maxPos−1,toCompact=0`），否则回弹收缩 5,6,7。
- 回归：点卡回应用/点空白回桌面/上滑关闭/右缘回桌面/删卡补位/两卡 6,7 与 8,9/门禁/标签/圆角；设置页与关闭失败弹窗不被遮挡、退出后台后窗口层级恢复。
