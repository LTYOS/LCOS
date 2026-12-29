# LCOS v1.0.212

主题：**修后台卡片拖动：拖动期间显示链接不再被起手 deck 吸附拉回、轴锁与松手速度重做、跨进程触摸桥只读完整行；修冷启动全屏显示模糊桌面（桌面层序只在桌面前台且无任务时置前）。**

## 1. 根因与需求

- **后台卡片上下左右滑动不跟手、来回跳**
  - v1.0.211 新引入：`Background/LCOSBackgroundView.m -motionTick:` 在 relay 拖动期间持续跑 deck 吸附。同一帧先 `applyPendingRelayMove` → `handleDragState:Changed` 把 `deckPos` 改到手指位置，紧接着吸附段又用起手时的 `deckTargetPos` 算 `remaining`，把 `deckPos` 拉回起手值；下一帧再跟手再拉回 → 左右来回跳。空白区走宿主 `UIPanGestureRecognizer` 直接写布局，不跑 `motionTick`，所以不跳。
  - 老问题：`Core/LCOSCore+Window.m -LCOSHostDrainGuestBridge` 用 `fgets` 读 `touchbridge.dat` 后直接 `ftello` 设偏移，没有判断一行是否以 `\n` 结束。读到客进程追加中的半行时字段不足会跳过并把偏移推过半行；半行凑出 4/5 个字段时会被当完整事件，尾部残余下一轮再被 `sscanf` 当新行，可能解析出任意 phase（含 `c` 取消）和任意 u/v → 卡片突然上下/左右跳。v1.0.153 起一直存在。
  - 老问题：`-handleDragState:` 4pt 首帧定轴，横向抖动会把竖滑锁成 deck；relay 用最后两点 + 0.016s 最小间隔算速度，批量回传时松手速度被放大/缩小，`settleDeckWithTranslation:` 的速度预测把卡片甩到邻页。
- **冷启动全屏显示模糊桌面（v1.0.211 引入）**
  - `Background/LCOSShellController.m -presentTask:` 进门先把 `task.alpha=0`；`:299` `reassertDesktopLayerOrder` 时 `anyTaskViewOnScreen=NO` 而 `isLauncherVisible=YES`，v1.0.211 的 `LCOSDesktopMount -reassert` 把桌面（启动交接的 0.93 + 全模糊状态）提到 `VirtualWindowsHostView` 之上；`hideLauncherForLaunchHandoff` 内又在 `isLauncherVisible=NO` 之前 reassert 一次，之后 `anyTaskVisible=NO && launcherVisible=NO` 时 v1.0.211 分支什么都不做，桌面留在最上。冷启动 `task.alpha` 保持 0 到揭盖，`:460` 的 `refreshInteractionState` 仍不纠正；揭盖把 `task.alpha` 设 1 后再无 reassert，模糊桌面一直盖在应用上。热启动在 `:460` 前 alpha 已为 1，所以正常。
  - 日志说明：上一轮两份日志只覆盖 21:58:29–21:58:53，全部是后台卡片点回应用的热恢复，没有 `cold=1`/`appearance start`/`LCOS Launcher: app tapped`，冷启动测试发生在日志轮转保留窗口之前。
- **圆角/无容器冷启动**：v1.0.211 主人反馈问题 1、2、3、5 正常；本版不改这些路径。

## 2. 改动清单

- `Background/LCOSBackgroundView.m`：
  - `-motionTick:` 开头消费 pending 后：`if (relayActive || deckDragging) return;`；`draggedPlacement && !cardSpringActive` 时 `stopMotion` 返回。拖动期间显示链接只做事件泵，松手后才跑吸附/回弹。
  - 轴锁：拖动中要求位移 10pt 且 `|abs(dx)-abs(dy)| >= 2pt`，松手/取消仍按 4pt 判短滑。
  - 新增 `relaySamplePoints/relaySampleTimes` 与 `-recordRelaySampleForPoint:time:`/`-relayVelocityToPoint:time:`，松手速度按 80–120ms 采样窗计算；新增 `relayMoveCount`，结束时限次记 `BG relay end phase=… trans=… vel=… moves=…`。
  - `-logCardGeometryIfNeeded` 改为每实例前 6 条 + 异常（empty/scale<0.05/>1.2）必打、上限 24，字段加 `bad=%d`。
- `Core/LCOSCore+Window.m`：
  - 重写 `-LCOSHostDrainGuestBridge`：一次读入新字节，只处理最后一个 `\n` 之前的完整行，半行不推进偏移；校验 phase∈{b,m,e,c}、hash≠0、u/v∈[0,1]，坏行限次记 `BG relay bad line`；积压 >512KB 整段丢弃。
  - `LCOSBackgroundGateHeartbeatBegin` 进后台先 `LCOSResetGuestBridge()` 清上一轮残行。
- `UI/LCOSDesktopMount.m`：`-reassert` 仅 `launcherVisible && !anyTaskVisible` 把桌面置前；其余情况（冷启动 `isLauncherVisible=NO`、后台、任务在台上）一律把桌面垫在任务容器下面；日志补 `tasks/front/launcher`、上限 16。
- `Background/LCOSShellController.m`：`-revealAppearanceContentForTask:`、热启动自然落地、露出式兜底的收尾各补一次 `refreshInteractionState`。
- `RELEASE_VERSION`=1.0.212；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步。

## 3. 删除清单

- `LCOSBackgroundView.m`：删除 relay 旧“最后两点 + 0.016s”速度算法；`BG card rect` static 计数改为实例计数；更新拖动/速度注释。
- `LCOSCore+Window.m`：删除 `LCOSHostDrainGuestBridge` 的 `fgets` 半行读取路径。
- 未改：后台门禁（同/跨进程门禁、客盾、触摸幕、冻结识别器、0.12s 输入拒绝、0.5s 心跳/2s 超时）、卡片视觉规格、点卡回应用/点空白退场/上滑关闭/删卡重排动画、启动时间轴/圆角/图标跟飞/导航条淡入/原生后台；`fullscreen corner confirm` 首次 mismatch 与热启动 main stall 不在本版范围。

## 4. 判据日志

- `BG relay end phase=… trans=(…) vel=(…) moves=… t=…`
- `BG relay bad line fields=… phase=… len=…`
- `BG card rect=… scale=… bad=… taskBounds=… stage=… window=… entry=…`
- `LCOS Desktop: mount re-asserted index=… hosting=… tasks=… front=… launcher=…`
- 保留 `BG drag axis=…`、`BG card drag y=… v=… remove=…`、`BG deck settle pos=…`。

## 5. 待真机验证

- 冷启动第一个应用：缩放后全屏显示应用界面，不再出现模糊桌面；日志有 `cold=1`、`appearance reveal seam` 与 `LCOS Desktop: mount re-asserted … tasks=0 front=0 launcher=0`；热启动正常。
- 卡片区与空白区上下左右滑动同手感：位置单调跟手、松手只吸附一次、无来回跳；`BG relay end … moves=` 正常递增，`BG relay bad line` 为 0；无 `host transform cancelled`。
- 桌面→后台→点空白回桌面后连点图标正常；滑导航条按住不闪回；圆角/关最后任务回桌面不回归。
- 下次日志请清空后从桌面冷启动第一个应用开始，再做后台卡片滑动（当前两份日志无冷启动/滑动段）。
