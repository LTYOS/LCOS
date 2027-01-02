# LCOS v1.0.221

主题：**修复桌面进后台闪卡（进场起点先于任何渲染）；删除单卡 1:1 抬升，普通/收缩/折叠拖动全部只走连续槽位布局；弹簧拉伸只在最左/最右端越界触发并按橡皮筋+临界阻尼弹簧重写；左端两卡左滑不再同步。**

## 1. 根因

v1.0.220 真机反馈：卡片滑动已正常，但桌面滑入后台时卡片先闪现在屏幕上再回到左边滑入（有时多张卡闪现）；左右弹簧拉伸影响正常滑动；收缩态回普通态 7 号单独向右拉伸；折叠左滑时 7 号先滑出左边屏幕再盖到 5 号；最左端两张态右滑回弹生硬、左滑两卡同步；整体不流畅。结合源码、v1.0.220 运行日志与两份录屏（视频1 iOS 参考、视频2 LCOS）确认：

- **进场闪卡**：`LCOSShellController -presentBackground` 依次调用 `setLiveTaskViews:`（末尾 `renderCards` 把卡片画在终点槽位）、`layoutIfNeeded`（`layoutSubviews` 再 `renderCards`）、`setTransitionProgress:1`（`renderCards`）、`animateDeckEntryFromLeft`。而 `animateDeckEntryFromLeft` 先 `[self renderCards]`（再次画终点槽位），再循环 `prepareSlideInForPlacement` 只改 `placement.entryStartCenter/entryStartTime` 等属性、**之后不再渲染**，就 `startMotion`。渲染服务器最后收到的仍是终点槽位几何，屏幕先显示至少一帧“终点卡片/多张卡”，下一显示帧 `motionTick` 才把卡片移到 `finalCenter−(0.55W+80|delta|)` 的左侧起点再滑入。`animateEntryForTask:` 也有同类顺序问题。
- **弹簧拉伸影响正常滑动 / 收缩→普通 7 号单独右拉 / 折叠 7 号先出屏 / 左端两卡左滑同步**：全部来自 `LCOSBackgroundView` 的 `anchorLiftActive` 单卡 1:1 抬升。横向拖动只要按在卡片上，`lockAxisWithDX` 就设 `anchorLiftActive=YES`，`displayRectForIndex:` 给抓卡 `anchorStartRect+trackFingerX`（尺寸不变），其他卡仍按 `cardRectForIndex` 槽位布局走。量化：收缩→普通时 7 号布局只从 x=70.18→106（+35.8pt），抓卡 1:1 却可向右 +233.72pt，松手再落回（单独右拉）；折叠段抓卡混 `LCOSRectLerp(lifted, layout, t)`，`lifted.x=70.18+D`、`t=−D/233.72`，D≈−151pt 时 x≈−12.4pt（滑出左缘），高度为 `651−20t²`（前半段几乎不缩），到 t=1 才回 0 盖住 5 号；最左两张态左滑抓卡 0 按手指 1:1 左移 −233pt，与卡 1 的布局位移 −229.2pt 几乎相同（同步滑动）；普通翻页抓卡与邻卡相对位移即被感知为弹簧拉伸。
- **回弹生硬**：左端越界 `over=clamp(excess×0.45, 0, 200)` 线性到上限硬截断；所有松手（含弹簧回弹）统一 `0.35s` `LCOSEaseOutCubic`，起始速度为平均的 3×，松手瞬间猛回、末端硬停；右端 `stackShrink=clamp(excess×0.45/60,0,1)` 线性且超出 133pt 就顶到 5% 上限。日志左端 `over=46`（trans 102）、`over=93`（trans 206）；折叠 `fold=1.00 squeeze=0.20`。
- **已确认保持**：v1.0.220 层命中门禁工作正常（日志 `BG layer hit disabled=+364 … classes=[CALayer CALayerHost _UILabelLayer _UIMultiLayer]`，退出 `restored layers=364`；49 次触摸全为宿主 `source=host`，卡片 `card=1`；客进程卡片 `UIWindow` 的 `Gate: hit bridged` 为 0，50 条 `Gate: hit` 仅宿主 `UITextEffectsWindow level=10` 空白触摸）。本版保留该路径，无桥。

## 2. 改动清单

- **`Background/LCOSBackgroundView.m`**
  - **进场**：`setLiveTaskViews:` 在末尾 `[self renderCards]` 之前统一准备进场状态：桌面进入对所有 placement 调 `prepareSlideInForPlacement:index:atTime:0`（`entryActive=YES`、`entryStartTime=0` 暂停在起点）；应用进入给非 `entryTask` 的卡同样准备 pending 起点（entryTask 沿用 `task.center/scale/alpha` 起点）。这样 `setLiveTaskViews`、`refreshCardBadges`、`layoutSubviews`、`setTransitionProgress:` 的渲染全部按 progress=0 画在左侧起点。`animateDeckEntryFromLeft` 删除开头 `[self renderCards]`，只补齐未准备卡、把所有 `entryActive` 的 `entryStartTime=now`，渲染一次起点帧，再 `startMotion`；新增日志 `BG entry start count=… focusShift=… duration=… t=…`。`animateEntryForTask:` 改为不覆盖已 pending 起点，统一起播后渲染起点帧。
  - **删除单卡抬升**：删除 `anchorLiftActive/anchorStartRect/anchorStartDelta/anchorIndex/anchorIndexValid` 属性及全部写入/读取（`touchBegan`、`lockAxisWithDX`、`displayRectForIndex:`、`renderCards`、`resetDragVisualState`、`beginDeckSettleToPage`、取消/点按/结束清理）。`displayRectForIndex:` 拖动时（`deckDragging`）只保留：左端越界锚点卡分支 → 统一 `cardRectForIndex:deckPos:compactness:` 槽位布局 → 越界非锚卡叠 `deckOverscrollX` → 折叠段 `stackShrunkenRect:`。`renderCards` 的折叠 delta 计算不再冻结抓卡起手 delta。`activeTouchCard` 保留用于点按、竖向拖卡和左端弹簧锚点选择。
  - **弹簧重写**：`applyDeckProgressFromFinger` 左端 `over = 160×(1−1/(1+excess/355.56))`（小位移斜率≈0.45，平滑趋近 160pt；`kLCOSOverscrollLimit=160`）；右端 `stackShrink = 0.05×(1−exp(−excess/80))`（平滑趋近 5%，去掉 60pt 线性满格）；只在 `rawPage<0` / `rawPage>maxU` 触发。左端锚点卡仍按 `trackFingerX−touchStartU×pageDistance` 1:1、其余卡叠 `deckOverscrollX`；锚点选择在 `lockAxisWithDX`：抓卡且该卡在 page 0 槽位可见则用该卡，否则按按压点从 page 0 可见卡中取覆盖/可见段中心最近者。
  - **回弹**：`beginDeckSettleToPage:compactness:spring:` 增加 `spring` 与 `deckSettleSpringActive`；`settleDeckWithVelocity:` 在左端越界回 page 0、折叠未过半页/未左甩回收缩、收缩态（含折叠/挤压）回收缩落点时传 `spring=YES`；`LCOSSpringEase(t)=1−(1+8.5t)e^(−8.5t)`、时长 `kLCOSSpringSettleDuration=0.50s`；`renderCards` 的 rect/alpha 混合按 `deckSettleSpringActive` 选弹簧或 `LCOSEaseOutCubic`（普通换页仍 0.35s）；settle 日志新增 `spring=0|1`；所有 `deckSettleActive=NO` 清理点同时清 `deckSettleSpringActive`。
  - 注释同步：头文件、`displayRectForIndex:`、`lockAxisWithDX`、`applyDeckProgressFromFinger`、`beginDeckSettleToPage`、`renderCards` 更新到 v1.0.221。
- **`RELEASE_VERSION`=1.0.221；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.220 真机结果并新增 v1.0.221 条目）。
- 未改：`Core/LCOSCore+Window.m` 门禁/客盾、`Core/LCOSVirtualWindowCoordinator.m`、`Background/LCOSShellController.m`、层命中门禁与窗口/容器/识别器/触摸幕、`LCOSBackgroundTouchBridge.{h,m}` 保持删除、普通/收缩/两张静止槽位、松手阈值/惯性 T=0.30s/`|v|≥300`、删卡 reflow 0.40s。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除单卡抬升属性 `anchorLiftActive/anchorStartRect/anchorStartDelta/anchorIndex/anchorIndexValid` 及全部引用（touchBegan 捕获、lockAxis `canLift/anchorRect`、displayRect lifted 与 `LCOSRectLerp(lifted, layout, t)` 折叠混合、renderCards 抓卡 delta 冻结/混合、reset/settle 清理）；`animateDeckEntryFromLeft` 开头 `[self renderCards]`（终点槽位预渲染）；`applyDeckProgressFromFinger` 的线性 `0.45×excess`/`clamp(...×0.45/60)` 旧公式；`kLCOSStackShrinkFullDistance` 常量（替换为 `kLCOSStackShrinkSoftness`）；旧 `0.35s easeOut` 统一回弹。
- `Background/LCOSBackgroundView.h`：删除“抓到的卡普通/收缩段 1:1”注释描述，改写为 v1.0.221 布局+端点弹簧+进场 pending 契约。
- **`docs/`**：01-architecture 后台触摸/Background 段、02-mechanisms 后台交互契约与机制段、03-lessons 第 28/29 条、05-history、INDEX 同步为 v1.0.221（写明 v1.0.220 真机结果、进场闪卡根因、单卡抬升删除、弹簧重写与回弹曲线）。
- 未改：层命中门禁、客盾、`LCOSBackgroundTouchBridge` 保持删除、普通 1–4/收缩 5,6,7/两张 6,7、8,9 静止槽位、折叠终点叠槽 5 几何、`stackShrink` 围绕左缘/垂直中心缩、松手阈值（折叠 ≥0.5 页/左甩落普通 4 槽）、惯性 T=0.30s/`|v|≥300`、删卡 reflow 0.40s、Shell 进退场/边缘手势、启动/圆角/图标跟飞/导航条/桌面层序；冷启动 `fullscreen corner confirm` 首次 mismatch、热启动 `main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG entry start count=… focusShift=… duration=… t=…`（桌面进入起播瞬间；此时首帧已在左侧起点）
- `BG touch begin source=host x=… y=… card=0|1 page=… t=…`
- `BG gesture lock axis=deck|card trans=… delay=… page=…`
- `BG gesture end source=host trans=… samples=… v=… page=… over=… squeeze=… cancelled=…`
- `BG overscroll begin over=… page=… anchor=…` / `BG overscroll end page=…`
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… fold=… squeeze=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=… spring=0|1 t=…`
- `BG deck settle end pos=… compact=… t=…`；保留 `BG layer hit disabled/restored`、`BG tap … source=host`、`BG reflow end`、`BG remove card animated`；无 `BG track`、无 `BG bridge *`、无 `BG touch capture`。

## 5. 待真机验证

- 进场：桌面边缘滑入后台，录屏 60fps 检查第一帧可见卡片只有焦点卡在左缘露出（右缘约 128pt，其余卡在屏外），随后单调右移到槽位（0.36–0.56s）；全程无终点槽位闪现、无多卡同现、无向左回跳；日志有 `BG entry start`。
- 正常翻页：page 0 左滑卡 0 −80pt、卡 1 −229.2pt（不再同步）；普通页拖动无单卡 1:1 拉伸；收缩右滑 7 号随布局 70.18→106 连续移动不单独右拉；点卡/点空白/上滑关闭正常。
- 折叠：收缩左滑 7 号 x=70.18→0、高 651→631 线性单调缩小并盖到槽 5，全程 x≥0 不出屏；5 号 alpha 0.8→0 标签淡出；终点叠堆只露 7；继续左拖 `squeeze` 平滑趋近 5%；松手未过半/未左甩为 `spring=1` 约 0.5s 平滑回弹；过半页/左甩仍落普通 4 槽。
- 左端弹簧：抓卡或按空白右拉，锚点卡 1:1、其余卡橡皮筋（`over` 平滑趋近 160）；松手 `spring=1` 约 0.5s 平滑回 page 0，无猛回；`anchor=` 与可见卡一致。
- 流畅度/回归：一次拖动每显示帧渲染一次不掉帧；`BG layer hit disabled=… classes=[CALayerHost …]`、退出 `BG layer hit restored layers=364`，应用内按钮可点；点空白/右缘回桌面/删卡补位/两卡 6,7 与 8,9/门禁/圆角/设置与关闭失败弹窗不回归。
