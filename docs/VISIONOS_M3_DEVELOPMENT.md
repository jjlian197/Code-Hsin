# M1–M3 开发与模拟器记录（Build 22 起）

日期：2026-10-11。分支 `codex/visionos-port`。用户授权继续推进到 M3，并在模拟器测试；沿用仅测试心一形态的范围。工作区含此前未提交改动，本次未提交、未安装 AVP。

## 当前能力

| 阶段 | 已实现 | 验证边界 |
| --- | --- | --- |
| M1 | Mixed／Full 切换、虚拟地面和距离标记；世界位置／物理比例／模型展示分层；走近、返回、往返演示、停止、重置；姿态／模型／模式变化取消移动 | 心一形态模拟器往返、停止、重置和比例检查通过；真实双眼透视、舒适度和其他模型的新移动动作未验收 |
| M2 | 两件虚拟家具及静态碰撞体；考虑角色半径的矩形可见性图寻路；每段移动再次检测通行；走到休息垫后调用已有侧躺／起身 | 模拟器绕行和休息通过；碰撞为平面身体包络，未实现家具与动态衣料逐顶点碰撞；没有新增坐下动作 |
| M3 | 用户主动开启 ARKit 世界跟踪和水平平面识别；地面／桌面分类、支撑范围显示、平面点击或面板选择；WorldAnchor 写入、按角色／形态保存标识、恢复更新、解除；跟踪失效停止运动，保持最后位置；权限拒绝／不支持／错误降级 | 真机 SDK Release 编译通过（未签名）；模拟器实测平面提供者不支持，正确显示手动摆放降级；测试平面与锚点更新单独标记模拟数据。真实感知和跨启动重定位仍待 AVP 验收 |

当前 Build 29：M1 自动移动仅开放心一形态；其他角色保留手动摆放、互动与 M3 平面摆放。Build 24 已接入距离驱动起停，Build 25 接入任意角度转身模板，Build 27 加入循环／停步姿态入口选择；尚未完成精确足接触相位或腿部 IK。下方 Build 22 证据及后续逐版记录分别保留当时边界。

## 实现和原因

- `SpatialLocomotionController.swift`：独立维护位置、朝向、目标和代次。单帧时间限幅；目标覆盖、停止和姿态互斥避免过期动作继续移动。演示保持物理比例，往返目标为 z=-4／-1.5。
- `SpatialNavigation.swift`：少量矩形家具使用可见性图和最短路径；膨胀障碍边界表示身体半径，拒绝被占用的起点／目标和无路可走的请求。不用根节点点碰撞代替身体体积。
- `MotionDebug.swift`／`prepare_spatial_locomotion.py`：复用已验证的完整关节播放器，按目标双脚纵向摆幅测得约 1.432 m 步行周期；按世界速度与比例调整播放时间，加入限幅 8 cm 的水平支撑脚补偿及约 0.18 秒初始混合。补偿不是完整腿部 IK，也不是精确鞋底碰撞。
- `CompanionStore.swift`：运动只更新世界位置和朝向；物理比例单独保留。实际步行姿势先写入，再运行现有衣发／胸部求解；移动期间暂停身体触摸，其他对话逻辑复用。手动摆放保存与临时移动分开。
- `SpatialTrackingState.swift`／`SpatialTrackingController.swift`：状态与真实 ARKit 输入分离，便于模拟器验证权限／失效行为。每次开启创建新的 provider；异步工作检查代次。更换锚点等待期间保留旧位置，添加失败还原原状态；拒绝许可之后不接受迟到锚点更新。仅清理本应用记录的锚点。
- `RoomPlacementPanel.swift`／`ImmersiveCompanionView.swift`：用户主动选择地面或桌面，按当前身体半径保留平面边界余量；采用半透明填充和轮廓，便于看清范围。锚定期间移动被拒绝，用户可解除锚定后自由摆放。模拟器测试入口和测试标签只用于开发构建。
- `Info.plist`：新增 `NSWorldSensingUsageDescription`；主动开启后申请 `.worldSensing`。默认不启动房间感知，不开麦。

## 验证证据

- 定向 Swift 检查：往返与到达、停止／重置、覆盖命令、掉帧限速、姿态拒绝；家具通行余量、不可达与阻塞起终点；平面边界余量、桌面高度、锚点身份、失效／恢复／移除、更换期间保留位置、过期旧锚点拒绝；场景开闭及角色／模式摆放隔离。
- Simulator Debug Build 22 构建通过；实际运行于 visionOS 27.0。五次以上世界运动阶段变化，家具绕行后返回起点；固定比例 1；到达休息处后侧躺，躺下时移动请求被拒绝。默认收音关闭。
- 原生模拟器综合回执约 49 个场景采样；支撑脚补偿的采样残差最大约 0.0182 m，物理步进持续，记录的求解耗时峰值约 2.31 ms。指标只证明本次场景和采样，不代表全动作或真机性能／足底接触验收。
- 显式模拟地面／桌面经同一状态与摆放路径运行：地面锚定、跟踪中断／恢复、锚定时拒绝移动、桌面根高度实际回读 0.75 m、解除、停止与重新开启通过。测试模型／平面已实际渲染。原生能力查询为 `unsupported`，没有将测试平面计作真实房间识别。
- Release 真机 SDK 编译通过，`CODE_SIGNING_ALLOWED=NO`；不是签名包或 AVP 安装成功。
- 私有证据：`.runtime/visionos-spatial22-native.log`、`.runtime/spatial22-validation/native-spatial-validation.json`、`.runtime/spatial22-validation/table-preview.png`；构建日志 `.runtime/visionos-spatial22-final-build.log` 和 `.runtime/visionos-spatial22-device-sdk.log`。

可复验：

```bash
python3 -m tools.prepare_spatial_locomotion --frames .runtime/walking-preview/first/walk --physics visionos/HsinVision/Resources/Characters/HsinFirst/Motions/physics.json --output visionos/HsinVision/Resources/Characters/HsinFirst/Motions/locomotion_walk.json
python3 -m tools.verify_vision_spatial --device <已启动模拟器ID> --app visionos/.build-simulator/Build/Products/Debug-xrsimulator/HsinVision.app --output /tmp/hsin-spatial-validation
```

生成姿势包、模型和截图保留本机，不进入 Git。验证工具会重新安装并启动目标模拟器中的开发应用；不操作 AVP，不调用聊天／语音服务。

## 验收和下一步

- 开发已接入 M3 的真实 API 和模拟器验证路径；M1–M3 的真机门槛仍分开登记，不宣称整体里程碑验收完成。
- M1／M2 动作继续精修：任意角度转身脚步、起停相位、足底接触、手动摆放中断与自然过渡；扩展到另外两份模型需要各自准备资源。
- M3 真机重点：首次许可／拒绝／撤销，实际地面与桌面选择，锚点追踪失效恢复，退出／重开后的重定位。当前平面使用范围矩形，不提供真实家具遮挡和避障；后者仍属 M4。

依据：[Apple ARKit 与 visionOS](https://developer.apple.com/documentation/visionos/bringing-your-arkit-app-to-visionos)、[检测平面摆放](https://developer.apple.com/documentation/visionos/placing-content-on-detected-planes)、[世界空间锚定](https://developer.apple.com/documentation/visionos/tracking-points-in-world-space)及本机 Xcode 27.0 SDK 的 ARKit 接口。

### 锚点异步更换补充

后续源码检查发现，同一场景代次不足以区分连续两次平面选择。已增加串行操作门和独立操作票据：忙时禁止再次更换／解除，退出、许可撤销或 provider 中断使票据失效，过期完成不能覆盖新状态。过期添加或旧锚点清理失败只登记本应用拥有的 UUID，下一次真实会话恢复时重试；不删除全部 ARKit 锚点。更换失败仅恢复锚点字段，保留期间收到的新平面数据。许可拒绝的状态优先于后到的 provider 暂停／锚点移除事件。

## Build 23：锚点切换与保存补强（2026-10-11）

- 锚点写入／解除使用串行票据，忙时界面禁止重复操作；退出场景、provider 暂停／出错及许可撤销使未完成票据失效。
- `SpatialAnchorPersistence.swift` 统一角色／形态锚点 ID 与本应用待清理 ID 的读写。重新创建存储实例、两形态与角色隔离、旧 ID 延迟移除不清掉新记录、失败清理去重／重试通过隔离 UserDefaults 检查。这证明标识保存，不等于 ARKit 真机重定位通过。
- 锚点更换失败只回滚锚点字段，保留期间新到的平面；中断后的迟到添加负责清理自己创建的锚点，不接管当前场景。拒绝许可后的 provider 暂停或移除不会把状态改回可用。
- 操作门的过期票据、新操作保护及阻止同时更换，通过定向 Swift 检查。Simulator Debug 和未签名 Release 真机 SDK Build 23 编译通过。
- 综合原生模拟器检查继续仅使用心一形态；模拟器真实平面检测仍为不支持。构建／运行证据在 `.runtime/visionos-spatial23-*.log`，不改变 AVP 上已安装版本。

## Build 24：起停按实际移动距离采样（2026-10-11）

### 变更与原因

- `SpatialGaitState.swift`、`CompanionStore.swift` 将长路段分为起步／循环／停步；`MotionDebug.swift` 通过共用 `SpatialTravelCurve` 反查采样时间。`prepare_spatial_locomotion.py` 共用 FK，依据当前模型支撑脚后移量生成累计曲线（起步约 1.390 m、停步约 1.151 m），按模型比例换算世界距离。
- 初次固定时长实验的起步／停步残差分别约 37／30 cm，原因是动作时间和世界速度分离。改为距离采样，到达前进入停步；短绕行段用循环加短过渡，避免把超过路段长度的片段强行压缩。手动停止立即停住并混合回待机。衣发／胸部求解保持原顺序。
- 起步在保留停步距离后切换循环，尚未选择精确左右脚循环入口。停步结束转待机，转向仍由世界父实体驱动；没有新增完整腿部 IK、鞋底碰撞或任意角度转身脚步。

### 验证与边界

- `SpatialGaitChecks.swift` 检查重复请求、重启／取消、掉帧限幅、距离驱动状态边界；共用曲线的平段插值、越界、非法／非有限输入通过。生成器共用 FK 改造后，三个片段与原生成 JSON 完全一致，原素材只读。
- 最终 Simulator Debug 与未签名 Release 真机 SDK Build 24 编译通过。仅心一形态，在 visionOS 27.0 模拟器完成 48 个场景采样：往返、立即停止、重置、家具绕行、到休息处侧躺、躺下拒绝移动、固定比例、持续物理步进、模拟地面／桌面锚定和跟踪失效恢复通过；麦克风关闭。
- 距离修正初次重测残差：起步 0、停步约 0.85 cm、循环约 0.15 cm；最终含截图检查采样为起步 0、停步 0、循环约 0.30 cm。均为 1 秒探针采样、8 cm 限幅补偿后的诊断残差，不是全帧鞋底接触误差。工具现按三个片段分别报告，并拒绝任一采样残差超过 5 cm。
- 已查看起步／循环／停步实际截图，姿势、衣发及场景可见；家具和裙摆遮住部分腿部，截图不能证明完整足底接触或过渡自然度。还需无遮挡连续画面精修。
- 真实 PlaneDetectionProvider 仍返回不支持；地面／桌面检查为明确标记的模拟数据。真实许可、地面检测、锚点跨启动重定位仍待 AVP。没有签名、安装 AVP、提交或推送。
- 证据：`.runtime/spatial24-final-validation/native-spatial-validation.json`、三个 `locomotion_*.png` 与 `table-preview.png`；`.runtime/visionos-spatial24-final-{build,native,device-sdk}.log`。

下一步：接入左右转身脚步与任意角度控制，选择起停脚相位，再检查无遮挡连续画面。M3 API 已接入，真实设备验收门槛保持未完成。

## Build 25：转身脚步接入世界移动（2026-10-11）

- `prepare_spatial_locomotion.py` 从左右约 90°／1.167 秒素材提取朝向进度，剥离 `j1` 根关节的 Y 旋转、保留倾斜与垂直起伏。世界父实体按同一曲线驱动朝向，避免重复转向。生成片段保留本机，原素材只读。
- `SpatialLocomotionController.swift` 支持正负任意目标角：超过 90° 分成连续四分之一转，末段按剩余角度驱动；`MotionDebug.swift` 同时缩放小转角姿势幅度。每步段重新从当前渲染姿态短混合，沿用衣发／胸部更新；转身不做直行支撑脚锁定，避免误锁拖动身体。停止仍立即取消。
- 定向 Swift 检查覆盖 ±方向、15°／45°／90°／180°、大转角分段、幅度、无世界平移及中断；已有绕行通行检查通过。两份生成资源的残留局部朝向小于 0.003 rad（保留倾斜造成的分解残差），原始 90° 朝向不再留在动作里。
- Simulator Debug 和未签名 Release 真机 SDK Build 25 编译通过。仅心一形态，visionOS 27.0 原生综合检查通过：53 个场景采样、左右两种转身、两步段、绕行／往返／立即停止／重置／休息，以及模拟地面／桌面／锚点失效恢复。13 个转身采样的渲染骨架局部朝向最大约 0.0072 rad，验证没有叠加原始 90° 根旋转；步幅增益约 0.439–1。
- 直行诊断残差：起步 0、循环约 0.37 cm、停步约 3.33 cm。仍为限幅补偿后的稀疏探针采样；与上一轮数值不同，不能宣称所有足底已锁住。转身跳过直行锁脚，其零残差不用于证明转身足底接触。
- 已查看左右实际渲染截图，可见方向／身体姿态变化；家具遮挡部分腿部，精确足底接触和过渡自然度仍待无遮挡连续画面。转身模板已接入，不再只是旋转父实体；左右脚起停相位选择、完整 IK 未完成。
- 证据：`.runtime/spatial25-validation/` 与 `.runtime/visionos-spatial25-{build,native,device-sdk}.log`。默认收音关闭；未签名、未安装 AVP、未提交／推送。真实房间识别与重定位仍待 AVP。

下一步：起停与循环的左右脚相位选择、无遮挡连续动作验证；同时检查 ARKit 启动失败与许可撤销事件的优先级。M1–M3 真实设备门槛仍未关闭。

## Build 26：M3 中断与恢复优先级（2026-10-11）

### 根因与修复

- 修复前的隔离复现：许可拒绝后写入 provider 错误会变成 `failed`；状态层接受迟到锚点后会变成 `anchored`。原控制器已有部分拦截，但 `session.run` 的失败没有撤销锚点票据，保护并不统一。
- `SpatialTrackingState.interrupt` 统一许可／错误／暂停优先级并撤销未完成票据。许可拒绝优先于迟到错误和暂停；错误优先于暂停。迟到锚点更新、新锚点期望和回滚不能清除拒绝／错误，移除锚点保留中断状态。重新开启仍由新的场景代次恢复。
- `SpatialTrackingController` 的许可事件、provider 错误／暂停及启动失败复用同一路径。平面按钮与空间平面显示在未就绪时禁用；没有拥有锚点的暂停，在 provider 恢复运行后重新允许选择平面。已有锚点仍等待真实 `isTracked` 更新，不能仅凭 provider 运行就宣布锚定恢复。
- 定向检查覆盖票据撤销、事件顺序、迟到锚点／回滚、新锚点拒绝、拒绝状态下解除、重开与恢复；隔离 UserDefaults 检查继续通过。只在 Debug 的模拟平面会话注入测试事件，真实会话不接受注入。

### 转身检查诊断

原生综合检查曾因转身朝向断言失败。保存原始观察并以 0.2 秒补采样确认，超阈值发生在最初 0.18 秒的姿态混合期间，继承了上一姿态的局部朝向（补采样最大约 0.155 rad）；稳定转身最大约 0.00272 rad，源 90° 根旋转没有重复叠加。检查改为分别记录初始混合与稳定段：稳定段保留 0.02 rad 门槛，初始混合设 0.35 rad 上限；不把早期混合误当作模板根旋转。失败时先保留 `native-observations.json`，不丢弃定位证据。过渡自然度仍不能靠这个数值验收。

### M1–M3 未关闭项目核对

| 范围 | 当前证据 | 未关闭的边界 |
| --- | --- | --- |
| Full／Mixed、原体积窗口入口、三层变换与单一场景生命周期 | 已有状态／尺度检查和原生模拟器运行；当前源码保持独立世界位置、比例和模型展示 | 真实双眼透视、舒适度、系统空间退出行为需 AVP |
| 4 → 1.5 → 4 m、停止／重置、绕行／休息 | 心一形态原生回执、关节播放器与实际截图；固定比例、路径通行、停止及侧躺拒绝移动 | 起停精确脚相位和无遮挡连续足底外观未完成；其余模型的自动移动资源未准备，未测试 |
| 原动作／面部／语音／触摸 | 保留原接口与实体层级，运动期间触摸暂停，默认收音关闭 | 本轮未调用真实语音／聊天服务，也未进行真人命中或其他模型全面回归 |
| 世界跟踪、水平地面／桌面、锚定／保存／恢复／解除 | 真实 ARKit API 与权限代码、未签名真机 SDK 编译、状态／存储检查；明确标记的模拟输入验证同一路径 | 模拟器 PlaneDetectionProvider 不支持；真实许可、平面检测、锚点跨启动重定位尚未证明 |
| 交付与安全 | 代码与文档保持当前工作区，私有资源／证据不进入 Git；无新麦克风采集 | 未签名部署、未安装 AVP、未提交／推送；不宣称完整里程碑真机验收完成 |

本轮不是 M3 真机验收完成。继续动作衔接与模型资源适配；实际 ARKit 行为须在设备验收时补足证据。

### Build 26 最终证据

- Simulator Debug 与未签名 Release 真机 SDK 最终构建通过。心一形态原生综合回归通过，55 个场景采样；新增的无锚点跟踪恢复、许可拒绝保留、迟到错误／锚点拒绝、拒绝状态解除与重开后桌面锚定均通过。真实 provider 能力仍为不支持，事件与平面均标记模拟数据。
- 稳定转身局部朝向最大约 0.00166 rad；含初始混合的最大值约 0.14562 rad。直行采样残差在限幅补偿内，不把稀疏采样的零值当作足底完全无滑步。
- 证据：`.runtime/spatial26-validation/native-spatial-validation.json` 与 `native-observations.json`；`.runtime/visionos-spatial26-final-{build,native,device-sdk}.log`。先前失败诊断保留在 `.runtime/spatial26-heading-diagnostic/` 和 `.runtime/spatial26-live-turns.json`。
- 默认收音关闭，未调用语音／聊天服务，未安装 AVP，未提交／推送。目标仍在推进，未关闭项保持上表状态。

## Build 27：按双腿姿态选择起停入口（2026-10-11）

- `prepare_spatial_locomotion.py` 为心一形态步态资源加入双腿六关节标识；`SpatialGaitPoseMatcher` 比较目标模型的局部旋转均方角差，四元数 q／-q 等价，衣发／脸部不参与选择。
- `RuntimeMotionClip` 从当前渲染姿态选择循环帧；停步仅在前 0.2 秒选择入口，剩余累计距离随之调整。`CompanionStore` 用独立的短混合时钟，不因选择后面的循环相位跳过 0.18 秒过渡。起步仍从片段首帧开始；不是完整接触相位求解或腿部 IK。
- 定向检查覆盖左右腿相位不匹配、四元数符号、非有限／空／零旋转拒绝，原状态和距离曲线检查通过。资源的六关节与源哈希匹配，原素材只读。
- Simulator Debug 与未签名 Release 真机 SDK Build 27 构建通过。仅心一形态，58 个原生采样完成往返、转身、停止／重置、绕行／休息及 M3 模拟平面／拒绝／恢复回归；收音关闭。
- 循环入口实际选到约 0.133／0.867 秒；代表性六关节 RMS 旋转差从约 20.4° → 13.6°、15.7° → 10.3°。停步入口约 0.067 秒，约 27.5° → 24.6°。匹配确实改善入口姿态误差，但残差仍存在；不能把它称作精确足接触相位已完成。
- 限幅支撑脚诊断残差：起步 0、循环约 3.31 cm、停步约 2.60 cm。与前几轮不同，不宣称本次改善了全程滑步；稀疏采样和 8 cm 补偿不代表真实鞋底误差。已查看循环与停步截图，模型／衣发可见，家具仍遮挡部分腿部，接触自然度继续待无遮挡连续画面。
- 证据：`.runtime/spatial27-validation/`、`.runtime/visionos-spatial27-{build,native,device-sdk}.log`。未签名、未安装 AVP、未提交／推送。实际 ARKit 感知、许可与跨启动重定位仍待 AVP。

下一步优先取得无遮挡连续动作画面并检查接触；另外两份模型的自动移动资源仍待适配，继续遵守仅测试心一形态的范围。

## Build 28：无遮挡原生录像检查（2026-10-11）

- Device Hub 27.0 提供模拟器窗口，旧 `Simulator.app` 路径已不适用；本轮相机拖动未产生可确认视角变化，未用它作为通过证据。
- `--spatial-gait-inspection` 仅在 Debug 隐藏两件测试家具的 ModelComponent，保留 CollisionComponent、静态 PhysicsBodyComponent、虚拟地面与原有寻路。长首段先暴露起步／循环／停步，再执行 4 → 1.5 → 4 m；不修改模型比例。检查模式不保存临时摆放，不随正常启动开启，Release 不含该入口。
- `tools/inspect_vision_gait.py` 复用已有模拟器命令函数，记录真实显示屏视频、逐段到达和场景观察；最终主动结束并等待视频编码器完成。不是离线姿态模拟或生成画面。
- Simulator Debug 与未签名 Release 真机 SDK Build 28 构建通过。仅心一形态，约 59.23 秒原生录像、172 个观察样本；三个路段到达目标、比例 1、收音关闭通过。两个家具网格隐藏，碰撞与静态物理组件均实测保留。
- 已查看原录像抽取的起步／迈步／收步帧：家具不再遮挡双腿，可见腿部姿态改变及衣发跟随。脚部与虚拟地面可见，但控制工具条仍遮挡部分腰部；本次抽帧不能证明全帧鞋底精确接触。连续视频保留，精确滑步和舒适度仍待进一步检查／真人验收。
- 证据：`.runtime/spatial28-inspection/gait.mp4`、`observations.json`、`summary.json` 与 `locomotion_*.png`；`.runtime/visionos-spatial28-{build,inspection,device-sdk}.log`。检查完成后恢复普通心一形态启动，家具隐藏入口不再启用。
- 未重复 M3 的平面／权限回归：本轮仅增加 Debug 观察方式，M3 生产状态逻辑未改；沿用 Build 26／27 已记录的模拟输入证据，实际 ARKit 感知与重定位仍待 AVP。本轮未调用语音服务、未安装 AVP、未提交／推送。


## Build 29：中断后的失败锚点更换（2026-10-11）

- 已复现旧逻辑：新锚点等待写入时被权限中断，随后写入失败，旧坐标仍在，但失败的新标识会残留。共享回退逻辑按场景代次、当前标识与新操作忙碌状态核对所有权；只恢复属于本次失败的旧锚点，保留许可中断状态及新平面更新。成功添加后仅旧锚点清理失败，仍保留已保存的新锚点。
- 状态定向检查通过：旧标识／坐标恢复、拒绝状态保留、平面更新保留；新操作、移除、标识替换及场景切换均拒绝过期回退。Simulator Debug 与未签名 Release 真机 SDK Build 29 构建通过。
- 仅心一形态进行原生 M3 定向回归：12 项检查通过，包含失败替换恢复、地面／桌面放置、跟踪丢失／恢复、拒绝状态、解除／关闭／重开。桌面渲染位置回读 0.75 m；收音关闭。本轮跳过已验的休息与步行全程，回执 restChecked=false，不重复计为通过。
- 失败替换注入只在 Debug 模拟平面状态中运行，调用生产共享回退函数；它不是实际 ARKit addAnchor 异常验收。模拟器真实 PlaneDetectionProvider 仍为 unsupported；AVP 的感知、许可及跨启动重定位继续待验。
- 证据：`.runtime/spatial29-room/receipt.json`、`.runtime/visionos-spatial29-{build,room,device-sdk}.log`。完成后恢复普通心一形态启动。未安装 AVP、未提交／推送。

### Build 29：低用量 M3 复验入口

- `tools/verify_vision_spatial.py --room-only` 复用原检查流程，仅启动心一形态并执行 M3 的 12 项检查，明确跳过路线／休息，不读取旧路线回执冒充本次验证。原完整检查入口保持不变。
- 原生执行通过并检查实际桌面摆放截图：模型双脚位于橙色测试平面附近，测试地面与桌面轮廓显示。这是模拟平面上的渲染证据，不能证明背景真实家具识别或真实碰撞。
- 复验记录：`.runtime/spatial29-room-tool/{native-spatial-validation.json,native-observations.json,table-preview.png}`。测试结束恢复普通启动；未新增应用构建／部署。

```bash
python3 -m tools.verify_vision_spatial --device 6488993B-48C5-401B-85A7-6444E49B8718 --app visionos/.build-simulator/Build/Products/Debug-xrsimulator/HsinVision.app --output /tmp/hsin-room-validation --room-only
```

**剩余验收门槛**：首次空间许可与拒绝／撤销、真实地面／桌面分类、实际 WorldAnchor 写入／中断恢复、应用退出重开后的真实重定位。当前模拟器能力返回 unsupported，以上四项不能通过增加模拟输入来关闭；需要 AVP 的运行证据。M4–M5 保持未开始。

## 2026-10-14：Build 29 真机安装

- 按用户授权，以原应用标识和团队重新签名 Release 并覆盖安装。设备应用列表确认 1.0.0 / Build 29，原有 13 项 UserDefaults 设置对比全部保持，远程启动命令成功。未卸载应用，未开启麦克风，未注入 Debug 测试平面。
- 描述文件包含目标 AVP，续签有效期至北京时间 2026-10-21 22:46。签名验证通过，包内未发现已知桥接令牌。Keychain 实际连接和真实空间操作仍需用户验收，安装／启动不代表 M3 真机验收通过。
- 私有回执：`.runtime/visionos-avp-install29-validation-20261014.json`、`visionos-avp-install29-20261014.json`、`visionos-avp-launch29-20261014.json`。本轮未提交／推送。

## Build 30：互动展开时保持面板可拖动（2026-10-14）

- 用户反馈真机验收基本通过，明确复现“展开互动菜单后，拖动面板把手失效”。源码中空间互动使用系统 `Menu` 弹出呈现，外部实体把手的输入会被菜单呈现占用；现改为同一附件内的互动面板，表情／视线用内嵌展开区域，不再依赖外部弹出层。窗口模式保留菜单，动作／移动／表情／视线按钮复用公共构建器，避免命令分叉。
- 与对话、摆放、设置等面板保持一次只展开一个；有限高度滚动支持访问完整选项。把手与面板仍在独立共同父实体中，原拖动和顶部对齐逻辑保持。模拟器仅心一形态已观察内嵌面板实际显示，收音关闭；桌面自动化没有证明真实捏合拖动恢复，需用户在 AVP 复验。
- Debug 与签名 Release 构建通过，覆盖安装 1.0.0 / Build 30，设备版本确认，原有 15 项设置全部保持。私有证据：`.runtime/visionos-spatial30-interaction.png`、`visionos-spatial30-{build,signed}.log`、`visionos-avp-install30-validation.json`。未提交／推送；真实 M3 逐项结果仍待补齐。

## Build 31：M4 接入后的 M3 回归

M4 的房间网格／遮挡／栅格导航与降级已接入，详见 [M4 实施与验证记录](VISIONOS_M4_PLAN.md)。本轮心一形态的 M3 room-only 12 项原生回归通过，明确跳过路线／休息，不将测试平面计为真实识别。模拟器已恢复普通启动，比例 1、位置 [0,0,-4]，房间识别及麦克风关闭。AVP 保持 Build 30，本轮未安装／提交。
