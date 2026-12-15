# LCOS v1.0.182

主题：把"打开应用 / 回到桌面"的动画收成**一条时间轴**，并把后台背景从两层材质换回**一层高斯模糊**。

## 一条时间轴：UI/LCOSLaunchTimeline.h/.m（新增）
- 0 = 图标位、0.62 = 后台焦点卡（`LCOSSwitcherCardScale` 0.681 在 ease-out 曲线上的进度）、
  1.0 = 全屏；时长 0.24 秒。
- 出场卡关键帧、卡底淡入、热启动应用画面、回桌面落地、桌面页收缩全部引用这里。
- 以前 `0.24` / `0.62` / `1-(1-t)^3` 在协调器、出场卡、壳的显示链接、回桌面四处各写一份。

## 冷启动"卡片边缘闪一下"
1. **卡底透明度改跟卡的缩放同一条 CA 曲线**（同一组 30 段 keyTimes）：e = 0.15 才开始、
   e = 0.62（后台焦点卡大小）正好不透明。以前是独立的 0.066 秒 UIView ease-out 定时器，
   第 2 帧就 56% 黑、第 4 帧 88%，而那几帧卡片才 138×300、图标还满亮——卡的两条上下边
   是在图标周围"啪"地出现的。
2. **图标淡出提前**：起播第一帧就开始、0.03 秒走完（以前 0.02 秒起、0.06 秒才没，
   和卡底不透明几乎同一刻，真机上就是"图标一直亮着放大，到卡变黑才走"）。
3. **揭卡门禁加两条**：首帧戳同一行带上客进程那一帧的安全区，宿主判"已按全屏安全区排好"
   并且任务视图已落成整个父视图（440×956）才揭卡。客进程第一帧常常排在 `{31,0,3}` /
   `{0,0,34}` 上，0.05–0.20 秒才 drift 到 `{62,0,34}`，在这之前揭卡露出来的就是它正在
   重排的那一帧。结构式全屏第一次落点若是 `{{0,62},{440,894}}`，揭卡前 re-assert 一次并记判据。

## 热启动：到最小卡片就实心
- 应用画面的淡入从"接管起 0.12 秒"改成**进度驱动**：从接管那一帧的 seed 到里程碑 0.62
  正好 1.0。真机日志接管在点击后 33–48ms（e = 0.356–0.492），旧时间轴要到约 160ms 才 1.0，
  而卡片 66ms 就已经是最小卡片——"到最小卡片应用画面还没到不透明、图标淡出后画面才出来"就是它。

## 回桌面：图标只留一份 owner
- 不再另建"图标副本卡"：真桌面图标在同一个 0.24 秒动画块里从 1.0 缩到 0.94（`kLCOSHomeLandingScale`），
  落地后在 0.20 秒内长回 1.0。副本（0.94）压在真图标（1.0）上、最后 0.11 秒露 6% 边、
  落地那一帧真图标又被掰到 0.94——"卡片图标挡住了桌面图标的缩小放大"就是这条。
- `homeModel` 先查任务记录（新增 `-attachAppModel:toTask:`），不再依赖 168ms 才建好的后台索引；
  取不到模型就不做落地动画，不再出现"半份动画"。

## 后台背景：一层高斯 + 10% 压暗
- 从 `UIBlurEffectStyleSystemThinMaterialDark` 换成 `UICustomBlurEffect`（半径 18）+ 10% 黑；
  私有类拿不到时退回 `UltraThinMaterialDark`。material 自带暗色 tint 且半径远大于 iOS，
  背景里图标连色块都不剩。
- 进后台时把桌面自身那层 26pt 模糊归零：它只在"打开应用"时拉满、回桌面才归零，
  从应用直接右滑进后台还是 1.0，会和后台材质叠成两层模糊。

## 判据
- `LCOS Launch: frame i=0..5 scale=… base=… icon=…`（起播前 ~100ms 的逐帧实渲染值）。
- `curtain up … iconFade=0.03@0.00 baseAlpha=1@0.62`。
- `appearance live base seed=0.452 e=0.620 alpha=1.00 milestone=0.62`。
- `appearance content ready … insets={62,0,34} settled=1 geometry=1`。
- `appearance reveal geometry fixed applied=… frame=… bounds=…`。
- `home shrink … landing=0.146 model=1`。
- `LCOS BG: backdrop blur=18 dim=0.10 custom=1`。
- `appearance stamp reset=1 exists=1 err=0`。

## 删除与合并
- 删除 `LCOSCurtainBaseFadeDuration()` 与协调器里的 `kLCOSCurtainCardMilestone`（并入 `LCOSLaunchTimeline`）。
- 删除 `LCOSLaunchCurtain -fadeBaseIn:`，换成 `-fadeBaseInAlongScaleCurve`。
- 删除 `LCOSLaunchCurtain -revealIconIn:delay:`（回桌面不再需要图标副本）。
- 删除 `LCOSLaunchCoordinator` 里的 `kLCOSCurtainDuration`（改用时间轴常量）。
- 删除 `LCOSShellController` 里的 `kLiveBaseFadeIn`（热启动改成进度驱动）。
- 删除 `-finishTransitionHome:` 里的图标副本卡（`curtainWithBaseImage:icon:opaqueBase:` 那一整段）。
- 删除 `SystemThinMaterialDark` 与写死的 0.06 压暗。
- `guest geometry drift` 探针改成"一次出场只留一条"，同一条 drift 不再在同一秒出现两次。
- `prepareAppIndex` 时机不动：真机日志里那 168ms 落在应用前台第 5 秒、不在 LCOS 动画里；
  本版只断掉"回桌面依赖索引"，分批建索引留到下一版。
