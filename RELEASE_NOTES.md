# LCOS 1.0.171

## 圆角常驻不再重渲染 + 点击即播（应用启动图）+ 原生不再回弹

- **"还是有一点、画面会跳一下"**：几何在 v1.0.170 已经稳了（全场 956 / 62·34，一条 894 都没有），
  剩下的是客进程每次打开被**整窗重渲染两次**：起播时把窗口 + 根视图的 `cornerRadius/masksToBounds`
  改成 62，1.5 秒后"自愈"又清回 0——第二次正好发生在用户已经看着应用的时候。现在圆角**常驻**：
  只要 LCOS 管着这个应用就一直是 62，只有任务真退出、或退回 LiveContainer 原生界面时才写回 0
  （判据 `geometry unlocked reason=task-exit|native-exit`）。第二次以后打开一次整窗渲染都不发生。
- **宿主"什么都没变"的 settings 写入不再推给客进程**：0.30 / 0.60 秒的 chrome 复查每次都写一遍
  scene settings，客进程要为一次没变化的更新跑一遍。现在值完全相同就跳过（判据 `geometry settled noop`）。
- **新增客进程几何漂移判据** `guest geometry drift bounds=… insets=…`：每次打开采样 5 次
  （0.05/0.20/0.40/0.80/1.50 秒），只要尺寸或安全区真的变过一次就记一条——以后这类问题一眼可见。
- **冷启动"跟第二次一样"**：不再等宿主把窗口建出来才起播。手指点下图标的那一帧，就用
  **应用自己的启动图**（`LaunchScreen` storyboard，渲染后缓存在应用模型里）在 overlay 里按图标
  矩形放大到全屏；宿主窗口建好后 shell 接管，显示链接从这张卡的**当前进度**接着走，一帧不差。
  首帧到了交叉淡入真画面。取舍：原来等首帧是为了不闪白，现在有启动图盖着，门禁从 3 帧/0.12 秒
  放宽到 2 帧/0.08 秒；首帧戳等待期间直读文件（绕开 50ms 缓存）、轮询 8ms。
  拿不到启动图的应用退回"图标 + 平均色底"。
- **原生界面重复打开应用不再弹一下**：宿主 `MultitaskDockView.animateViewAppearance` 对"已经在跑的
  应用"会先缩到 `bringToFrontScale` 再弹回（Swift private func，swizzle 不到）。现在协调器带一个
  轻量看门狗：只在"桌面/后台都不在台上、也不是我们的出场动画"时，把登记过的任务视图上任何
  非 identity 的等比缩放直接归位（判据 `host transform cancelled scale=…`）。
- **顺手清掉的**：`guest corner skipped` 判据原来每次出场 7 个客进程各写一条共享日志，现在每个
  进程 3 秒最多一条；`-returnHome` / `-showBackground` 里失效的注释一并修正。
- **待真机验证**：① 连开同一应用 5 次不再有跳动（`geometry settled noop` 有、`guest geometry drift` 应无）；
  ② 冷启动第一次点击是否"点下就动"、卡片里是应用自己的启动图；③ 原生界面里重复打开应用不再回弹；
  ④ 三指下滑退回原生界面后，应用窗口恢复方角（`reason=native-exit`）。
