# LCOS v1.0.214

主题：**修正后台手势坐标体系与触摸桥协议——保序事件环＋按来源卡片 transform 把客本地坐标还原为屏幕坐标、宿主改裸 touches、点击用按下点命中（不再把未配对 Ended 当点击）；收紧速度预测。**

## 1. 根因与需求

v1.0.213 真机反馈：后台卡片仍左右/上下跳，并新增“滑卡片直接退出后台”“点 4 号卡打开 2 号卡”。复查日志与录屏确认是 v1.0.213 三个实现错误叠加：

- **坐标体系错（主因）**：客盾 `Core/LCOSCore+Window.m -forwardTouches:phase:` 写的是 `[touch locationInView:window]/window.bounds`（客窗 440×956 本地坐标，中心 (220,478)）；任务视图在 `Background/LCOSBackgroundView.m -renderCard:...` 被 `layer.transform=scale`（焦点 0.681，其余槽位 0.660–0.691）、`layer.position=卡片中心` 缩放移动，UIKit 转发触摸进客窗时按该 transform 换算。v1.0.213 的 `motionTick` 却把 `u*440,v*956` 直接当屏幕坐标：
  - F1 03:25:34 S1 序 `[INSAV, Guoguo, HentaiPark, i短剧]`：4 号卡 i短剧（中心 487.3,468.4、s=0.6915）屏幕 (399.5,468.4) 的触点，客本地 (93,478)；宿主 raw (93,478) 命中 2 号 Guoguo 并打开 5FF2D13A——即“点 4 号开 2 号”。
  - 位移被放大 1/s≈1.47 倍；卡片跟随移动后下一次客本地坐标反向变化 Δ/s，竖向形成 `d(n+1)=-d(n)/0.681`（每帧反向、幅度×1.47）反馈振荡，横向在右侧槽位增益≈1.55>1；空白区走宿主屏幕坐标无此反馈，所以“空白不会”。
  - F2 03:26:32 客本地 dx≈324pt、屏幕实际 220.7pt，宿主算成 deckPos 2→0.5→0（2 张）；F2 03:26:43 客本地 dy=233pt、屏幕实际 158.7pt，卡片却跳 233pt。
- **单槽覆盖丢事件＋未配对 Ended 当点击**：`Core/LCOSBackgroundTouchBridge.m` 每 hash 仅 1 个槽、每次覆盖；客盾主线程批量处理时 Began/Moved 被 Ended 覆盖（实测 guest 记录到宿主消费固定 32–37ms）。`LCOSBackgroundView.m` 对 `!touchActive && Ended && bridge` 直接 `performTapAtPoint(终点)` 且用终点 `placementAtPoint:`。6 次无 `BG touch begin`/`BG gate touch` 的 `BG tap`（F1 03:25:40/43/49，F2 03:26:17/24/40）起点到终点差 218–293pt：F2 03:26:17 起点 (226,612)→终点 (440,593) 落空 → 退出后台（录屏 4.4–5.4s 红果卡没动、随后回桌面）；F2 03:26:24/40 向上 180/218pt 上滑被当点击打开应用（录屏 11.4–12.4s INSAV 卡没动、随后全屏打开）；F1 03:25:40 起点 (329,505)→终点 (47,579) 打开 2 号 HentaiPark。
- **宿主 UIPan 起点错**：`handlePan:` 用 `location-translationInView` 还原按下点；本机 `.began` 时 translation≈0，7 次手势起点比 gate 按下点偏 13–28pt（(225,805)→(221,792)、(243,802)→(244,786) 等）；卡底 793.96 外的空白点被命中成卡片 → 空白竖拖出现 `BG card drag y=-31 / y=44`。
- **速度/吸附放大**：稀疏样本下 v 在 ±3000 与 0 间跳；`settleDeckWithVelocity` 预测 ±1.2 张、page=0.78×卡宽＋1.08 增益，叠上坐标放大后一次手势可翻 2 张。

## 2. 改动清单

- **`Core/LCOSBackgroundTouchBridge.h/.m`（协议 v2：保序事件环）**
  - 文件布局：64B 全局头＋64 槽×64B 槽头（session/hash/latestSeq）＋64 槽×16 条×64B 环（共 69,696B）。`HostBegin` 递增 session 并截断/重建文件清零；客盾按 `(session,hash)` 线性探测领取专属槽（一应用一槽，避免 hash%64 碰撞），每次事件写 `ring[seq%16]` 后再推进槽头 `latestSeq`（seq 单调递增）。
  - `HostDrain` 每帧读槽头表（4KB），仅对 `latestSeq>seen` 的槽读该槽环（1KB），按 seq 升序校验 session/magic/seqHead==seqTail/phase/u,v/hash 并**全部回调**；缺口记 `BG bridge gap`；坏记录记 `BG bridge bad record`。Began/Moved/Ended 同帧批量写成也不再互相覆盖。
  - 头注释明确 u/v 是客窗本地坐标，不是宿主屏幕坐标。
- **`Core/LCOSCore+Window.m`**：客盾仍只跟踪第一根手指并写全部阶段（注释更新为本地坐标＋保序环）。
- **`Background/LCOSBackgroundView.h/.m`**
  - 恢复 `LCOSCardPlacement.appHash`（FNV-1a(bundleIdentifier)，与客盾同算法），后台装配与索引补齐时写入；`refreshCardBadges` 在索引就绪后补 hash。
  - 每张卡维护最近 16 次渲染历史 `(time, center, scale)`；桥事件用 hash 找来源卡片，取“时间 ≤ 事件时间”的最近 transform 做 `screen = center + (local - 任务视图bounds中心)*scale`（本地坐标来自 u/v×任务视图 bounds；正常 440×956）还原屏幕坐标；`BG bridge map … inside=` 判据（前 40 条/异常）。
  - 删除宿主 `UITapGestureRecognizer`/`UIPanGestureRecognizer` 与 `handleTap:/handlePan:`/手势 delegate；改为 `touchesBegan/Moved/Ended/Cancelled` 裸触摸（精确按下点与 `touch.timestamp`），与桥换算后屏幕点进同一个 `-ingestTouchPhase:point:time:bridge:hash:bridgePlacement:`。
  - 删除 `!touchActive && Ended && bridge → performTapAtPoint`；未配对 Moved/Ended 一律丢弃（记 `BG bridge stale`/`BG touch stale`）；点击只在 Ended 且屏幕位移 `<8pt`、时长 `<0.5s` 时触发，用按下点命中的 `activeTouchCard`/空白（`performTapOnPlacement:atPoint:bridge:`），不再用终点重新命中；微拖锁轴后点击会复原 deck/card。
  - 来源隔离：宿主与桥的触摸互不串线（`touchFromBridge`）；Began/Ended 清状态。
  - 速度：屏幕坐标样本、80–120ms 窗、要求 ≥2 样本且跨度 ≥30ms，否则 0；±3000 夹取。新增 `BG gesture end source=… trans=… samples=… v=…` 判据。
  - 吸附：`deckPageDistance` 保持 0.78×卡宽=233.72pt，手势增益 `1.08→1.0`；`settleDeckWithVelocity:samples:` 预测 `v*0.12/page` 收紧到 ±0.35 张（原 ±1.2），日志补 `samples=`。
  - `renderCard:` 用传入 `now`，每次写 layer 后记录渲染历史；`LCOSLogGuestSettingsBeat` 节流与 layer 直写保留。
- **`RELEASE_VERSION`=1.0.214；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步。**

## 3. 删除清单

- `Core/LCOSBackgroundTouchBridge.m`：删除 v1.0.213 单槽覆盖记录、`LCOSBgHostSeenSeqForHash`/`LCOSBgHostRememberSeq` 仅按槽读最新一条的逻辑。
- `Background/LCOSBackgroundView.m/.h`：删除 `UITapGestureRecognizer`/`UIPanGestureRecognizer` 及 `handleTap:`/`handlePan:`/`gestureRecognizerShouldBegin:`/`gestureRecognizer:shouldReceiveTouch:`；删除 `performTapAtPoint:` 终点命中路径与 `!touchActive && Ended && bridge` 点击兜底；删除 1.08 增益、±1.2 张预测与旧 `location-translation` 起点写法/注释。
- 未改：后台五层门禁（同/跨进程门禁、客盾接住、触摸幕、冻结识别器、0.5s 心跳）、卡片视觉规格与槽位常量、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序；冷启动 `fullscreen corner confirm` 首次 mismatch、`main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG touch begin source=host|bridge x=… y=… card=… hash=… t=…`（屏幕坐标；每实例前 80 条）
- `BG bridge map hash=… local=(…) screen=(…) srcCard=… hitCard=… inside=… t=…`（前 40 条＋inside=0 必打）
- `BG bridge stale phase=… hash=… t=…` / `BG bridge unmapped …` / `BG touch stale …`（限 12）
- `BG gesture lock axis=deck|card|none trans=(…) delay=…ms t=…`
- `BG gesture end source=… trans=(…) samples=… v=(…) cancelled=… t=…`
- `BG deck settle pos=… -> … v=… samples=… count=… pose=… compact=…`
- `BG card drag y=… v=… samples=… remove=…`
- `BG tap x=… y=… card=… source=… t=…`（按下点坐标）
- `BG bridge gap slot=… hash=… seen=… latest=…` / `BG bridge bad record …`
- `LCOS Window: guest settings beat …`（同一掩码 ≤2 条/s）

## 5. 待真机验证

- 点 1/2/3/4 号卡（可见区）分别打开对应卡；`BG tap` 坐标=按下点，`BG bridge map … inside=1`，无 `BG bridge stale`；不再出现“点 4 号开 2 号”。
- 卡片区/空白区上下左右慢拖与快甩：卡片中心屏幕位置逐帧跟随手指、无反向跳动/振荡；半屏（约 220pt）快甩翻 1 张，全屏（440pt）最多 2 张；`BG gesture lock … delay=` ≤33ms。
- 滑卡右滑终点在卡外/空白不再退出后台（只有点空白才退出）；上滑未过阈值回弹、过阈值才走 closeTask 确认后删卡，不再打开应用；空白竖滑不出现 `BG card drag`。
- 点卡回应用/点空白退场/上滑关闭（不播宿主原生翻页）/右缘回桌面/删卡补位/关最后任务回桌面/圆角/标签/进场/点卡放大不回归；无 `APP touch` 穿透。
