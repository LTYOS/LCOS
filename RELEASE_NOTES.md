# LCOS 1.0.160

## 出场缩放：有画面才起播，三个差异全部收敛到"像第 2、3、4 个那样"

- **第一个应用没有动画**：图标矩形是按 `appModelForTask:` 的 bundle 去取的，而这个映射来自 `LCOSSwitcherAppIndex`——它是第一次启动完成之后才由 `prepareAppIndex` 建出来的。第一次打开应用时模型是 nil，`consumeLaunchIconFrameForBundleIdentifier:` 又"先清零再校验"，把刚记下的矩形一并清掉，兜底分支也要求模型非空，于是退到 0.92 中心缩放（92%→100%，肉眼等于没有动画）。现在模型缺失时退到这次启动请求自己的 `pendingVirtualApp`，消费改成"先校验后清零"，传空 bundle 也认当前记录（仍受 6 秒 TTL 约束）。
- **部分应用闪白、部分"没有动画"**：起播时窗口里还没有画面，白纸被放大。现在客进程在应用变为活跃后挂一条显示链接，第二帧回调（首帧已经提交）时把时刻写进 App Group 的 `appearance.firstframe`；宿主起播前最多轮询 0.6 秒，有画面才起播。画得快的应用几乎立刻起播，画得慢的最坏也只是退回原来的行为，不会白闪。
- **从后台重开时放大不流畅**：窗口里已有真实画面，圆角 + 遮罩等于每帧一次离屏裁切，再叠加 0.164→1 的重采样就掉帧。现在只有空白窗口（新启动）才做圆角，已有画面的窗口只写 transform/center/透明度。
- **重开时"上面和下面的布局被调了一下"**：出场期间 `applyStructuralFullscreenToWindow:` 整段提前返回，连隐藏窗口条和重装约束都跳过了；宿主自己的 `updateVerticalConstraints` / `setUpAppPresenter` 在这段时间把 44pt 的条装回去，内容被挤开，动画结束再弹回来。现在只跳过几何写入与强制布局，约束与 chrome 照常执行；`assertSystemChromeForWindowIfNeeded:` 也不再整段返回。
- **判据日志**：`appearance content ready (first-frame)` / `timeout (no first frame)` / `appearance start … contentReady=N live=N` / `guest first frame reported`，下一份日志能直接看出每次是等到了首帧还是超时起播。
