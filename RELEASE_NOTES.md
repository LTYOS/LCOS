# LCOS v1.0.202

主题：**冷启动带启动图的应用落地后保持启动图静态显示（不再清空成黑卡）；回桌面图标只对图标本体做“卡片不透明时远边不可见预放大 1.0→1.05 → 淡出开始缩回 0.94 并回中心 → 落地 0.13s 回弹到 1.0”，名称标签不缩放，卡片盖不住时跳过预放大。** 保留启动卡 440×956/圆角 62、0.34s/0.28s 时长曲线、0.12s 揭盖淡出、揭盖门禁、cover 空闲上屏与桌面快照/模糊、窗口层级、presentTask 顺序与客进程圆角归属；不提前揭盖、不改 hold 的窗口层级/时长。

## 1. 根因（具体文件/方法）

- **带启动图应用冷启动时被黑卡盖一下**
  - `Background/LCOSShellController.m -finishAppearanceZoomWithReason:` 的 cold 落地分支调 `LCOSLaunchCoverWindow -freezeCurtainToStaticBlack`，再调 `LCOSLaunchCurtain -freezeBaseToStaticBlack`；后者为了“冻结卡底”执行了 `baseImageView.hidden = YES; baseImageView.image = nil`，把已经显示的应用启动图清空成纯黑卡。
  - 冷启动落地后不立即揭盖，要等有效首帧、安全区与几何就绪后再 0.12s 淡出 cover；这段等待里带启动屏的应用只能看到黑卡，表现就是“启动图被黑卡盖一下”。
  - 修复：`LCOSLaunchCurtain -holdBaseStatic`（替换 `-freezeBaseToStaticBlack`）只确认卡底黑底、alpha/opacity 与 `baseImageView.hidden = NO`，保留启动图；`LCOSLaunchCoverWindow -holdCurtain`（替换 `-freezeCurtainToStaticBlack`）调它并记录 `base=launch|black image=%d`。卡后桌面快照/模糊层、窗口层级与揭盖时序不变。
- **回桌面图标缩放观感（v1.0.201 真机反馈“图标缩放观感待调整”）**
  - 旧 `UI/LCOSGrid.m -setIconScale:forAppModel:` 在壳的 UIView 动画块里直接写整个 `LCOSAppIconView.transform`；`iconImageView`、按压层与 `nameLabel` 同属这一个视图，所以名称标签也跟着缩放。旧 `-bounceIconForAppModel:fromScale:` 也从整个视图起步播 UIView 回弹，没有独立的图标本体层。
  - 旧路径只在整段 0.28s 里把整个图标格从 1.0 缩到 0.94，没有“卡片不透明时先在远边不可见地放大 → 淡出起点缩回 0.94 并回中心 → 落地后回弹”的分段，也没有办法让预放大藏在不透明卡片下面。
  - 修复：`LCOSAppIconView` 增加私有 `tileView`，只装 `iconImageView` 与 `highlightView`，`nameLabel` 留在外层不参与缩放；布局只写 `tile.bounds/center`，不写带 transform 的 `tile.frame`；图标本体的收缩与回弹关键帧只挂 `tile.layer`，动画期间图标仍在桌面层、位于应用卡片之下。

## 2. 日志其他问题（本版判据）

- 冷启动落地 hold 行由 `LCOS Launch: cover hold curtain=... desktopBehind=1` 改为 `LCOS Launch: cover hold base=launch|black image=%d curtain=%d desktopBehind=1 t=%.3f`：带启动图的应用应为 `base=launch image=1`，没有启动图仍为 `base=black image=0`；`curtain=1` 与 `desktopBehind=1` 保持。
- 回桌面有图标路径：
  - `LCOSShell: home shrink icon=... scale=... landing=... from=... pageScale=... pop=%d model=%d t=%.3f`：`icon` 是换算到满页的图标矩形；`pageScale` 是起手桌面页比例（0.93）；`pop=1` 表示允许 0–0.04s 远边预放大且几何上被卡片完全盖住，`pop=0` 表示直接 1.0→0.94。
  - `LCOS Launcher: home icon anim landing=... shrinkStart=... duration=... pop=... found=... t=...`、`LCOS Launcher: home icon bounce from=... to=1.000 duration=0.130 found=... t=...`。
- 无图标回桌面路径保留 `LCOSShell: home shrink center scale=... from=... iconSide=... center={...} t=...`，仍不播图标回弹。
- 删除旧 `LCOS Launcher: home icon scale=... found=...` 行；`home icon bounce` 补 `to=`、`duration=` 与 `t=`。

## 3. 方案

- **A：落地 hold 保持卡底启动图**（`UI/LCOSLaunchCurtain.h/.m`、`UI/LCOSLaunchCoverWindow.h/.m`、`Background/LCOSShellController.m`）
  - `LCOSLaunchCurtain`：导出只读 `hasLaunchImage`（`baseImageView != nil`）；`-holdBaseStatic` 保持 `base.backgroundColor = black`、`base.alpha = 1`、`base.layer.opacity = 1`、`baseImageView.hidden = NO`，不再置 `image = nil`；头文件注释改为“有启动图继续显示启动图，没有则保持纯黑”。
  - `LCOSLaunchCoverWindow`：`-holdCurtain` 用内部 `curtainHeld` 防重入，调 `[curtain holdBaseStatic]`，日志带 `base=` 与 `image=`；不碰窗口 `hidden`/`alpha`/层级，不撤 cover，不改 0.12s 揭盖门禁与时长。
  - `LCOSShellController.m` cold 落地分支只改调 `[cover holdCurtain]`。
- **B：回桌面图标本体动画**（`UI/LCOSAppIconView.h/.m`、`UI/LCOSGrid.h/.m`、`UI/LCOSLauncherView.h/.m`、`Background/LCOSShellController+Edge.m`、`Core/LCOSCore+Lifecycle.m`）
  - 常量：`LCOSHomeIconPopScale = 1.05`、`LCOSHomeIconPopDuration = 0.04`、`LCOSHomeIconBounceDuration = 0.13`。
  - `LCOSAppIconView`：`tileView` 只装 `iconImageView` + `highlightView`（`clipsToBounds = NO`、`userInteractionEnabled = NO`），`nameLabel` 直挂本视图；`layoutSubviews` 只写 `tile.bounds/center` 与子视图 bounds/center，不写 `tile.frame`；`iconBodyFrame` 用 `tile.bounds + tile.center` 取未变换几何（不再取 `iconImageView.frame`）；`homeAnchorOffset` 将 window 中心转入本视图与 `tile.center` 比较，`>=` 取远边，方向规则与卡片覆盖检查一致。
  - 远边锚定变换 `LCOSHomeIconTransform(scale, anchorOffset)`：`m11 = m22 = scale`、`m41 = (1-scale)*dx`、`m42 = (1-scale)*dy`，缩小时中心朝屏幕中心挪、远角不动。
  - `-playHomeShrinkWithLandingScale:shrinkStartFraction:duration:allowPop:`：`allowPop` 需 `popFraction < 0.999` 且 `popFraction <= fadeStart`。允许时 4 点关键帧 `0→popFraction` 远边 1.0→1.05（easeOut），`popFraction→fadeStart` 保持 1.05（linear），`fadeStart→1.0` 从 1.05 缩回 0.94 并回中心（easeOut）；`fadeStart` 与 `popFraction` 边界不足时退 3 点关键帧；不允许时 `0→1.0` 中心 1.0→0.94（easeInEaseOut）。key 为 `lcos.home.icon.shrink`，`fillMode = both`、`removedOnCompletion = YES`，模型层写终点 0.94（中心），`CATransaction` 禁隐式动画。
  - `-playHomeBounceFromScale:`：key `lcos.home.icon.bounce`，0.13s easeOut 从落点（0 < fromScale < 1 否则 1.0）到 identity；`-resetHomeAnimation` 撤两条动画并把 `tile.layer.transform` 归 identity。
  - `LCOSGrid`：删除 `-setIconScale:forAppModel:` 与 `-bounceIconForAppModel:fromScale:`；新增 `-playHomeShrinkForAppModel:landingScale:shrinkStartFraction:duration:allowPop:`、`-playHomeBounceForAppModel:fromScale:`、`-resetHomeIconAnimations`；抽出 `LCOSAppIconMatchesModel` 与 `-iconViewForAppModel:` 共用匹配；`setApps:` 移除旧页前先复位图标动画。
  - `LCOSLauncherView`：同名路由三方法与判据日志；`found` 用 `iconFrameForAppModel:inView:` 非空判断；无 appModel/grid 直接返回。
  - `LCOSShellController+Edge.m -finishTransitionHome:cancelled:` 有图标路径：先 `resetHomeIconAnimations`；在 `fromLCOS` 分支里桌面页无动画归到 `LCOSDesktopPageScale` 后、启动 1.0 动画前读取起手 `pageScale`（否则 `updatePageScale:` 已把模型写成 1.0）；再算 `taskLandingScale = homeIconScale * 0.94`、`iconLandingScale = 0.94`、`shrinkStartFraction = LCOSHomeFadeStartFraction(currentScale, taskLandingScale)`；`allowPop = shrinkStartFraction * kLCOSHomeTotalDuration >= LCOSHomeIconPopDuration`，再经 `LCOSHomeIconPopHiddenByCard(...)` 检查：包络取 `pageScale` 与 1.0 两端各按远边放大 1.05 的并集，卡片在 `0` 与 `popDuration/totalDuration` 两个线性上界点用 `LCOSDisplayCornerRadius() * cardScale` 的圆角矩形完整包含包络四角，任一不满足即 `pop = 0`。随后 `removeAllAnimations` → `beginHostTransformHold` → 启动图标 shrink 关键帧 → 同一条 0.28s easeInOut UIView 动画（task transform/center、导航条 alpha）→ completion 中 `performWithoutAnimation` 写 `alpha = 0`、撤 fade key、`endHostTransformHold`、`returnHome`、再 `playHomeBounceForAppModel:homeModel fromScale:iconLandingScale`；最后装 `LCOSInstallHomeAlphaFade`。无图标路径不改，仍中心收缩且不回弹。
  - `Core/LCOSCore+Lifecycle.m`：`hideLauncher` 与 `hideLauncherForLaunchHandoff` 开始退桌面时各调一次 `[self.launcherView resetHomeIconAnimations]`，防上一轮图标动画残留。
  - 本版不改：冷启动 `late`、`tap=` 延迟、暖启动主线程 stall（只保留记录/补日志）、dock、无图标 fallback 路径；不改卡片 440×956/圆角 62、0.34s/0.28s 时长曲线、0.12s 揭盖淡出、揭盖门禁、桌面快照/模糊、窗口层级，不提前揭盖。
- **清理与文档**：删除旧 `freezeBaseToStaticBlack`/`freezeCurtainToStaticBlack` 及清空启动图的实现；删除旧整视图缩放方法 `LCOSGrid -setIconScale:forAppModel:`、`-bounceIconForAppModel:fromScale:` 与 `LCOSLauncherView` 对应包装/旧日志，替换为新的路由三方法；删除旧 `home icon scale=` 日志。同步 `docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`（补 v1.0.201 PR/merge/CI/tag/Release 事实并追加 v1.0.202）。

## 4. 建议：有没有更好替代方案

- A 没有更小的替代修法：hold 的作用仍是确认卡底保持静态与不透明，只是不再清空启动图。保留旧方法名会与行为不符，因此直接改名并删掉 `hidden = YES`/`image = nil`；也不在揭盖前另加黑底或第二张启动图视图，避免多一条路径。
- B 不缩放整个图标格：那会连带名称标签一起缩小，且会推动整格布局；用私有 `tileView` 只包图标本体与按压层，名称标签继续由原布局摆放，最贴合“只缩图标本体”。不直接用复制图标 overlay：会产生第二个图标副本、层级与命中都不一致；不全程远边锚点：淡出阶段需要“缩回中心”，全程远边会让可见段方向错误；不做纯中心缩放：0–0.04s 的预放大要求远边不动、朝屏幕中心长。
- 预放大只在能证明不可见时开启：桌面页此刻在 `pageScale`、0.04s 内长回 1.0，两个端点按远边放大 1.05 的并集包住中间所有帧；卡片在 UIView easeInOut 下 0.04s 的行程不超过线性上界，检查 0 与 `popDuration/totalDuration` 两端圆角矩形包含即可；任何一端盖不住就 `pop = 0`，直接 1.0→0.94→1.0。
- 长期建议（不在本版）：若真机仍看到放大，先对照 `home shrink icon` 的 `pop`/`pageScale` 与 `home icon anim` 的 `landing`/`shrinkStart`，确认是覆盖判定放行还是卡片实际缩放曲线与线性上界不一致，再收紧包络，不改卡片时长/层级。

## 5. 其他建议与真机验证

- 版本：v1.0.202。改动文件：`RELEASE_VERSION`、`RELEASE_NOTES.md`、`UI/LCOSAppIconView.h`、`UI/LCOSAppIconView.m`、`UI/LCOSGrid.h`、`UI/LCOSGrid.m`、`UI/LCOSLaunchCoverWindow.h`、`UI/LCOSLaunchCoverWindow.m`、`UI/LCOSLaunchCurtain.h`、`UI/LCOSLaunchCurtain.m`、`UI/LCOSLauncherView.h`、`UI/LCOSLauncherView.m`、`Background/LCOSShellController.m`、`Background/LCOSShellController+Edge.m`、`Core/LCOSCore+Lifecycle.m`、`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。
- 真机验收点：
  1. 冷启动带启动图的应用：落地后到揭盖前保持显示启动图，不再黑一下；日志 `LCOS Launch: cover hold base=launch image=1 curtain=1 desktopBehind=1`。
  2. 冷启动无启动图应用：仍为 `base=black image=0`，纯黑卡表现不变。
  3. 带启动图应用等首帧较久（或快速点开）时，启动图保持到 0.12s 揭盖，揭盖后正常显示应用。
  4. 回桌面有图标（卡片起点足以盖住图标）：图标本体在卡片不透明时完成不可见 1.0→1.05；淡出开始后可见它从 1.05 缩回 0.94 并回中心；落地后 0.13s 回弹到 1.0。名称标签全程不动。日志 `home shrink icon ... pop=1 model=1`、`home icon anim ... pop=1 found=1`、`home icon bounce from=0.940 ... found=1`。
  5. 回桌面有图标但卡片起点盖不住图标（如边缘图标、起手已很小）：`pop=0`，图标直接 1.0→0.94→1.0，不应看到放大。
  6. 回桌面当前页无该应用图标：走 `home shrink center` 中心收缩路径，无图标回弹。
  7. 回桌面图标动画期间再次打开应用（`hideLauncherForLaunchHandoff`）或切后台/回桌面触发 `hideLauncher`：图标复位，不残留缩放。
  8. 冷热启动、后台卡片、左划回桌面、回桌面再打开应用的既有表现不回归；录屏逐帧对照 `cover hold`、`home shrink icon`、`home icon anim` 与 `home icon bounce`。
- 本版代码已完成、静态检查与 CI 随 PR；效果与手感 `[待真机验证]`，真机回报前不写 `[已真机验证]`。
