# LCOS v1.0.201

主题：**修复冷启动卡第一帧就全屏/看不出缩放（带 transform 写 frame 反算 bounds）、冷启回桌面/左划跟手/切后台再回无圆角且露黑方角（宿主任务视图底色没清）、删除揭盖后 0.4s 延迟建索引的主线程卡顿，并补齐起播/揭盖/回桌面日志时间戳与判据。** 保留 0.34s easeInOutCubic、首帧空档 0.05s、0.12s 揭盖、440×956/圆角 62、独立 cover 与 hold、结构式全屏、动画时长/层级与几何常量；不改宿主 mask、揭盖门禁、presentTask 顺序与客圆角归属。

## 1. 根因（具体文件/方法）

- **冷启动卡第一帧就是全屏、没有缩放行程**
  - `Core/LCOSLaunchCoordinator.m -prepareLaunchCurtainForModel:` 旧顺序是 `curtain.frame = hostRect` → `layoutIfNeeded` → `[curtain prepareAtCenter:fromCenter scale:fromScale]`（写入非 identity 的 transform）→ 之后才 `[cover attachCurtain:curtain]` / `[curtain mountInContainer:container]`；`UI/LCOSLaunchCurtain.m -mountInContainer:` 与 `+reassertLayerOrder` 里又无条件 `self.frame = container.bounds`。
  - UIView 带 transform 时写 frame，UIKit 会按反变换重算 bounds/center：写 440×956 的 frame 得到 bounds=2820×6128（440/0.156、956/0.156），中心被改成容器中心。卡在挂载那一帧已经“视觉全屏”（2820×6128 × 0.156 ≈ 440×956），还从屏幕中心而不是图标位开始放大；到落地时 bounds 已是 2820×6128，62 圆角相对 6.4 倍画面几乎看不见。冷启动因而表现为首帧即全屏、无缩放、落地无圆角。
  - 修复：协调器改为先以 identity 挂载（`attachCurtain:` / `mountInContainer:`），再 `prepareAtCenter:fromCenter scale:fromScale` 摆起点；`LCOSLaunchCurtain.m` 新增私有 `-resizeToContainerBounds:`（identity 时写 frame，非 identity 时只写 `bounds.size`、中心不动），挂载与重挂都走它；`autoresizingMask` 改为 `UIViewAutoresizingNone`，卡几何固定 440×956 不跟容器自动改 frame。新增 `LCOS Launch: curtain staged bounds=... center=... scale=...` 与 `landed ... bounds=...` 判据。
- **冷启回桌面、左划跟手、切后台再回无圆角，应用四角露黑色方角**
  - 宿主任务视图是 LiveContainer 的 `DecoratedAppSceneViewController.view`（`UIStackView`，init 时 `self.view = [[UIStackView alloc] initWithFrame:...]`；`setupDecoratedView` 里 `self.view.backgroundColor = UIColor.systemBackgroundColor`，深色下为黑）。
  - `Core/LCOSVirtualWindowCoordinator.m -reallyApplyStructuralFullscreen:allowLayout:` 旧实现只清 `masksToBounds`、`cornerRadius`、`borderWidth`，没有清这层宿主底色。旧代码只在 `Background/LCOSShellController+Edge.m -finishTransitionHome:YES` 的两条回桌面分支里临时 `self.activeTask.backgroundColor = UIColor.clearColor`：冷启后没回桌面就左划/切后台，或取消回应用时，临时清底没有执行；客进程 62 圆角切掉的外侧就露出 UIStackView 的黑底，看起来就是“四角黑方角/卡片没有圆角”。
  - 修复：在结构式全屏里 `view.backgroundColor = UIColor.clearColor`，作为任务视图底色的唯一清空点（每轮都执行；任务在 LCOS 下恒全屏，底色透明无可见副作用）；删除 Edge 两处临时清底；两处结构全屏日志补 `bg=%.2f`（任务视图底色 alpha，0.00 为已清）。
- **揭盖后 0.4 秒建应用索引堵主线程**
  - `Background/LCOSShellController.m` reveal completion 中旧代码 `dispatch_after 0.4s → [[LCOSTaskRegistry shared] prepareAppIndex]`。日志事件 212 `LCOS Switcher: app index built count=49 cost=152ms t=1318735.087` 正好落在冷启动揭盖后，空闲时制造一次 150ms 主线程卡顿。
  - 该路径功能上已被 `backgroundPresented` 的同步 `prepareAppIndex` 与 0.35 秒补刷覆盖（`LCOSShellController.m` 保留这两处）；删除 reveal completion 里的延迟调用及对应注释。
- **日志缺时间戳、看不出动画回调延迟**
  - `LCOS Desktop: page scale=...`（`Core/LCOSCore+Window.m`）、`LCOS Desktop: app launch from icon=...` 与 `app launch centered ...`（`Background/LCOSShellController.m`）、`LCOSCore: hideLauncher` 与 `hideLauncher (launch handoff)`（`Core/LCOSCore+Lifecycle.m`）都没有 `t=%.3f`，无法和 `LCOS LaunchTx:` 事务、录屏帧对齐；本版统一补 `CACurrentMediaTime()`。
  - `LCOS Launch: card/task animation started ...` 只有相对点击的 `at +Xms` 与 `fill`，分不清 `animationDidStart` 回调比 `beginTime` 晚了多少（晚多少就说明开头被跳过多少）；补 `late=%.0fms`。

## 2. 日志其他问题（本版一并补的判据）

- 起播挂载不再有判据：新增 `LCOS Launch: curtain staged bounds={...} center={...} scale=... t=...`，bounds 必须是 440×956、scale 是图标起点（约 0.156），可直接判断卡有没有被 transform 反算撑大。
- 协调器与壳的 `landed` 行补 `bounds=`（`LCOS Launch: landed ... bounds=...`、`LCOSShell: launch animation landed ... bounds=...`，探针 `landed` Mark 同步），一眼看出落地时卡/任务是否规范全屏。
- 结构式全屏两行补 `bg=%.2f`（`fullscreen structural applied ... bg=0.00`、`fullscreen re-asserted settled=1 applied=1 bg=0.00 t=...`），确认宿主任务视图底色已清且之后没被重写回来。
- `animation started` 行补 `late=%.0fms`，和 `fill`、`at +Xms` 一起判断动画开头是否被回调延迟吃掉。
- 补齐 5 处 `t=%.3f`：`page scale`、`app launch from icon`、`app launch centered`、`hideLauncher`、`hideLauncher (launch handoff)`。
- 其余探针/心跳行按现有判据工作，本版不扩大日志范围，不改 gate、探针事务与动画时长。

## 3. 方案（A/B/C/D）

- **A：起播卡先挂载再摆起点，几何写入做 transform-safe**（`Core/LCOSLaunchCoordinator.m`、`UI/LCOSLaunchCurtain.m`）
  - `prepareLaunchCurtainForModel:`：`curtain.frame = hostRect` → `layoutIfNeeded` → `if (opaqueBase) [cover attachCurtain:curtain] else [curtain mountInContainer:container]` → `prepareAtCenter:fromCenter scale:fromScale`；顺序装好后打 `curtain staged` 日志（读 `bounds`/`center`/`transform.a`）。
  - `LCOSLaunchCurtain.m` 新增 `-resizeToContainerBounds:`：`CATransform3DIsIdentity(self.layer.transform)` 时 `self.frame = bounds`，否则只写 `self.bounds = CGRectMake(0, 0, bounds.size.width, bounds.size.height)`；`-mountInContainer:` 与 `+reassertLayerOrder` 重挂分支改调它，`autoresizingMask = UIViewAutoresizingNone`；重挂仍保留现有坐标换算与 `curtain.center = newCenter`。
  - 不改 `prepareAtCenter:` 的禁动画事务、时间轴参数、动画时长、层级与 cover 契约。
- **B：任务视图底色由结构式全屏唯一清空**（`Core/LCOSVirtualWindowCoordinator.m`、`Background/LCOSShellController+Edge.m`）
  - `-reallyApplyStructuralFullscreen:allowLayout:` 在 `view.layer.borderWidth = 0` 后加 `view.backgroundColor = UIColor.clearColor`；新增私有 `LCOSViewBackgroundAlpha(view)` 供两处结构全屏日志打 `bg=%.2f`。
  - 删除 `Background/LCOSShellController+Edge.m -finishTransitionHome:YES` 的两处 `self.activeTask.backgroundColor = UIColor.clearColor`（有图标分支与无图标分支），保留原位置注释说明清底已归结构式全屏；不改客进程 62 圆角写入、`updateInteractiveProgress`、`clearAncestorRoundingForTasks:` 与宿主 mask。
- **C：补齐日志时间戳与起播延迟判据**（`Core/LCOSLaunchCoordinator.m`、`Background/LCOSShellController.m`、`Core/LCOSCore+Window.m`、`Core/LCOSCore+Lifecycle.m`）
  - `didStartAnimation:` 计算 `late = MAX(0.0, now - self.beginTime) * 1000.0`，写入 `animation started ... late=%.0fms`；`landed` 两处补 `bounds=%@`；5 处日志补 `t=%.3f`。
- **D：删除揭盖后 0.4 秒的延迟索引构建**（`Background/LCOSShellController.m`）
  - 删除 reveal completion 里 `dispatch_after 0.4s → prepareAppIndex` 与对应注释；保留 `backgroundPresented` 的同步 `prepareAppIndex` 与 0.35 秒后的补刷（`refreshCardBadges` 路径）。
- **清理与文档**：删除两处临时清底、删除延迟索引路径、删除 `mountInContainer:`/`+reassertLayerOrder` 的旧 `frame = bounds` 写法与 Flexible 自动尺寸；同步 `docs/05-history.md`（补 v1.0.200 PR/merge/CI/真机失败并追加 v1.0.201）、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/01-architecture.md`（版本基线）。
- **日志**：`LCOS Launch: curtain staged bounds=... center=... scale=...`、`late=%.0fms`、`landed ... bounds=...`、`fullscreen structural applied ... bg=%.2f`、`fullscreen re-asserted ... bg=%.2f`，以及 5 处 `t=%.3f`。

## 4. 建议：有没有更好替代方案

- 没有比“先挂载再摆起点 + transform-safe 尺寸写入”更小且不改契约的替代方案。若只在 `mountInContainer:` 归零 transform 再重设起点，会让 `prepareAtCenter:` 的模型/时间轴语义分叉；若反过来把挂载放在 `startLaunchAnimation` 里，会破坏 cover 复用与首帧时机。统一走 helper 是同时覆盖挂载与窗口重建重挂的最小修法。
- 任务视图底色不能在客进程补（客进程只裁 62 圆角，改不了宿主 UIStackView 的底色），也不能恢复宿主 `masksToBounds + cornerRadius`（双 owner，已否决）；因此在结构式全屏这一唯一会碰宿主任务视图的入口清底，并删掉回桌面里的临时清底，避免两个 owner 时序不一致。
- 延迟索引构建不保留“只拉长延迟”的改法：进后台已有同步构建，尖峰只是从揭盖后挪到别处；删除后由现有后台路径负责，冷启动路径不再排队。
- 长期建议（不在本版）：若真机再加卡仍出现 `staged bounds` 不是 440×956，先看 `late`、`curtain mounted/remounted` 与 `staged` 三行的时间关系，再决定是否调整挂载入口，不改动画时长与层级。

## 5. 其他建议与真机验证

- 本版是“修冷启动卡第一帧几何 + 把宿主底色唯一 owner 收回结构式全屏 + 删一个揭盖后主线程尖峰”的组合，不改启动顺序、presentTask 顺序、揭盖时序、几何常量、宿主 mask、gate、动画时长与 anchor。
- 真机验收点：
  1. 冷启动点应用：卡片从图标位长出，不再一出现就贴满屏（无上/右贴屏，无 6.4 倍放大），落地首帧即 62 圆角；日志 `curtain staged bounds={{0, 0}, {440, 956}} center≈图标位 scale≈0.156`、`landed ... bounds={{0, 0}, {440, 956}}`。
  2. 冷启动全屏后四角不再出现黑色方角；日志 `fullscreen structural applied ... bg=0.00`、`fullscreen re-asserted ... bg=0.00`。
  3. 冷启动回桌面（含快速左划）：卡片第一帧即 62 圆角。
  4. 不回桌面、直接切后台再回应用：仍保持 62 圆角，无黑方角。
  5. 回一次桌面后再热启动：缩放正常、无黑方角。
  6. 当前页无图标的应用：冷启与回桌面正常。
  7. 带启动图的应用：落地瞬间不放大、不裁剪、圆角正确。
  8. 左划取消回应用：不跳变、圆角保持。
  9. 冷启动后快速回桌面：图标与名称正常（无 0.4 秒延迟建索引后依赖进入后台时的同步构建与 0.35 秒补刷）。
- 回归：热启动、后台卡片、回桌面与取消回应用；录屏逐帧对照 `curtain staged`、`animation started`（`late`）、`landed bounds` 与 `bg` 判据。
- 本版代码已完成、效果与手感 `[待真机验证]`；真机回报前不写 `[已真机验证]`。
