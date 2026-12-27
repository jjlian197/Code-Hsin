# M4：真实环境遮挡与静态避障

日期：2026-10-14 起。基线：Build 30，`codex/visionos-port`。用户已确认本方案并授权开工。当前开发为 Build 31：房间网格、遮挡、静态占用规划与环境变化降级已接入；继续仅测试心一形态。开发回合未安装 AVP，随后按用户明确授权已覆盖安装 Build 31，真实 ARKit 扫描仍待用户验收。

## 范围与实施顺序

1. **房间网格生命周期**：在现有 `SpatialTrackingController` 的 ARKit 会话中加入可选 `SceneReconstructionProvider`，复用主动开启、worldSensing 许可、代次及退出清理。处理网格新增／更新／移除；不建立第二个互相竞争的世界跟踪会话。设备不支持重建时保留 M3，明确区分 M3 与 M4 的能力状态。
2. **遮挡与调试显示**：单独的房间网格实体根，真实网格使用 `OcclusionMaterial`，调试模式可显示网格。异步网格生成检查场景代次与该网格修订号，删除或迟到更新不能重新挂入旧实体。房间网格不作为互动按钮的输入目标。
3. **静态避障**：依据角色当前支撑高度及身体高度带，从网格三角形提取保守的水平占用区域，保留身体半径余量。避免把包含地面／墙面的整块 mesh anchor 包围盒当作家具。对大量网格使用有预算限制的占用栅格与路径规划，不能将大量小障碍直接塞进现有少量家具可见性图。目标、路径、单帧运动均检查安全；未知范围、无可行路径或处理预算超限时拒绝移动。
4. **更新与降级**：障碍变动先停止正在执行的路线，再允许用户重新发起规划；跟踪暂停、许可撤销、网格无效或扫描失效时冻结最后位置、禁用环境导航并显示原因。恢复感知后仍需新鲜有效环境数据，不能把 provider 恢复运行直接当作障碍地图已恢复。

## 与已有功能的边界

- Full 模式继续使用虚拟家具路线；Mixed 模式仅在有效房间数据下启用真实环境导航。M3 世界锚点保持独立所有权；锚定时不直接覆盖世界位置或偷偷解除锚定。
- 遮挡采用房间网格，不提供逐顶点衣料与真实家具的精密碰撞。动态环境降级是停止并重新规划，不是实时追踪行人绕行；跟随、巡游与 AI 意图执行仍属 M5。
- 保留角色动作、衣发求解、侧躺、对话、现有设置与窗口入口。只读原模型／动作资源；默认不开麦、不开启空间感知，不自动安装 AVP。

## 验证与完成门槛

| 项目 | 模拟器／开发证据 | 真实 AVP 证据 |
| --- | --- | --- |
| 网格生命周期 | 明确标记的网格新增、更新、移除、异步迟到拒绝及退出／重开 | 真实 ARKit 网格与权限行为 |
| 遮挡 | 同一网格呈现路径中的角色前后遮挡画面，调试显示切换 | 实际桌椅／墙体遮挡及边界质量 |
| 静态避障 | 心一形态绕障、身体余量、目标被占／路径不可达／地图预算降级 | 真实家具路线与实际空间位置一致 |
| 环境变化 | 障碍更新及时停止，跟踪／许可失效冻结位置，恢复需新鲜数据 | 真实网格更新与跟踪中断／恢复 |
| 回归 | M1 虚拟路线、M3 平面摆放、比例及衣发持续更新；Debug 和 Release SDK 构建 | 空间手势、舒适度及对话由用户主动验收 |

模拟器测试网格不得计为真实房间扫描通过。实施与验收逐项记录，当前 AVP 安装为 Build 31。用户反馈 Build 29 真机基本通过，但真实 M3 逐项结果未收齐，M4 的真实网格不能以该反馈替代验收。

## Build 31 实现与边界

- `SpatialRoomMesh.swift`：渲染／导航共用的局部三角形与世界变换；每个网格的修订票据、移除与场景代次保护。新网格生成期间禁止导航；单个网格 5 万顶点／10 万面、全图 20 万顶点／20 万面及 64 个网格修订记录预算，超限进入降级状态，不使用部分地图继续走动。
- `SpatialRoomMeshLoader.swift`：核对顶点格式、缓冲边界和索引宽度，按 12 字节 float3 读取，避免按 SIMD3 内存布局多读一个 float；同一快照生成真实输入和测试输入的渲染网格。遮挡实体不设置输入目标，避免抢占控制面板与角色的点击。
- `SpatialTrackingController.swift`：可选 SceneReconstructionProvider 共用原会话；新增／变化／移除更新实体和导航状态，完全相同的更新不反复取消行走。恢复时清除渲染缓存与旧任务，必须收到新网格，防止一个新块重新启用旧遮挡。
- `SpatialRoomNavigation.swift`：0.2 m 栅格，限定当前空间控制范围 x∈[-3,3)、z∈[-6,-0.8)。按当前脚底高度筛选地面、按身体高度带投影障碍；地面支持检查单元四角，身体半径随模型比例膨胀并保留栅格不确定性余量。未知支持、被占用目标／起点、不同支撑高度、不可达路径或 20 万次栅格检查预算超限时拒绝移动。它是保守的水平导航，不是完整 NavMesh、楼梯／多层行走或精确衣料碰撞。
- `CompanionStore.swift`：Mixed 环境显式开启网格功能后使用上述规划；每帧检查路径，新环境输入及时取消旧移动。重置需确认目标安全，真实环境演示从当前位置出发，不先传送到固定起点。用户需重新发起命令，不在恢复时偷偷继续旧路线。状态栏显示扫描暂停、恢复等待、路线取消及目标不可通行原因，语音进行时保留语音状态优先级。
- `ImmersiveCompanionView.swift`／`RoomPlacementPanel.swift`：主动开启房间扫描、可选轮廓显示；只有当前会话已接受的网格可呈现。Debug 测试入口均明确标记模拟数据，Release 不含自动测试入口。

第一轮原生导航测试因近距离遮挡卡片的保守膨胀占用起点而未开始移动。此拒绝行为保留；绕行测试使用路段中间的障碍，原始失败回执保留，不将其计为通过。

当前验证工具：`tools.verify_vision_room_mesh` 检查实际遮挡／轮廓／移除画面及生命周期；`tools.verify_vision_environment` 检查实际路线／到达和更新／跟踪中断时停止。原始记录保留在私有 `.runtime`，最后验证结果见迁移计划及下方续记。

## Build 31 验证记录

| 要求 | 当前证据 | 未完成门槛 |
| --- | --- | --- |
| 网格新增／更新／移除与晚到保护 | Swift 状态检查覆盖修订替换、移除、代次、拒绝／错误优先级、等待生成时禁用导航、顶点／索引预算；原生测试网格呈现及移除回执 | 真正的 ARKit MeshAnchor 缓冲与更新顺序需设备验证 |
| 角色遮挡与轮廓显示 | 已查看原生 occlusion／debug／removed 截图：遮挡挡住下半身，轮廓显现，移除后全身恢复；实体实际有 OcclusionMaterial 且无输入目标 | 真实桌椅／墙体网格精度与遮挡边缘待 AVP |
| 静态避障 | 直接通路、身体余量、绕行各段、起点／目标被占、未知支撑、不同高度、巨大坐标、预算及非单位世界变换检查通过；64 个原生样本中实际到达近处，最大横向偏移约 1.30 m，起步／循环／停步均出现；四个障碍附近样本保留身体余量 | 实际房间地图与角色脚底坐标、复杂家具和性能待 AVP |
| 环境变化降级 | 原生 11 项回执通过：到达、更新时正在行走、立即停止与位置保持、重新规划、跟踪丢失停止／冻结／拒绝、没有新网格不能恢复、收到新网格重新允许移动、许可拒绝停止。恢复走同一个生产缓存清理函数 | 真实许可变化、provider 暂停与移动家具的数据更新待 AVP |
| 回归与构建 | 原有移动控制器定向检查通过；M3 的 12 项 room-only 原生回归通过，未重复路线／休息；Debug 与未签名 Release SDK 构建通过 | 本轮不启用真人麦克风／服务，不将静态代码保留当作全部语音和触摸重新验收 |

私有证据：`.runtime/m4-environment31-validated/native-environment.json` 与 `mesh-detour.png`；`.runtime/m4-mesh31-validated/native-room-mesh.json`、`occlusion.png`、`debug.png`、`removed.png`；`.runtime/visionos-m4-{build31,sdk31,environment31-validated,mesh31-validated,m3-regression31}.log`。原始未通过的近距离障碍检查保留在 `.runtime/m4-environment31/`。

当前模拟器 `SceneReconstructionProvider.isSupported=false`，M3 平面提供者也不支持。上述模拟输入和实际渲染证明开发路径可执行，**不能证明真实房间扫描或整体 M4 真机验收完成**。按本轮确认范围，不签名安装 AVP、不提交／推送；头显保留 Build 30。

复验命令（会重装并启动目标模拟器开发应用）：

```bash
python3 -m tools.verify_vision_room_mesh --device <模拟器ID> --app visionos/.build-simulator/Build/Products/Debug-xrsimulator/HsinVision.app --output /tmp/hsin-m4-mesh
python3 -m tools.verify_vision_environment --device <模拟器ID> --app visionos/.build-simulator/Build/Products/Debug-xrsimulator/HsinVision.app --output /tmp/hsin-m4-navigation
```

## Build 31 安装回执

用户在开发验证后明确要求安装。已用原团队与应用标识签名 Release，签名、目标设备描述文件及已知凭据包扫描通过；AVP 应用列表确认 1.0.0 / Build 31，安装前后原有 15 项 UserDefaults 设置全部保持。远程启动命令超时，尚未确认用户打开画面，未主动开启麦克风／房间扫描。私有记录：`.runtime/visionos-m4-signed31.log`、`visionos-avp-install31-validation.json`、`visionos-avp-launch31.log`。未提交／推送；此回执不代表 M4 真机功能验收通过。

## 实施前 SDK 验证

2026-10-14，独立接口探针以工程最低版本 visionOS 2.0 为目标通过类型检查，确认以下调用可在本机 Xcode 27.0 SDK 编译：

- `SceneReconstructionProvider(modes: [.classification])`、所需授权查询，以及与现有 world／planes provider 在同一会话中运行。
- 网格顶点 offset／stride／format、面索引宽度与三角形类型、分类缓冲及世界变换读取。
- `MeshResource(from: MeshAnchor)`、`ShapeResource.generateStaticMesh(from:)`、`OcclusionMaterial`、静态碰撞体组件。

私有探针与日志位于 `.runtime/M4SDKProbe.swift`、`.runtime/m4-sdk-probe.log`。这是实施前证据，只证明 API 可编译；当前接入和模拟器证据另外记录，不能把探针当作真实遮挡／导航验收。

## 依据

- [Apple：SceneReconstructionProvider](https://developer.apple.com/documentation/arkit/scenereconstructionprovider)
- [Apple：用真实环境遮挡虚拟内容](https://developer.apple.com/documentation/visionos/obscuring-virtual-items-in-a-scene-behind-real-world-items)
- 本机 Xcode 27.0 SDK 提供 `MeshResource(from: MeshAnchor)` 与 `ShapeResource.generateStaticMesh(from:)`；实际使用须通过构建验证。
