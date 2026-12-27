# 心 · Hsin 项目交接与改进路线

更新于 2026-12-27，覆盖 Windows、macOS 和 Hsin Spatial（visionOS）。近期重点是 Apple Vision Pro（下文简称 AVP）。

**先用 TestFlight 的 Build 47 完成一次从安装到真实房间互动的验证，同时保全源码。** 当前最值得回答的问题是，用户换到 TestFlight 后，能否保留设置、顺利连接角色、在定位中断后继续使用。先记录阻碍这条流程的具体问题，再决定下一版改什么。

## 版本与交付证据

| 对象 | 已确认 | 仍需确认 |
| --- | --- | --- |
| Windows | [v1.3.0 已发行](https://github.com/jjlian197/Code-Hsin/releases/tag/v1.3.0) | [v1.4.0 计划](ROADMAP.md)中的跑步等源码改动尚不能按已发行功能介绍 |
| macOS | Apple Silicon 源码与 arm64 应用包做过实测，Mac 同时承担 AVP 网关 | [签名、公证、Spaces 与外接屏](MACOS_STATUS.md)，本机推理仍需单独验证 |
| visionOS 1.0.0 (43) | [用户认可的正式基线](VISIONOS_RELEASE_BUILD43.md)，心一形态起停和换脚体验获确认 | 该结论只覆盖已体验的范围，不能推及另外两个模型或所有房间 |
| visionOS 1.0.0 (47) 开发包 | 11 月 8 日 AVP 覆盖安装后 16 项设置保持一致，心一形态通过 13 项面板实体检查 | 当时远程启动超时，真人捏合和步行舒适度尚待验证。旧开发签名已过期 |
| visionOS 1.0.0 (47) 内测包 | 12 月 27 日通过 Xcode Organizer 上传成功，仅限 TestFlight 内部测试 | 最后一次 Apple 回执为 `PROCESSING`。处理完成、测试权限、安装及首次启动均需分别核实 |

### 接手时先查这里

- [App Store Connect → Hsin Spatial → TestFlight](https://appstoreconnect.apple.com/apps/6852768945/testflight) · visionOS · `com.hsin.spatial` · SKU `hsin-spatial`。上传回执为 `11c60140-f742-49c6-9c0d-075663ea890f`。
- 本机归档在 `.runtime/testflight47/HsinVision.xcarchive`。同目录的 `upload.log` 记录首次命令行上传因缺应用记录而失败。随后 Skydive 通过 Xcode 创建记录并完成上传，最终回执为 `UPLOAD SUCCEEDED with no errors`。不要因旧日志重复上传 47。
- 分支 `codex/visionos-port`，交接前 HEAD 为 `c62a860`。写本文前有 20 个已跟踪文件修改、86 个未跟踪文件，包含 Swift 空间模块、网关、测试和文档。**仅检出 HEAD 无法还原 Build 47**。现有归档可用于核对成品，不能恢复全部源代码。

## 下一轮工作顺序

以下是建议优先级，尚未排期。下一次确需上传时再核对 Apple 端的构建号，若 47 仍为最新则建议使用 48。

### P0 · 保留可复现版本，验证首次安装

1. 从仓库根目录运行 `git status --short --untracked-files=all` 和 `git diff --stat`，同时检查新增文件。按 Xcode 工程引用、Swift 源码、Python 网关、工具与测试整理清单，审查后做本地版本快照。在快照完成前避免清理工作区或覆盖未提交文件。
2. 单独保留私有资源的生成步骤、输入版本和哈希清单。上传前比对过原开发候选与当时资源目录，43 个 USDZ 和 77 个 JSON 内容一致。后续应在独立目录按[资源说明](VISIONOS_HSIN_ASSETS.md)重建并核对。原模型、贴图、私有动作、密钥、个人配置及归档不放入 Git。此次授权仅覆盖内部测试。
3. 在 Apple 后台按平台和构建号查状态。若处理失败，先保存错误原文；若已处理但设备看不到，先查合规提示和本人内部测试资格。保留已有设置，记录安装前后角色、面板位置、网关连接及权限变化。不要在记录中保存令牌。
4. 在 AVP 从 TestFlight 启动，先不开麦、不扫描房间，检查体积窗口、心一形态加载、触摸和设置重开。再主动进入空间模式。若无法启动，优先收集系统版本、时间、崩溃报告与复现步骤。

**完成标准**　另一位开发者可从快照和独立私有资源完成 Release 构建；测试者能从 TestFlight 安装、启动并再次打开应用。两项分别登记。

### P1 · 先验证心一形态，再扩大测试范围

按下表顺序跑同一条路线，保持房间、模型大小、物理设置一致。遇到异常先记下上一个成功动作，每次只改变一个条件。完整用例见 [AVP 验收清单](VISIONOS_M5_AVP_ACCEPTANCE.md) 和 [M5 状态](VISIONOS_M5_STATUS.md)。

| 场景 | 操作与预期 | 问题优先排查位置 |
| --- | --- | --- |
| 随身面板 | “更多 → 界面大小与位置”中步行、转头，展开互动菜单后捏合把手。拖动时暂停跟随，松手后相对位置稳定。切换固定、召回、重开，角色位置不受影响 | `SpatialPanelLayout.swift`、`ImmersiveCompanionView.finishPanelDrag()`。先分清面板漂移和角色移动 |
| 定位中断 | 在地面或桌面摆放，离开再回到空间。定位失效时面板冻结，召回等待恢复。角色恢复锚点后须重新获取支撑，不能沿旧路线自动走 | `SpatialTrackingController.swift`、`SpatialAnchorPersistence.swift`、`CompanionStore.configureRoomCallbacks()` |
| 房间与路线 | 主动开启扫描，分别试窄桌、重叠地面、未知空隙和障碍。可用地面应可到达，支撑不足时停止并说明原因。再试跟随、转头停步、巡游和手动取消 | `SpatialRoomNavigation.swift`、`SpatialRoomMesh.swift`、`SpatialCompanionBehavior.swift` |
| 对话与取消 | 先文字后语音，用户主动开麦。分别在录音、生成、播放、移动时取消或换角色，检查旧声音、旧指令和旧回复不会继续。断开网关时确认错误可见 | `CompanionStore.cancel()`、`SpatialIntent.swift`、`src/core/vision_gateway.py`、`src/core/spatial_intent.py` |
| 另外两个模型 | 心二形态、爱弥斯分别复跑起停转向、脚底接地、侧躺对话、衣发、口型、音色与触摸。逐个登记结果 | `SpatialModelCapability.swift`、`SpatialGaitState.swift`、`RealityCloth.swift` 和对应模型资源 |

Swift 文件均位于 [visionos/HsinVision/App](../visionos/HsinVision/App)。[随身面板说明](VISIONOS_PANEL_FOLLOW.md)列出了当前参数。面板追赶、角色跟随和锚点恢复分属三套状态，先判明是哪一个对象出现偏差，再调整参数。

### P2 · 根据验证结果选择改进项

- **降低首次连接难度。** 建议在设置中分别展示 Mac 网关、角色后端、语音识别与合成状态。心默认经 Mac 接 PC Hermes，爱弥斯默认接 OpenClaw，详见[角色后端](VISIONOS_CHARACTER_BACKENDS.md)。用断网、鉴权失败、后端停机三种情况验证提示，确保用户知道从哪一步恢复，且不会静默切换角色后端。
- **让空间错误可解释。** 若真机反复出现无法摆放或移动，优先统一显示定位过期、缺少支撑、空间不足、路线受阻及对应恢复动作。用同一房间的失败录像复测，避免通过放宽桌缘或空隙限制掩盖问题。
- **先测性能，再挑瓶颈。** 用相同设备、路线和模型分别记录静止、行走、侧躺对话的帧间隔、超过 25 ms 的更新次数、步态与物理耗时。接着比较冷启动和热启动到首段可听语音的时间。`SpatialFrameTiming.swift` 记录更新节奏，实际呈现帧率需另用设备工具测量。Debug 与 Release 数据分列。
- **缩小修改影响面。** `CompanionStore.swift` 已接近 2,900 行，同时处理跟踪、AI 意图、播放和录音。先给“换角色时取消旧任务”补回归用例，再逐步分离对话任务生命周期和空间指令处理。保留现有设置键及协议，避免把重构和行为调整放在同一次改动里。
- **桌面端独立推进。** Windows 优先完成角色音色导入与试听、缺文件提示，再精修动作。macOS 优先验证 Finder 启动、权限、外接屏和长时间运行，再决定公证发行节奏。共用网关变更须回归桌面与 AVP 两端。

## 本地快速回归

在仓库根目录使用 macOS、Xcode 和已有 Python 虚拟环境。下列检查只覆盖面板状态与空间指令解析，不连接私人服务，也不需要启动 AVP。

```zsh
check_dir="$(mktemp -d)" &&
xcrun swiftc visionos/HsinVision/App/{ModelPlacement,SpatialCompanionBehavior,SpatialPanelLayout}.swift \
  tests/visionos/SpatialPanelChecks.swift -o "$check_dir/panel-checks" &&
"$check_dir/panel-checks" &&
.venv/bin/python -m unittest discover -s tests -p 'test_spatial_intent.py'
```

若需进一步定位，先看 [M5 计划](VISIONOS_M5_PLAN.md) 中对应场景及工具。模拟器检查不能证明真机舒适度、真实收音或实际播放。默认不开麦，不自动启动或修改私人 Agent。

## 验收记录模板

把实测结论补到 [M5 状态](VISIONOS_M5_STATUS.md)，本页保留版本与下一步决策。未测项目明确标为待测。

| 日期 / 来源 / Build | 设备与系统 / 角色形态 | 场景与前置条件 | 预期与实际 / 复现次数 | 证据位置 / 下一步 |
| --- | --- | --- | --- | --- |
| 待填 | 待填 | 待填 | 待测 | 待填 |
