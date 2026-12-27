# visionOS 空间意图协议 v1（D 开发中）

## 当前边界

开发 Build 35 已接入 AI 开关、网关事件、准入门与实际动作执行器；心一形态通过隔离本机网关的真实 WebSocket／原生实体联调。测试 Agent、平面、网格与头显姿态明确为模拟输入，不能替代私人 Hermes／OpenClaw 或 AVP 验收。Mac／PC 桥接已更新并启动，真实爱弥斯 OpenClaw／TTS 链路通过；Build 38 已通过真实心 Hermes 原生到达与完成回执确认；AVP 门槛仍待完成，AVP 仍为 Build 31。详见 M5 计划 Build 37 后端记录。

保留 `tools/hsin_vision_gateway.py` 的角色绑定：心 → PC Hermes `default`／`pc_bridge`，爱弥斯 → 现有参考 OpenClaw。空间附加指令只进入本轮 prompt，不改 Agent 配置、工具或身份；普通回合未附加 `spatial_control` 时保持原有聊天／语音路径。用户主动选择的其他聊天后端继续沿用原选择逻辑。

本协议只覆盖高层空间意图，不等同于旧迁移阶段 5 的完整控制／状态／事件接口。

## 协议与约束

- `/health` 和 WebSocket welcome 新增 `spatial_protocol: 1`，聊天协议仍为 1，旧客户端可忽略新字段；沿用原有认证及 `/ws`，不增加对外端口。
- 用户明确开启后，头显在普通文字／语音请求中附加 `spatial_control`：`protocol`、32 位十六进制 `session_id`、整数 `epoch`、`character_id`、`form_id`、`targets`、`actions`。请求角色必须匹配，上下文只含受限能力，不上传房间网格或任意路径。
- 目标只能是已知 `patrol_stop_1` 至 `patrol_stop_6`；动作允许列表为 `stop`、`follow`、`patrol`、`move_to`、`keep_distance`。`move_to` 仅带已知 `target_id`，`keep_distance` 仅带 1–3 m 的 `distance`，其他动作不带参数；不支持原始坐标、脚本或任意工具调用。
- Agent 正常文字回复后，可附加唯一的 `<hsin_spatial>{...}</hsin_spatial>`。网关流式保留可能的分隔符前缀，完整识别后隐藏其后内容，避免指令被字幕或 TTS 读出。仅在最终回复完成后解析一次；格式错误、重复 JSON 键、无效动作／参数或额外尾随内容拒绝执行，并保持正常回复文字。附加内容最多 2048 字符。
- 网关签发独立 `spatial_intent` 事件：`version`、`command_id`、`control_session`、`control_epoch`、`character_id`、`form_id`、`turn_id`、`issued_at`、`expires_at`、`action` 和该动作所需参数。身份／时效由网关从已验证上下文填写，不让模型生成。
- 当前签发有效期为 20 s；Swift 门拒绝有效期超过 30 s、过期／过远未来／非有限时间、错误角色／形态／会话／回合／代次、重复 ID、不支持能力、未知目标及额外／空参数。最多保留 128 个未过期准入记录；重复包不能改变已有任务生命周期。
- 回执消息为 `{"type":"spatial_result","result":...}`，result 必须含 `command_id`、`control_session`、`control_epoch`、`character_id`、`form_id`、`turn_id`、`status`、`reason`、`phase`、`sequence`、`at`。状态为 `accepted`／`rejected`／`executing`／`completed`／`cancelled`／`failed`，序号单调递增。网关核对签发记录与身份后返回 `spatial_result_ack`，拒绝重复／乱序及终态后的状态回退。
- `accepted` 只说明本地准入；实际路线、开始、到达和取消需执行器报告。持续跟随／巡游不能因 Agent 已回复或一次到达就宣称整个任务完成。
- 每连接最多保留 64 条签发记录，不逐出仍在执行的任务；最近四条同角色／同形态回执摘要会进入该角色下一轮 prompt，跨角色不混用。此实现不是额外的 Agent 工具通道，也不会为了回执自动向 Agent 发送新的聊天回合。
- 使用空间上下文后，网关每 3 s 发送独立的 `spatial_heartbeat`。头显执行器在连接断开或 10 s 没有有效空间心跳时取消 AI 来源任务，不停止用户发起的本地跟随。该行为已通过本机网关断连／静默测试，实际外网连接仍待联调。

## 长消息与旧客户端

原用户输入仍限制 4000 字；附加空间说明限制 4096 字。PC Hermes 转发入口将有界请求上限扩为 8192 字，以容纳两部分，不截断用户原文。`RemoteHermesBridge` 的认证、原有会话和默认 Agent 配置保持原有路径；该模块已部署到 PC，旧版已备份；真实 Hermes 联调仍等待默认 Agent 服务启动。

Swift 的损坏意图包装可单独丢弃无效意图，避免一个可选字段损坏导致整个聊天／音频连接被解码器中止。旧网关不宣告空间能力时，客户端关闭 AI 空间许可并显示需更新，普通聊天继续；原生旧协议回退测试通过。

## 当前验证

- `test_spatial_intent.py`：分隔符所有切分位置、逐字符流式隐藏、普通文字保留、格式／类型／重复参数／深度异常拒绝、上下文身份／预算、回执次序／隔离和容量。
- `test_vision_spatial_gateway.py`：隔离假后端验证心走 Hermes 分支、爱弥斯走参考 OpenClaw；字幕／音频不含附加指令，坏指令不破坏正常回复；回执确认并仅回传同角色下一轮，独立心跳在回合结束后仍可用。
- 原有 10 项网关回归和 3 项本地模拟 PC Hermes 转发检查通过，包括完整 4k 用户文字加附加说明、超限拒绝、认证、会话复用及取消仅影响本客户端。
- `SpatialIntentChecks.swift`：开关、角色／形态／回合／代次、TTL、严格参数与 JSON、重放／容量、取消优先级、迟到结果拒绝及回执字段一致性检查通过。它是协议检查，不能证明角色实际执行或到达。
- 协议准备阶段 Debug 模拟器与未签名 Release SDK 构建通过；当时没有新增原生动作验收、部署网关、启动用户 Agent、开启麦克风或安装 AVP。协议日志在 `.runtime/m5-intent/`；Build 35 的原生执行证据见下节。

## Build 35：已接入 D 执行器（运行服务待部署）

1. 默认关闭的 AI 空间开关；绑定角色、形态和本次空间会话；开启需使用用户已经选定的活动范围。握手检测服务端能力，不能自动开启房间感知。
2. 在 `beginConversation` 发送当前范围的目标／能力，在 `GatewayEvent` 解码可选意图和心跳；不要阻塞语音事件读取。
3. 让结构化意图调用同一跟随／巡游／命名目标执行路径，区分手动与 AI 来源。内部启动不能把自身当作手动停止撤销；手动停止、摆放／设置、角色／姿态／场景变化必须撤销旧 epoch 和待执行任务。
4. 任何等待或规划后再次核对命令 ID／epoch；所有目标仍经身体余量、支撑、用户排斥区及每帧通行检查。命名目标移动需增加明确的实际到达状态，不能用 HTTP 或 Agent 回复作为完成证据。
5. 串行发送回执并显示本地状态；来源网络失效取消 AI 任务，保留用户发起的本地任务。原生测试验证接受与执行／到达分离、迟到包、停止优先级及断连冻结；再与实际服务联调，核对部署版本，保持已有 Agent 配置。


### 原生执行验证与剩余门槛

- `CompanionStore` 通过显式来源参数区分手动与 AI 命令；手动停止／摆放／设置撤销旧 epoch，AI 内部启动不会错误撤销自己。任何异步准备后检查当前命令 ID、角色模型代次及取消状态；命名目标仅从当前停留点注册表解析，不接收原始坐标。
- `SpatialCompanionBehavior.moveTo` 区分规划、执行、暂停与实际到达；最终回执还核对实际 RealityKit 位置距目标不超过 6 cm。持续跟随／巡游保持执行状态，直到明确取消／失败，不把一次到达或 Agent 回复结束视为整项持续任务完成。
- 回执串行发送，下一聊天请求等待已观察结果的发送任务，避免 Agent 先看到旧状态；回执发送异常、网关断连及心跳超时取消 AI 来源任务。损坏可选指令独立拒绝，不中止普通音频事件读取；执行 Task 不阻塞网关读循环。
- 最终展开面板截图 `panel35.png` 已查看，AI 许可开关默认关闭、状态和直接停止按钮可见；捏合／拖动仍待 AVP。15 项原生联调断言通过：默认关闭、接收早于实际到达、角色实体到达、已知点被新障碍占用时失败并保持位置、未知目标、过期、手动停止后迟到指令、AI 巡游、AI 自动选点巡游、AI 调整到 2 m、AI 停止、断连冻结、手动跟随不被网络取消、心跳失效取消、旧网关降级。已查看实际移动截图。
- 隔离网关实际收到命名目标 `completed`／`failed`、过期和迟到 `rejected`、巡游及距离任务 `cancelled`、停止命令 `completed`。断链或测试切换端点时，本地取消可能无法再得到对端确认，服务端日志可停留在最后的 `executing`；本地取消与位置保持由原生回读证明，不宣称断开连接的对端已确认。
- 测试只运行心一形态，使用独立临时聊天记录并跳过测试聊天奖励，不连接用户 Agent、不调用 TTS／STT、不主动开麦。回环假凭据和测试入口仅在 DEBUG 内，Release 二进制已检查不含该凭据。
- Swift 命名目标／跟随／巡游状态检查及 Debug／未签名 Release 构建通过。证据在 `.runtime/m5-executor/{build35-final,release35-final,native35-validated}.log`，`validated/native-intent.json`、`intent-moving.png`；复验工具 `tools.verify_vision_intent` 会启动两个仅监听回环的隔离网关，不启动私人服务。

上方执行器要求 1–4 和第 5 项的本机原生检查已实现。第 5 项的真实服务联调、部署版本核查及 AVP 证据尚未完成；不能把测试 Agent 输出的结构化内容当作真实 Agent 已符合协议。


## Build 37 真实服务状态

Mac／PC 桥接部署与真实爱弥斯 OpenClaw 空间提议／TTS 链路已通过；凭据引用由本机 SDK 只读解析，OpenClaw 流和取消按 runId 隔离。测试不播放音频、不执行空间动作，不产生假的完成回执。心的 Hermes 端口当前无监听，真实 Agent 与头显动作仍待后续；部署证据与失败记录见 M5 计划 Build 37。


## Build 38：真实 Hermes 与原生完成确认

心一形态通过角色默认 PC Hermes 的真实意图、原生路线与实体到达，并回读服务器对该完成结果 command_id／sequence 的确认。Debug 验收会等确认后再关闭连接；空间／用户输入为模拟数据，音频丢弃、麦克风关闭。隔离网关另通过 16 项检查，新增无活动指令时的后端错误显示。签名候选已准备，真实 AVP、其他模型外观及感知门槛仍保留，见 M5 计划及 AVP 验收清单。
