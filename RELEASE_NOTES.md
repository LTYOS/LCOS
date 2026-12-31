# LCOS v1.0.217

主题：**后台手势按帧批处理＋帧级 PD 跟踪器（不再逐条积分/逐条手指采样）；横向改均匀 page 坐标＋整排 1:1 平移（删除槽位反解）；越界槽 5 固定与松手回普通 4 槽修正；惯性 T=0.30s。**

## 1. 根因

v1.0.216 真机反馈：竖拖卡片上下跳；横向不跟手且左右跳；普通态慢拖抓卡不跟手、左右手感不一致；快右滑仍到最左、快左滑一张张；收缩态最右继续左滑槽 5 会移动、6/7 拉伸，松手回收缩态而非普通态；左端 8,9 正常；普通 1–4 槽拖动会弹。全量阅读后台相关源码（`Background/LCOSBackgroundView.{h,m}`、`LCOSShellController.{h,m}`/`+Edge`/`+Private`、`Core/LCOSBackgroundTouchBridge.{h,m}`、`Core/LCOSCore+Window.m` 客盾/门禁、`Core/LCOSCore+Edge.m` 窗口层级）后确认：

- **横向不跟手/左右不一致/普通槽位弹**：[LCOSBackgroundView.m] `applyActiveDragWithFingerPoint:` → `applyDeckDragDesiredCenterX:` → `uForIndex:centerX:` 用抓住卡片中心反解非均匀槽位状态；count=6、deckPos=3 时抓 idx1/idx2/焦点/idx4 一页分别只需 0/28.3/82.3/231.5pt（向右 28.3/82.3/231.5/544.8pt），且 `delta<=-2` 钉住会直接跳状态并进入越界。日志 #278 左拖 123pt 跨 3 页并 `over=-4`；#274 左拖 152pt 只 0.61 页；普通态起手越界 #278/#483/#513/#520 `over=-4/-7/-14/-33`。
- **快甩不对称/快右到最左**：一帧 drain 的桥记录逐条进状态机，逐条更新 `dragOffsetY/deckPos` 并逐条用 `fingerPointForBridgeLocalU`（实时卡片中心+local）记速度样本；同帧后续记录既对同一份旧 local 重复积分，又把控制器自身位移算进手指位置。日志 23 次横向手势中 6 次 `v.x` 与 `trans.x` 反号（#364/#371/#380/#401/#464/#356），3 次 `|trans.x|` 超出屏幕（#266 326、#469 281、#314 206），`coast` 出现 6.14/5.99/3.93/3.48 页；惯性 T=0.499s 放大误速度且规则左右不对称。
- **竖拖上下跳**：竖向 `dragOffsetY += clamp(0.5×errY, ±40)` 是逐条记录、无阻尼积分器；一帧多条记录对同一份 old local 各积一次，加上客侧几何相对宿主渲染的帧级延迟，过冲后反向。模拟：k=0–2 收敛，k=3 在 −100…−300 振荡，k=5 在 −20…−380；日志竖拖时长 3.32s/1.84s/1.46s（正常关闭 0.34s），#258 `trans=(32,-64)` 但 `v=(187,+2205)`、#345 `trans=(-2,+49)` 却 `v=(0,-951)`。`cardSpringActive` 只在松手后执行，不是竖拖跳主因。
- **槽 5 会移动**：`deckOverscrollOffsetForDelta:` 固定条件 `delta <= -2.5`，但收缩态槽 5 卡片 `delta=-2.0`，不命中；#281/#359/#484/#514/#521 的 `over=-4/-17/-7/-14/-33` 槽 5 跟着动。
- **松手回收缩态**：`settleDeckWithVelocity:` 右端收缩越界分支目标 `targetDeck=maxPos`；count≥4 时 `deckPos=maxPos` 只有 3 张卡在槽 1,2,3（槽 4 空）；主人确认应回普通 4 槽填满。
- **弹簧/回弹审计**：后台只有手势控制器、`cardSpringActive`（松手 0.45s）、`closingActive`（上滑 0.22s）、`settleActive`（旧 13×dt 指数逼近）、删卡 reflow 写这些状态；Shell 进退场/激活只在进场/退场写 layer，不在拖动中介入。橡皮筋阻尼 0.45 本身无问题，问题是普通槽位被反解推进越界、槽 5 条件写错、回弹目标写错、旧 settle 不是时间轴弹簧。

## 2. 改动清单

- **`Background/LCOSBackgroundView.h/.m`**
  - **按帧批处理**：`motionTick` 先把 drain 记录收进数组再由 `-ingestBridgeBatch:` 处理；批内所有 Moved 只用同一份帧初几何算门限/锁轴，只存最后一条 local；帧尾或 Ended 只调一次 `-commitBridgeDragForFrameWithLocalU:localV:`，帧尾统一 `renderCards`。速度只用每帧跟踪器样本（80–120ms 窗），不再用“卡片中心+local”逐条采样。
  - **帧级 PD 跟踪器**：`trackFingerX/Y` 以 `err=(local−anchor)×当前卡片宽/高` 为传感器，每帧一次 `step=clamp(0.4×err+0.3×(err−lastErr), ±30pt)`（0.5pt 死区；对帧级几何延迟 0–3 帧仿真稳定）。竖向 `dragOffsetY=trackFingerY`；横向 `page=clamp(pageStart−trackFingerX/233.72, 0, maxU)`。越界段（`deckOverscrollX≠0` 或 page 越界）改用“当前卡片实际位移+锚点误差”直接估手指，避免橡皮筋下继续追平锚点造成假积分。
  - **横向 page 均匀 + 整排 1:1 平移**：删除 `-uForIndex:centerX:`、`-applyDeckDragDesiredCenterX:`、`-applyActiveDragWithFingerPoint:...`；`-lockAxisWithDX:` 横向锁轴时把每张卡当前静止 rect 存入 `dragBaseRect`；`-applyHorizontalPageFromTrackedFinger` 里 `page=clamp(touchStartU−trackFingerX/233.72,0,maxU)` 均匀推进，拖动期间 `displayRectForIndex:` 返回 `dragBaseRect+dragTranslationX`（`dragTranslationX=trackFingerX`），抓到的卡中心=起手中心+trackFingerX，与槽位间距/抓到哪张卡无关；越界端 `dragTranslationX=boundaryFingerX` + `dragOverX=0.45×excess` 连续接上，右端收缩态 `dragFixedIndex=maxPos−2` 的槽 5 卡不叠 `dragOverX`；普通 1–4 槽内 `deckOverscrollX=0`。
  - **越界与槽 5**：越界视觉改由 `dragOverX` 施加（`displayRectForIndex:` 对 `index != dragFixedIndex` 的卡叠加），`deckOverscrollX` 只作越界逻辑/日志量；右端收缩态起手 `dragFixedIndex=maxPos−2`（槽 5，index 对应 delta=-2）固定不叠，槽 6/7 叠 0.45×越界位移；删除旧 `deckOverscrollOffsetForDelta:`（不再按 delta 阈值判断）。左端 8,9 回弹不变。
  - **松手目标与过渡**：`settleDeckWithVelocity:` 改 `pageStart/page/targetFloat/targetPage/toCompact/v/over` 日志；T=0.30s，`|v|≥300` 左右对称至少翻 1 页；普通页（count≥4 为 0…maxPos−1、count=3 为 0…maxPos）与收缩端点（maxU）；右端收缩越界松手 targetPage=(count≥4 ? maxPos−1 : maxPos)、toCompact=0（普通 4 槽填满）；左端越界回 0；收缩态右滑慢拖过半页（或快甩）才离开收缩，小抖动回弹。新增 `LCOSCardPlacement.dragSettleFromRect/Alpha` 与 `deckSettleActive`：释放瞬间快照每张卡 rect/alpha，0.35s `LCOSEaseOutCubic` 混合到目标槽位，替换旧 `settleActive` 指数逼近；收尾记录 `BG deck settle end`。
  - **清理状态**：删除 `settleActive/deckTargetPos/compactnessTarget/deckStartPos/compactnessStart/deckOverscrollTargetX`、旧 `ingestBridgePhase:`、旧跟踪/反解方法；`resetInteractionState/prepareForTaskActivation/removeTaskFromCards/exit/fade/Began` 清 `deckSettleActive/dragVisualActive/dragBaseRectValid/dragSettleFromRectValid`；`logCardGeometryIfNeeded` 跳过松手过渡；`lockAxisWithDX` 初始化跟踪器。
  - 日志：`BG touch begin … page=`、`BG gesture lock … page=`、`BG gesture end … trans samples v anchorErr page over`、`BG deck settle … targetCompact toCompact`、`BG deck settle end`、`BG card drag`。
- **`RELEASE_VERSION`=1.0.217；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.216 真机失败结果并新增 v1.0.217 条目）。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 `uForIndex:centerX:`、`applyDeckDragDesiredCenterX:`、`applyActiveDragWithFingerPoint:localU:localV:bridge:`、`ingestBridgePhase:hash:u:v:time:windowSize:`、`settleActive`/`deckTargetPos`/`compactnessTarget`/`deckStartPos`/`compactnessStart`/`deckOverscrollTargetX` 全部读写与 motionTick 的 13×dt 指数吸附块；删除旧 `BG deck settle … u=…->…`/`BG bridge map` 风格日志；删除 `trackerActive` 只写不读状态；更新头文件与注释。
- **`docs/`**：`02-mechanisms.md` 后台交互段、`03-lessons.md` 第 28/29 条按新机制改写；`01-architecture.md` 触摸桥/后台描述同步；03 超 12KB 的压缩留待下一版继续。
- 未改：后台五层门禁、`LCOSBackgroundTouchBridge` 保序环协议、卡片静止槽位布局与视觉规格（含两卡 6,7）、删卡 `reflowFromRect` 0.40s 补位、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序；冷启动 `fullscreen corner confirm`、`main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG touch begin source=bridge … anchor=(u,v) page=…`；`BG gesture lock … page=…`
- `BG gesture end source=bridge trans=(fingerX,fingerY) samples=… v=(…) anchorErr=(dx,dy) page=… over=…`（期望 trans 与手指位移一致、|trans| 不超屏、v 与 trans 同向；anchorErr 收敛）
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=…`（右端收缩越界：targetPage=maxPos−1、toCompact=0.00、rightOver=1；普通页 leftOver=rightOver=0）
- `BG deck settle end pos=… compact=…`（过渡 0.35s 完成）
- 保留 `BG card drag y=… v=… samples=… remove=…`、`BG tap`、`BG reflow end`、`BG remove card animated`、`BG bridge stale/unmapped`

## 5. 待真机验证

- 竖拖慢拖/快拖/松手取消：卡片 y 单调跟手不上下跳；`BG gesture end` anchorErr 收敛、v/trans 同向；上滑关闭阈值正常、下拉不误关；取消回位 0.45s。
- 横向慢拖（约 200pt/s、120pt）：page 变化 0.51±0.05 页，抓 idx1/2/3/4 一致；抓卡中心=手指位移（稳态 ≤20pt），无反向跳、无 v/trans 反号与超屏 trans。
- 快甩：同速度左右对称（T=0.30：1000pt/s≈1.3 页、2000≈2.6 页），不再“快右到最左、快左一张张”。
- 收缩态最右继续左滑：槽 5 卡 x=0±1pt 固定，6/7 向左拉伸；松手目标 `targetPage=maxPos−1`（count≥4），四张卡在槽 1,2,3,4（x=0/26/106/335.2），`toCompact=0.00`；左端 8,9 右滑回 8,9；普通 1–4 槽拖动无橡皮筋。
- 两卡收缩（桌面进入/删槽 7 剩 2 张）6,7、应用入 2 卡 8,9；点卡/点空白/上滑关闭/右缘回桌面/删卡 0.40s 补位/圆角/标签/进场/门禁不回归。
