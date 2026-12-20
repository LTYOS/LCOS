# LCOS v1.0.194

主题：**揭盖去掉 v1.0.193 新增的 settled 第二戳与 33ms 等待，恢复按首帧戳、安全区与任务几何触发；探针补采开场覆盖层窗口状态。** 本版只收窄揭盖门禁与补日志，视觉规格、94% 揭盖、0.12s easeIn 淡出、覆盖层销毁时机均不变。

## 1. 揭盖门禁：只认首帧戳、安全区与任务几何
- 根因：v1.0.193 在 `pollAppearanceFirstFrameForTask:` 的 `ready` 里加入了 `settledValid` 与 `now - stamp >= 0.033`。客进程的内容 settled 第二戳比首帧戳晚 ≥0.08s（首帧后再画 6 帧、稳定 4 帧才写），日志里 `rootSubviews` 始终是 1，settled 只证明子视图数没变；结果不透明全屏卡在客画面落地后又白留 100–150ms（193 日志落地 `.410` → 首帧 `.459` → 揭盖 `.570`），闪帧就落在这段停顿里。首帧行本身已要求客进程画满 10 帧 / 0.22s 且根视图挂上子视图，露出来的不再是白纸或重排中的那一帧。
- 方案：`ready = stampValid && insetsSettled && geometrySettled`，去掉 `now - stamp >= 0.033` 与 `settledValid`；settled 戳的读取与 `settledAge/settledValid` 日志保留作观察。94% 揭盖门禁、首帧/安全区/几何判据、2s/5s/8s 兜底、0.12s easeIn 淡出与卡销毁时机不变。
- 94% 揭盖逻辑 v1.0.193 已在（`revealAppearanceContentForTask:` 的 94% 门、`appearanceTick:` 到档当场换、`finishAppearanceZoomWithReason:` 落地补换），门禁缩短后它按首帧戳到点触发。

## 2. 探针：补采开场覆盖层窗口
- `sampleAppearanceFinishProbe` 新增 `cover.*`：`hidden / scene / level / alpha / key / subviews / frame`，无覆盖层时 `cover=nil`；并计入 `windowSignature`，覆盖层窗口状态变化会落 `windowJump=1` 记录。
- 覆盖层销毁已有 `LCOS Launch: cover destroyed t=` 日志；揭盖、落地、94% 延迟、首帧、内容 settled 日志均保留。

## 3. 删除与合并
- 删除揭盖门禁对 settled 第二戳与 33ms 等待的依赖；settled 写入保留作观察。本版无其他删除、无新增方法、无第二条路径。
- 同步更新 `LCOSShellController+Private.h`、`LCOSAppearanceBridge.h/.m` 与 `LCOSShellController.m` 中“双戳才揭卡/必须同时看到两行”的旧注释。

## 4. 判据日志
- 揭盖就绪：`..: appearance content ready (frame) after .. polls age=..s settledAge=..s settledValid=.. insets=.. settled=.. geometry=.. stampValid=1`
- 超时：`timeout (waiting insets/geometry)` / `timeout (no first frame)`。
- 探针 state 行新增 `cover.h=.. cover.scene=.. cover.level=.. cover.a=.. cover.key=.. cover.sub=.. cover.frame=..`（原先只采 host / overlay / edge / task.win）。
- 预期：`appearance content overlaid` 从 193 的落地后 160ms 提前到首帧戳到即换（193 日志首帧戳在落地 `finish` 后 49ms）。

## 5. 未真机验证
- 本版未做真机验证。复测用出现过闪帧的同一应用冷启动，录屏 + 240fps 慢动作拍屏各一次：慢动作无旧帧而录屏有 → 采集/播放管线；两边都有 → 窗口合成层，下一步再按“去掉合成卡、直接缩放真实任务视图”的结构方案确认，不在本版做。

# LCOS v1.0.193

主题：**冷启动改用独立开场覆盖层，桌面快照按真实桌面的收缩/失焦曲线重播；等客进程首帧与内容 settled 双戳、出场缩放到 94% 后再揭盖，收掉冷启动“闪屏”。** 本版只改冷启动开场覆盖层与揭盖判据，热启动、返回桌面、Dock、导航条路径保持原样。

## 1. 冷启动：独立开场覆盖层重播桌面收缩与失焦
- 根因：冷启动卡此前直接挂在宿主主窗口 root 最上层，盖在真桌面之上；点击后的 `launch` 会占住主线程建任务窗，真桌面的收缩/模糊与卡片起播、客进程首帧之间没有独立的时间轴可对齐。冷启动卡要在真桌面还没落到目标状态、或客进程画面还没稳定时切换画面，就会出现启动图/白屏一闪。
- 方案：
  - 新增 `UI/LCOSLaunchCoverWindow.{h,m}`：只在冷启动（`opaqueBase=YES`）使用，窗口层级在宿主窗口之上、触摸穿透。点击时按当前桌面状态同步拍两张快照——壁纸满屏不缩放，`pageContainer`（图标、页面指示器、Dock，含当前按下态）保存为页面层。
  - 覆盖层自己的时间轴与真桌面同一条曲线：页面层从桌面当前 `pageScale` 收到 **0.93**，同参数模糊层（`UICustomBlurEffect`，半径 **26**，初始 `backdropBlurProgress`）升到 **1**；现有 `LCOSLaunchCurtain`（黑卡/预缓存启动图）整张挂在这一层最上层。真桌面仍在宿主窗口中照常收缩、模糊，揭开时底下的桌面与返回状态完全一致。
  - 覆盖层与卡片沿用 440:956、圆角 62、图标起点 68.5（scale≈0.156）到全屏的既有视觉契约；不做逐像素分析，也不渲染整页位图。
  - 壁纸快照失败时退回 `wallpaper.image`，再退回桌面同色底；页面快照失败时该层留空，覆盖层仍可显示。`launcher` 未加载或场景不可用时不建冷卡，**绝不把冷卡落回宿主 root**；失败会打 `cover unavailable, cold curtain skipped`，热启动仍走原来的透明卡路径。
- 桌面空闲预热：桌面展示后 0.30s 建好隐藏的覆盖层空窗口，并按网格 `allApps` 逐个预热尚未缓存的启动图，每张间隔 0.07s；点击启动期间每 0.25s 让路重试，全部完成或视觉被禁用时收尾。点击后只取 `cachedLaunchImage`，不再同步渲染启动图。

## 2. 揭盖：客进程双戳 + 安全区 + 几何 + 94% 出场收口
- 客进程首帧行保持旧格式不变（`首帧时刻 + 安全区四边`），首帧写入后继续观察至少 6 帧（≥0.08s、key window 与根视图子视图数量稳定 ≥4 帧），再原子追加第二行 `内容 settled 时刻 + 根视图子视图数`；2.5s 未稳定则打 `guest content settle timeout` 停止观察。
- 宿主 `LCOSHostAppearanceContentSettledStampFresh()` 只认至少两行、第二行有效且 `settled ≤ now+1s` 的文件；旧单行格式返回 0，仍按未 settled 处理。
- `awaitAppearanceContentForTask:` / `pollAppearanceFirstFrameForTask:` 改为双戳判据：首帧戳、settled 戳、安全区、任务全屏几何全部就绪才揭；2s 无首帧只告警，5s 完全无客画面兜底，8s 绝对清理（露任务、移除占位、清覆盖层），超时路径不再无条件揭卡。
- 揭盖门禁：出场缩放的呈现值到 **94%**（或已等满 2.5s 兜底）才允许换画面；提前到达的揭卡请求记为 `deferred`，由逐帧 `appearanceTick:` 当场触发。揭盖先设 `task.alpha=1`，再把整个覆盖层 alpha 用 **0.12s easeIn** 淡出，卡与任务同步几何；不再只淡出单张卡。
- 覆盖层内的冷卡在接管、重新断言层级时只认挂载指针，不重挂宿主 root；接管与坐标换算统一经窗口基准/屏幕坐标跨窗口换算。返回桌面、任务退出、切后台、取消启动、超时清理都会销毁覆盖层。

## 3. 删除与合并
- 删除 `LCOSLaunchCurtain -setBaseImage:` 及“启动图晚到补进卡底”的第二条路径；卡底启动图只走桌面空闲预热缓存，建卡时写入。
- 删除 `LCOSShellController -awaitAppearanceFirstFrameForTask:` 与旧“首帧到即揭、2s 无条件揭卡”兜底；只保留双戳内容等待与 `appearanceMorphSettledForTask:` 门禁。
- 删除冷启动卡走 `preferredContainerForOverlay:` 的宿主挂载路径，以及冷启动兜底卡再落回宿主 root 的分支；冷路径只认覆盖层。
- 合并：`LCOSLaunchCurtain -reassertLayerOrder` 与 `adoptAppearanceCurtain:forTask:` 共用“卡是否在覆盖层里”的识别，覆盖层内不重复挂载；`LCOSGrid` 对外暴露只读 `allApps` 供预热扫描。
- 旧注释、旧日志字段同步清理：首帧等待不再写“2 秒兜底/单行戳”，`LCOSCore+Lifecycle` 预热注释改为“覆盖层空窗口与启动图缓存”，`LCOSLaunchCoverWindow.h` 注释与实现一致。

## 4. 判据日志
- 覆盖层：`LCOS Launch: cover prepared wallpaper=.. page=.. scale=.. blur=.. bounds=.. t=..`、
  `LCOS Launch: cover curtain attached options=opaque t=..`；
  覆盖层不可用：`LCOS Launch: cover unavailable, cold curtain skipped`、
  `..: appearance curtain fallback skipped (cover unavailable)`。
- 揭盖：`..: appearance reveal deferred to 94% (e=..)`、
  `..: appearance live card alpha elapsed=..ms liveElapsed=..ms e=.. alpha=..`、
  `..: appearance timeout 5.0s no guest frame`、
  `..: appearance timeout 8.0s absolute cleanup`、
  `ready (frame+content settled)` / `timeout (waiting settle)` / `timeout (no first frame)`。
- 客进程：`LCOS Appearance: guest content settled reported frames=.. stable=.. rootSubviews=.. elapsed=..s t=..`、
  `LCOS Appearance: guest content settle timeout frames=.. stable=.. rootSubviews=.. elapsed=..s`。

## 5. 待真机验证（本版未在真机验证）
- 冷启动开场：覆盖层与 overlay/后台/边缘层的实际叠放顺序正确，导航条不穿透到覆盖层，真桌面不出现在覆盖层缝隙里。
- 冷启动观感：逐个应用录屏至少 2 次，点击后先看到与桌面一致的壁纸+页面收缩/模糊，再是卡片放大到全屏；不再出现启动图/白屏闪一下。对比热启动仍然只有透明卡路径。
- 揭盖：日志同时出现首帧戳与 `guest content settled reported`，随后 `ready (frame+content settled)`；覆盖层整层淡出 0.12s，四周无桌面/任务边缘缝隙。
- 异常路径：壁纸或页面快照失败时覆盖层用桌面底色；5s 无客画面兜底、8s 绝对清理、切后台/取消/返回桌面后覆盖层不残留。
