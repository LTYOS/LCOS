# LCOS v1.0.204

主题：**客应用全屏落定后客窗口圆角切 0（卡片/过渡期保持 62；离开全屏入口预写 62 并等客进程回执、宿主有上限等待，超时记日志后继续，取消/拒绝写回 0）；热启动 pending 重锚去掉额外 50ms（`beginTime=now`）；回桌面改由真实桌面图标从 t=0 跟随卡片飞回图标位，t=0.28s 落 0.94 倍图标位后 0.13s 回弹到 1.0，并预生成 5× 屏宽高清图标。** 保留冷热启动 0.34s 时间轴、卡片 440×956、桌面页 0.93→1.0 与模糊、0.12s 揭盖淡出、窗口层级、presentTask 顺序与无图标回桌面路径。

## 1. 根因（具体文件/方法）

- **全屏客应用圆角仍是 62，与物理屏弧线不一致、边缘漏光**
  - 圆角从 v1.0.172 起只由客进程窗口裁切，`Core/LCOSAppearanceBridge.m` 的 `LCOSHostSetGuestCornerRadius` 在点击/`presentTask` 时写 62；v1.0.200 起客侧读盘并重试。但全屏落定后没有任何一处改成 0，全屏应用四角一直是 62 圆角，物理屏本身的弧线之外露出宿主/桌面底色，观感是圆角过大、边缘漏光。
  - 修复：契约改为“卡片及过渡期 62、全屏落定 0”。宿主新增 `-requestGuestCornerRadius:forTask:reason:timeout:`（`Background/LCOSShellController.m`）：优先用 appearance 当前 guest，否则按 task 找 guest；无 guest 记 skipped 返回 NO；timeout≤0 只写不等。客进程 `LCOSGuestCornerApplier` 对窗口及 `rootViewController.view` 设 continuous 圆角与 `masksToBounds=(radius>0.5)`，有窗口后写回执 `appearance.cornerack`（`<target> <radius> <stamp> <now>`，仅新 stamp）。宿主 `LCOSHostWaitForGuestCornerAck` 每 2ms 轮询，校验 target 相等、radius±0.51、stamp±0.0006，到上限一半重发通知一次；超时只记日志并继续，不阻塞手势。全屏落定（`fullscreen-reveal`、`fullscreen-hot`、`expose-<reason>`、`switcher-return`）与手势取消（`edge-cancel`）写 0 等回执（上限 0.04s）；离开全屏的起手（`edge-begin`/`edge-begin-hot`/`edge-begin-revealed`、`switcher-present`）写回 62 等回执（0.04/0.06s）；`present` 写 62 不等；`edge-rejected` 拒绝分支写回 0 不等；`prepareTaskStage` 不再把 radius 记入 `taskState`，宿主任务层恒不裁切。
- **控制中心返回后快速热启动仍慢/看不到缩放**
  - v1.0.203 已给热启动 pending 挂 task 首帧 hold，并在 scene 激活恢复时重锚时间轴；但 `Core/LCOSLaunchCoordinator.m -rebaseHotLaunchTimelineForPendingResume` 写的是 `tapTime=now; beginTime=now+FirstFrameDelay`（额外 50ms），恢复后时间轴起点仍比首帧时刻晚 50ms，真机上表现为恢复后停顿感仍在。
  - 修复：重锚改为 `tapTime=now; beginTime=now`，去掉额外 50ms；hold、observer、禁隐式事务与撤 hold 顺序不变。
- **回桌面图标收尾与卡片脱节，且桌面图标清晰度不足**
  - v1.0.203 的 settle 关键帧先让图标（独立副本观感）预放大 1.05、等卡片淡出中段再缩回 0.94 并回弹；真机上 B 功能已恢复，但图标不是真实桌面图标，飞行过程与卡片位置/宽度的对应关系是估的，观感仍不自然。另外桌面一直用 LCAppInfo 原图，放大显示时偏糊。
  - 修复（`Background/LCOSShellController+Edge.m`、`UI/LCOSAppIconView.m`、`UI/LCOSGrid.m`、`UI/LCOSLauncherView.m`）：删除 settle 关键帧/预放大/覆盖判定与旧 key，改为 `LCOSBuildHomeFollowAnimation` 生成 96 段采样关键帧：0–0.28s 内每帧按卡片 easeInOut 解析轨迹与桌面页 easeOut 现行比例计算真实桌面图标的 layer transform，使其视觉中心=卡片中心、视觉宽度=卡片宽度；落点 `taskLandingScale=homeIconScale*0.94`，页面 1.0、模糊 0；0.28–0.41s 图标 0.13s easeOut 回弹到 identity。卡片淡出起点由 2000 步扫描“图标方块完整落入桌面页可见区”（容差 0.25pt，未满足取 0.98）决定。`LCOSAppIconView` 的 `tileView.clipsToBounds=NO`，飞行期间名称标签插到 `tileView` 下、阴影隐藏、取高清缓存图，落地后 `restoreHomeIconChrome`。新增 `Core/LCOSHighResIcon.h/.m`：复用 LiveContainer 已装的 IconServices swizzle（调 `+[UIImage generateIconForBundleURL:style:hasBorder:]` 入口触发，不重复交换），按 HomeScreen 描述符 `scale=UIScreen.scale×5` 请求；结果须 ≥max(480px, 原图宽px×1.5) 才收，NSCache countLimit=2，同 bundle 不并发；启动后（仅 fromLCOS，非起播关键路径）`prepareForAppModel:` 在工具队列异步生成，桌面空闲 1s `warmUpWithBundlePath:` 只预热一次 swizzle；入口缺失/未装上记一次 unavailable；未就绪/失败回退原图。

## 2. 日志其他问题（本版判据）

- 第二份日志缺 `hot` 段：真机回报中第二份日志未覆盖热启动 pending 段，无法据此判断恢复后时间轴是否仍晚 50ms 或 hold 是否残留；本版按第一份日志的 pending 段 + 旧 `newBegin=oldBegin+…+50ms` 逻辑修正，后续需补一份完整冷 + 热启动日志（含控制中心返回）核对。
- 圆角判据：`LCOS Appearance: host set guest corner radius=... guest=... stamp=... t=`、`host corner ack reason=... radius=... guest=... wait=...ms polls=... stamp=...`、`host corner ack timeout reason=... radius=... guest=... timeout=...ms polls=...`、`guest corner ack radius=... target=... stamp=... windows=...`、`guest corner ack write FAILED`、`guest corner request skipped (no guest)`、`edge begin rejected (no verified task stage)`。正常应看到落定后 `radius=0.0` 的 ack，切回卡片/手势起手写 `radius=62.0`；超时行可见但不应卡住手势。
- 回桌面跟飞：`LCOSShell: home follow icon=... from=... landing=... fadeStart=... pageScale=... duration=280ms bounce=130ms samples=96 maxCenterErr=... maxWidthErr=... highRes=%d model=%d t=`、`LCOS Launcher: home icon follow landing=... bounce=... total=... found=%d t=...`；不再出现 `home icon settle`、旧 `home icon anim`/`home icon bounce`。无图标仍 `home shrink center ...`。
- 高清图标：`LCOS Icon: high-res bundle=... source=...px target=...px result=...px ready=1 t=`、`high-res rejected ... min=... ready=0`、`high-res FAILED ... ready=0 [reason=services]`、`services swizzle installed=%d bundle=... t=`、`installed=0 ... reason=no-entry`。
- 热启动：`LCOS Launch: hot appearance timeline rebased pending=... oldBegin=... newBegin=...` 的 `newBegin` 应与恢复时刻一致，不再固定多 50ms；`hot launch hold installed` / `discarded` / `task animation armed` / `started ... late=... presented scale=...` 保留。

## 3. 方案

- **A：全屏 0 圆角 + 客进程回执**
  - `Core/LCOSAppearanceBridge.h/.m`：新增 `LCOSHostWaitForGuestCornerAck(stamp, guest, radius, timeout, reason)`；客侧 `LCOSGuestCornerApplier` 增加 `writeCornerAckIfNeededForRadius:windows:`（仅当 `cornerStamp>0 && cornerStamp>ackedStamp` 写 `"<target> <radius> <stamp> <now>\n"`，写失败不记 ackedStamp）。
  - `Background/LCOSShellController.m`：新增 `-requestGuestCornerRadius:forTask:reason:timeout:`；`present`（62，timeout 0）、`fullscreen-reveal`/`fullscreen-hot`/`expose-<reason>`/`switcher-return`/`edge-cancel`（0，0.04）、`switcher-present`（62，0.04）接入；`prepareTaskStage` 删除 `taskState[@"radius"]`。
  - `Background/LCOSShellController+Edge.m`：`edge-begin`/`edge-begin-hot`/`edge-begin-revealed` 写 62 等回执（0.06s）；`edge-rejected` 拒绝分支在日志后先写回 0 再 `resetTransition`；`edge-cancel` 先写 0 等回执再 0.20s 复原。
  - `UI/LCOSLauncherView.m`：点击时 `LCOSHostSetGuestCornerRadius` 预写 62（不等）。
  - 删除：`taskState[@"radius"]` 读写、旧“宿主任务层裁切”残留与过时注释。
- **B：热启动 pending 重锚去 50ms**
  - `Core/LCOSLaunchCoordinator.m -rebaseHotLaunchTimelineForPendingResume`：`timeline.tapTime=now; timeline.beginTime=now;`，日志保留 `oldBegin/newBegin`。
- **C：真实桌面图标跟飞 + 高清图标**
  - `Background/LCOSShellController+Edge.m`：`finishTransitionHome:YES` 取当前页图标矩形与 `clipFull`，构造 `LCOSBuildHomeFollowAnimation`（96 段 + identity，98 values/keyTimes、97 timingFunctions，duration 0.41，fillMode Both，removedOnCompletion YES），自检段中点中心/宽度误差；调用 `playHomeFollowForAppModel:animation:landingTime:totalDuration:`，同时页面 1.0/模糊 0（0.28s）；0.28s 后撤 transform hold 并 `returnHome`；无图标/失败走原中心收缩路径。`finishTransitionHome:NO` 先等 `edge-cancel` 圆角回执再 0.20s 复原。
  - `UI/LCOSAppIconView.h/.m`：新增 `playHomeFollowWithAnimation:landingTime:`、`resetHomeAnimation`、`iconBodyFrame`；`tileView` 只包图标与高亮，`clipsToBounds=NO`，飞行期间换高清图、标签下插、阴影隐藏，落地 `restoreHomeIconChrome`；删除旧 settle/shrink/bounce 常量、方法与 `allowPop`。
  - `UI/LCOSGrid.h/.m`：新增 `iconViewForAppModel:`（仅当前页）、`playHomeFollowForAppModel:animation:landingTime:totalDuration:`、`resetHomeIconAnimations`，按代次临时置顶并在 0.41s 后插回原 index；删除旧 settle/shrink/bounce 路由与 `LCOSHomeIconPopHiddenByCard`/`LCOSPointInsideRoundedRect`/`LCOSRoundedRectContainsRect`/`LCOSRectPoppedAwayFromCenter`。
  - `UI/LCOSLauncherView.h/.m`：新增 `playHomeFollowForAppModel:animation:landingTime:totalDuration:`（返回 BOOL）与 `resetHomeIconAnimations`；删除旧 settle 路由与旧日志。
  - `Core/LCOSHighResIcon.h/.m`（新增）：`+prepareForAppModel:`、`+cachedIconForBundleIdentifier:`、`+warmUpWithBundlePath:`；`kLCOSHighResIconScaleFactor=5.0`、`kLCOSHighResIconBasePoints=60.0`、`kLCOSHighResIconMinPixels=480.0`；串行队列 `com.ltyos.lcos.highresicon`（utility），结果不足最小像素不入缓存；`Background/LCOSShellController+Edge.m` 与 `UI/LCOSAppIconView.m` 取缓存图并记 `highRes=%d`。`Core/LCOSLaunchCoordinator.m` 在 fromLCOS 启动后 `prepareForAppModel:`、桌面空闲 1s `warmUpWithBundlePath:`。
  - 删除清单：`LCOSHomeIconPopScale`/`LCOSHomeIconPopDuration`/`LCOSHomeIconShrinkDuration`/`LCOSHomeIconShrinkStartOfFade`/`LCOSHomeIconBounceDuration`/`LCOSHomeIconSettleHoldEnd`/`LCOSHomeIconSettleTotalDuration`、`playHomeSettle...`/`playHomeShrink...`/`playHomeBounce...`、key `lcos.home.icon.settle`/`lcos.home.icon.shrink`/`lcos.home.icon.bounce`、旧 `home icon settle/anim/bounce` 日志、`allowPop` 与四角/弹出判定函数、`taskState[@"radius"]`、热启动重锚额外 `FirstFrameDelay`；`Core/LCOSHighResIcon.m` 五个无调用死类/形状（`LCOSHRFakeBundle`/`LCOSHRFakeAppRecord`/`LCOSHRFakeBundleIcon`/`LCOSHighResIconRecordProviderShape`/`LCOSHighResIconIFBundleShape`）及 `LCOSHighResIconBundleIconShape` 的 `-url`/`-makeResourceProviderOrignal` 声明。
- **清理与文档**：同步 `docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`（本版真机状态 `[待真机验证]`）。

## 4. 建议：有没有更好替代方案

- 圆角不在宿主裁切：宿主任务层一直不裁切，圆角只归客窗口一个所有者，避免出现宿主 0/客 62 或反之的两套圆角打架；全屏落定 0 与卡片 62 都由客进程自己落窗，宿主只负责在几何改变前确认回执，超时计时上限保证手势不被卡死。
- 等回执不用无上限轮询：轮询只等 40/60ms（每 2ms 一次、过半重发一次通知），超时记日志后继续；真机若出现手势起点发涩，可再考虑把回执等待改成异步、几何延迟一帧起手，但本版不做。
- 跟飞不用“副本+近似缩放”：直接改真实图标的 layer transform，以解析出的卡片中心/宽度为唯一目标，每帧自检误差写日志；这样桌面页缩放与模糊退去同一时钟推进，图标在页面缩放后的视觉位置仍严格等于卡片。代价是只对当前页可见图标生效，当前页找不到仍走中心收缩。
- 高清图标不阻塞起播：生成放在工具队列，缓存上限 2，只有达标结果入缓存；不重复安装 IconServices swizzle，只复用 LiveContainer 的入口；失败/未就绪立刻回退原图，起播路径只多一次 O(1) 判断。
- 不把全屏 0 圆角做成客进程 ~0.08s 过渡动画：本版先直接切，若真机在落地瞬间看到可见跳变，再按计划只在客进程加短过渡遮掉，不在宿主另做一套。

## 5. 其他建议与真机验证

- 版本：v1.0.204。改动文件：`RELEASE_VERSION`、`RELEASE_NOTES.md`、`Background/LCOSBackgroundView.h/.m`、`Background/LCOSShellController+Edge.m`、`Background/LCOSShellController+Private.h`、`Background/LCOSShellController.m`、`Core/LCOSAppearanceBridge.h/.m`、`Core/LCOSHighResIcon.h/.m`（新增）、`Core/LCOSLaunchCoordinator.h/.m`、`UI/LCOSAppIconView.h/.m`、`UI/LCOSGrid.h/.m`、`UI/LCOSLaunchTimeline.h`、`UI/LCOSLauncherView.h/.m`、`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。
- 真机验收点：
  1. **A 全屏圆角 0**：冷启动、热启动、后台点卡回应用、露出式兜底落地后，客应用四角只有物理屏弧线、无 62 圆角露底/漏光；点卡/起手/回桌面过渡与卡片仍是 62 圆角。日志有对应 `host corner ack reason=... radius=0.0` 与起手 `radius=62.0`，不再有全屏后 `radius=62.0` 的残留。
  2. **A 手势与拒绝分支**：边缘手势起手前见 `radius=62.0` 回执；取不到可信 stage 时 `edge begin rejected (no verified task stage)` 后立即写 0，应用仍全屏 0 圆角不残留 62。
  3. **B 热启动 pending**：控制中心返回快速热启动，日志顺序 `hot appearance pending` → `hot launch hold installed` → `hot appearance resumed after scene activated` → `hot appearance timeline rebased ... oldBegin=... newBegin=...`（`newBegin` 与恢复时刻一致，不再晚 50ms）→ `task animation armed` → `task animation started ... presented scale` 非 1.000；恢复即起播、可见从图标放大、无停顿感。
  4. **C 回桌面真实图标跟飞**：60fps 录屏逐帧量当前页真实图标的视觉中心/宽度，与卡片误差 ≤2pt；t=0.28s 卡片与图标同到 0.94 倍图标位、页面 1.0、模糊 0；0.28–0.41s 图标 0.13s easeOut 回弹到 1.0；无裁切/重影/残留，名称标签不缩放，飞行中图标阴影消失、落地恢复。日志 `home follow ... maxCenterErr/maxWidthErr` 接近 0、`highRes=1`。
  5. **C 高清图标**：桌面图标在放大/跟飞时明显更清晰；日志 `LCOS Icon: high-res ... ready=1` 或 `services swizzle installed=1`；若入口不可用/失败应看到 `installed=0 ... reason=no-entry` 或 `high-res FAILED ... reason=services`，图标回退原图且不影响启动。
  6. **C 边界**：当前页找不到该应用图标仍走 `home shrink center`（中心收缩、不回弹）；跟飞期间换页/隐藏桌面/点击应用/再启动，图标动画与层级能复位（`resetHomeIconAnimations`），不残留缩放或置顶。
  7. **不回归**：冷启动带/不带启动图、正常热启动（无 pending 无 hold/rebase）、后台卡片、应用内横滑、回桌面后再次打开，既有表现不回归；注意观察圆角回执等待是否造成手势起点卡顿、全屏切 0 是否有可见跳变（如出现需按计划在客进程加短过渡）。
- 未修改项：v1.0.202 式“未激活就直接起播”、冷启动与已激活热启动的 0.05s 首帧空档、卡片 440×956、桌面页 0.93→1.0 EaseOut、无图标回桌面路径、56.4ms 主线程抖动；不提前揭盖、不建占位卡。
- 真机回报前统一标记 `[待真机验证]`，不写 `[已真机验证]`。
