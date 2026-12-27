# visionOS 姿势与 Mac 动作调试

2026-10-09：新增心一／二阶段 UE4 A／T 参考姿势及局域网 TCP 接收端，端口 **18767**。
首次安装含接收端的版本后，完整姿势 JSON 可从 Mac 更新，无需重新构建应用。
2026-10-10：新增 `clip` 命令，支持外部连续动画的整段上传与头显本地时间轴插值循环；
此前逐帧发送受每帧往返耗时限制（约 18 fps 上限），clip 模式上传一次后由头显按帧率插值播放。

## 使用

头显显示心模型后，打开设置 → 动作调试，可直接选择 A 姿势、T 姿势、恢复待机。
开启「接收 Mac 动作」，使用当前显示的临时配对码；每次开启都会换码。
输入头显的局域网 IP，Mac 在项目根目录发送：

```sh
# 配对码自行保存到私有文件；不要写入 Git 或共享日志。
python3 -m tools.send_vision_motion --host <头显局域网IP> --token-file <配对码文件> --status
python3 -m tools.send_vision_motion --host <头显局域网IP> --token-file <配对码文件> \
  --pose .runtime/ue4-reference/first/t_pose.json
python3 -m tools.send_vision_motion --host <头显局域网IP> --token-file <配对码文件> --motion wave
python3 -m tools.send_vision_motion --host <头显局域网IP> --token-file <配对码文件> --reset

# 逐帧模式：Mac 持续按帧间隔发送，节奏受每帧回执耗时限制。
python3 -m tools.play_motion_frames --host <头显局域网IP> --token-file <配对码文件> \
  --frames-dir .runtime/fbx-motion-test/frames --interval 0.1 --loops 2
# clip 模式：一次上传整段量化序列，头显本地按时间轴插值循环，Mac 可断开。
python3 -m tools.play_motion_frames --host <头显局域网IP> --token-file <配对码文件> \
  --frames-dir .runtime/fbx-motion-test/frames-dense --clip
```

帧序列由 [bake_motion_frames.mjs](../tools/bake_motion_frames.mjs) 生成：把源 FBX 循环动作经方向
拟合重定向到心 PMX 并逐帧采样（`--stride` 控制密度），输出协议姿势包与 manifest。
根位移以源绑定姿势（T-pose 站立）为基准，写入 センター／全ての親 的三维位置通道：
站立循环的水平位移≈0，俯身／四足动作首帧自动下沉约 15 厘米；顶胯类动作（Doggy）的
骨盆前后摆动在水平 Z 向，仅映射垂直位移会丢失动作韵律。

## 桌面桥接与动作库

2026-10-10 起桌面应用内置动作库与桥接发送（协议实现 `src/core/motion_link.py`，
管理器 `src/core/motion_bridge.py`）。烘焙产物放 `.runtime/motion-library/<动作名>/`，
托盘菜单「动作桥接…」列出库中动作，填写头显 IP 与当前配对码即可整段上传；
发送在后台线程执行，结果与失败原因在对话框内显示。上次成功的主机地址记录在
`.runtime/motion-bridge.json` 供回填；配对码是临时凭据，不落盘、不入配置、不入 Git。
命令行工具 `tools/play_motion_frames`、`tools/send_vision_motion` 与桌面桥接共用同一协议层。

## 内置动作库（应用内点播）

2026-10-25 起心一阶段资源可携带内置动作库：`tools/build_vision_motion_library.py`
把一个 FBX 目录递归烘焙为接收端协议命令 JSON（与 Mac 发送内容一致、仅无 token），
`prepare_hsin_visionos --motion-library` 复制为 `Characters/HsinFirst/Motions/Library/`，
设置 → 动作调试中的「动作库」列表点播。点播与 Mac 发送共用 `applyExternalPoseCommand`
同一条指纹／骨架验证与渲染路径。分类按源文件名后缀：`_Loop` 循环播放、
`_Climax` 单次播放末帧定格、`_Pose` 单帧姿势。索引 `index.json` 的字段名与
Swift 端 `MotionLibraryEntry` 解码严格一致，由 `tests/test_motion_library.py` 守护。
库内片段按当前一阶段试验 PMX（793b1e9e，876 关节）烘焙；更换试验 PMX 或在
二阶段／爱弥斯下点播会被指纹校验拒绝并显示原因。重建命令：

```sh
.venv/bin/python -m tools.build_vision_motion_library \
  --source <私有FBX目录> --model <当前试验PMX> --output .runtime/visionos-motion-library
```

二阶段使用 `second` 子目录。也可以通过本机环境变量 `HSIN_MOTION_CODE` 提供配对码。
调试只在应用窗口显示、角色已加载时接受动作；隐藏窗口关闭监听。
关闭接收端会恢复外部姿势至待机。此开发连接使用明文 TCP，仅用于可信局域网。
最多同时处理四个连接，单包上限 2 MiB，十秒超时；每连接发送一条 JSON 加换行，收到一条 JSON 回执后关闭。

## 数据与模型校验

`pose` 请求包含 `name`、`sourceSHA256`、`jointNames` 和 `transforms`；发送工具增加 `token`。
`jointNames` 必须完整匹配导出 USD 骨架路径顺序，例如 `j1/j2`。
每条变换为 `[x,y,z,qx,qy,qz,qw]`，位置为米、旋转为单位四元数，采用骨骼局部坐标。
模型指纹来自当前资源的 `Motions/physics.json`，不是凭形态名猜测。
无效指纹、骨架、数值或配对码均拒绝，保留已显示的姿势。

`clip` 请求在姿势字段之外携带 `frameTimes`（秒，首帧 0、严格递增）、`loops` 与 `framesBinary`。
`framesBinary` 为 base64 的逐帧逐关节定长记录（little-endian）：位置 3×Float32 米、
旋转 4×Int16 量化（除以 32767）。接收端解码后按与姿势相同的指纹、骨架与数值规则验证整段序列，
上限 1024 帧；包体仍受 2 MiB 单包上限约束（876 关节 × 16 帧约 420 KB）。
播放由 `RuntimeMotionClip` 在每个场景帧按已过时间取相邻两帧 slerp／lerp 插值写回，
`pose`／`motion`／`reset` 或关闭接收端都会清除片段并恢复待机。
回执包含帧数、时长、循环标记与当前帧索引；读回误差含义与姿势相同。

姿势先在主线程完整验证，再停止旧动画、清除排队动作并写入渲染骨骼。
每场景帧保持同一完整姿势；参考姿势期间暂停物理，避免诊断姿势被衣发／胸部求解覆盖。
恢复待机或播放内置动作后回到原动画与物理流程。暂停姿势期间关闭原动画触摸区域，避免区域错位。
回执包含骨骼数与渲染骨骼读回误差；成功回执仍需配合截图／真机外观检查。

## 重新生成私有参考姿势

```sh
node --loader ./tools/node_three_loader.mjs tools/bake_ue4_reference_pose.mjs \
  <SK_Female_Tpose.fbx> <当前导出使用的PMX> <输出t_pose.json> t_pose
```

A 姿势对应 `SK_Female_Apose.fbx` 与 `a_pose`。
转换按参考关节方向拟合身体、四肢、手掌与手指前两节，并计算 PMX Grant 辅助骨；
保持目标模型的尺寸与骨长，不直接复制 UE4 局部欧拉角。
末节指骨、头部绕轴细节仍保留目标默认状态，这两个文件用于参考姿势诊断，不代表完整动画重定向器。
同时生成 `.preview.json`，记录实际变形后的网格与方向误差，不包含贴图。
转换器拒绝覆盖原始输入；私有 PMX／FBX 和生成的姿势不提交 Git。

`tools.prepare_hsin_visionos` 增加 `--reference-apose`／`--reference-tpose`，
可在重建模型资源时同步生成并复制姿势至对应的 `Motions` 资源目录。
现有资源使用胸辅助骨试验 PMX 的指纹；更换原版 PMX 时必须重新生成相应姿势。

## 验证

```sh
python3 -m tools.verify_vision_motion --host <设备IP> --token-file <配对码文件> \
  --poses .runtime/ue4-reference/first --report .runtime/motion-first-check.json
```

检查实际写回、跨帧保持、错模型／错骨架／无效四元数／错配对码拒绝、挥手与恢复待机。
模拟器启动参数 `--character-hsin --form-first --motion-debug-check` 仅在 Debug 生效：
自动开启接收，并将临时配对码写入应用私有 Documents，供本机集成验证，不进入日志。
真机需正常在设置中开启；模拟器检查不代替头显局域网可达性与外观验收。

### 本次执行记录

- 2026-10-10 clip 时间轴：外部 FBX 循环动作经 `bake_motion_frames` 重定向为 16 帧（0.5 秒），
  `--clip` 单包 420 KB 上传真机，876 关节回执读回误差 0；头显本地时间轴推进与 0.5 秒循环吻合，
  Mac 断开后持续循环；面朝方向、起伏、插值平滑度经真机外观确认。模拟器 runtime 已随磁盘清理移除，
  本轮未做模拟器回归；帧序列重定向细节见 `.runtime/fbx-motion-test/`（不入 Git）。
- 2026-10-10 三维根位移：bake 改为绑定姿势基准的 XYZ 位移后重烘 Mast Loop0 与 Doggy Loop0 至
  `.runtime/motion-library/`；Doggy 呈现恒定 -15 厘米下沉加 Z 向 ±15 厘米骨盆摆动，符合源动作。
  桌面动作库与桥接菜单交付，命令行与桌面共用 `src/core/motion_link`；9 项桥接单元测试与
  桌面／设置回归通过。Doggy clip（16 帧 / 420 KB / 876 关节 / 读回误差 0）已上传真机，
  俯身下沉、顶胯节奏、面朝方向、手膝位置与循环衔接经用户真机确认 OK。
- 两种形态的 A／T 共四个姿势，关节方向拟合最大误差小于 0.000002 度。
- visionOS 模拟器真实网络发送、跨帧保持及 ModelEntity 渲染读回误差均为 0；截图确认网格随姿势改变。
- 两种形态均通过五类拒绝测试、挥手与恢复待机；另验证外部姿势 → 侧躺 → 起身 → 待机。
- Debug 模拟器构建、Release 真机签名构建及签名校验通过；Build 17 已安装至连接的 AVP。
- AVP 安装成功；开发工具自动启动请求在 30 秒后超时，需在头显手动打开应用。
- AVP 上手动开启端口后的局域网连通性、参考姿势外观仍待实机验收。
- 模拟器截图与回执保存在 `.runtime/ue4-reference/`，不提交私有模型或派生姿势。
