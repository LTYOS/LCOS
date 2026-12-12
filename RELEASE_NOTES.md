# LCOS 1.0.163

## 出场缩放：恢复 159 的实心长大曲线，圆角改推给客进程 scene

- **"不流畅 / 缩放时又调整了一次"**：v1.0.160 为了压住白色首帧，把透明度从 v1.0.159 的
  `MIN(1, e * 1.8)`（约 61ms 就完全不透明）改成了整段淡入 `(e - 0.25) / 0.75`，到最后一帧才实。
  首帧门禁稳定生效后，它成了和 159 唯一的可见差异：真机 0.15s 时 `alpha` 只有 0.83–0.88，
  透过去的桌面还在同时收缩 0.9，看起来就是"缩放中途又调整了一次"。
  现在首帧已就绪（`contentReady=1`）时恢复 159 的曲线，卡片实心长大；只有等不到首帧的兜底
  （`fast=1`）继续用后半段显形，避免白纸长大。
- **"卡片没有弧度"**：客应用的画面是另一个进程里的 scene（宿主用 `_UISceneHostingController` 托管），
  宿主 view 的 `cornerRadius / masksToBounds` 裁不到它——v1.0.162 日志里 17 次打开全部
  `mask=1 radius0=98.4`，仍然方角，原因就在这里。画面自己的圆角由 scene 设置里的
  `cornerRadiusConfiguration` 决定，而宿主只在窗口创建时按窗口态设过一次（10pt）。
  现在 `-pushAppearanceSceneRadius:forTask:` 把半径直接推给客进程的 scene：起播推 98.4，
  逐帧半径变化 ≥4pt 时再推（约 10 次），收尾推 0。
- **判据日志**：`task appearance animated … scenePushes=N reason=complete|detached|watchdog|…`
  能直接看出收尾是谁触发的（上一版有一次只播 9 帧 / 0.202s 找不到来源）；
  `APP live` 追加 `scene=… content=…`，下次能判定内容有没有在缩放中途被重排。
