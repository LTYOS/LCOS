# LCOS v1.0.213

主题：**后台交互层全量重写——固定槽二进制触摸桥＋每帧轮询，按按下点命中卡片/空白、统一输入状态机、卡片几何/动画全部改由唯一 CADisplayLink 直接写 layer；guest settings beat 日志节流。**

## 1. 根因与需求

- **后台卡片上下左右滑动仍不跟手、位置跳（v1.0.212 修复失败后的重查结论）**
  - **跨进程触摸桥延迟与被合并**：`Core/LCOSCore+Window.m -LCOSGuestBridgeAppend` 每次 `touchesMoved` 都 open/write/close 一次 `touchbridge.dat` 并 post Darwin 通知；宿主 `-LCOSGuestBridgeCallback` 再 `dispatch_async` 到主队列、`-LCOSHostDrainGuestBridge` 读文件解析；`Background/LCOSBackgroundView.m -relayTouchPhase:` 每帧只留最后一点。v1.0.213 日志实测 5 次卡片 relay 手势首个被消费位移为 13/19/26/76/12pt（轴锁阈值本应 10pt），按下到首个卡片运动相隔 46/53/108/120/199ms；其中 76pt/199ms 一次已证实是批处理（逐帧消费不可能单帧 76pt）。
  - **每帧写 UIView 几何触发 FBScene settings 更新风暴 + 全量重写日志**：`LCOSBackgroundView -applyCardRect:delta:toPlacement:` 每帧写 `task.transform/center`、`label.frame`、`shield.center/transform`；卡片一移动，宿主对客 scene 的 settings 更新就以帧率进入 `Core/LCOSVirtualWindowCoordinator.m -LCOSFBSceneUpdate` → `LCOSApplyFinalGuestSettings` → `LCOSLogGuestSettingsBeat`。日志 4 份 2478 条里 beat 1264 条（51.0%），后台两份 1350 条里 beat 1203 条（89.1%）；单卡竖拖 62–90 条/s、整排移动 240–265 条/s。`Settings/LCOSLogManager.m -writeLogInternal:` 每写一条都在跨进程全局 flock 下把整个 ≤256KB JSON 读入/解析/追加/整体序列化原子写回，主线程被持续占满，relay 事件进一步排队后整段应用 → 不跟手、一下跳；日志也被快速轮转（4 份只剩两段时间，水平卡片起手证据被切掉）。
  - **轴锁与命中放大跳变并把空白区拖进卡片**：`-handleDragState:` 要等 `max(|dx|,|dy|)≥10` 且两轴差 ≥2pt 才锁轴，锁轴当帧才把整段 translation 写进 `dragOffsetY`/`deckPos`；竖拖命中用轴锁时的 location 再 `placementAtPoint:`，relay 则按 hash 无视点位锁卡。日志实证空白区 `BG gate touch x=242 y=810 / x=106 y=806`（卡底 793.96 之外）后出现 `BG card drag y=3 / y=10`；relay `u=.56 v=.94`→(246,899)、`u=.19 v=1.00`→(84,956) 也在卡外却 `card=1 fallback=0` 锁到卡片。
- **v1.0.212 真机反馈**：后台卡片上下左右滑动仍不跟手、位置上下/左右跳（失败，本版重写）；冷启动模糊桌面本轮未再反馈。
- **历史脉络**：v1.0.153/154 引入客盾＋文本触摸桥；v1.0.156 曾提出“宿主 60Hz 主动读点”未实施；v1.0.211 只统一了动画驱动；v1.0.212 只修了 motionTick 回拽与完整行读取，输入桥延迟与本帧风暴未动。本版按主人确认“后台部分全部重新写”。

## 2. 改动清单

- **新增 `Core/LCOSBackgroundTouchBridge.h/.m`（固定槽二进制触摸桥）**
  - `touchbridge.bin` 固定 8192B：64B 头（magic/version/session/capacity/stride）+ 64 槽 × 64B 记录（magic/version/session/seqHead/phase/hash/u/v/time/windowWidth/Height/seqTail）；每个应用哈希独占一槽，客进程只写自己槽的一条最新记录（单个 pwrite，无锁、无半行、无解析）。
  - 宿主 `LCOSBackgroundTouchBridgeHostBegin/End`：进后台 `session+1` 并清零环形；退后台 `session=0`；`HostDrain` 每帧一次 `pread` 环形，校验 session/seqHead==seqTail/phase/u,v/hash，按采样时刻排序回调。
  - 客进程 `LCOSBackgroundTouchBridgeGuestWrite`：无活动会话直接忽略；每次写入带双份 seq 防半写。
- **`Core/LCOSCore+Window.m`（客盾改接新桥）**
  - `LCOSGuestTouchShield` 只跟踪第一根手指（`touchesBegan` 事件多于 1 指忽略），Began/Moved/Ended/Cancelled 全部写固定记录，End 不再依赖 Darwin 通知是否送达；`LCOSGuestShieldForWindow` 手指按住期间不再重排子视图置前。
  - `LCOSBackgroundGateHeartbeatBegin/End` 改调 `LCOSBackgroundTouchBridgeHostBegin/End`；删除旧文本桥读写/通知/偏移/半行解析与 `LCOSGuestBridgeCallback` 观察者；保留同/跨进程门禁、客盾接住、触摸幕、冻结识别器与 0.5s 心跳原逻辑。
- **`Background/LCOSBackgroundView.h/.m`（全量重写）**
  - 唯一 `CADisplayLink` 在后台展示期间常驻：每帧先 `LCOSBackgroundTouchBridgeHostDrain` 轮询桥记录，再推进进场/吸附/垂直回弹/收起/补位/激活/退场；宿主 `UIPan` 与桥产出相同的原始样本，进同一个 `-ingestTouchPhase:point:time:bridge:hash:` 状态机。
  - 按下点命中：Began 用按下点（宿主 pan 以 `location - translation` 还原真实按下点；桥直接用起手记录）按 `cardRect` 与 z 顺序命中卡片，卡外=空白；relay 不再按 hash 锁卡。点卡回应用、点空白退场、上滑关闭、删卡补位、右缘回桌面、进场滑入的回调与视觉契约不变。
  - 轴锁：首个 `max(|dx|,|dy|)≥6pt`（或 80ms 后≥3pt）的样本定轴（水平优先，斜向按两轴大小）；从按下点算位移，锁轴当帧就到手指位置；竖直只在按下命中卡片时成立，空白竖拖无效。
  - 拖动手感：沿用 `deckPos = rubber(deckStart - dx*1.08/page)`（page=0.78×卡宽=233.72pt）、收缩态 80pt、垂直 `dragOffsetY=dy`；松手速度统一按最近 80–120ms 样本窗计算（两端输入同一算法）、预测限 ±1.2 张；上滑关闭 `dy<-100 或 vy<-800`；点击 `位移<8pt 且 <0.5s`（桥；宿主点击仍由 Tap 手势处理）；保留 `presentedAt` 0.12s 防抖。
  - 渲染：卡/标签/shield 每帧只写 `layer.position/transform/opacity/cornerRadius/zPosition/masksToBounds`（单个 `CATransaction disableActions`），不再写 `task.transform/center/frame`、`label.frame`、`shield.center/transform`，不触发宿主容器 layout → 不再每帧推 FBScene settings。
  - `teardownPlacements/restoreTaskGeometry` 用 `-restoreTaskToCanonical:placement:` 清 layer 几何/圆角/遮罩/z/opacity 并恢复 hidden/交互；`setLiveTaskViews` 只取一次 entryTask 手势起点，其余归一全屏。
  - 点卡回应用的 0.30s 放大＋邻卡滑出、点空白的左滑退场、`fadeOutBackgroundWithCompletion:` 0.30s 淡出、上滑关闭 0.22s 收起、删卡 0.45s 补位全部由同一显示链接逐帧写 layer；`tickClosing` 在动画结束才调 `onCloseTask`，返回 YES 才进 `closedAway` 等宿主移除，返回 NO 复原。
  - 新判据日志：`BG touch begin source=host|bridge x= y= card=%d hash=%u t=`、`BG gesture lock axis=deck|card|none trans=(...) delay=%.0fms t=`、`BG deck settle …`、`BG card drag …`、`BG tap …`、`BG card rect …`（限量）；桥坏记录 `BG bridge bad record slot=…`。
- **`Core/LCOSVirtualWindowCoordinator.m`**：`LCOSLogGuestSettingsBeat` 节流——`applied` 掩码变化立即记；同一掩码 0.5s 内重复只留一条（拖动段 ≤2 条/s）；注释同步改为真实节流规则。
- **`RELEASE_VERSION`=1.0.213；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步。**

## 3. 删除清单

- 删除 `Core/LCOSCore+Window.m`：`touchbridge.dat` 文本桥（`LCOSGuestTouchBridgePath`/`LCOSGuestBridgeAppend`）、`LCOSGuestTouchBridgeNotification`、`LCOSBridgeReadOffset`、`LCOSHostApplyRelayedTouch`、`LCOSHostDrainGuestBridge`、`LCOSGuestBridgeCallback`、`LCOSResetGuestBridge` 及 loader 里的触摸桥通知观察者。
- 删除 `Background/LCOSBackgroundView.m/.h`：`relayTouchPhase:hash:u:v:time:` 整段与 `relayActive/relayPlacement/relayMovePending/relaySamplePoints/Times/relayMoveCount` 状态；`handleDragState:` 旧轴锁/旧速度算法；`applyCardRect:` 的 UIView 几何写法；`layoutCards`；`animateOtherCardsOutForActivation:`、`handleTapAtPoint:`（并入 `performTapAtPoint:`/`activatePlacement:`）；`appHashForTask:`/`LCOSBridgeHashString`/`placement.appHash`；`LCOSCardPlacement.baseCenter/lastDelta/wasRadius/wasMasksToBounds` 等只写不读状态；旧 `motionTick` relay 泵与 `finishEntryImmediately` 旧布局调用。
- 未改：后台五层门禁（同/跨进程门禁、客盾接住、触摸幕、冻结识别器、0.5s 心跳/2s 超时）、卡片视觉规格与槽位常量、`LCOSShellController` 的进退场/回调/边缘手势、启动时间轴、圆角、图标跟飞、导航条、桌面层序；冷启动 `fullscreen corner confirm` 首次 mismatch、`main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG touch begin source=host|bridge x=… y=… card=… hash=… t=…`（每实例前 80 条）
- `BG gesture lock axis=deck|card|none trans=(…) delay=…ms t=…`（每实例前 80 条）
- `BG deck settle pos=… -> … v=… count=… pose=… compact=…`
- `BG card drag y=… v=… remove=…`
- `BG tap x=… y=… card=…`
- `BG card rect=… scale=… bad=… taskBounds=… stage=… window=… entry=…`（稳定前 6 条＋异常，上限 24）
- `BG bridge bad record slot=… phase=… u=… v=…`（限 12）
- `LCOS Window: guest settings beat …`（同一掩码 ≤2 条/s）

## 5. 自动验证口径（实现后由 CI 编译；效果待真机）

- 拖动期间不再出现 `BG relay end/bad line`（旧桥已删）；`BG touch begin source=bridge` 出现，随后 `BG gesture lock … delay=` 一般 ≤33ms（60Hz 两帧内）。
- 相同手势下 `guest settings beat` 由 62–265 条/s 降到 ≤2 条/s；日志不再被 beat 淹没、一份可覆盖完整测试。
- 空白区起手不出现 `BG card drag`；`BG touch begin … card=0` 的点位都在 `cardRect` 外；relay 卡外坐标不再按 hash 锁卡。
- 真机：卡片区/空白区上下左右滑动跟手、位置单调、松手只吸附一次；卡片慢拖/快甩/对角、点卡、点空白、上滑关闭、右缘回桌面、删卡、关最后任务回桌面、圆角/标签/进场视觉不回归；无 `APP touch` 穿透。
