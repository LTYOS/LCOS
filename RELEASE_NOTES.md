# LCOS v1.0.216

主题：**后台手势闭环根治——触摸桥改用“手指锚点误差”跟手（不再用实时 transform 反算客盾 local）；松手按 UIKit 惯性公式翻页（慢拖一张、快甩多张、左右对称）；收缩态最右继续左滑拉伸后回弹到普通槽位；收缩态 2 卡槽位改 6,7。**

## 1. 根因与需求

v1.0.215 真机反馈：上下滑动卡片仍上下跳、左右也一样不跟手；按速度快滑有问题（快右滑直接到最左、快左滑一张张滑）；弹簧拉伸期望与 iOS 后台一致（右端两张态 8,9 越界回弹正常；收缩态 5,6,7 最右继续左滑 5 号固定、其余拉伸后回弹普通 1,2,3,4）；收缩态 2 卡显示 5,7 要改 6,7；退出 7 号剩 2 张同样改 6,7。

- **上下/左右跳动、不跟手：桥坐标反算闭环（v1.0.214/215 两次“换 transform 来源”都未打断）**
  - `Background/LCOSBackgroundView.m -convertBridgePointU:...` 用 `placement.task.layer.position` + `transform.m11`（当前渲染几何）把客盾归一化 local 反算成屏幕点；该点经 `-ingestTouchPhase:` 算 `dx/dy = point - touchOrigin`，再由 `-applyActiveDragWithDX:dy:` 写 `dragOffsetY=dy` / `-applyDeckDragDX:` 写 `deckPos`，`-renderCards:` 又改 `task.layer.position`。客盾 local 是系统按转发时的客窗几何算出的（与宿主写回的实时 layer 不是同一时刻），于是“卡片自身位移”被计入下一次反算，形成正反馈。
  - 日志实证（563 条，5 任务）：16:51:55 竖拖一张卡（hash 2410730713）起连续 107 条 `BG bridge map` 全部 `inside=0`，`local y` 在 956/0 间跳、`screen y` 895→1046→-936→+948，录屏同段卡片上下出屏，4s 后 `trans=(69,-632) v=(522,-3000)` 被当上滑关闭；整份日志 176/216 `inside=0`，全部始于这次竖拖。横向右滑（槽位增益 229.2/233.72≈0.98）：16:51:44 `trans=(672,-10) v=3000`、16:51:52 `trans=(825,-31)`、16:52:04 `trans=(892,-25) samples=10`（0.13s 走 892pt，屏宽仅 440pt）→ settle `4→1.12→1`、`2→-0.82→0`，即“快右滑直接到最左”。普通态左滑焦点槽增益 0.34 → 误差按 1/(1−0.34)≈1.5 放大，卡片只走约一半手指距离（不跟手）。
  - v1.0.214 按事件时间戳挑 16 条渲染历史（40/73 inside=0）、v1.0.215 改用当前 layer（176/216 inside=0）都仍是“用移动中的实时卡片几何反算 local”，闭环未断；v1.0.215 文档“C 精确抵消”假设被真机推翻。弹簧/`cardSpringActive`/`rubberDeckPos` 不是跳动根因（只在松手/端点执行）。
- **快滑左右不对称**：`-applyDeckDragDX:` 无惯性预测（`deckPos=deckStart-dx/page`），`-settleDeckWithVelocity:` 仅 `v*0.12/page` 限 ±0.35 张；收缩态右滑还要先耗 80pt 展开 compactness，导致右滑一次跨 2–3 张、左滑每次一张。主人确认：慢拖跟手一张，快甩可翻多张，与 iOS 一致。
- **弹簧拉伸**：`-rubberDeckPos:` 只在 `applyDeckDragDX` 最后一个 `else` 分支；收缩态最右继续左滑走 `raw>maxPos` 分支，`deckPos=maxPos`、`compactness` 已 1，两量都不变 → 左划不动。普通态左端 `raw<0` 直接进橡皮筋，且竖拖闭环下橡皮筋并非问题根因。
- **收缩态 2 卡槽位**：`-deckSlotXForDelta:` `count==2` 的 `anchors[2]=0`（槽 5）、`anchors[3]=center`（槽 7）；桌面进入 2 卡和收缩态删槽 7 后剩 2 卡都是 `deckPos=1`（delta −1,0）→ 5,7。应用进入普通 2 卡 `deckPos=0` → 8,9。

## 2. 改动清单

- **`Background/LCOSBackgroundView.m`**
  - 删除桥绝对反算路径 `-convertBridgePointU:...`、`-hitPlacementForPoint:bridgePlacement:`、`-applyDeckDragDX:`、`-rubberDeckPos:`、`-applyActiveDragWithDX:dy:`、`cardRectForDelta:`、`aspectForTask:`；`-ingestBridgePhase:` 只按 hash 找来源卡片并把归一化 `u/v` 交给统一输入状态机，不再计算屏幕绝对点。
  - **锚点误差跟手**：新状态 `anchorIndex/anchorLocalU/anchorLocalV/anchorStartCenter`。起手记录来源卡片与客盾本地锚点 (u0,v0)；锁轴后每个桥事件按 `err=(local-anchor)*当前卡片宽/高` 计算手指在卡上的锚点偏差，卡片向偏差方向移动 `0.5×err`（单事件上限 40pt）。竖向 `-applyActiveDragWithFingerPoint:...` 累加 `dragOffsetY`；横向将“让抓住的卡片中心落到手指处”的目标中心 X 用二分反解为连续状态 `u`（见下），不再读 `task.layer.position/transform.m11`。宿主裸触摸仍用屏幕位移，走同一连续状态。
  - **连续状态 `u`**：新状态 普通态 `u=deckPos∈[0,maxPos]`，收缩态 `u=maxPos+compactness∈(maxPos,maxPos+1]`（`maxDeckU`）；`cardRectForIndex:deckPos:compactness:` 纯函数、`layoutCenterXForIndex:u:`、`uForIndex:centerX:` 二分、`applyDeckU:overscroll:`；`deckSlotXForDelta:compactness:` 拆出 compactness 参数。拖动中卡片 1:1 跟手，收缩态进入/退出也沿同一连续状态。
  - **松手惯性（iOS 式）**：`-settleDeckWithVelocity:samples:` 用 UIKit `UIScrollView` 默认 `decelerationRate=0.998/ms` 的滑行时间常数 `T=d/(1-d)/1000≈0.499s`：`targetFloat = u − v.x×T/page`（page=0.78×卡宽=233.72pt），`target=round(clamp(targetFloat,[0,maxPos]))`；`|v|≥300pt/s` 的甩动至少翻一张（方向对称），慢拖按最近页吸附。普通态左滑到最后一卡（`d>=maxPos` 且 `v.x<=0`）仍进收缩态；收缩态右甩至少退回一张；左/右端越界按端点规则回弹。
  - **弹簧拉伸独立状态**：新增 `deckOverscrollX/deckOverscrollTargetX`，视觉位移不混进 `deckPos`。普通态在 1–4 槽之间拖动无橡皮筋；左端（`u=0`，含两张态 8,9）继续右滑整排右拉、松手回 8,9；收缩态最右（`u=maxPos+1`）继续左滑时槽 5 卡片（delta −2）钉在 x=0，槽 6/7 向左拉伸（阻尼 0.45、上限 200pt），松手 `compactnessTarget=1→0、deckPos=maxPos`，回弹到普通态槽位（5 号卡固定成普通 1 号 x=0，6/7 回普通 2/3 号；最右端无下一张，4 号空）。滑块动画在 `motionTick` 的 settle 分支同时推进 `deckPos/compactness/deckOverscrollX`。
  - **两卡槽位**：`deckSlotXForDelta:compactness:` `count==2` 的 `anchors[2]=kLCOSCompactMiddleX(13)`（槽 6）；`anchors[3]=center`（槽 7/8）、`anchors[4]=center+229.2`（槽 9）；应用进入 2 卡仍 8,9，收缩态 2 卡/删槽 7 后剩 2 卡为 6,7。
  - **日志**：新增 `BG touch begin … anchor=(u,v) u=…`、`BG gesture lock … u=…`、`BG gesture end … anchorErr=(…,…) u=… over=…`、`BG deck settle … u=…->… coast=… over=… leftOver=… rightOver=…`；保留 `BG tap`、`BG card drag y/v/samples/remove`、`BG reflow end`、`BG remove card animated`、`BG bridge stale/unmapped`。
- **`RELEASE_VERSION`=1.0.216；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05，05-history 补 v1.0.215 真机失败结果与 v1.0.216 条目）。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 `convertBridgePointU:v:windowSize:hash:outScreen:outPlacement:`、`hitPlacementForPoint:bridgePlacement:`、`applyActiveDragWithDX:dy:`、`applyDeckDragDX:`、`rubberDeckPos:`、`cardRectForDelta:index:task:`、`aspectForTask:`、`kLCOSCompactTravel`、`deckSlotXForDelta:` 单参数版；删除 `layoutSubviews` 里“整批换算同一 transform”的过期注释、`convertBridgePointU` 上方“C 精确抵消”注释。
- 未改：后台五层门禁与 `LCOSBackgroundTouchBridge` 保序环协议、卡片视觉规格（除两卡槽位）、删卡 `reflowFromRect` 0.40s 补位、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序；竖拖取消的 `cardSpringActive` 0.45s 回弹保留。

## 4. 判据日志

- `BG touch begin source=bridge x=… y=… card=1 hash=… anchor=(u,v) u=… t=…`
- `BG gesture lock axis=deck|card trans=(…) delay=…ms u=… t=…`
- `BG gesture end source=bridge trans=(…) samples=… v=(…) anchorErr=(dx,dy) u=… over=… cancelled=0 t=…`（期望 `anchorErr` 收敛到 0 附近，`|trans|` 不超屏，v 与 trans 同向、无 892/±3000 假值）
- `BG deck settle pos=… -> … v=… samples=… count=… pose=… compact=… toCompact=… u=…->… coast=… over=… leftOver=… rightOver=…`（快甩 coast 按 0.499s×v/233.72 换算，目标页在 [0,maxPos] 或收缩态）
- `BG touch begin source=host …`、`BG card drag y=… v=… samples=… remove=…`、`BG tap x=… y=… card=… source=…`、`BG bridge stale/unmapped`、`BG reflow end`、`BG remove card animated`

## 5. 待真机验证

- 竖拖卡片慢拖、快拖、松手取消：卡片跟手不上下跳；`BG gesture end anchorErr` 收敛到 ≤0.05，无 local 夹 0/956 的持续大偏差；松手取消回位约 0.45s；上滑关闭阈值 `dy<-100 或 vy<-800` 不误触发。
- 横向普通态慢拖/慢滑：抓住的卡片 1:1 跟手，松手按最近页吸附（慢拖一张）；左右方向对称；无 `trans` 超屏或 `v=±3000` 假值。
- 快甩：左/右快速甩动按速度可翻多张（0.499s×v/page），速度越快翻得越多，但不超过 0..maxPos/收缩态；`BG deck settle` 的 `coast` 与目标页和录屏逐帧一致；不再出现“快右滑直接最左、快左滑一张张”。
- 收缩态：普通态左滑到最后一卡仍进 5,6,7；收缩态右滑退出普通；收缩态最右再左滑：槽 5 卡片 x=0 固定，6/7 向左拉伸，松手回弹到普通槽位（5→普通 1 号、6/7→普通 2/3 号）；左端两张态 8,9 继续右滑拉伸回 8,9；普通态 1–4 槽拖动无橡皮筋。
- 两卡：桌面进入 2 卡与收缩态删槽 7 后剩 2 卡显示 6,7（左卡 x=13 露 13pt）；应用进入 2 卡仍 8,9；1 卡居中。
- 不回归：点卡回应用/点空白退场/上滑关闭/右缘回桌面/删卡 0.40s 补位/圆角/标签/进场/门禁五层。
