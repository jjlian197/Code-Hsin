# TASK-003 · 拆分爱弥斯 3D 伴侣前端并入 `aemeath-ios-remote`（先 iPhone，后 visionOS，最后剥离 Code-Hsin）

## 目标与可观察结果
- **用户希望完成的操作与可观察结果**：
  1. **Phase 1（iPhone 3D 伴侣舞台）**：在 `aemeath-ios-remote` 中建立跨平台 Swift Package `AemeathCompanion3D`（iOS 17+ / macOS 14+ / visionOS 1+），复用 `Code-Hsin` 经过验证的口型时间轴、行为状态机与触摸反应，并在 iPhone 端默认首页 [AemeathChatView.swift](file:///Volumes/D%20-%20Data/Xiaomi/aemeath-ios-remote/AemeathRemoteApp/AemeathRemote/Views/AemeathChatView.swift) 接入可折叠/可切换近景与全身的 RealityKit 3D 爱弥斯舞台（加载 `Aemeath.usdz` + 动作、实时语音口型同步、思考/说话姿态联动、拖拽旋转、轻触互动）。
  2. **Phase 2（visionOS Target 并入）**：给 `AemeathRemoteCore` 增加 `.visionOS(.v1)` 支持，在 `aemeath-ios-remote` 新增 visionOS Target，将空间爱弥斯与 Apple Music / 家居控制合而为一。
  3. **Phase 3（收尾剥离）**：等新端真机验收稳定后，从 `Code-Hsin` 彻底移除爱弥斯角色代码分支与 116 MB 私有资源（`Aemeath.usdz` + `Motions/`），让 `Code-Hsin` 回归纯粹的「心（Hsin）」专属项目。
- **范围外事项、假设及需决定的问题**：
  - **资源与隐私红线**：80 MB `Aemeath.usdz` 与 36 MB `Motions/` 属于私有受限资产，**绝不提交到 `aemeath-ios-remote` Git 仓库**；通过 `.gitignore` 严格隔离，并提供本机同步脚本 `scripts/sync-aemeath-3d-assets.sh` 供构建与真机安装使用。缺少私有模型时 App 必须优雅降级为纯文字/语音聊天，绝不崩溃。
  - **兼容约束**：iPhone 遥控器的搜索、正在播放、歌词、场景、设备配对及无 3D 时的聊天/语音功能必须 100% 保持可用、0 回归；Phase 1 期间**暂不动 `Code-Hsin` 中的爱弥斯资源与代码**，确保零空窗期。

## 受影响层级、接口约定与数据归属

| 层级 | 涉及仓库与路径 | 职责与边界 |
| --- | --- | --- |
| **跨平台 3D 核心包** | `aemeath-ios-remote/AemeathCompanion3D/`（新建 Swift Package） | 平台无关的口型包络（`SpeechMouthTimeline`）、平滑器（`SpeechMouthSmoother`）、行为/眨眼/环顾/冷却（`CompanionBehavior`）、舞台状态机（`CompanionStageState`）、爱弥斯触摸短句（`AemeathTouchPhrases`）与 `XCTest` 单测 |
| **核心网络包** | `aemeath-ios-remote/AemeathRemoteCore/Package.swift` | 补充 `.visionOS(.v1)` 平台声明，保持 iOS/macOS 现有 API 与单测 0 变更 |
| **iOS 音频桥接** | `aemeath-ios-remote/AemeathRemoteApp/AemeathRemote/AudioIOController.swift` | 暴露当前播放中的 `AVAudioPlayer` 实时进度（`currentPlaybackTime`）与对应 `SpeechMouthTimeline`，供 3D 舞台按真实播放时钟驱动五元音口型 |
| **iOS 3D 舞台与聊天页** | `aemeath-ios-remote/AemeathRemoteApp/AemeathRemote/Views/Aemeath3DStageView.swift`（新建）与 `AemeathChatView.swift` | `ARView(cameraMode: .nonAR)` 加载 `Aemeath.usdz` + `Motions/` 动画与 `BlendShapeWeightsComponent` 口型/眨眼/环顾、拖拽旋转、触摸动作、近景/全身切换与收起/展开开关 |
| **私有资产同步与忽略** | `aemeath-ios-remote/.gitignore`、`scripts/sync-aemeath-3d-assets.sh` | 忽略 `AemeathRemoteApp/AemeathRemote/Resources/{Aemeath.usdz,Motions}`，本机一键同步私有资源进 Xcode Bundle |

## 实施顺序及可独立验收步骤

1. **Phase 1a · 创建 `AemeathCompanion3D` Swift Package 与单测**
   - 移植并清理角色无关的口型/行为/状态机代码，接入 `swift test` 全绿；同步为 `AemeathRemoteCore` 补充 `.visionOS(.v1)` 声明并复跑 `swift test`。
2. **Phase 1b · 接入 iOS 端 `Aemeath3DStageView` 与 `AemeathChatView`**
   - 扩展 `AudioIOController` 暴露播放时钟与口型时间轴；实现 `Aemeath3DStageView`（RealityKit nonAR 场景 + 灯光 + 相机取景 + 动画切换 + BlendShape 口型/眨眼 + 触摸互动 + 缺失资源优雅降级）；在 `AemeathChatView` 顶部集成可折叠/可切大小的 3D 伴侣舞台。
3. **Phase 1c · 配置私有资源同步脚本、Xcode 工程引用与编译验证**
   - 更新 `.gitignore` 与 `AemeathRemote.xcodeproj`，运行本机资源同步脚本，完成 `swift test`（双包）与 `xcodebuild`（`iphonesimulator`, `CODE_SIGNING_ALLOWED=NO`）编译验证。
4. **Phase 1d · iPhone 真机验收**
   - 真机安装验证 3D 爱弥斯外观/打光、待机呼吸/眨眼、文字/语音对话口型同步、触摸动作、收起/展开与键盘联动、热度和帧率表现。
5. **Phase 2 · 扩展 `aemeath-ios-remote` 的 visionOS Target**：**已跳过（2026-12-29 用户决策）**——AVP 端后续仅保留使用「心（Hsin）」，不再在 `aemeath-ios-remote` 维护 visionOS Target。
6. **Phase 3 · 从 `Code-Hsin` 彻底剥离爱弥斯代码与 116 MB 私有资源**：**已完成（2026-12-29）**——私有资源已无损迁移至 `/Volumes/D - Data/Xiaomi/aemeath-3d-assets/`（同步更新 `aemeath-ios-remote/scripts/sync-aemeath-3d-assets.sh`），`HsinVision` 已移除爱弥斯分支与资源引用，回归纯「心（Hsin）」一/二阶段。

## 验收矩阵

| 前置条件 | 操作 | 预期结果 | 实际结果与证据 |
| --- | --- | --- | --- |
| 离线开发环境 | 运行 `AemeathCompanion3D` 与 `AemeathRemoteCore` 的 `swift test` | 全部单测通过，覆盖 PCM 五元音口型、平滑器、触摸冷却、舞台状态转换 | ✅ 已通过：`AemeathCompanion3D` 5/5 通过（0.044s）；`AemeathRemoteCore` 41/41 通过（0.042s） |
| iOS 模拟器（无/有私有资源） | 编译并检查缺省降级与资源加载路径 | `xcodebuild` 编译 0 错误；无模型时优雅降级不崩溃，有模型时正常加载 `Aemeath.usdz` 与 `Motions/` | ✅ 已通过：`xcodebuild -scheme AemeathRemote -sdk iphonesimulator CODE_SIGNING_ALLOWED=NO` `BUILD SUCCEEDED`（新增 3D 代码 0 告警）；Bundle 已包含 `Resources/Aemeath.usdz`（80M）与 `Resources/Motions/`（36M），且 `git status -uall` 确认私有资产已被 `.gitignore` 完全隔离 |
| iPhone 真机已配对 Mac 网关 | 打开默认首页「爱弥斯」发文字与语音、点播报、触摸角色、拖拽旋转、收起/展开舞台 | 3D 爱弥斯随真实音频实时张嘴对口型、思考/说话动作切换自然、触摸触发动作与短句、键盘弹出不遮挡输入框 | ✅ 已通过（TestFlight `1.0 (Build 12)` 真机验收满意：已修复动作切换直接 handoff、全身 70% 窗口取景、近景留头顶余量、双指缩放与拖动、移除下眼睑 `smile` 变形并修复 `m21/m23/m24` 胸甲下缘误镂空） |
| iPhone 其余 4 个 Tab | 搜索、正在播放、歌词、场景、设备页 | 与改动前完全一致，0 回归 | 用户验收满意并已推送远端 |
| `Code-Hsin` Phase 3 剥离验证 | 迁移 116 MB 爱弥斯私有资源、移除 `HsinVision` 爱弥斯分支与资源引用，运行 `engineering/check.py` 与 `xcodebuild -scheme HsinVision -sdk xrsimulator` | Python/Swift 检查全绿；`HsinVision.app` 仅打包 `Characters/{HsinFirst,HsinSecond}` | ✅ 已通过：Python 94 tests OK（6 skipped）；Swift 8/8 PASS；`HsinVision` visionOS 模拟器 `BUILD SUCCEEDED`（Bundle 无 `Aemeath.usdz` 与顶层 `Motions/`） |

## 交付与交接
- **当前状态**：**DONE（2026-12-29）**——Phase 1（iPhone 3D 伴侣舞台）已通过 TestFlight `1.0 (Build 12)` 真机验收并推送远端；Phase 2（visionOS Target）按用户决策跳过；Phase 3（剥离 `Code-Hsin` 中的爱弥斯分支与 116 MB 私有资源）已完成并验证通过。
- **资产独立来源**：爱弥斯私有 USDZ 与动作已迁移至本机 `/Volumes/D - Data/Xiaomi/aemeath-3d-assets/`，供 `aemeath-ios-remote/scripts/sync-aemeath-3d-assets.sh` 使用。
- **回退方式**：`aemeath-ios-remote` 与 `Code-Hsin` 改动均独立提交，可按 commit 回退；私有资产无损保留在独立目录。
