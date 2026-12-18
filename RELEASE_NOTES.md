# LCOS v1.0.189

主题：**交接交绝对锚，卡和壳从此走同一条时间轴。** 冷启动"放大到全屏又缩一下再全屏"，
同一张卡被两只钟驱动：卡的关键帧锚在**点击**（CA beginTime），壳的显示链接锚在**第一帧**；
交接时只交了"已经走了多少"、没交"0 点在哪"，壳只好拿自己的第一帧反推基准，模型于是
整体落后"交接 → 首帧"这段差（实测 66–68ms）。落地撤关键帧那一帧，屏幕就回退一次。

## 冷启动落地回退（闪屏）
- 现象（逐帧）：卡片放大到全屏后又缩回去再放大。宽度序列 852 → 738 → 886px，
  progress 0.955 → 0.802，曲线行程回退 49ms；整趟从最小卡片到全屏 283ms（设计 230ms）。
  热启动同一处也有，幅度小些。
- 根因（两条，凑一起才成立）：
  - `Core/LCOSLaunchCoordinator.m -takeLaunchCurtainWithElapsed:` 交接时**立刻**
    `stopScaleAnimation` + `applyScale:`，把卡按"按行程算出的几何"写死。冷启动交接发生在
    点击后 121–175ms，卡此刻还在 CA 上跑到全屏的路上——撤帧等于把它冻在那一格，
    等壳的第一帧来续。
  - `Background/LCOSShellController.m -appearanceTick:` 第一帧用
    `appearanceStartTime = now - appearanceTapElapsed` 反推基准。`now` 是壳的第一帧，
    不是交接那一刻：显示链接的第一次回调只能排在交接那一轮 runloop（task active /
    window preference / fullscreen re-assert / handoff complete）之后，实测晚 66–68ms。
    模型因此比卡落后 66ms，撤帧后卡被写回 66ms 前的那一格。
- 修法：交出**绝对锚**，交接不再写几何。
  - `UI/LCOSLaunchCurtain.h/.m`：起播关键帧的 `animationBeginTime` 公开为只读；新增
    `-handOverFromAnimationWithScale:center:` —— 同一 `CATransaction` 里读回呈现层缩放 →
    撤关键帧 → 写模型 → commit → `flush`，撤帧和写值一起上屏，中间不插帧。
  - `Core/LCOSLaunchCoordinator.m -takeLaunchCurtainWithElapsed:` 只交时间（起播到现在、
    已扣 FirstFrameDelay），删掉几何计算 / `stopScaleAnimation` / `applyScale:`。
  - `Background/LCOSShellController.m`：交接时把 `curtain.animationBeginTime` 存进
    `appearanceAnchor`，第一帧以它为基准算 `elapsed = now - anchor`；撤帧写值走
    `-handOverFromAnimationWithScale:center:`。只有"没有点击卡"的兜底路径才从第一帧起算。

## 判据日志（新增 / 改名）
- `LCOS Launch: curtain adopted ... elapsed=124ms sinceStart=174ms anchor=...` —— 交接只交
  时间；`elapsed` 是时间轴时间（已扣 50ms 首帧冻结），`anchor` 是卡那条轴的 0 点。
- `appearance first tick elapsed=...ms anchor=1` —— 首帧算出的时间轴时间；`anchor=0`
  说明走了"居中等首帧"的兜底路径。
- `appearance handoff gap=...ms ca=... model=... d=...` —— **本版核心判据**：`gap` = 首帧比
  交接晚多久（正常 10–20ms）；`ca` = 撤帧前 CA 呈现的缩放，`model` = 写进去的值，
  `d` 应 ≤0.005。`d` 大就说明两边的 0 点还没对齐。
- `appearance backstep e=... was=...` —— 模型回退才打；本版应为 0 条。
- `LCOS Launch: card base image set/absent` —— 卡底最后是启动图还是黑卡。
- 改名：`appearance start ... sinceStart=`（原 `tap=`）、
  `task appearance animated ... elapsed=...s adopted=...ms`（原 `fromTap=` / `tap=`），
  `appearance first tick elapsed=`（原 `tap=`）。

## 删除与合并
- 删掉交接里的几何计算、`stopScaleAnimation` 与 `applyScale:`：把卡摆到某一格这件事
  只剩壳的第一帧一个写入口。
- `UI/LCOSLaunchCurtain.m -applyScale:` 与新增的交接共用私有 `-writeScale:center:`；
  `-stopScaleAnimation` 从公开头文件收回类扩展（唯一调用方是交接）。
- 本版**不动**：曲线与时长（0.34s）、`e >= 0.999 → 1.0` 钳制、揭示 0.90 门槛、
  1.0.188 的落地安全区单一来源、`LCOSLaunchTimeline`、回桌面与后台路径。

## 待真机验证
- 冷启动、热启动各 3 次：卡片一次放大到全屏，落地后不再"缩一下再全屏"。
- 抽帧：宽度序列单调不减（≤2px 抖动），首次可见到全屏 ≈340ms + ≤2 帧。
- 日志：`appearance handoff ... d=` ≤0.005、`gap=` ≤17ms；`first tick ... anchor=1`；
  `appearance backstep` 0 条。
- 回桌面、后台卡片路径（未改）表现不变；热启动全屏时间不变慢。
