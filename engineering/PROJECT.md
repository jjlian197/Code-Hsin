# 心 · Hsin 项目地图（PROJECT.md）

> 唯一项目总览入口。所有路径均为仓库相对路径；历史阶段记录已归档至 `docs/archive/`，不要将归档文件当作现行规格。更新日期：2026-12-27。

| 内容 | 项目事实与依据 |
| --- | --- |
| **主要用户、核心操作、明确不做的功能** | **用户**：个人桌面与空间计算陪伴用户（近期重点为 Apple Vision Pro）。<br>**核心操作**：透明桌面/混合空间 3D 角色渲染（心双形态、爱弥斯）、触摸互动与衣发物理、文字/语音对话（中日语分句朗读与口型）、番茄钟与情绪/好感度、AVP 真实空间摆放/锚定/跟随/巡游及 AI 空间意图执行。<br>**明确暂缓/不做**：OpenClaw 自动启动管理、便签/待办/软件启动器/文件附件分析（见 `docs/ROADMAP.md`）；禁止把受限原模型、语音权重、私钥打入 Git 或公共发行包。 |
| **前端入口、支持设备、技术栈** | **Windows（v1.3.0 已发行）**：`src/main.py` → `src/app.py` → `src/core/sprite_window.py`，PyQt6 + QWebEngine 6.10.0 + Three.js/MMDLoader + Ammo/Bullet（`src/assets/pmx_viewer/`）；启动器 `启动心.vbs` / `scripts/start.ps1`。<br>**macOS（Apple Silicon 开发快照）**：同源码树 + `src/core/platform_support.py`（Cocoa 原生窗口/Spaces 策略），入口 `启动心.command` / `scripts/build_macos.sh`；兼任 AVP 网关宿主。<br>**visionOS（1.0.0 Build 43 正式基线 / Build 47 TestFlight 内测已上传）**：独立 SwiftUI + RealityKit 工程 `visionos/HsinVision.xcodeproj`，入口 `visionos/HsinVision/App/HsinVisionApp.swift`，核心状态 `CompanionStore.swift` 与沉浸视图 `ImmersiveCompanionView.swift`。 |
| **API 定义、调用方、身份与授权边界** | **桌面控制接口**：本机回环 `ws://127.0.0.1:18765/sprite`（`src/core/websocket_server.py`）与 `http://127.0.0.1:18766`（`src/core/http_server.py`），JSON 包络 `type`/`data`，经 `src/core/control_bridge.py` 排队至 Qt 主线程。<br>**Mac 空间网关**：`tools/hsin_vision_gateway.py` + `src/core/vision_gateway.py` + `src/core/spatial_intent.py`，供 AVP 客户端连接，协议见 `docs/VISIONOS_SPATIAL_PROTOCOL.md`。<br>**PC 语音与 Hermes 桥接**：`tools/hsin_pc_voice_server.py` + `src/core/remote_voice.py` + `src/core/remote_hermes.py` + `src/core/pc_hermes.py`，HTTPS/SSH 鉴权（Bearer Token 仅存私有配置），路由规则见 `docs/VISIONOS_CHARACTER_BACKENDS.md`（心 → PC Hermes，爱弥斯 → 参考 OpenClaw，DeepSeek 可选直连）。 |
| **业务模块、后台任务、外部服务** | **核心域**：配置 `src/core/app_config.py` & `user_settings.py`；角色包 `character_package.py` & `character_settings.py`；对话 `chat_manager.py` & `chat_backends.py`；语音 `stt_manager.py`、`tts_manager.py`、`speech_stream.py`、`voice_player.py`；陪伴状态 `mood.py`、`pomodoro.py`；动作桥接 `motion_link.py`、`motion_bridge.py`。<br>**外部/独立服务**：本地或远程 Hermes Agent、OpenClaw（凭据由 `src/core/openclaw_credentials.py` 只读解析）、DeepSeek API、智谱 GLM-ASR、Edge TTS、本地 Ollama/Qwen 独立推理进程（`qwen_worker.py`）、GPT-SoVITS（`tools/hsin_voice_server.py`）。 |
| **持久化数据、配置、文件与缓存** | **无关系型数据库**，采用 YAML/JSON 文件持久化：<br>- 仓库默认配置：`config.yaml`、`packaging/config.yaml`；本机私有覆盖：`config.local.yaml`（已 gitignore，含令牌，绝不入库）。<br>- 源码运行期数据：`.runtime/`（已 gitignore，支持 `HSIN_DATA_DIR` / `--data-dir` 隔离）。<br>- 发行版用户目录：Windows `%LOCALAPPDATA%\Hsin`（便携版 `./data`），macOS `~/Library/Application Support/Hsin`。<br>- visionOS 设置与锚点：App 内 `UserDefaults`/Keychain 及 `SpatialAnchorPersistence.swift`。<br>- 私有模型资产（已 gitignore）：本机 PMX 贴图目录、`visionos/HsinVision/Resources/{*.usdz,Characters/,Motions/}`（构建方式见 `docs/VISIONOS_HSIN_ASSETS.md`）。 |
| **本地启动、依赖版本、测试数据准备** | **Python 依赖**：Python 3.11（`.venv`），主依赖 `requirements.txt`（PyQt6 6.10.0、aiohttp 3.13.3、websockets 12.0 等）；macOS 加 `requirements-macos.txt`；打包 `requirements-build*.txt`；离线资产转换 `requirements-motion.txt`、`requirements-visionos-assets.txt`。<br>**启动**：macOS `./scripts/setup_macos.sh && ./启动心.command`；Windows `scripts/install.ps1` / `启动心.vbs`；AVP 网关 `.venv/bin/python tools/hsin_vision_gateway.py`。<br>**测试数据**：单元测试使用临时目录与 mock 响应；真实模型/音频回归需本机私有 PMX/USDZ 与权重，不入库。 |
| **部署目标、健康检查、备份恢复入口** | **Windows**：`tools/build_windows_release.py` 生成便携版与安装版（v1.3.0 已在 GitHub Releases 发布）。<br>**macOS**：`scripts/build_macos.sh` + `packaging/Hsin-macos.spec`（签名与 Apple 公证待核实，见 `docs/MACOS_STATUS.md`）。<br>**visionOS**：Xcode Organizer → App Store Connect (`com.hsin.spatial`, SKU `hsin-spatial`) TestFlight 内测；Build 47 源码快照为本地 tag `visionos-v1.0.0-b47`，本机归档 `.runtime/testflight47/HsinVision.xcarchive`。<br>**健康检查**：桌面 `http://127.0.0.1:18766/health`；PC 桥接 `/health`；AVP 网关状态端点（详见 `docs/VISIONOS_SPATIAL_PROTOCOL.md`）。 |
| **自动检查命令来源、未覆盖的手工检查** | **统一门禁**：`python3 engineering/check.py` 读取 `engineering/checks.json`（实测基线：18 个离线 Python 测试模块 94 项用例 + 7/7 项 visionOS Swift 纯状态检查，零网络、零副作用）。<br>**未纳入离线门禁的自动测试缺口**：依赖本机 loopback socket 的网关/桌面集成测试（如 `test_desktop.py`、`test_vision_gateway.py`、`test_remote_voice.py`、`test_remote_hermes.py`）需在允许绑定 `127.0.0.1` 的终端单独运行；`test_character_package.py` 在 macOS 上存在 `/var` 与 `/private/var` 路径规范化的既有差异。<br>**未覆盖的手工/真机检查**：AVP 真实 ARKit 平面/网格扫描、锚点重定位、捏合手势与步行舒适度、实际呈现帧率、真人开麦收音与实机扬声器播放、心二形态与爱弥斯全流程画面验收、macOS Spaces/外接屏与签名公证、Windows 8GB 显存长时间离线负载（见 `engineering/ACCEPTANCE.md` 及 `engineering/tasks/`）。 |

## 核心操作调用路径（以 AVP 语音/文字空间对话为例）

```text
AVP 用户文字/开麦输入 (CompanionStore.swift)
  ├─ [状态写入] 本地会话历史 / 取消旧任务代次 (ConversationHistory.swift, CompanionStore.cancel())
  ▼
Mac 空间网关 (src/core/vision_gateway.py + spatial_intent.py)
  ├─ [鉴权与路由] 心 → remote_hermes.py → PC 桥接 (/v1/hermes) → Hermes
  ├─              爱弥斯 → openclaw_credentials.py → OpenClaw
  ├─              语音 → remote_voice.py (/v1/stt, /v1/tts) 或智谱/Edge
  ▼
流式返回：文字分句 + 高层空间意图指令 + 音频 WAV/PCM
  ├─ [失败反馈] 断网/鉴权/后端停机显式回传错误，绝不静默切换角色后端
  ├─ [本地仲裁] SpatialIntent.swift + SpatialRoomNavigation.swift 校验支撑/障碍/取消优先级
  └─ [表现与落盘] RealityKit 骨骼/衣发/口型播放；锚点与布局由 SpatialAnchorPersistence / SpatialPanelLayout 持久化
```

## 架构决策记录

| 日期 | 约束 | 决策 | 代价 | 重新评估条件 |
| --- | --- | --- | --- | --- |
| 2026-10-06 | 三端共用角色配置、网关、对话与语音协议 | 保持单一代码仓，Windows/macOS 共用 Python+WebEngine，visionOS 作为子目录独立工程 | 根目录工具与历史文档易膨胀，需严格归档与门禁 | 当 visionOS 团队独立发布周期且与 Python 网关协议完全冻结时再评估拆仓 |
| 2026-10-07 | 角色身份不可串线，凭据不可泄露 | 心默认走 PC Hermes，爱弥斯默认走 OpenClaw，失败显式报错不自动回退其他 Agent | 首次排障链路较长（AVP → Mac → PC → Agent） | 引入统一健康诊断页或可选托管云网关后重新评估连接体验 |
| 2026-12-27 | Build 47 已上传 TestFlight 但分支分散、文档膨胀 | 锁定 `visionos-v1.0.0-b47` 快照并收敛回单主干 `main`，接入 `AI-Engineering v1.0` 管住后续改动 | 需先完成真机验收与文档归档，暂缓叠加新功能 | Build 47 真机验收闭环且 `CompanionStore.swift` 拆解完成后评估下一里程碑 |
| 2026-12-28 | 避免污染主产品 `aemeath-ios-remote`，同时降低角色与空间交互试错成本 | 将 `Code-Hsin` 定位为 **3D 虚拟形象陪伴模块的独立试验 App 与资产烘焙工坊**；真机稳定后再抽离核心引擎作为独立 Feature 并入 `aemeath-ios-remote`。**角色归属进一步明确：后续将爱弥斯从 `Code-Hsin` 拆分出去，直接加入 `aemeath-ios-remote` 前端；`Code-Hsin` 最终只保留心（Hsin）与通用 3D/空间引擎能力** | 拆分时须隔离“通用 3D/空间引擎”与“角色私有资产/逻辑”，避免在两仓重复维护爱弥斯 | Build 48 在统一新网关上真机验收稳定、准备迁移爱弥斯前端模块时 |
| 2026-12-28 | Mac mini 同时维护两套网关成本高，`hsin_vision_gateway.py` 缺乏配对、证书固定与设备管理 | **停止向旧 `hsin_vision_gateway.py` 堆新功能，规划全面切换至 `aemeath-ios-remote/mac-gateway` 统一新网关**（Pinned-HTTPS + Bonjour + 配对码 + Keychain），将多角色路由（PC Hermes/OpenClaw/远程语音）与空间意图协议作为扩展接入新网关 | 迁移期需在 `aemeath-ios-remote/mac-gateway` 扩展 `/api/v1` 契约并保持现有 iPhone/音箱 0 回归，随后替换 visionOS 端网络层 | 新网关扩展与 visionOS 客户端切换完成真机验收后，正式退役 `hsin_vision_gateway.py` |
