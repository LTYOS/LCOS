# LCOS 1.0.169

## 后台卡片沿用同一套几何 + 首开即时反馈 + 挂掉的应用不再拖死桌面

- **"有的应用从后台打开、内容跳一下"**：客进程在后台是 `440×894 / 顶部 0`（LiveContainer 的
  `-updateWindowedFrameWithSettings:`），每次从桌面/卡片打开都要先改回 `956 / 62·34` 再排版。
  轻的应用一帧排完看不出来，重的应用把这次重排丢进放大动画里，就是"内容跳了一下"。
  现在进后台**不再解锁几何**：卡片就是这张全屏任务视图缩小后的样子，客进程在后台也保持
  `956 / 62·34`，从后台打开不再有任何一次重排。解锁只留回桌面、退回原生界面两条路。
- **宿主的"最大化 / 窗口化"两条路在锁定期间整段跳过**：只挡 scene settings 不够——容器自己
  被 0.3 秒动画搬成 894，客进程按 956 画的画面就会被裁掉底下 62pt（"卡片变短"）。
  `-updateMaximizedFrameWithSettings:` / `-updateWindowedFrameWithSettings:` 在几何锁定期间
  只把容器拉回全屏，不启动宿主的搬运动画。
- **scene settings 就地合并**：以前是"先让宿主写进去、再发第二次 update 改回来"，客进程会收到
  两次 update，重的应用先按 894 排一遍版再改回 956。现在在同一次 update 里把尺寸与安全区覆盖回
  锁定值，客进程只收到一次、值也没变，一次重排都不会发生（判据：
  `geometry merged into host scene update frame=… insets=…`）。
- **首次从桌面打开"点了有点延迟"**：这段等待是客进程冷启动 + 首帧门禁，本身去不掉，但以前
  **整个等待期屏幕上什么都不动**（桌面页 1.0→0.90 也被推到出场第一帧）。现在手指点下应用的那一刻
  桌面页就开始收缩，屏幕上立刻有反馈；出场那条显示链接只在页面还没收缩时补一次，不会重起动画。
  新增判据 `deep link dispatch … tap=…ms`、`appearance start … tap=…ms`，把
  "点 → dispatch → 宿主回调 → 首帧 → 起播"整段量出来。启动失败会顺手把桌面页还原成 100%。
- **"有一个应用后面打不开"**：那个应用打开 1 秒后客进程自行退出，此后每次点击宿主都回
  `deep link accepted=1` 却再也不建窗口。原因是客进程退出时我们只把任务视图摘掉，没有销毁它的
  多任务窗口场景，宿主 SwiftUI 认为同一个 UUID 的窗口还开着，`openWindow(value: 同一 UUID)`
  只把那个空窗口提到前面。现在客进程真的退出（`isAppRunning == NO`）时会请求销毁该窗口场景
  （只对 application role，且排除 overlay / 桌面所在的宿主主场景），判据
  `destroying guest window scene …` / `guest window scene destruction failed …`。
- **顺手清掉的残留**：进后台前给 8 个任务各跑一遍 `reassertFullscreenForTaskView` 的整段删除
  （几何锁着，宿主写不进去，只剩 8 次布局开销）；`layout during page scale animation` 判据挪到
  尺寸短路之后，只在真的重排时记录。
- **待真机验证**：① 从后台打开重应用不再跳；② 冷启动首开点击到出画面；③ 打开一个应用再退出、
  立刻重新打开；④ 进后台看卡片画面是否完整（下边不再被裁）。
