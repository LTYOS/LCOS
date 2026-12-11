# LCOS 1.0.162

## 出场缩放：动画期间连宿主的重排也挡掉，落位那一帧不再重排，圆角每帧确认遮罩

- **"缩放了两次"**：v1.0.161 只冻结了我们自己的结构式全屏，宿主那三个回调还在跑——`updateVerticalConstraints`、`setUpAppPresenter`、`windowDidLayoutSubviews`。前两个会把 44pt 窗口条那套约束重新装回去，内容在 0.26 秒里被重排成 912 高；动画结束 `finishAppearanceZoom` 又落一遍全屏，内容再变回 956——一前一后两次重排，眼睛看到的就是"像缩放了两次 / 全屏后再调一下"。现在：`updateVerticalConstraints` 在出场期间连原实现都不跑并记日志（`appearance blocked host vertical constraints`）；`setUpAppPresenter` 跑完原实现后**同一个 runloop** 里把全屏约束换回来并同步 layout（`appearance blocked host presenter rebuild`）；`finishAppearanceZoom` 不再做任何结构式全屏（几何已在起播前落定，动画期间也没人改得动）。
- **卡片没有弧度**：`masksToBounds` 以前只在摆起播态时写一次，0.26 秒里没有任何人再确认，宿主对自己 view 的圆角逻辑只要关它一次，之后半径写得再大也不会裁。现在每帧和 `cornerRadius` 一起写 `masksToBounds = YES`，并在收尾前打 `mask=%d radius0=… endRadius=…` 判据。
- **动画被截断**：`-appearanceTick:` 原来只要有一帧任务不在父视图上就立刻收尾（上一版第 7 个应用只播了 9 帧 / 0.153 秒，直接跳到全屏）。现在允许宿主短暂摘挂，连续 3 帧都挂不回去才收尾，并记 `appearance detached`。
- **等首帧期间不再开交互**：0.15 秒那次状态修复在 `appearanceLink` / `appearanceTask` 存在时直接返回，不会再在 `alpha=0` 时把任务打开。
- **背景不再多动一下**：0.34 秒那条桌面页兜底只在动画已经落定（`transform=1`）时才写 0.90，不再和第一帧那条动画重复。
- **判据日志**：`appearance blocked host vertical constraints` / `appearance blocked host presenter rebuild` / `appearance detached` / `task appearance animated … mask=N endRadius=…`。
