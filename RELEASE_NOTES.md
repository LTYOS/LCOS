# LCOS v1.0.218

主题：**后台手势输入改绝对位移测量（自己的位移历史＋客盾误差，有界延迟预测，删除 PD 积分）；拖动改连续槽位布局＋抓卡 1:1 抬起（删整排冻结平移）；收缩态左滑改折叠翻页；空白区补齐竖滑并统一渲染/锁轴。**

## 1. 根因

v1.0.217 真机反馈：上下与左右慢滑卡片仍抖动、不跟手；弹簧拉伸变成“只要滑动就有弹簧效果”；收缩态继续左滑 6/7 同步滑出屏幕而不是 6 盖 5、7 盖 6；后台卡片下方空白区左右手感不一致、不能上下滑动。读 `Background/LCOSBackgroundView.{h,m}`、`Core/LCOSBackgroundTouchBridge.{h,m}`、`Core/LCOSCore+Window.m` 与三份真机日志后确认：

- **不跟手/慢滑抖动**：`-commitBridgeDragForFrameWithLocalU:localV:` 用帧级 PD 跟踪器 `step=clamp(0.4×err+0.3×(err−lastErr), ±30pt)` 对滞后客盾 local 误差做积分，稳态滞后≈每帧手指位移÷0.4（60Hz 下 300pt/s 约 12.5pt、1500pt/s 约 62pt）。日志 32 次横向桥手势里卡片只走了手指位移的 63.7%–102.3%（中位 79.1%）；28 次普通横滑有 8 次按起点与屏幕边界推算实际手指位移已超物理上限 16–83pt（例 log1#546 `trans=203`+误差 84pt=287pt，起点 x=236 最多到 204pt），说明桥 local 相对宿主当前卡片位移至少滞后 1–3 帧以上；导数项遇到滞后/成批样本会反向修正。竖向只在收到 Moved 时更新：log1#406 按住 1.4s 卡片只到 11pt（手指约 57pt），停手后不再收敛；#456 `trans y=168` 但 `v=−53`。`±30pt/帧` 还砍掉了快滑。
- **每次滑动都有“弹簧/拉伸”**：拖动期间 `-displayRectForIndex:` 返回起手快照 `dragBaseRect+dragTranslationX`（整排刚性平移），松手 `-beginDeckSettleToPage:` 却把释放位置 0.35s 混合到目标页静止槽位；静止槽位非等距（0/26/106/335.2，一页 233.72pt），两者对不上，松手时每张卡修正量不同且方向相反。量化：log3#61（page1→0，右拖 161）可见卡 idx0 187→106(−81)、idx1 267→335(+68)、idx2 496→880(+384)；log1#303（page4→3，右拖 162）idx2 −136、idx3 −82、idx4 +67、idx5 +383；log3#88（page5→收缩，左拖 146）左侧三张 +146，idx6 −119。普通滑动 `over=0`，橡皮筋没在普通滑动误触发，观感来自这次释放归位。
- **收缩态左滑 6/7 同步**：`-applyHorizontalPageFromTrackedFinger` 在 `rawPage>maxU` 时改走越界分支，`dragFixedIndex=maxPos−2` 只固定槽 5，其余卡统一叠 `dragOverX`；日志 log2#60/#78 `over=−96/−94`、log3#94 `over=−47` 都是 6/7 同步左移。
- **空白区**：空白走宿主裸触摸（直接 1:1），卡片走桥 PD（中位 79%），且宿主 Moved 路径只改状态、没有 `requestRender`，拖动中只有松手才渲染；竖向锁轴时 `activeTouchCard==nil` 直接落到 `axis=none`（log3 空白区 21 次手势：9 次横向 deck、11 次竖向 `axis=none` 无效果）；另 1 次竖向被“80ms 后 3pt”放宽阈值误锁成 deck（#195 在 87ms 以 `(−4,3)` 锁横向，最终 `(18,−218)` 把 page 7 翻到 page 5）。

## 2. 改动清单

- **`Background/LCOSBackgroundView.h/.m`**
  - **输入绝对测量**：删除 `kLCOSAnchorGain/DerivativeGain/MaxStep/Deadband` 与 PD 积分。新增 12 帧 `dragGeomTimes/dragGeomX/dragGeomY` 记录拖动期间每帧渲染后被抓卡自己的实际位移；`-commitBridgeDragForFrameWithLocalU:localV:eventTime:predict:` 用桥记录自带 `time` 在历史里找参考位移 `ref`，`D = ref + (local−anchor)×起手卡宽/高`，直接作为手指位移（不积分误差）；时间戳无效/超窗时用最近 3 帧均值。横向/竖向在事件时刻用连续实测位移估速度并有界预测到当前：延迟最多 120ms、最多补 60pt、速度 <80pt/s 不预测，无新事件 35ms 后 30ms 内衰减回实测；Ended 用实测不预测。速度样本改为相对测量位移 + 事件时间（80–120ms 窗、±3000）。
  - **连续槽位布局**：`-deckSlotXForDelta:compactness:` 拆出普通/收缩锚点函数，`compactness` 扩到 0…2（1…2 为折叠段）；`-displayRectForIndex:` 拖动时普通卡走 `cardRectForIndex:deckPos:compactness:` 连续布局，桥抓到的卡按起手 rect + 手指位移 1:1 抬起（尺寸不变、z/alpha/标签保持起手槽位）；删除 `dragBaseRect/dragVisualActive/dragTranslationX/dragOverX/dragFixedIndex`。
  - **橡皮筋只留左端**：`-applyDeckProgressFromFinger` 仅 `rawPage<0`（最左端 p=0 继续右拉）叠 `deckOverscrollX=0.45×excess`（上限 200pt），松手回 p=0；右端收缩改由折叠段 `compactness 1→2` 表现，无拉伸；普通页间无越界。新增 `BG overscroll begin/end` 日志。
  - **收缩态左滑=折叠翻页**：折叠段槽 5 固定 x=0、槽 6 从 13→0 盖 5、槽 7 从中心 70.18→13 盖 6（z：7>6>5）；`-settleDeckWithVelocity:` 按普通翻页阈值：折叠进度 ≥0.5 页或左甩（v≤−300）落普通 4 槽（count≥4 为 `deckPos=maxPos−1,compact=0`；count=3 为普通末页），否则回弹收缩 5,6,7；`maxDeckU`=count+1，`currentDeckU`/`poseName` 支持 fold。
  - **空白区**：竖向锁轴无命中卡时绑定焦点卡为 `draggedPlacement`（上滑关闭/下拉回弹同一套规则）；宿主 Moved 补 `requestRender` 保证拖动中逐帧渲染；锁轴改 6pt 且主轴占优（|dx|≥1.3|dy| 或反向），去掉 80ms/3pt 放宽，删除 `axis=none` 分支；点空白/点卡逻辑不变。
  - **清理**：删除 `fingerPointForBridgeLocalU`（桥位移改 local 相对锚点换算）、`recordTrackerSampleAtTime`、`applyHorizontalPageFromTrackedFinger`、`trackLastErrX/Y`、`dragBaseRect/Valid`、`bridgeMapLogCount`、`anchorStartCenter` 等旧状态；所有 reset/exit/remove/activation 路径统一走 `resetDragVisualState`；头文件与注释更新为 v1.0.218。
  - 日志：新增 `BG track n=… event=… lat=… ref=(…) err=(…) D=(…) X=(…) v=(…) page=…`（每手势前 5 条 + 延迟 >80ms 或预测 >0.5pt）；`BG gesture end` 增 `D=(…)`、`BG deck settle` 增 `fold=…`、`BG gesture lock axis` 只有 deck/card。
- **`RELEASE_VERSION`=1.0.218；`RELEASE_NOTES.md` 整文件替换；`docs/` 同步**（INDEX/01/02/03/05；05-history 回写 v1.0.217 真机失败结果并新增 v1.0.218 条目；`03-lessons.md` 压缩到 12KB 内）。

## 3. 删除清单

- `Background/LCOSBackgroundView.m`：删除 `kLCOSAnchorGain`、`kLCOSAnchorDerivativeGain`、`kLCOSAnchorMaxStep`、`kLCOSAnchorDeadband`；删除 `dragVisualActive`、`dragTranslationX`、`dragOverX`、`dragFixedIndex`、`dragBaseRect`、`dragBaseRectValid`、`trackLastErrX`、`trackLastErrY`、`anchorStartCenter`、`bridgeMapLogCount`；删除方法 `applyHorizontalPageFromTrackedFinger`、`recordTrackerSampleAtTime:`、`fingerPointForBridgeLocalU:...` 与 PD 积分路径、右端 `dragOverX` 越界路径、`axis=none` 分支、`lockAxisWithDX:dy:time:` 旧签名；更新头文件与注释。
- **`docs/`**：`02-mechanisms.md` 后台交互段、`03-lessons.md` 第 28 条及超长压缩、`01-architecture.md` 触摸桥/后台描述同步为 v1.0.218。
- 未改：后台五层门禁、`LCOSBackgroundTouchBridge` 保序环协议、卡片静止槽位布局与视觉规格（普通 1–4、收缩 5,6,7、两张 6,7/8,9）、删卡 `reflowFromRect` 0.40s 补位、`LCOSShellController` 进退场/回调/边缘手势、启动时间轴/圆角/图标跟飞/导航条/桌面层序、惯性 T=0.30s 与 `|v|≥300` 规则；冷启动 `fullscreen corner confirm`、`main stall`、原生后台不在本版范围。

## 4. 判据日志

- `BG touch begin source=… x=… y=… card=… anchor=(u,v) page=…`
- `BG track n=… event=… lat=…ms ref=(…) err=(…) D=(…) X=(…) v=(…) page=…`：首 5 条与异常；`lat` 为事件到达延迟、`ref` 为历史参考位移、`D` 为实测手指位移、`X` 为显示位移（含预测）。
- `BG gesture lock axis=deck|card trans=… delay=… page=…`（不再出现 axis=none）
- `BG gesture end source=… trans=(…) D=(…) samples=… v=(…) anchorErr=(…) page=… over=… cancelled=…`
- `BG overscroll begin over=… page=…` / `BG overscroll end page=…`（只在最左端 p=0 右拉时出现）
- `BG deck settle pageStart=… page=… targetFloat=… targetPage=… toCompact=… fold=… v=… samples=… count=… pose=… over=… leftOver=… rightOver=…`（rightOver 表示进入折叠段）
- `BG deck settle end pos=… compact=…`；保留 `BG card drag y=… v=… samples=… remove=…`、`BG tap`、`BG reflow end`、`BG remove card animated`、`BG bridge stale/unmapped`

## 5. 待真机验证

- 慢拖（横/竖，约 200–300pt/s）：抓到的卡与手指位移一致（`BG gesture end` `trans≈D`，follow 97–103%），`BG track` 无反向步；停手 1 帧内追平（不再出现 1.4s 拖 11pt）；竖拖不上下跳、松手取消回位 0.45s。
- 快甩：速度来自实测位移，左右对称（T=0.30）；无 v/trans 反号与超屏位移。
- 滑动松手：普通页之间不再出现“有的卡左移、有的卡右移”的拉伸；只有被抓卡落槽。
- 弹簧：普通滑动/普通→收缩无 `BG overscroll begin`、`over=0`；只有最左端 p=0（含两张态 8,9）继续右拉有 0.45×拉伸并回端点；普通页 0 在 8 卡时右拉也会拉伸（按 iOS 最左端行为，若只要两张态请指出）。
- 收缩态继续左滑：槽 5 固定 ±1pt，槽 6 从 13 滑到 0 盖 5、槽 7 从 70.18 滑到 13 盖 6；过半页或左甩落普通 4 槽（`targetPage=maxPos−1, toCompact=0`），小拖回弹收缩 5,6,7（`toCompact=1`）。
- 空白区（卡片下方）：竖滑有 `axis=card` 且焦点卡跟手、上滑 >100pt 或 v<−800 关闭、下拉回弹；空白横滑与卡片同一套位移/落点；不再有 `axis=none`、不再竖滑误翻页。
- 回归：点卡/点空白/上滑关闭/右缘回桌面/删卡补位/两卡 6,7 与 8,9/门禁/标签/圆角；桥 `stale/gap/bad/unmapped` 仍 0。
