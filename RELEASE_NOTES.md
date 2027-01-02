# LCOS v1.0.222

主题：**进场从屏幕左缘外以略大尺寸滑入并缩回正常卡大小；点空白退场卡片不再淡出透明度；左端弹簧锚点卡也走橡皮筋+0.60s 柔回弹；滑动标签名字按 |delta| 连续淡入淡出、图标常显；点卡进入应用图标+标签跟随卡片缩放并钉在卡片左上角相对位置。**

## 1. 根因

v1.0.221 真机反馈：桌面进后台第一帧还是从屏幕边缘内约 1/3 卡片开始，不是从屏幕边缘滑入，也没有 iOS 那种“卡片略大→滑入同步缩回正常大小”；点空白退场卡片有透明度淡化；最左端弹簧回弹仍生硬（右端正常）；滑动卡片时标签生硬；点卡进应用时图标/标签没有跟随卡片缩放固定在左上角。结合日志、源码与两份录屏（视频1=12-50-47 iOS、视频2=12-49-24 LCOS）确认：

- **进场起点定错**：`LCOSBackgroundView -prepareSlideInForPlacement:index:atTime:` 用 `shift = bounds.width×0.55 + 80|delta|`、`entryStartCenter.x = finalCenter.x − shift`、`entryStartScale = finalScale`。桌面进入焦点卡最终 x=70.18、宽 299.64、中心 x=220，shift=242 → 起点中心 x=−22、右缘在 127.8pt（≈29% 屏宽，约 1/3），且与终点同大；日志 `BG entry start count=6 focusShift=242 duration=0.36` 与视频2 1.05–1.25s 首帧即露 1/3 卡片吻合。视频1 iOS 0.97–1.27s 是卡片从屏幕左缘外滑入、初始略大并同步缩回正常后台卡大小。
- **点空白退场淡出透明度**：点空白走 `-animateExitToLeftWithCompletion:`；`-tickExit:` 的 `exitFadeMode=NO` 分支里 `card.layer.opacity = exitFromAlpha×(1−eased)`、`label.layer.opacity = exitFromLabelAlpha×(1−eased)`，卡片一边左移一边变透明（视频2 14.12–14.35s 可见）。
- **左端回弹生硬**：`-displayRectForIndex:` 左端越界给锚点卡 `cardRect(deckPos=0)+(trackFingerX−touchStartU×pageDistance)` 1:1 跟手，日志 `trans=(197,-90) over=57`、`trans=(213,-121) over=60`：手指走 200pt，锚点卡走 ~200pt、其余卡仅走 57–60pt；松手后锚点卡要从 ~200pt 处回弹，0.50s 临界阻尼曲线 0.25s 已回 ~93%，视觉硬。右端只有 `stackShrink`（≤5%）所以正常。
- **标签生硬**：`-layoutLabelForPlacement:rect:delta:alpha:` 用 `focus=|delta|<0.5` 布尔：宽度在 26/满宽间硬切（图标 30pt 被 26 容器裁 4pt），名字用独立 `UIView animateWithDuration:0.18` 在跨 0.5 时触发，与手指进度脱节；`LCOSCardBadge -layoutForWidth:` 注释本就要求“图标尺寸固定、名字只由 alpha 控制”，调用方未实现。
- **点卡进入应用标签不跟随**：`-activatePlacement:` 只动画任务 layer 的 center/scale；`-tickActivation:` 对焦点卡标签在 0.15s 内 `opacity=1−elapsed/0.15` 淡出，从不更新标签 position/transform；非焦点标签直接置 0，所以标签原地消失、不跟随卡片放大、不锚定左上角相对位置。

## 2. 改动清单

- **`Background/LCOSBackgroundView.m`**
  - **进场起点**：常量 `kLCOSEntryStartScale=1.12`、`kLCOSEntryStackGap=40`；`prepareSlideInForPlacement:` 改为 `startScale=finalScale×1.12`、`startWidth=finalRect.width×1.12`、起点中心 `screenX=−startWidth/2 − 40×|delta|`（焦点 delta=0 时卡片右缘正好在屏幕左缘 x=0，完全在屏外；相邻卡再向左错开）、屏幕 Y 保持 `finalRect.midY`，再 `convertPoint:toView:task.superview`；`entryStartScale=startScale`。起播后 `entryEased=1−(1−p)^3` 同时插值 center 与 scale（0.36–0.56s），卡片从 1.12× 连续缩回 1.0×；应用进入的 entryTask 自身逻辑不变，非 entryTask 卡走同一新起点。`animateDeckEntryFromLeft` 日志改为 `BG entry start count=… focusShift=… startScale=1.12 duration=…`。
  - **点空白退场**：`-tickExit:` 的 `exitFadeMode=NO` 分支写入 `card.layer.opacity = placement.exitFromAlpha;`、`placement.label.layer.opacity = placement.exitFromLabelAlpha;`（不再乘 `1−eased`），卡片/标签只按 `dx=−(W+260)×t²` 左移出屏；`fadeOutBackgroundWithCompletion:`（`exitFadeMode=YES`）保持原淡出路径不改。
  - **左端弹簧**：常量 `kLCOSOverscrollSecondaryRatio=0.55`、`kLCOSLeftSpringSettleDuration=0.60`；`displayRectForIndex:` 左端越界时锚点卡改为 `cardRect(deckPos=0)+deckOverscrollX`（橡皮筋 `160×(1−1/(1+excess/355.56))`，不再 1:1），其余卡 `cardRect+deckOverscrollX×0.55`；锚点选择逻辑不变。`deckSettleLeftSpringActive` 属性 + `LCOSLeftSpringEase(t)=1−(1+7t)e^(−7t)`；`beginDeckSettleToPage:compactness:spring:leftSpring:` 新增 `leftSpring` 参数，左端越界 `spring=1,leftSpring=1` 用 0.60s 低频率临界阻尼曲线；右端折叠/挤压/收缩回弹仍 0.50s/`LCOSSpringEase`（不动）；普通换页仍 0.35s `LCOSEaseOutCubic`。所有 `deckSettleSpringActive=NO` 清理点同步清 `deckSettleLeftSpringActive`；settle 日志加 `leftSpring=0|1`。
  - **标签淡入淡出**：`-layoutLabelForPlacement:rect:delta:alpha:` 容器宽度恒为 `labelWidth=MAX(60, rect.width−30)`（仅卡片宽度变化时更新 bounds/`layoutForWidth:`），去掉 26/满宽切换与 0.18s `UIView` 动画；`focusAmount=clamp(1−|delta|,0,1)`、`nameAlpha=focusAmount²×(3−2×focusAmount)` 直接写 `label.nameLabel.alpha`；`label.layer.opacity` 只跟随卡片 alpha/entry/exit 因子；图标固定 30pt 常显。`LCOSCardBadge -applyName:` 删除旧的 `gainingName` 压透明逻辑。
  - **点卡进入应用标签跟随**：`LCOSCardPlacement` 新增 `activateFromLabelCenter`（task.superview 坐标）与 `activateFromLabelAlpha`；`-activatePlacement:` 记录焦点卡标签位置/透明度（从 label.superview 转到 task.superview）及非焦点状态；`-tickActivation:` 焦点卡每帧 `relScale=scale/activateFromScale`，`offset=labelStart−startCenter`，`labelCenterInTask=center+offset×relScale`，转回 label.superview 写 `label.layer.position`，`label.layer.transform=CATransform3DMakeScale(relScale,relScale,1)`，`label.layer.opacity=activateFromLabelAlpha`（不再 0.15s 淡出）；非焦点标签仍立即隐藏；`t≥1` 时 `restoreTaskGeometry` 移除标签。
  - 注释同步：头文件、`displayRectForIndex:`、`beginDeckSettleToPage`、`layoutLabelForPlacement`、`tickActivation`、`tickExit`、`prepareSlideInForPlacement` 更新到 v1.0.222。
- **`RELEASE_VERSION`=1.0.222；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.221 真机结果并新增 v1.0.222 条目）。
- 未改：层命中门禁/客盾/门禁心跳、`Core/LCOSCore+Window.m`、`LCOSVirtualWindowCoordinator.m`、`LCOSShellController.m`、右端折叠叠槽 5 与 stackShrink、右端回弹曲线、普通/收缩/两张静止槽位、松手阈值/惯性 T=0.30s/`|v|≥300`、删卡 reflow 0.40s。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 `prepareSlideInForPlacement:` 的 `shift=0.55W+80|δ|` 与 `entryStartScale=finalScale` 旧起点（替换为屏外+1.12×）；删除 `tickExit:` 左移退场分支的 `opacity × (1−eased)` 淡化；删除 `displayRectForIndex:` 左端锚点卡 `trackFingerX−touchStartU×pageDistance` 1:1 位移（改 `deckOverscrollX`）；删除 `layoutLabelForPlacement:` 的 `focus` 布尔、26/满宽容器切换与 0.18s `UIView` 名字动画；删除 `LCOSCardBadge -applyName:` 的 `gainingName` 压透明；删除 `tickActivation:` 焦点标签 0.15s `labelT` 淡出。
- `Background/LCOSBackgroundView.h`：旧 v1.0.221 注释改写为 v1.0.222 进场/左端弹簧/标签/退场/激活契约。
- **`docs/`**：01-architecture Background 段、02-mechanisms 后台交互契约与机制段、03-lessons 第 29 条、05-history、INDEX 同步为 v1.0.222（写明 v1.0.221 真机结果与本次根因/曲线/起点数值）。
- 未改：层命中门禁、客盾、`LCOSBackgroundTouchBridge` 保持删除、普通 1–4/收缩 5,6,7/两张 6,7 与 8,9 静止槽位、折叠终点（槽 5、旧 5 号大小、只露 7）、`stackShrink` 幅度、右端回弹曲线、松手阈值（折叠≥0.5 页/左甩落普通 4 槽）、惯性 T=0.30s/`|v|≥300`、删卡 reflow 0.40s、Shell 进退场/边缘手势、启动/圆角/图标跟飞/导航条/桌面层序；冷启动 `fullscreen corner confirm` 首次 mismatch、热启动 `main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG entry start count=… focusShift=… startScale=1.12 duration=… t=…`
- `BG touch begin source=host x=… y=… card=0|1 page=… t=…`
- `BG gesture lock axis=deck|card trans=… delay=… page=…`
- `BG gesture end source=host trans=… samples=… v=… page=… over=… squeeze=… cancelled=…`
- `BG overscroll begin over=… page=… anchor=…` / `BG overscroll end page=…`
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… fold=… squeeze=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=… spring=0|1 leftSpring=0|1 t=…`
- `BG deck settle end pos=… compact=… t=…`；保留 `BG layer hit disabled/restored`、`BG tap … source=host`、`BG reflow end`、`BG remove card animated`；无 `BG track`、无 `BG bridge *`、无 `BG touch capture`。

## 5. 待真机验证

- 进场：桌面边缘滑入后台录 60fps，起点帧卡片完全在屏幕左缘外（可见宽度 0），下一帧左缘出现少量卡片且略大（约 1.10×），0.36s 内滑到槽位并缩回正常大小（焦点卡右缘单调 0→405.6pt）；不再出现首帧约 1/3 卡片闪现；日志 `BG entry start … startScale=1.12`。
- 点空白退场：卡片/标签从原位左移出屏，全程 opacity 与释放时一致、不淡化；出屏后桌面恢复；`fadeOutBackground` 路径（如其他手势触发）保持原淡出。
- 左端弹簧：右拉 200pt 锚点卡仅移 ≈57pt、其余卡 ≈31pt（相对差 ≈26pt 仍不同步）；松手 `spring=1,leftSpring=1` 约 0.60s 平滑回 page 0，不再 200pt 猛回；右端折叠/挤压/收缩回弹保持原样。
- 标签滑动：拖动跨卡时旧名字连续 1→0、新名字 0→1（无跨 0.5 跳变/容器宽度突变/0.18s 独立动画）；图标 30pt 常显；停稳后只有焦点卡名字为 1。
- 点卡进入应用：0.30s 放大期间焦点卡图标+标签按同比例放大（卡片 0.681→1.0 时标签约 1.47×），始终贴卡片左上角原相对位置，不提前淡化；其它卡标签随卡滑出隐藏；全屏后标签移除；应用内按钮正常。
- 回归：层命中门禁 `BG layer hit disabled/restored`、折叠叠槽 5、右端弹簧、点空白/上滑关闭/右缘回桌面/删卡/两卡 6,7 与 8,9/门禁/圆角/设置弹窗。
