# LCOS v1.0.207

主题：**修复局部文字阴影真机不生效：删除 attributed/NSShadow 路径，改写到 `nameLabel.layer` 的黑色柔边阴影并记录实际 `layer.shadowOpacity`；把应用卡片/过渡圆角从系统物理圆角 62 统一收缩为显示安全半径（系统回报值 − 2，本机 60，回退 42），消除 iPhone 17 Pro Max 四角漏光；iOS 26+ Dock 改用公开 `UIGlassEffect` 系统液态玻璃，iOS 15–25 保留原高斯回退，两条路径不叠加。**

## 1. 根因与需求

- **A 局部文字阴影没有效果**
  - v1.0.206 真机反馈：冷/热启动稳定、启动图标动画和圆角收尾正常，但截图/照片里亮壁纸上的应用标签仍看不到黑色柔边阴影；`grid built`/`sample` 采样日志已存在，问题出在显示端。
  - 源码根因（`UI/LCOSAppIconView.m`）：`-applyLocalTextShadowIfNeeded` 在亮处只设置 `NSAttributedString + NSShadowAttributeName` 并赋给 `label.attributedText`，同时把 `label.layer.shadowOpacity` 归 0；真机上这条 attributed NSShadow 路径没有产生可见文字阴影。暗处分支又只是清空 attributedText/图层阴影，日志也只能看到开关值，没有实际图层参数。
  - 修复：删除整条 attributed/NSShadow 路径，`nameLabel` 初始化后始终是普通 `text`；亮处直接在 `nameLabel.layer` 写黑色阴影（`shadowColor=black`、`shadowOpacity=0.7`、`shadowRadius=2.0`、`shadowOffset=(0,1)`，`CATransaction` 关闭隐式动画），暗处 `shadowOpacity=0.0` 并清空 `shadowColor`；`label.layer.masksToBounds=NO`，标签和父视图都不裁剪。阈值 0.30、网格、采样、缓存与刷新时机不变。
  - 日志扩为 `LCOS AppIcon: local shadow app=... luma=... shadow=%d layer=%.2f rect=... t=...`，`layer` 是应用后实际读回的 `layer.shadowOpacity`，可直接区分“开关打开但图层没生效”。
- **B 客应用 62 圆角在 iPhone 17 Pro Max 漏光**
  - 真机反馈：冷启动收尾已正常，但客应用卡片/过渡圆角在 iPhone 17 Pro Max 上仍与物理屏幕圆角不匹配，四角出现漏光。
  - 根因（`Core/LCOSAppearanceBridge.m`）：`LCOSDisplayCornerRadius()` 原样返回 `UIScreen._displayCornerRadius`（本机 62），宿主卡片、启动遮罩与客窗口都用这个物理圆角值；四角边缘没有任何安全余量，面板/遮罩取整差一点就会在角上露底。
  - 修复：统一在 `LCOSDisplayCornerRadius()` 里先取系统值（读不到/≤1 回退 44），再统一减 2pt 安全余量后返回：本机 62→60，回退 44→42。所有显示圆角写入（`LCOSVirtualWindowCoordinator`、`LCOSLaunchCurtain`、`LCOSLauncherView`、`LCOSShellController`、`LCOSShellController+Edge`）都经该 helper，不在各处散写 60；半径比物理圆角浅，多填出来的面积由屏幕自身圆角裁掉。安全区顶部 62 不变。
- **C Dock 改为 iOS 桌面同款液态玻璃观感**
  - 需求：LCOS Dock 重新设计成接近 iOS 26 桌面 Dock 的液态玻璃材质。本版只改 Dock 材质，不补 Dock 图标（已确认）。
  - 源码根因（`UI/LCOSDock.m`）：旧实现无论系统版本都用私有 `UICustomBlurEffect` 高斯模糊，再叠加 3% 白 tint、1.2pt 渐变描边和 sheen；在 iOS 26 上没有使用系统 Liquid Glass。
  - 修复：按系统版本二选一。iOS 26+ 用 `if (@available(iOS 26.0, *))` 创建公开 `UIGlassEffect`（`effectWithStyle:UIGlassEffectStyleRegular`、`interactive=NO`）装进 `UIVisualEffectView`，`alpha=1.0`，layer 圆角 34、`kCACornerCurveContinuous`、`masksToBounds=YES`，只保留外层黑阴影；不再创建白 tint/edgeGradient/sheenGradient。iOS 15–25 把原高斯回退拆到 `-legacyGlassBlur` / `-setupLegacyGlassWithRadius:`，独立创建旧叠加层，两条路径互斥。先试 `.regular`，若真机偏灰再评估 `.clear`；层级、frame、高度、侧距、底部 inset、圆角 34 和外层阴影均未改。
- **v1.0.206 日志其他问题**
  - 上一版真机日志无真实 error，冷/热启动流程完整，无 `animation-skipped`/`unavailable`/超时；冷启建窗瞬时 `insets={31,0,3,0}` 后回到 `{62,0,34,0}`；`guest settings beat radius=62.0` 的每条 `applied` 只有 `frame`/`safeAreaEdge`、无 `cornerRadius`。这些本版不修，分别属于既有的建窗/安全区时序与日志字段范围，留待后续版本单独排查。

## 2. 改动清单

- `UI/LCOSAppIconView.m/.h`：删除 attributed/NSShadow 路径；`nameLabel` 始终普通 `text`，初始化只设 `layer.masksToBounds=NO`；`-applyLocalTextShadowIfNeeded` 改为写 `nameLabel.layer` 阴影并用 `CATransaction` 关闭隐式动画；日志增加 `layer=%.2f`；注释改为 CALayer 阴影。
- `UI/LCOSLocalTextShadow.m`：仅更新文件顶注（文字阴影由 `LCOSAppIconView` 写到 `nameLabel.layer`）；采样/阈值/缓存逻辑未改。
- `Core/LCOSAppearanceBridge.m/.h`：`LCOSDisplayCornerRadius()` 在回退 44 后统一 `MAX(0.0, radius - 2.0)`；头文件/实现注释改为 v1.0.207 显示安全半径契约。
- 圆角注释同步（仅注释，逻辑不变）：`Core/LCOSAppearanceBridge.m`、`Core/LCOSLaunchCoordinator.h/.m`、`Core/LCOSVirtualWindowCoordinator.m`、`UI/LCOSLaunchCurtain.h/.m`、`UI/LCOSLaunchTimeline.h`、`Background/LCOSBackgroundView.h/.m`、`Background/LCOSShellController.m`、`Background/LCOSShellController+Edge.m`。
- `UI/LCOSDock.m/.h`：按 iOS 26+/15–25 重写材质初始化；`blurView` 改名 `effectView`；`-setupLegacyGlassWithRadius:` 承载旧系统 blur/tint/edge/sheen；`layoutSubviews` 逐层判空；删除未使用的 `dockItems` 属性与 `#import <objc/runtime.h>`；新增 `#import "LCOSLogManager.h"` 与两行材质日志。
- `Background/LCOSBackgroundView.m`：仅把背景模糊注释改为“和 `UI/LCOSDock.m` 的旧系统回退路径、`UI/LCOSLauncherView.m` 同一套写法”。
- `RELEASE_VERSION`：`1.0.206` → `1.0.207`；`RELEASE_NOTES.md` 整文件替换为本正文。
- **文档同步**：`docs/INDEX.md`、`docs/01-architecture.md`、`docs/02-mechanisms.md`、`docs/03-lessons.md`、`docs/05-history.md`。

### 删除清单

- 删除 `UI/LCOSAppIconView.m` 中 attributed 文字阴影整条路径：`NSMutableParagraphStyle`、`NSShadow`、attributes 字典、`NSAttributedString` 赋值，以及 `label.attributedText = nil` / `label.shadowColor = nil` 旧开关写法；亮处不再把 `layer.shadowOpacity` 归 0。
- 删除 iOS 26+ Dock 的白 tint、`edgeGradient`、`sheenGradient` 创建（旧系统回退路径保留）；删除 `LCOSDock.m` 中 `blurView` 旧名和 `#import <objc/runtime.h>`。
- 删除 `UI/LCOSDock.h` 中无赋值、无读取的 `dockItems` 属性。
- 无整文件删除；无死代码/无调用声明残留（新拆出的 `-legacyGlassBlur` / `-setupLegacyGlassWithRadius:` 均有调用）。

### 未改项

- 文字阴影阈值 0.30、网格尺寸/采样/缓存/刷新时机、白色字色；未加其他阴影层。
- 安全区 `UIEdgeInsetsMake(62, 0, 34, 0)` 与安全区顶部 62；全屏落定归零的 0.5 秒节奏；`gesture-handoff` 不归零；`edge-cancel` 0.20s 回弹后 0.5s；其他 `sheetRadius`/图标/卡片圆角保持不变。
- Dock 的 frame、高度 110、侧距 16、底部 `bottomInset * 0.6`（无 inset 8）、圆角 34、外层阴影；`pageContainer` 层级与桌面页缩放 transform；启动快照路径；本版不补 Dock 图标。
- 启动时间轴、冷/热启动动画、图标跟飞、预热与 v1.0.206 的稳定性修复均保持原样。

## 3. 判据日志

- **文字阴影**：每个图标首次判据/开关翻转应见 `LCOS AppIcon: local shadow app=... luma=... shadow=1 layer=0.70 rect=... t=...`（亮区）或 `shadow=0 layer=0.00`（暗区/无壁纸）。`LCOS TextShadow: grid built ...` 与前 8 条 `sample #N ...` 仍照常输出，用来确认采样结果。照片对照亮处标签有黑色柔边、暗处没有。
- **圆角**：客窗口写入日志 `LCOS Appearance: host set guest corner radius=60.0 guest=...`（本机），回退机型应为 `42.0`；不再出现 62.0 的显示圆角写入。仍见约 0.5s 后 `guest corner zero scheduled radius=0 delay=0.50s reason=...` 与 `guest corner zero apply radius=0 ...`；`gesture-handoff` 保持 60 不提前归零。
- **Dock 材质**：iOS 26+ 首次创建应见 `LCOS Dock: material=system-glass style=regular interactive=0 radius=34.0 t=...`；旧系统见 `LCOS Dock: material=legacy-blur radius=34.0 t=...`，两者每次启动只会出现一条。
- **不回归判据**：冷/热启动仍应走完 `animation token installed` → `task animation armed`/`landed` → `appearance finish`；无 `fallback-4s`、无新 ips、无真实 error。

## 4. 真机验收点（`[待真机验证]`）

1. **A 局部文字阴影**：换亮/暗/混合壁纸，亮处应用标签出现清晰黑色柔边阴影，暗处无阴影；日志对应 `shadow=1 layer=0.70` 与 `shadow=0 layer=0.00`；换壁纸后采样重建、切页刷新正常。
2. **B 圆角漏光**：iPhone 17 Pro Max 上冷/热启动、卡片→全屏、回桌面、边缘手势往返，四角不再漏光/露底色；`host set guest corner radius=60.0`；安全区仍为 `{62,0,34,0}`，布局不跳；0.5s 归零观感与上一版一致；`gesture-handoff` 不提前归零。
3. **C Dock 液态玻璃**：iOS 26+ 见 `material=system-glass style=regular interactive=0`，Dock 观感接近 iOS 桌面液态玻璃且无白 tint/描边/sheen；桌面页缩放、返回手势帧率和启动快照中 Dock 的显示需重点确认；若偏灰再评估 `.clear`。iOS 15–25 见 `material=legacy-blur` 且旧外观不回归。
4. **不回归**：冷/热启动稳定、启动图标动画、圆角收尾时间、无启动图冷启、覆盖层销毁重建、任务切换均保持 v1.0.206 表现；无新 ips。
