# LCOS v1.0.223

主题：**左端弹簧恢复 v1.0.221 拖动跟手（锚点 1:1、其余卡橡皮筋）并把回弹放慢到 0.80s smoothstep；进场起始尺寸 1.12→1.18；点卡回应用保持两侧卡横向滑出/淡出、只改缩放为与焦点卡同倍率且两侧图标标签跟随；上滑关闭时邻卡按拖动进度向移除后槽位补位预览（下滑/回落反向）；进场/松手/点卡激活/退场改走 Core Animation 关键帧（不锁帧），交互拖动渲染裁剪+层命中巡检减负。**

## 1. 根因

v1.0.222 真机反馈：左端右拉有点拉不动、回弹仍像闪现回原位；进场卡片可再略大；点卡回应用两侧卡横向滑出正常但图标标签没跟随、缩放要改成跟焦点卡一样（保持横向滑出）；上滑退出时补位卡没有随上滑靠近、下滑也一样；后台进场/滑动仍掉帧不流畅（不是近几版才出现，是后台一直用 CADisplayLink 逐帧手写 layer）。结合日志、源码、录屏确认：

- **左端拉不动 + 回弹太快**：v1.0.222 把左端锚点卡也改成橡皮筋 `deckOverscrollX`（日志 `trans=(250,-32) over=66`、`trans=(225,-36) over=62`；手指 250pt 锚点卡只走 66pt），所以拉不动；回弹 `LCOSLeftSpringEase=1−(1+7t)e^(−7t)` 0.60s，0.30s 已回约 86%、0.35s 约 91%，日志两次松手后下一次触摸只隔 0.35s/0.54s，肉眼就是闪现回原位。v1.0.221 是锚点卡 1:1、其余卡 `deckOverscrollX`。
- **进场大小**：`kLCOSEntryStartScale=1.12`，日志 `BG entry start count=6 focusShift=388 startScale=1.12 duration=0.36`，起点已完全屏外，只需把起始倍数再调大一点。
- **点卡回应用两侧卡**：`activatePlacement:` 焦点卡 `activateFromScale→1.0`；两侧卡 `activationSlideOut` 横向滑出 `travel=width×(1.05+0.10|delta|)`、`activateToScale=startScale×1.45`、`activateToAlpha=0`，并立刻 `label.layer.opacity=0` / `tickActivation` 固定 0。横向滑出本身正常，问题是两侧缩放没按焦点卡倍率、两侧图标标签没有跟随缩放/淡出。
- **上滑补位不跟手**：`applyTrackedFingerToCards` 竖向分支只改 `draggedPlacement.dragOffsetY`；邻卡保持原槽位，直到 `removeTaskFromCards:` 才启动 0.40s reflow。日志：`BG gesture lock axis=card trans=(2,-7)` → `BG gesture end trans=(124,-214) v=(926,-903) remove=1` → `BG card drag y=-214 v=-903 remove=1` → `BG remove card animated remain=5 focus=1` → `BG reflow end`，过程无邻卡几何变化。
- **长期掉帧**：桌面打开应用/跟飞走 `LCOSLaunchCoordinator.m` 的 `LCOSLaunchAnimationGroup`（CAKeyframeAnimation：`transform.scale`/`position`/`opacity`，keyTimes 预计算），在渲染服务器插值，最高刷新率也顺；后台 `LCOSBackgroundView` 的进场/吸附/回弹/补位/点卡激活/退场/收起一直靠唯一 `CADisplayLink` 的 `motionTick` 每帧 `renderCards` 写 6–7 张远程场景 layer + shield + label，主线程忙不过来就掉帧；另外 0.12s 门禁巡检递归 312 个 layer（每层 `[sublayers copy]` + selector 调用）周期性占用主线程；隐藏/屏外卡也逐帧写整组 layer。录屏 PTS 平均约 53.9fps、P90=25ms、P95=33.3ms，与体感一致。

## 2. 改动清单

- **`Background/LCOSBackgroundView.m`**
  - **左端弹簧**：常量 `kLCOSLeftSpringSettleDuration=0.80`（原 0.60），`LCOSLeftSpringEase(t)=t²(3−2t)`（smoothstep，起止速度为 0）；`displayRectForIndex:` `p<0` 恢复锚点卡 `cardRectForIndex:index deckPos:0 compactness:0 + (trackFingerX−touchStartU×pageDistance)`（1:1 跟手），其余卡 `cardRect(deckPos=0)+deckOverscrollX`（橡皮筋不变）；删除 `kLCOSOverscrollSecondaryRatio`/`×0.55`；`beginDeckSettleToPage:...` 左端 `leftSpring=1` 用 `LCOSEaseKindSmoothstep`+0.80s，右端仍 `LCOSEaseKindSpring`+0.50s，普通换页仍 `LCOSEaseKindOutCubic`+0.35s。
  - **进场**：`kLCOSEntryStartScale=1.18`（原 1.12）；`addSlideInAnimationForPlacement:...` 用 `CAKeyframeAnimation`（position/transform.scale/opacity + 标签 position/opacity，16 段 OutCubic）从屏外起点（焦点卡右缘=0、相邻卡再左 40×|δ|、起始 1.18×）动画到最终模型；`setLiveTaskViews` 不再 pending，直接渲染最终模型；`animateDeckEntryFromLeft`/`animateEntryForTask` 只给最终 alpha>0 的可见卡挂 CA（紧凑态隐藏卡不参与进场），日志 `BG entry start count focusShift startScale=1.18 duration`。
  - **点卡回应用**：`activatePlacement:` 保持两侧卡横向 `travel` 滑出、`activateToAlpha=0`、z 顺序不变；只改缩放：焦点卡 `toScale=1.0`，两侧卡 `toScale=startScale × (1.0/focusStartScale)`（与焦点卡同倍率）；全卡标签都参与跟随：`relScale=scale/startScale`、标签中心=`cardCenter+(labelStart−cardStart)×relScale`、标签 transform=`scale(relScale)`，两侧卡标签透明度随各自卡片 alpha 淡出（不再瞬间置 0）；焦点卡 center/scale 用 easeInOutCubic，两侧卡保持横向 easeInQuad、缩放用 easeInOutCubic；全部改为 CAKeyframeAnimation（0.30s，20 段），`tickActivation` 只等 0.30s 后走收尾流程，不逐帧写 layer。
  - **进场/松手/激活/退场 CA 化**：新增通用 `LCOSKeyframePosition/TransformScale/Opacity/Values`（`keyTimes` 预采样、`fillMode=Both`、`removedOnCompletion=YES`）与 `LCOSRemoveAnimationsWithPrefix`；`finishEntryImmediately`/`clearDeckSettleState`/`prepareForTaskActivation`/退场前按前缀移除动画；`motionTick` 对 entry/settle 只等时长清标志与日志、不逐帧渲染；`tickExit` 只等时长触发 completion；`animateExitToLeftWithCompletion:`/`fadeOutBackgroundWithCompletion:` 最终模型+CA位置/透明度动画（点空白退场仍不改透明度）。
  - **上滑补位预览**：`prepareVerticalDragPreviewForPlacement:` 在竖向锁轴时按 `removeTaskFromCards:` 同规则算 `dragPreviewFocus/dragPreviewCompactness`；`applyTrackedFingerToCards` 竖向拖动更新 `dragPreviewProgress=clamp((−dragOffsetY−12)/160,0,1)`；`displayRectForIndex:` 非拖动卡按 `previewIndex=(index>removedIndex?index−1:index)` 的 `cardRectForIndex:deckPos:dragPreviewFocus compactness:dragPreviewCompactness` 与当前布局做 smoothstep 混合；`beginClosingPlacement/tickClosing` 让进度在 0.22s 收尾到 1，`removeTaskFromCards` 从当前 `cardRect` 无缝接管 reflow；松手 remove=NO 时 `cardSpringActive` 驱动 `dragPreviewProgress→0` 退回；取消/点按/删卡/退场清理预览状态；`BG card drag` 日志加 `preview=%.2f`。
  - **流畅度减负**：`refreshWindowBlockingForTasks:` 层命中巡检只每 8 次（约 1s）或首次全量递归，其余 0.12s 仅重申 `blockedLayers` 已有层（不 `[sublayers copy]`、不做 selector 查）；`LCOSBackgroundCollectBlockedLayers` 直接遍历 `layer.sublayers`；`renderCard:` 加 per-placement 缓存（center/scale/cornerRadius/opacity/z/rect/标签位置/名字 alpha），未变不写 layer；去掉每帧 `task.userInteractionEnabled=NO`/`cornerCurve`/`masksToBounds`，shield 只在变化时写；`alpha≈0` 隐藏卡首帧写 0 后跳过整组写入；标签用 `nameLabel.layer.opacity` 直接写并缓存；`cachedFullSize` 缓存全屏尺寸；`CADisplayLink` 不设上限，保持最高刷新率。
- **`RELEASE_VERSION`=1.0.223；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.222 真机结果并新增 v1.0.223 条目）。
- 未改：层命中门禁/客盾/门禁心跳、`Core/LCOSCore+Window.m`、`LCOSShellController.m`、`LCOSVirtualWindowCoordinator.m`、右端折叠叠槽 5 与 stackShrink、右端回弹 0.50s、普通/收缩/两张静止槽位、松手阈值/惯性 T=0.30s/`|v|≥300`、删卡 reflow 0.40s（保留手写逐帧，已做渲染缓存）。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 `kLCOSOverscrollSecondaryRatio` 与左端非锚卡 `×0.55`；删除 `prepareSlideInForPlacement:` 旧手写进场起点/逐帧混合与 `entryEased` 分支；删除 `dragSettleFromRect/Valid/Alpha` 三个属性及 `renderCards/renderCard` 手动 settle 混合；删除 `exitFadeMode`/`exitMoving/exitFromCenter/exitFromLabelCenter/exitFromAlpha/exitFromLabelAlpha/exitDuration` 旧退场字段与 `tickExit` 逐帧分支；删除 `activateFromCenter/ToCenter/FromScale/ToScale/FromAlpha/ToAlpha/FromLabelCenter/FromLabelAlpha/activationSlideOut` 只写字段（改用局部变量）；删除 `LCOSEaseOutCubic`/`LCOSSpringEase`/`LCOSLeftSpringEase` 不再使用的旧 C 函数；删除左端锚点卡橡皮筋与 0.60s 回弹；删除 `renderCard` 每帧常量写 layer/`task.userInteractionEnabled` 与标签每帧 `nameLabel.alpha` 写；删除 0.12s 层树全量递归与 `[sublayers copy]`。
- `Background/LCOSBackgroundView.h`：旧 v1.0.222 左端弹簧/进场/标签/激活注释改写为 v1.0.223 契约（1.18×、锚点 1:1+0.80s smoothstep、激活同倍率缩放+标签跟随、CA 动画、补位预览）。
- **`docs/`**：01-architecture Background 段、02-mechanisms 后台交互契约与机制段、03-lessons 第 29 条、05-history、INDEX 同步为 v1.0.223。
- 未改：层命中门禁、客盾、`LCOSBackgroundTouchBridge` 保持删除、普通 1–4/收缩 5,6,7/两张 6,7 与 8,9 静止槽位、折叠终点（槽 5、旧 5 号大小、只露 7）、`stackShrink` 幅度、右端回弹曲线、松手阈值、惯性 T=0.30s/`|v|≥300`、删卡 reflow 0.40s、Shell 进退场/边缘手势、启动/圆角/图标跟飞/导航条/桌面层序；冷启动 `fullscreen corner confirm` 首次 mismatch、热启动 `main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG entry start count=… focusShift=… startScale=1.18 duration=… t=…`
- `BG touch begin source=host x=… y=… card=0|1 page=… t=…`
- `BG gesture lock axis=deck|card trans=… delay=… page=…`
- `BG gesture end source=host trans=… samples=… v=… page=… over=… squeeze=… cancelled=…`
- `BG overscroll begin over=… page=… anchor=…` / `BG overscroll end page=…`
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… fold=… squeeze=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=… spring=0|1 leftSpring=0|1 t=…`
- `BG card drag y=… v=… samples=… remove=0|1 preview=0.00–1.00`
- `LCOS Switcher: activate task (live view -> fullscreen)`；保留 `BG layer hit disabled/restored`、`BG tap … source=host`、`BG reflow end`、`BG remove card animated`、`BG deck settle end`；无 `BG track`、无 `BG bridge *`、无 `BG touch capture`。

## 5. 待真机验证

- 左端弹簧：右拉 200–250pt 时锚点卡 1:1 跟手、其余卡橡皮筋 ≈57–66pt（拉得动）；松手 `spring=1,leftSpring=1` 0.80s smoothstep 平滑回 page 0（0.4s 约回 50%），不再闪现；右端回弹不变。
- 进场：首帧卡片完全在屏幕左缘外，第二帧起左缘露出，起始尺寸 1.18×，0.36s 滑入同时缩回正常大小；`BG entry start … startScale=1.18`；进场由 CA 动画完成，主线程不逐帧 renderCards。
- 点卡回应用：点任意卡（含两侧卡），两侧卡保持原有左右横向滑出与淡出，同时按焦点卡相同倍率放大（`startScale/focusStartScale`）；两侧图标/标签跟随各自卡片缩放并随卡淡出、不再瞬间消失；焦点卡标签跟随不变；0.30s 后全屏。
- 上滑关闭：拖动卡上移 12pt 起邻卡向移除后槽位靠拢，160pt 到满；上滑过程邻卡连续移动；松手 remove=YES 邻卡无缝接管补位，remove=NO 邻卡随拖动卡一起回原位；下滑反向；`BG card drag … preview=…` 可核对。
- 流畅度：不锁帧（保持设备最高刷新率）；进场/滑动录屏帧间隔应明显改善、接近桌面打开应用；`BG layer hit disabled=… classes=[…]`/`restored` 正常；后台门禁/折叠/右端/点空白不淡出/标签淡出/点卡激活/上滑/右缘/删卡/两卡/圆角/设置弹窗回归。
