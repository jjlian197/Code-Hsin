# TASK-002 · 统一至 `mac-gateway`（Pinned-HTTPS）并接入多角色对话语音与空间意图

## 目标与可观察结果
- **用户希望完成的操作与可观察结果**：
  1. 淘汰 `Code-Hsin` 旧版明文/手工令牌网关（`hsin_vision_gateway.py`），以 `aemeath-ios-remote/mac-gateway`（Pinned-HTTPS + Bonjour `_aemeath-music._tcp` + 8 位配对码 + Keychain + 独立设备撤销）作为 Mac mini **唯一统一网关**。
  2. 将**多角色对话、语音识别（STT）、分句语音合成（TTS）、触摸语音及主动取消打断**统一收口进 `mac-gateway`，同时支持 **爱弥斯（默认，向后兼容现有 iPhone 遥控器）** 与 **心（中日音色 + PC Hermes 桥接）**。
  3. 同步支持可选的 **visionOS 空间意图侧车与回执**，让 `Code-Hsin`（AVP 试验 App）直接通过配对码连接新网关完成文字/语音/空间全流程互动，为后续将 3D 角色模块抽离为 `aemeath-ios-remote` Feature 铺平协议底座。
- **范围外事项、假设及需决定的问题**：
  - **范围外**：本任务不迁移 3D 渲染代码到 `aemeath-ios-remote`、不修改 Windows 桌面端、不改动 `soundhelm` 对外脱 IP 分支、不自动启动或修改用户的 Hermes / OpenClaw Agent。
  - **严格兼容约束**：现有 iPhone 客户端调用 `mac-gateway` 的所有 `/api/v1/*` 接口（音乐、场景、音频、无 `character_id` 的旧 `/api/v1/chat/*`）必须 **100% 向后兼容、0 回归**。
  - **安全红线**：TLS 私钥、PC 桥接 Bearer Token、Hermes Key、智谱 Key、OpenClaw 凭据仅留 Mac 本机私有目录（`0600`），永不下发客户端、不进 Git、不进日志与测试快照。
  - **待确认细节（采用可逆默认值）**：
    - 默认仍保持爱弥斯在 `mac-gateway` 走既有本机 Hermes (`aemeath-voice`)，心走 PC 桥接 Hermes（`pc_bridge`）；爱弥斯是否按需切回 OpenClaw 可通过角色配置项切换，失败显式报错，绝不静默切换后端。
    - 语音合成默认优先按角色走对应音色（爱弥斯走本机/PC 预设，心走 PC 中日音色），若客户端显式传 `want_audio: false` 则纯文字返回。

## 受影响层级、接口约定与数据归属

| 层级 | 涉及文件 / 模块 | 变更内容与职责边界 |
| --- | --- | --- |
| **Mac 统一网关（路由与鉴权）** | `aemeath-ios-remote/mac-gateway/ios_gateway.py` | 扩展 `/api/v1/chat/*` 可选参数；新增 `POST /api/v1/chat/cancel`、`GET /api/v1/chat/capabilities`、`POST /api/v1/spatial/receipt`；复用现有 Pinned-HTTPS、Bearer 令牌与设备撤销复检 |
| **Mac 统一网关（多角色对话与语音）** | `aemeath-ios-remote/mac-gateway/ios_gateway_extensions.py`（及新增独立模块 `character_router.py` / `spatial_intent_sidecar.py`） | 将现有 `AemeathChatController` 泛化为多角色控制器：会话按 `(device_id, character_id)` 隔离；接入 PC 桥接 Hermes/TTS/STT 适配与 OpenClaw 只读凭据解析；实现 LLM 流读取与分句 TTS 有界并行队列 + 显式取消令牌 |
| **visionOS 试验客户端（网络解耦）** | `Code-Hsin/visionos/HsinVision/App/`（新增 `UnifiedGatewayClient.swift`、`GatewayPairingStore.swift`，瘦身 `CompanionStore.swift`） | 从 `CompanionStore.swift` 剥离网络、配对与 SSE 协议层；接入 Bonjour 发现、证书指纹固定、8 位配对码、Keychain、SSE 流与录音/触摸语音/取消调用 |
| **配置与持久化归属** | Mac 私有目录 `~/.local/share/hermes-voice-node/ios-gateway/`（角色路由与 PC 桥接配置，`0600`）；AVP 端 Keychain（设备令牌、证书指纹）+ `UserDefaults`（保留既有 16 项设置，新增独立网关模式配置） | 升级后不破坏原有 iPhone 配对文件与 AVP 既有布局/角色设置 |

### 接口契约增量设计（全部向后兼容 `/api/v1`）

1. **`GET /api/v1/chat/capabilities`（Bearer 鉴权，新增）**
   - 返回可用角色（`aemeath`、`hsin`）、支持语言（`zh`、`ja`）、可用 STT 提供方（`auto`、`zhipu`、`local`、`pc_bridge`）及各后端轻量就绪状态（不含任何 URL、本机路径或密钥），供 AVP 与 iPhone 设置页诊断连接问题。
2. **`POST /api/v1/chat/transcribe`（Bearer 鉴权，扩展查询参数）**
   - 保持现有 raw PCM WAV 请求体不变（旧 iPhone 无参调用行为不变）。
   - 新增可选 query 参数：`?provider=auto|zhipu|local|pc_bridge&language=zh|ja&character_id=aemeath|hsin`（支持角色热词与指定识别引擎；不静默把离线请求切到云端）。
3. **`POST /api/v1/chat/tts`（Bearer 鉴权，扩展可选字段）**
   - 请求体在现有 `{"text": "..."}` 基础上新增可选字段：`character_id`（默认 `"aemeath"`）、`language`（默认 `"zh"`）、`purpose`（`"chat" | "touch"`）。
   - 直接承接 AVP 触摸固定台词语音与单句试听，返回 `audio/wav` 或结构化 JSON 错误。
4. **`POST /api/v1/chat/stream`（Bearer 鉴权，SSE 增强，兼容旧客户端）**
   - 请求体在现有 `text` / `session_id` / `want_audio` 基础上新增可选字段：
     - `character_id`（默认 `"aemeath"`）、`language`（默认 `"zh"`）、`turn_id`（32 位 hex，用于取消关联）、`chat_provider`（可选，默认走角色绑定）、`spatial_control`（可选，visionOS 空间控制上下文，复用 `spatial_intent.py` 严格校验）。
   - SSE 事件流（旧 iOS 客户端仅消费 `segment` / `done` / `error`，新增事件安全向后兼容）：
     - `event: delta` → `{"turn_id": "...", "text": "..."}`（已通过 `SpatialReplyFilter` 过滤侧车标记，供实时字幕显示）
     - `event: segment` → 保留 `index`、`text`、`audio_b64`、`duration_ms`，新增可选 `turn_id`、`audio_error`（使用最多 2 句有界预合成队列，TTS 不再阻塞 LLM 流读取）
     - `event: spatial_intent` / `event: spatial_intent_error` → 仅当请求携带 `spatial_control` 且产生合法/非法空间意图时下发
     - `event: done` → 保留 `ok`、`session_id`、`reply`、`created_at`，新增 `turn_id`、`character_id`
     - `event: error` → 明确区分断网、鉴权失效、后端不可用、已取消，绝不静默切换角色后端
5. **`POST /api/v1/chat/cancel`（Bearer 鉴权，新增）**
   - 请求体：`{"turn_id": "<optional>", "character_id": "<optional>"}`。
   - 立即触发该设备当前在途回合的取消事件，中止上游 LLM 流、调用 PC 桥接 `/v1/cancel`、停止待合成 TTS 队列，并返回 `{"ok": true, "cancelled_turn_id": "..."}`。同设备发起新回合或切换角色时服务端也自动先取消旧回合。
6. **`POST /api/v1/spatial/receipt`（Bearer 鉴权，新增）**
   - 接收 AVP 上报的空间指令执行回执（沿用 `SpatialCommandLedger` 严格字段、身份、单调序号与状态机校验），返回 `{"ok": true, "command_id": "...", "sequence": N}`，供下一轮 Agent 摘要使用。

## 实施顺序及可独立验收步骤

1. **阶段 1 · 后端模块化拆分与多角色对话/语音接入（`aemeath-ios-remote/mac-gateway`）**
   - 抽离角色路由与 PC 桥接适配器（复用 `Code-Hsin` 已验证的 `remote_hermes.py` / `remote_voice.py` / `openclaw_credentials.py` 逻辑，保持零外部重依赖）。
   - 升级 `AemeathChatController`：按 `(device_id, character_id)` 隔离会话、实现有界并发分句 TTS 预合成、接入 `turn_id` 取消令牌与 `POST /api/v1/chat/cancel`、扩展 `/chat/transcribe`、`/chat/tts` 与 `/chat/capabilities`。
   - **独立验收**：在隔离测试环境用 Mock 上游跑通自动化契约测试（旧 iPhone 回归 + 心/爱弥斯隔离 + 并发取消 + 断网/401/503 错误语义）。
2. **阶段 2 · 空间意图侧车与回执接入（`aemeath-ios-remote/mac-gateway`）**
   - 将 `Code-Hsin/src/core/spatial_intent.py` 完整迁入 `mac-gateway` 作为纯标准库模块（零第三方依赖），接入 `/api/v1/chat/stream` 可选 `spatial_control` 与 `POST /api/v1/spatial/receipt`。
   - **独立验收**：完整移植 `tests/test_spatial_intent.py` 用例并在 `mac-gateway` 侧全绿通过。
3. **阶段 3 · visionOS 客户端切入新网关并解耦 `CompanionStore.swift`（`Code-Hsin/visionos`）**
   - 新增 `UnifiedGatewayClient.swift`（Pinned-HTTPS + Bonjour + 8 位配对码 + Keychain + SSE + 录音上传 + 触摸语音 + 取消 + 空间回执）和 Swift 纯状态单测。
   - 在 `CompanionStore.swift` 中替换旧 WebSocket 通信逻辑（保留清晰接口协议，为将来抽离 3D 引擎 Feature 做好边界）。
   - **独立验收**：通过 `python3 engineering/check.py`（含新增 Swift 网关状态检查）与本地隔离联调（AVP 模拟器 → 本地 TLS `mac-gateway` → Mock 后端）。
4. **阶段 4 · 真机联调、回退演练与旧网关退役**
   - 在 Mac mini 部署新版 `mac-gateway`（保留 `releases/` 回退软链），先后验证 **iPhone 遥控器无回归** 与 **AVP 真机配对 + 心/爱弥斯文字/语音/触摸语音/取消/空间指令全链路**。
   - 确认稳定后，另开收尾提交正式退役 `Code-Hsin` 的 `hsin_vision_gateway.py`。

## 验收矩阵

| 前置条件 | 操作 | 预期结果 | 实际结果与证据 |
| --- | --- | --- | --- |
| 旧 iPhone 客户端不升级，连接新版 `mac-gateway` | 搜索歌曲、播放/暂停、控制场景、发起无 `character_id` 的 `/chat/stream` 与 `/chat/transcribe` | 全部功能与旧版完全一致，0 回归 | 后端控制器默认路由单测通过（`test_unified_gateway.py`）；真实旧 iPhone 连网待 Mac mini 部署后验收 |
| AVP 未配对状态 | Bonjour 发现或手动输入地址 + 证书指纹 + 8 位配对码 | 配对成功并将令牌写入 Keychain；错误配对码返回 `401`，过期返回 `409`，高频触发 `429` | `UnifiedGatewayPairing` / 请求构造单测通过；真机配对与 Keychain 写入待部署后验收 |
| AVP 已配对，分别选择「心」与「爱弥斯」 | 交替进行文字与主动开麦语音对话（中/日文） | 两角色会话历史、后端路由、TTS 音色严格隔离；首段文字通过 `delta` 实时显示，音频按句顺序播报 | 离线契约单测通过（会话隔离、有界并发预合成、`delta` 先于慢 `segment`、触控 TTS 与 PC STT 路由） |
| 对话生成或语音播放中途 | 点击取消、快速切换角色，或服务端撤销该设备令牌 | 立即触发 `/chat/cancel` 中止上游与 TTS；旧音频与迟到文本不再播放；撤销后后续请求返回 `401 device_revoked` | 取消中断单测通过（`cancel_turn` 立即中止并调用 `pc_bridge.cancel_request`）；真机听音待验收 |
| 刻意断开 PC 桥接或停掉目标后端 | 分别用「心」和「爱弥斯」发消息及触发触摸语音 | 返回明确结构化错误并在设置/状态页可见；**绝不静默切换到其他角色 Agent 或云端回退** | 离线契约单测通过（`pc_bridge_unconfigured` 返回 503 且绝不回退到爱弥斯） |
| AVP 开启空间控制并发出移动指令 | 下发合法/非法空间意图，并上报 `accepted → executing → completed/cancelled` 回执 | 合法意图剥离标记不朗读并经 `spatial_intent` 下发；非法意图报 `spatial_intent_error`；回执按序号与身份严格校验 | 离线契约单测通过（`spatial_intent_sidecar.py` 边界切分、参数校验、回执状态机与 SSE 流解析） |
| 覆盖升级与回退演练 | 覆盖安装新版 AVP Build；模拟 Mac 端回退旧版 `mac-gateway` | AVP 原有 16 项设置保留；Mac 侧 `launchctl` 切回旧软链后音箱与 iPhone 立即恢复 | 待 Mac mini 部署阶段执行 |

## 交付与交接
- **当前状态**：**Mac mini 统一新网关已部署上线并验证健康，visionOS 工程已默认切换至新网关并升至 `1.0.0 / Build 48`（待打包安装 AVP 做最终真机配对与全链路验收）**。
  - 爱弥斯已按用户确认**继续沿用本机 Hermes (`aemeath-voice`)**；心默认走 PC 桥接 Hermes 与 `hsin` 中日音色。
  - **Mac mini 现网部署（2026-12-28）**：
    - 旧文件备份后缀：`.pre-unified-20261228-093303`（位于 `~/.local/share/hermes-voice-node/current/music-bridge/`）。
    - 已写入私有 `~/.local/share/hermes-voice-node/ios-gateway/pc-bridge.json`（权限 `0600`，仅含 `url` / `token` / `timeout`，未入库未打印）。
    - 已同步 `ios_gateway.py`、`ios_gateway_extensions.py`、`pc_bridge_adapter.py`、`spatial_intent_sidecar.py` 并通过 `launchctl kickstart -k gui/$(id -u)/ai.hermes.ios-music-gateway` 重启（`state = running`, PID `65533`）。
    - 探针验证：`GET /api/v1/health` → `200`；未鉴权访问 `/api/v1/chat/capabilities`、`/api/v1/chat/cancel`、`/api/v1/spatial/receipt` → 全部 `401`。
    - 内部 `get_capabilities()` 显示：`aemeath`（local_hermes）、`hsin`（pc_bridge）的 `chat_ready` / `tts_ready` 与全部 4 种 STT（`auto` / `zhipu` / `local` / `pc_bridge`）均为 `true`。
    - **一键回退命令**：将 `*.pre-unified-20261228-093303` 覆盖回原文件名并执行 `launchctl kickstart -k gui/$(id -u)/ai.hermes.ios-music-gateway`。
  - **`Code-Hsin` Build 48**：`useUnifiedGateway` 默认改为 `true`（保留设置开关可切回），`CURRENT_PROJECT_VERSION` 升至 `48`。
- **尚未完成（阶段 4 收尾）**：
  - 将 Build 48 打包/上传 TestFlight（或本地开发签名安装 AVP），用 `ios_gateway.py pair-code` 生成 8 位配对码完成 AVP 真机配对与全链路验收。
  - 同时确认 **旧 iPhone 遥控器 0 回归**。
  - 全部确认稳定后，另开收尾提交正式退役 `Code-Hsin/tools/hsin_vision_gateway.py`。
