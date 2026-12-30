# LCOS v1.0.215

主题：**后台滑动跳动根治——触摸桥坐标反算改用批处理时最近渲染 transform（删除按事件时间戳挑 16 条渲染历史）；普通态左滑直接进入收缩态；两张卡片收缩态槽位 5,7；删卡补位改 per-placement rect 混合动画。**

## 1. 根因与需求

v1.0.214 真机反馈：点卡已正常对应卡片；后台上下左右滑动仍跳动、不丝滑（问是否弹簧拉伸）；普通态左滑未直接进入收缩态；桌面进入后台 2 张卡片第一张一半在左屏外（应槽 5,7）；收缩态删到 2 张同样；退出卡片补位动画不平滑。

- **滑动跳动：坐标反算按事件时间戳逐条挑 16 条渲染历史，和系统实际 transform 错位形成闭环（不是弹簧）**
  - `Background/LCOSBackgroundView.m -convertBridgePointU:v:windowSize:hash:time:outScreen:outPlacement:`（v1.0.214 :2035-2056）用 `-[LCOSCardPlacement transformAtTime:center:scale:]` 按客进程 `touch.timestamp` 在 16 条 `(time,center,scale)` 渲染历史里选 transform；历史由 `-renderCard:...` 每次渲染写入。
  - `-motionTick:` 先 `LCOSBackgroundTouchBridgeHostDrain` 批处理移动记录、帧尾才 `renderCards` 一次。同一批多条记录的时间戳会落在不同历史条目上，被用**不同旧 transform** 反算；而系统转发整批触摸进客窗用的是同一份“最近一次上屏”的 transform。误差 `e=C_hist−C_sys` 直接进 `P_est`，再驱动同一张卡的 center/scale，形成闭环。槽位 3→4 斜率 229.2pt / page 233.72pt ≈0.98，4 号位往外 544.8/233.72≈2.33；增益 >1 后逐帧放大。
  - 日志实证（466 条，8 任务）：`BG bridge map` 73 条中 **40 条 `inside=0`（55%）**、25 条 `hitCard=0`；反算 screen x 范围 **71…692**（屏宽 440）、y 139…877；同手势 local x 在 0…402 间反复跳；按 local/screen 反推的卡片中心 Cx 在同一手势出现 `410→596→606→410→770→841→220`。`BG gesture end` 出现 trans=(-163,1) 但 v=(-3000,-38)、trans=(463,-26) v=(2764,-65)、trans=(2,159) v=(30,408)、trans=(-8,254) v=(18,-1043)（位移与速度反向）。
  - 弹簧/橡皮筋不是原因：`cardSpringActive`（松手后 0.45s 回弹）与 `rubberDeckPos`（越界 0.45 阻尼）只在松手/端点生效；跳动在按住拖动的每个 `BG bridge map` 帧已发生。本版保留这两个机制。
- **普通态左滑未直接进入收缩态**：`-settleDeckWithVelocity:samples:`（:2363-2397）`compactTarget = compactness>=0.35 ? 1 : 0; if target<maxPos → 0`；普通态 compactness=0、左滑到最后一卡 `target==maxPos` 时 compactTarget 仍为 0 → 停在普通 1,2,3 槽位，再左滑一次才进 5,6,7。日志 11:15:41 `BG deck settle pos=6.70 -> 7 ... count=8 pose=normal compact=0.00` 复现。
- **两张卡片收缩态槽位错误**：`-deckSlotXForDelta:`（:969-1013）`count==2` 分支 `spacing=0.48W+18=229.2`、`anchors[2]=center-spacing=70.18-229.2=-159.0`（d=-1 左卡左边缘），卡宽约 300pt → 左半张在屏外。桌面进入后台 2 卡 focus=count-1=1/deckPos=1、收缩 3 卡删 7 以外剩 2 张 newFocus=1、都走 anchors[2]；应用进入 2 卡 focus=0/deckPos=0 走 delta 0/1（8,9 槽位）所以正常。另 `count==2` 时 `applyDeckDragDX` 仍走 compactness 展开：收缩 2 卡右滑前 80pt 只消耗 compactness、槽位表不读 compactness → 80pt 死区。
- **退出卡片补位动画不平滑**：`-removeTaskFromCards:`（:1727-1785）删后重排 placement 索引并立即改 focusIndex，再用 deckPos 从旧值缓到 newFocus；`renderCards` 用“新索引+旧 deckPos”求位置。日志 11:15:53 `remain=7 focus=5 removed=6`（删 focus）：原 4 号卡 old7→new6，首帧 delta=6-6=0 → x=106，而删除前在 4 号槽 x=335.2，**首帧跳 229pt**，随后 deckPos 6→5 才滑回；11:15:55 第二次删除同。另 `self.compactness = targetCompact` 在 reflow 开始即被改写（:1780）。

## 2. 改动清单

- **`Background/LCOSBackgroundView.m`**
  - 删除 `LCOSCardPlacement` 的 16 条渲染历史（`_renderTimes/_renderCenters/_renderScales/_renderCount/_renderNext`、`recordRenderTime:center:scale:`、`transformAtTime:center:scale:`）及 `renderCard:` 里的历史写入；`-convertBridgePointU:...` 直接用 `placement.task.layer.position` 与 `layer.transform.m11`（当前最近一次渲染的 transform）。
  - 依据与防线：`motionTick` 先 drain 整批再帧尾 `renderCards`，整批触摸都由系统用同一份最近 transform 换算，宿主用同一 transform 反算时 C 精确抵消；`layoutSubviews` 在 `batchingInput` 时只置 `needsRender` 不渲染，确保一批内 transform 不变。`BG bridge map` 继续作判据（期望 `inside=1`、screen 在屏内/卡内）。
  - 普通态左滑入收缩：`settleDeckWithVelocity:samples:` 中 `count>=3 && target==maxPos` 时，`compactnessStart<0.35`（普通态起手）→ `compactTarget=1.0`；`compactnessStart>=0.35`（收缩态起手）沿用 `compactness>=0.35 ?1:0`；其他情况/两张态/一张态 → 0。日志补 `toCompact=%.2f`。
  - 两张态槽位：`deckSlotXForDelta:` 的 `count==2` 分支改 `anchors[2]=0.0`（delta -1 → 槽 5=1 左缘）、`anchors[3]=center`（槽 8=0=7 居中）、`anchors[4]=center+spacing`（槽 9=299.38）；按 deckPos 得位：应用进入普通 2 卡 deckPos=0 → 8,9；桌面进入/收缩删到 2 卡 deckPos=1 → 5,7；1 卡仍居中（0 槽）。`applyDeckDragDX` 对 `count<=2` 直接 `deckPos = rubberDeckPos(raw)`（跳过 compactness 展开，消除 80pt 死区）；删卡后 `count<=2` 时 `targetCompact=0`。
  - 删卡补位动画：`LCOSCardPlacement` 增加 `reflowFromRect/reflowFromRectValid/reflowFromAlpha`；`removeTaskFromCards:` 删除前记录每张剩余卡当前 `cardRect`（连续接管未结束的补位），删后算 newFocus/targetCompact 并**直接落终态** `deckPos/compactness`，置 `reflowActive=YES; reflowDuration=0.40`；删除 `reflowFromDeckPos/reflowFromCompactness` 与 deckPos/compactness 补位动画分支。`renderCards` 对 target rect 与 `reflowFromRect` 按 0.40s easeInOutCubic 做 x/y/w/h 混合（`LCOSRectLerp`），`renderCard:` 同步混合 alpha；标签/shield/scale 全部由混合 rect 推导；补位结束 motionTick 清 flag 并记 `BG reflow end`。`ingestTouchPhase` Began 不再硬切 `reflowActive`（保持自然收尾，deckPos 已是终态）；`prepareForTaskActivation`/`resetInteractionState` 清 reflow；`logCardGeometryIfNeeded` 在补位期间跳过。
  - 日志：新增 `BG reflow end remain=… focus=… t=…`，`BG remove card animated … toCompact=…`、`BG deck settle … toCompact=…`；保留 `BG bridge map`、`BG gesture end`、`BG tap`、`BG card drag`。
- **`RELEASE_VERSION`=1.0.215；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步。**

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 16 条渲染历史相关 ivar/方法/写入（`recordRenderTime:center:scale:`、`transformAtTime:center:scale:`、`kLCOSCardRenderHistory`）；删除 `reflowFromDeckPos/reflowFromCompactness` 及 deckPos/compactness 补位动画路径；删除旧 `count==2` 的 `anchors[2]=center-spacing` 与过期注释；删除 `removeTaskFromCards` 中提前写 `self.compactness = targetCompact` 的写法；删除 ingest Began 里的 `self.reflowActive = NO`。
- 未改：后台五层门禁（同/跨进程门禁、客盾接住、触摸幕、冻结识别器、0.5s 心跳）、`LCOSBackgroundTouchBridge` 保序环协议、卡片视觉规格（除两张态槽位）、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序、弹簧/橡皮筋；冷启动 `fullscreen corner confirm` 首次 mismatch、`main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG bridge map hash=… local=(…) screen=(…) srcCard=… hitCard=… inside=… t=…`（前 40 条＋inside=0 必打；期望 inside=1、screen 在屏内/卡内）
- `BG gesture end source=… trans=(…) samples=… v=(…) cancelled=… t=…`（trans 与 v 同向、无 ±3000 噪声）
- `BG deck settle pos=… -> … v=… samples=… count=… pose=… compact=… toCompact=…`
- `BG remove card animated remain=… focus=… pose=… removed=… toCompact=…`、`BG reflow end remain=… focus=… t=…`
- 保留 `BG card drag y=… v=… samples=… remove=…`、`BG tap x=… y=… card=… source=… t=…`、`BG touch begin …`、`BG gesture lock …`、`BG bridge stale/gap/bad record`

## 5. 待真机验证

- 8+ 卡普通态左滑一次：松手后直接进入收缩态 5,6,7（不是停在普通 1,2,3）；日志 `BG deck settle … toCompact=1.00`。
- 桌面进入后台剩 2 卡：第一张在 5 号槽 x=0 完整可见、第二张在 7 号槽居中；收缩 3 卡删 7 以外剩 2 卡同样 5,7；应用进入 2 卡仍 8,9；1 卡仍 0。
- 删卡补位：右侧卡保持原地（整段位移 ≤2pt），左侧卡 0.40s 平滑右移一槽，无首帧跳变（旧实现 4 号卡 229pt 跳）；`BG reflow end` 出现。
- 任意方向慢拖/快甩：卡片中心逐帧连续跟手、无反向抖动；`BG bridge map` `inside=0` 接近 0、screen 不越屏；`BG gesture end` trans 与 v 同向且量级合理（无 ±3000 假值）；松手只吸附一次。
- 点卡回应用/点空白退场/上滑关闭（等 closeTask 确认才删卡、不播宿主原生翻页）/右缘回桌面/删卡/关最后任务/圆角/标签/进场不回归；无 `APP touch` 穿透。
