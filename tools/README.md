# tools/ 工具目录索引

> 日常开发提交前的统一自动门禁请直接运行 **`python3 engineering/check.py`**（由 `engineering/checks.json` 管理），无需手动逐条执行本目录的验证脚本。历史一次性调研与早期评测脚本已无损归档至 `tools/archive/`。

## 1. 服务、网关与发行入口
- **统一空间/语音网关**：已切换至 `aemeath-ios-remote/mac-gateway`（Pinned-HTTPS，`ai.hermes.ios-music-gateway`）；旧版 `hsin_vision_gateway.py` 与 `verify_vision_gateway.py` 已退役归档至 `tools/archive/`。
- `hsin_pc_voice_server.py` / `deploy_pc_voice.py` — （历史保留）Windows PC 端 STT/TTS/Hermes 桥接服务与部署
- `hsin_voice_server.py` / `hsin_gptsovits.py` / `gsv_conservative_entry.py` — 本机 GPT-SoVITS 语音推理服务
- `build_windows_release.py` — Windows x64 安装包与便携版构建入口
- `resolve_openclaw_secret.mjs` — 只读解析 OpenClaw 凭据引用（供 `src/core/openclaw_credentials.py` 调用）
- `provision_visionos_connection.py` / `launch_diagnostics.py` — 连接配置与启动诊断辅助

## 2. visionOS 模型、动作与空间资产流水线
- `prepare_hsin_visionos.py` / `prepare_visionos_assets.py` / `prepare_aemeath_interactions.py` — visionOS 私有模型与互动资产构建（步骤见 `docs/VISIONOS_HSIN_ASSETS.md`）
- `prepare_spatial_locomotion.py` / `prepare_spatial_capability.py` / `measure_spatial_envelope.py` — 空间步态、能力清单与身体通行包络生成
- `export_hsin_usdz.py` / `repair_spatial_face.py` / `spatial_face_mesh.py` — USDZ 导出与面部网格修复
- `bake_*.mjs` / `spatial_*.mjs` / `build_vision_motion_library.py` — 动作烘焙、衣发配置与局域网动作库生成
- `send_vision_motion.py` / `play_motion_frames.py` — Mac ↔ AVP 动作调试发送工具

## 3. 桌面角色包、骨架与动作转换
- `analyze_pmx_rig.mjs` / `build_character_package.mjs` / `register_character.py` / `inspect_pmx.mjs` / `rig/` — PMX 骨架分析与角色包构建
- `convert_cmu_motion.py` / `retarget_cmu_transitions.mjs` / `convert_heart_pose.py` / `node_three_loader.mjs` — CMU 侧躺/起身与手势重定向

## 4. 语音素材准备与训练（私有权重不入库）
- `prepare_kurobbs_voice.py` / `prepare_wuwa_wiki_voice.py` / `prepare_release_voice.py` / `train_hsin_voices.py` / `finalize_hsin_voices.py` / `validate_hsin_voice.py`

## 5. 定向专项验证脚本（按需手动运行）
- **visionOS 专项**：`verify_vision_*.py`、`verify_live_spatial_gateway.py`、`verify_spatial_gait_resources.py`
- **桌面与平台专项**：`verify_macos.py`、`verify_macos_app.py`、`verify_windows_release.py`、`verify_pmx.py`、`verify_running.py`、`verify_side_lying.py`、`verify_pose_transitions.py`、`verify_gestures.py`、`verify_companion.py`、`verify_streaming_speech.py` 等（具体使用场景见 `docs/ROADMAP.md` 与 `docs/MACOS.md`）

## 6. 历史归档（`tools/archive/`）
早期 Gemma/Qwen 评测与微调脚本、早期权重/FBX/骨架一次性调试脚本共 30 份已移至 `tools/archive/`，仅供追溯。
