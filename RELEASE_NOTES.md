# LCOS v1.0.200

主题：**修复冷启动看不出缩放、冷启动回桌面/左划无圆角与无图标回桌面曲线不一致——cover 空闲上屏常驻、落地 hold 只冻结卡底并保留桌面快照、点击预写客圆角＋客侧重试/窗口通知、无图标回屏幕中心改同曲线同 alpha。** 保留 0.34s easeInOutCubic、首帧空档 0.05s、0.12s 揭盖、0.18s 导航条淡入、440×956/圆角 62、独立 cover 与 hold；不改动画时长、anchor、揭盖门禁、窗口层级、几何常量、宿主 mask、presentTask 顺序。

## 1. 根因（具体文件/方法）

- **冷启动看不到缩放、像直接黑屏淡入**
  - `UI/LCOSLaunchCoverWindow.m +prewarmForLauncher:` 旧实现新建 cover 后立即 `hidden=YES`，窗口没有渲染表面；`Core/LCOSLaunchCoordinator.m +prewarmLaunchCoverWithLauncher:` 又把建窗和启动图预热一起压到 0.30s 后，所以桌面空闲期间 cover 根本不在屏。
  - 点击 runloop 里 `+coverForLaunchWithLauncher:` → `-prepareWithLauncher:` 才首次 `hidden=NO`，并在同一次点击里同步做 `snapshotViewAfterScreenUpdates:NO`（壁纸、桌面页两份快照）、`layoutIfNeeded`、挂卡、起播。窗口首次合成＋快照布局占住主线程，动画组按点击时刻的 anchor 已经在走；等首帧真正提交时 0.34s 动画已跑到末段甚至终点，肉眼就是“黑卡/黑屏一闪、应用淡入”，看不到从图标位开始的缩放。
  - 旧 `+coverForLaunchWithLauncher:` 用 `!cover.isHidden` 判断“上一张未收尾”；窗口改为空闲常驻上屏后该判据失效，必须按 `prepared` 与 scene 判断复用/重建。
  - 旧 `-freezeToStaticBlack` 在落地后清空 snapshot hosts、壁纸改黑、隐藏 pageHost/blur 并把卡底切成静态黑；动画落地到首帧就绪之间，卡后桌面快照与模糊被抹掉，剩余可见面变成整屏静态黑——缩放失去参照、卡片圆角也看不到，放大了“没有缩放/卡片没圆角”的观感。
- **冷启动回桌面、左划跟手、切后台再回仍无圆角**
  - 旧宿主只在 `Background/LCOSShellController.m -presentTask:`（出场开始）写 `LCOSHostSetGuestCornerRadius`，晚于客进程启动早期；`Core/LCOSAppearanceBridge.m` 旧 `LCOSGuestCornerApplier` 只在 observer 安装时 `applyFromDisk` 一次，`-applyRadius:` 在没有 window 时只记目标值就返回；之后窗口真正出现/激活时没有补充读盘，也没有短重试或窗口通知补刀，首个窗口按未圆角提交。冷启动首次回桌面时圆角缺失，缩到一定阶段宿主/客侧后续写入才补上；切后台再进再回同理。
  - 3 秒新鲜度、Darwin 通知早于 observer 安装或主线程繁忙排队，都会让“安装时读盘”扑空；旧路径没有在窗口最终出现后再读一次。
- **无图标回桌面与有图标路径不一致**
  - `Background/LCOSShellController+Edge.m -finishTransitionHome:NO` 的无图标分支旧代码写死 `endScale=currentScale*0.86`、使用 `UIViewAnimationOptionCurveEaseIn`，并在 animations block 里同时改 transform 与 `fadingTask.alpha=0`；而图标路径用 0.28s `CurveEaseInOut`＋`LCOSInstallHomeAlphaFade` 延迟淡出。回桌面曲线、淡出起点与落点比例都不同；取消回应用分支也没有清 `kLCOSHomeFadeKey`。

## 2. 日志其他问题（本版一并补的判据）

- 旧日志只有 `cover prewarmed` 一行，分不清窗口是否已上屏、是否同 scene 复用、点击时有没有新建窗口，无法区分“窗口从未在屏”还是“动画跑完才看到”。本版改为 `cover prewarmed onscreen=1 reused=0|1`，新增 `cover became visible`；`cover prepared` 增加 `alreadyOnScreen=%d`；hold 日志改为 `cover hold curtain=... desktopBehind=1`，明确卡后桌面快照保留。
- 旧圆角日志只有成功改窗后的 `guest window corner radius`；冷启动落空时全静默，无法区分“共享文件没写”“读盘时没窗口”“窗口后出现没重读”。本版新增 `corner observer installed windows=%lu applied=%d`，并保留 host 写入与 guest 成功施加两行；重试期间只有真正改到窗口才打 `guest window corner radius`，不刷屏。
- 旧无图标回桌面没有任何落点/缩放日志；本版新增 `LCOSShell: home shrink center scale=... from=... iconSide=... center={...}`，用于核对落点为中心且终点缩放与图标路径同源。
- 两份日志其余探针/心跳行按现有判据工作，本版不扩大日志范围，不改 gate、探针事务或动画时长。

## 3. 方案（A/B/C/D）

- **A：cover 空闲常驻上屏＋prepared 规则**（`UI/LCOSLaunchCoverWindow.{h,m}`、`Core/LCOSLaunchCoordinator.m`）
  - 空闲 cover 改为真正上屏：`hidden=NO`、`backgroundColor=clear`、`userInteractionEnabled=NO`、`alpha=1`，rootView 隐藏并 `accessibilityElementsHidden=YES`；窗口不能成为 key、不能成为 focused。渲染表面随窗口常驻，点击时只做轻量拍快照/挂卡，不再在点击 runloop 首次建 surface。
  - `+prewarmForLauncher:`：已有 cover 时，`prepared` 直接返回不碰；异 scene 销毁重建；同 scene 空闲窗复用并记 `reused=1`；新建 cover 先赋 `LCOSSharedLaunchCover` 再 `enterIdlePrewarmState`，记 `reused=0`。
  - `+coverForLaunchWithLauncher:` 删除旧 `!cover.isHidden` 判据：`cover.prepared` 残留或 launcher scene 不一致才销毁重建；否则走 `prewarmForLauncher:`。
  - `-prepareWithLauncher:` 记录 `alreadyOnScreen`，结尾显示 rootView、清 `accessibilityElementsHidden`、置 `prepared=YES`、`hidden=NO`；`-attachCurtain:` 同样先显示 rootView 再挂卡；`-dealloc` 移除窗口可见 observer；`UIWindowDidBecomeVisibleNotification` 记一次 `cover became visible`。
  - `+prewarmLaunchCoverWithLauncher:`：下一 runloop 立即建窗上屏（launcher 未就绪时每 0.05s 重试，最多 6 次）；0.30s 后只保留 `prewarmLaunchImagesForLauncher:`，不再把建窗压到 0.30s。
  - `-destroyCover` 收尾及新增的 `UIApplicationDidBecomeActiveNotification`：桌面可见、无 cover、无当前冷卡时，下一 runloop 重建空闲 cover（从后台被销毁后回前台回暖）。
- **B：落地 hold 保留桌面快照**（`UI/LCOSLaunchCoverWindow.m`、`Background/LCOSShellController.m`）
  - 旧静态黑冻结方法改名 `freezeCurtainToStaticBlack`，只做 `self.staticBlack=YES` 与 `[self.coverCurtain freezeBaseToStaticBlack]`；不再清快照宿主、不把壁纸改黑、不禁 pageHost/blur。卡底启动图冻结为纯黑并释放启动图，卡后桌面快照/页面/模糊原样保留。
  - `LCOSShellController.m` 冷启动落地调用点同步改名；不改揭盖门禁、不提前揭盖、不改时长/层级、不撤卡、不取消协调器。
- **C：点击预写客圆角＋客侧重试/窗口通知**（`UI/LCOSLauncherView.m`、`Core/LCOSAppearanceBridge.m`）
  - `LCOSLauncherView.m` 点击块中，`running` 分支之前、`appModel launch` 之前先调用 `LCOSHostSetGuestCornerRadius(LCOSDisplayCornerRadius(), containerFolderName)` 预写本轮半径；`LCOSShellController.m -presentTask:` 第二次写入保留。
  - `LCOSGuestCornerApplier` 新增 `appliedToWindows`、`retriesArmed` 状态与 `-armApplyRetries`：安装读盘后若尚未真正改到窗口，按 0.05/0.10/0.20/0.40/0.80/1.20/1.60s 主队列重试 `applyFromDisk`，`appliedToWindows=YES` 即停；新增 `UIWindowDidBecomeVisibleNotification`、`UIWindowDidBecomeKeyNotification`、`UIApplicationDidBecomeActiveNotification` 监听补读；不改 Darwin 通知、3 秒新鲜度、`didMoveToWindow`/`makeKeyAndVisible` hook、几何漂移探针与首帧 reporter。
  - 日志新增 `LCOS Appearance: corner observer installed windows=... applied=...`。
- **D：无图标回桌面落中心、同曲线同 alpha**（`Background/LCOSShellController+Edge.m`）
  - 无图标路径仍落 `overlay.bounds` 中心；终点缩放改为 `iconSide / taskWidth * kLCOSHomeLandingScale`（`iconSide=[LCOSLayout value:@"iconSize"]`、`kLCOSHomeLandingScale=0.94`；下限 0.05、不超过 `currentScale`；`taskWidth<=1` 时回退 `currentScale*0.86`）。
  - 动画改为与有图标路径同一个 `kLCOSHomeTotalDuration`（0.28s）`UIViewAnimationOptionCurveEaseInOut | BeginFromCurrentState`；用同一条 `LCOSInstallHomeAlphaFade(fadingTask, LCOSHomeFadeStartFraction(currentScale, endScale), kLCOSHomeTotalDuration)` 做 alpha，不在 UIView animations block 里写 task alpha；completion 先 `performWithoutAnimation` 写 `fadingTask.alpha=0`、清 `kLCOSHomeFadeKey`，再 `endHostTransformHold`、`returnHome`；不播图标回弹。
  - 取消回应用分支在 0.20s 复原动画前先 `[self.activeTask.layer removeAnimationForKey:kLCOSHomeFadeKey]`，避免残留淡出继续吃掉卡片。
- **清理与文档**：删除旧 `freezeToStaticBlack` 方法名与调用、旧 `!cover.isHidden` 复用判据、无图标旧 0.86×+CurveEaseIn+block alpha 写法；同步 `docs/05-history.md`（v1.0.199 PR/merge/CI/真机失败与 v1.0.200 条目）、`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`。
- **日志**：`cover prewarmed onscreen=1 reused=...`、`cover became visible`、`cover prepared ... alreadyOnScreen=...`、`cover hold curtain=... desktopBehind=1`、`cover destroyed`；`LCOS Appearance: corner observer installed windows=... applied=...`；`LCOSShell: home shrink center scale=... from=... iconSide=... center={...}`。

## 4. 建议：有没有更好替代方案

- 没有比这四条更小且不违背契约的替代方案。只改动画时长/提前揭盖/取消独立 cover/改宿主黑 hold 已否决，分别破坏视觉契约、揭盖语义、窗口结构或无法消除触发源。
- 只把 `prewarmLaunchCoverWithLauncher:` 的 0.30s 提前、仍让窗口保持 `hidden=YES`，点击时仍要首次建渲染表面并同步拍快照，不能解决“首帧提交时动画已跑完”；所以必须让空窗真正上屏，同时保留点击帧的 `[CATransaction flush]`。
- 把圆角改回宿主 `task.layer.cornerRadius+masksToBounds` 已否决：既恢复双所有者，也不能裁客进程真实窗口；所以采用 tap 预写＋客侧有窗口才停的重试/窗口通知。
- 无图标回桌面若只把 `0.86×` 换成同曲线、仍保留 block 内立即淡出，透明节奏仍与有图标路径不同；本版按同一 alpha 关键帧和图标尺寸比例统一，落点中心不变。
- 长期建议（不在本版）：若真机仍出现首帧提交过晚，下一版先补 `prepareWithLauncher` 耗时与首帧提交时间戳判据，再决定是否动结构，不再盲改时长或层级。

## 5. 其他建议与真机验证

- 本版为“先恢复可见缩放与首帧圆角、统一回桌面手感”的止血组合，不改启动顺序、presentTask 顺序、揭盖时序、几何常量、宿主 mask、gate、动画时长与 anchor。若真机显示缩放起点仍晚，先看 `cover prewarmed onscreen=1`、`cover became visible`、`cover prepared ... alreadyOnScreen=1` 三行与点击时刻的关系，再另开版本处理。
- 真机验收点：
  1. 冷启动点应用：卡片从图标位开始可见连续缩放、首帧即圆角 62、到全屏不黑屏突跳；点击前已有 `cover prewarmed onscreen=1` 与 `cover became visible`，点击时 `cover prepared ... alreadyOnScreen=1`，不再出现点击 runloop 新建窗口。
  2. 冷启动后立即回桌面、左划跟手、切后台再进再回：卡片第一帧即圆角；客进程日志有 `corner observer installed windows=... applied=1` 与 `guest window corner radius=62`。
  3. 当前页无图标的应用回桌面：落屏幕中心，缩放/透明度节奏与有图标路径一致，日志出现 `LCOSShell: home shrink center`；取消回应用不跳变。
  4. 落地 hold：首帧未就绪期间卡底启动图变黑但卡后桌面快照/模糊仍在，不整屏静态黑；日志 `cover hold ... desktopBehind=1`。
  5. 热启动及热启动回桌面回归正常；240fps 慢动作核对缩放与圆角首帧。
- 本版代码已完成、效果与手感 `[待真机验证]`；真机回报前不写 `[已真机验证]`。
