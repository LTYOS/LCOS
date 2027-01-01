# LCOS v1.0.220

主题：**后台门禁关闭任务视图层树 `allowsHitTesting`（托管场景 CALayerHost 不再截走卡片触摸，卡片/空白都走宿主原始触摸）；左端弹簧按锚点卡 1:1 + 其余卡 0.45×阻尼；收缩态左滑终点全部叠到槽 5（5 淡出、6/7 同槽同位旧 5 号大小）；拖动改为显示链接每帧渲染一次。**

## 1. 根因

v1.0.219 真机反馈：后台页卡片上下左右滑动没有反应、空白背景滑动正常；最左端弹簧两张卡仍同步拉伸；最右端收缩左滑 6 盖住 5 后 7 没盖到槽 5（视觉仍是两张卡）；滑动掉帧。结合日志、LiveContainer `MultitaskSupport` 与 `ref/LC-SS-widget-export` 源码确认：

- **卡片滑动无反应**：v1.0.219 把宿主 overlay 提到 `UIWindowLevelAlert−2=1998`（日志有 `BG touch capture active=1 level=1998`、`LCOSPassThroughWindow:1998`），但日志里 37 次卡片区触摸仍在客进程触发 `Gate: hit bridged win=UIWindow level=0`（pid 50724/50723/50712），宿主只收到空白区触摸（20 多次 `BG touch begin source=host … card=0`，`y=820–895`）。原因不在窗口层级：LiveContainer 用 `_UISceneHostingController` 托管客场景（`AppSceneViewController.m:158-166`，`contentView = hostingController.sceneViewController.view`），客场景的 `CALayerHost` 在 **Core Animation 命中层**就能拿到触摸，即使宿主已关窗口/容器/手势识别器/盖了触摸幕。`ref/LC-SS-widget-export/LCOrbit/Core/LCOrbitTaskSwitcher.m:123-131` 的 `LCOrbitTaskPlacement -suppressLayerInput` 就是对此：`A hosted scene can receive touches at its Core Animation context even when the enclosing UIKit view has userInteractionEnabled=NO.` 它给 `view.layer` 和所有 `CALayerHost` 子层设 `allowsHitTesting=NO`，随后 `OverviewWindow`（Normal+80）就能接住全部卡片手势。LCOS v1.0.219 从没关过层命中，又把客盾改成纯吸收层，所以卡片触摸被客盾吞掉，所有方向无反应。
- **最左端弹簧同步**：卡片触摸被吞后唯一能触发弹簧的是空白区拖动；空白起手横向拖动 `anchorLiftActive=NO`，`displayRectForIndex:` 给所有卡叠同一个 `deckOverscrollX=0.45×excess`（日志 page 0 空白 `trans=(256,14) over=115`），两张卡位移相同。需要给左端弹簧单独选锚点卡：抓卡就是该卡，空白起手取按压点横向覆盖/最近的可见卡。
- **收缩折叠 7 没盖槽 5**：v1.0.219 `compactness 1→2` 用 `d=index−deckPos−(compactness−1)` 的收缩槽位表，终点 5 x=0/高−20/alpha0、6 x=0/高−20/alpha0.8、**7 x=13/高−10/alpha1**，所以 7 停在槽 6（13pt 露出），视觉是两张卡。主人要 7 也到槽 5/x=0 并同样缩到旧 5 号大小（高−20），三张同槽同位、5 淡出后只露最上层 7。
- **掉帧**：v1.0.219 `touchesMoved` 每次事件直接 `requestRender` → `renderCards`（立即写全部卡片 layer/标签/alpha/z），触摸频率与显示帧不对齐时一帧多次渲染；`motionTick` 开头还把 `needsRender` 清零，直接置脏标记会被吞。另 overlay 提 1998 增加全屏高等级透明窗口合成。

## 2. 改动清单

- **`Background/LCOSBackgroundView.{h,m}`**
  - **层命中门禁（核心）**：`refreshWindowBlockingForTasks:` 在窗口/容器/手势识别器之后增加第四道门：用 `NSSelectorFromString(@"allowsHitTesting")` / `setAllowsHitTesting:`（`respondsToSelector` 保护）递归遍历每个 task 的 `task.layer` 整棵子树，首次出现的层记入 `blockedLayers/blockedLayerValues`（`NSHashTable` 对象指针去重）并设 `NO`；每 0.12 秒巡检重复执行，新任务/新挂出的远程子层也会被关掉；新增时日志 `BG layer hit disabled=+N total=M classes=[…]`。`restoreBlockedWindows` 逐个恢复记录的 `allowsHitTesting` 原值并清空，日志 `BG layer hit restored layers=N`。任务视图自身 `task.userInteractionEnabled=NO`、窗口/容器/识别器/触摸幕/客盾吸收层全部保留。
  - **左端弹簧锚点**：`lockAxisWithDX` 横向锁轴时确定 `springAnchorIndex/Valid`：抓卡拖动取抓到那张；空白起手用 page 0 槽位在屏幕内可见的卡，按按压点 `x` 落在可见段内/最近选取（重叠区按可见段中心距离选）。`displayRectForIndex:`：抓卡仍 `anchorStartRect+trackFingerX` 1:1；空白起手越界（`deckOverscrollX>0`）时锚点卡 = `cardRectForIndex(deckPos=0)+trackFingerX−touchStartU×pageDistance` 1:1，其余卡 = `cardRectForIndex(deckPos=0)+deckOverscrollX`（0.45×excess，≤200pt）；松手回 page 0，0.35s settle。`BG overscroll begin` 日志增 `anchor=…`。
  - **折叠终点叠槽 5**：`-cardRectForIndex:deckPos:compactness:` 在 count≥3 且 `compactness>1` 时以 `t=compactness−1` 把每张卡从当前收缩槽位（5 x0/高−20、6 x13/高−10、7 x70.18/高0）连续插值到“槽 5、旧 5 号大小”（x=0、高−20，宽度等比）；`-deckSlotXForDelta:compactness:` 去掉旧 shifted-delta 折叠分支（`compactness` 夹到 1）。`renderCards` 仍按 `delta−=compactness−1` 计算 alpha/标签（终点 5 alpha0 且标签淡出、6 alpha0.8、7 alpha1；z 7>6>5），折叠终点三张同槽同位只露 7。抓卡进入折叠段仍从起手抬起 rect 按 `compactness−1` 连续混到折叠布局；`stackShrink`（继续左拖整叠最多再缩 5%）保留。松手规则不变。
  - **渲染节流**：`touchesMoved` 不再 `requestRender`，只置 `self.needsRender=YES`；`motionTick` 改为开头先保存 `BOOL needsRender = self.needsRender; self.needsRender = NO;` 再处理各动画，帧尾统一 `renderCards` 一次。`touchesBegan/Ended/Cancelled` 与 settle/回弹仍按原路径渲染。
  - 注释同步：头文件、`ingestTouchPhase`、`displayRectForIndex`、`renderCards`、`BG overscroll begin` 更新到 v1.0.220。
- **`Core/LCOSCore+Window.m`、`Core/LCOSCore+Private.h`、`Background/LCOSShellController.m`**
  - 删除 v1.0.219 的 `-setBackgroundTouchCaptureActive:` 及 5 处调用（present/onTaskPresented/finishHideBackground/applicationDidEnterBackground/dealloc）；`LCOSPassThroughWindow` 保持 `Normal+100`；`hitTest` 后台返回 switcher 的注释/逻辑更新为“层命中门禁关闭后整页触摸归 switcher”。客盾吸收层与心跳保留。
- **`RELEASE_VERSION`=1.0.220；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.219 真机反馈并新增 v1.0.220 条目）。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 v1.0.219 折叠的 shifted-delta `deckSlotXForDelta` 分支、旧 `springAnchorStartRect` 预留字段、`setBackgroundTouchCaptureActive` 相关注释；`touchesMoved` 的直接 `requestRender` 改为脏标记。
- `Core/LCOSCore+Window.m`、`Core/LCOSCore+Private.h`：删除 `-setBackgroundTouchCaptureActive:` 方法/声明、`BG touch capture active=…` 日志与 1998 窗口层级注释；`Background/LCOSShellController.m`：删除 5 处 `setBackgroundTouchCaptureActive:` 调用。
- **`docs/`**：`01-architecture.md` 后台触摸捕获/门禁段、`02-mechanisms.md` 后台交互契约与机制段、`03-lessons.md` 第 28/29 条与已否决、`05-history.md`、`INDEX.md` 同步为 v1.0.220（写明 v1.0.219 窗口层级方案被证伪、LCOrbit `allowsHitTesting` 参考结论）。
- 未改：后台五层门禁中的窗口/容器/识别器/客盾吸收层、`LCOSBackgroundTouchBridge.{h,m}` 保持删除、卡片静止槽位布局（普通 1–4、收缩 5,6,7、两张 6,7/8,9）、删卡 `reflowFromRect` 0.40s 补位、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序、惯性 T=0.30s 与 `|v|≥300` 规则；冷启动 `fullscreen corner confirm` 首次 mismatch、热启动 `main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG layer hit disabled=+N total=M classes=[CALayerHost …]`（后台门禁首次/新增层命中关闭）；`BG layer hit restored layers=N`（退出后台恢复）
- `BG touch begin source=host x=… y=… card=0|1 page=… t=…`（卡片区应为 `card=1`；空白 `card=0`）
- `BG gesture lock axis=deck|card trans=… delay=… page=…`
- `BG gesture end source=host trans=(…) samples=… v=(…) page=… over=… squeeze=… cancelled=…`
- `BG overscroll begin over=… page=… anchor=…` / `BG overscroll end page=…`
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… fold=… squeeze=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=…`
- `BG deck settle end pos=… compact=…`；保留 `BG card drag y=…`、`BG tap … source=host`、`BG reflow end`、`BG remove card animated`；无 `BG track`、无 `BG bridge *`、无 `BG touch capture`。

## 5. 待真机验证

- 卡片恢复：后台展示后触摸卡片出现 `BG touch begin source=host … card=1`，客进程不再出现卡片 `Gate: hit bridged`；卡片横/竖慢拖、快拖、点卡回应用、卡片上滑关闭都响应。
- 跟手/不跳：卡片拖动 `trans` 与手指位移一致、`page` 单调不往返；无惊跳/无回弹异常；`BG layer hit disabled` 首次列出层类名（预期含 `CALayerHost`），退出后台出现 `BG layer hit restored`，应用内触摸恢复。
- 左端弹簧：抓卡右拉，抓卡 1:1 跟手、另一张卡 0.45×excess；空白起手右拉，按压点覆盖/最近的可见卡 1:1、其余卡 0.45×excess（`anchor=` 可在 `BG overscroll begin` 核对），松手 0.35s 回 page 0；两张卡不再同步平移。
- 折叠：收缩态左拖，5 alpha 0.8→0 且标签淡出；6 x13→0、高 −10→−20；7 x70.18→0、高 0→−20；终点三张同槽同尺寸、只露 7；继续左拖整叠再缩最多 5%；过半页/左甩落普通 4 槽（count≥4 `targetPage=maxPos−1,toCompact=0`），否则回弹收缩 5,6,7。
- 流畅度：一次拖动期间 `renderCards` 次数≈显示帧数，无同帧多次渲染；空白与卡片拖动都顺滑不掉帧。
- 回归：点空白/右缘回桌面/删卡补位/两卡 6,7 与 8,9/门禁/圆角/设置与关闭失败弹窗；退出后台卡片缩回全屏后应用内按钮可点。
