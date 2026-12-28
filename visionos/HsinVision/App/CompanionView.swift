import Combine
import PhotosUI
import RealityKit
import SwiftUI

struct CompanionView: View {
    var controlsOnly = false
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var showConnection = false
    @State private var showChat = false
    @State private var showInteraction = false
    @State private var selectedPairPhoto: PhotosPickerItem?
    #if DEBUG
    @State private var showCare = ProcessInfo.processInfo.arguments.contains("--care-panel-probe")
    #else
    @State private var showCare = false
    #endif
    private let animationClock = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if controlsOnly {
                spatialControls.task {
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--spatial-interaction-check") {
                        collapseSpatialPanels()
                        companion.spatialPanelLayout = SpatialPanelLayout(x: -0.4, y: 1.3, z: -1.4, scale: 1.2)
                        while !companion.modelReady {
                            if Task.isCancelled { return }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        showInteraction = true
                    }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-panel-follow-check") {
                        collapseSpatialPanels(); showPanelLayout = true
                    }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-panel-check") {
                        collapseSpatialPanels()
                        companion.spatialPanelLayout = SpatialPanelLayout(x: -0.4, y: 1.3, z: -2, scale: 1.1)
                        while !companion.modelReady {
                            if Task.isCancelled { return }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        showPanelLayout = true
                        try? await Task.sleep(for: .seconds(10))
                        collapseSpatialPanels()
                    }
                    #endif
                }
            }
            else if companion.isSpatial {
                VStack { Text(companion.spatialStatus); SpatialModeButton() }
                    .padding().glassBackgroundEffect()
            } else { volumeView }
        }
    }

    private var volumeView: some View {
        RealityView { content in
            await companion.load(into: content)
        }
        .id(companion.modelResource)
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { hit in companion.touch(hit.entity) })
        .ornament(attachmentAnchor: .scene(.trailing)) {
            if !companion.caption.isEmpty || showChat {
                VStack(alignment: .leading, spacing: 10) {
                    Text(companion.characterName).font(.caption).foregroundStyle(.secondary)
                    if !companion.caption.isEmpty { Text(companion.caption).lineLimit(5) }
                    if showChat { chatPanel }
                }
                .padding(14).frame(width: 320, alignment: .leading).glassBackgroundEffect()
            }
        }
        .ornament(attachmentAnchor: .scene(.bottom)) {
            controls.padding(12).glassBackgroundEffect()
        }
        .onReceive(animationClock) { _ in if !companion.isSpatial { companion.advanceFace() } }
        .onAppear {
            if !companion.isSpatial { companion.setSceneVisible(scenePhase == .active) }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--placement-check") {
                companion.placement = ModelPlacement(scale: 1.2, yaw: 90, x: 0.08)
                companion.placementEditing = true
            }
            #endif
        }
        .onChange(of: scenePhase) { _, phase in if !companion.isSpatial { companion.setSceneVisible(phase == .active) } }
        .onChange(of: companion.inputText) { _, _ in companion.noteInteraction() }
        .onDisappear { if !companion.isSpatial { companion.setSceneVisible(false) } }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            controlBar
            SpatialModeButton()
            if companion.placementEditing { PlacementPanel(companion: companion) }
            if showConnection { ScrollView { connectionPanel }.frame(maxHeight: 360) }
            if controlsOnly && showChat { chatPanel.frame(width: 400) }
            if controlsOnly && !companion.caption.isEmpty { Text(companion.caption).lineLimit(5) }
            CompanionCareView(care: companion.care, expanded: showCare)
            if !companion.transcript.isEmpty { Text("你：" + companion.transcript).font(.caption).lineLimit(2) }
            Text(companion.status).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var controlBar: some View {
        HStack(spacing: 10) {
            Button("挥手", systemImage: "hand.wave") { companion.wave() }
                .disabled(!companion.modelReady)
            interactionMenu
            voiceButton
            if companion.voiceSessionActive && companion.busy {
                Button("打断回复", systemImage: "hand.raised") { companion.interruptVoiceTurn() }
            }
            Button("聊天", systemImage: "text.bubble") { companion.noteInteraction(); showChat.toggle() }
            Button("陪伴", systemImage: "heart") { companion.noteInteraction(); showCare.toggle(); if showCare { showConnection = false; companion.placementEditing = false } }
            Button("摆放", systemImage: "move.3d") {
                companion.placementEditing.toggle()
                if companion.placementEditing { showConnection = false; showCare = false }
            }.disabled(!companion.modelReady)
            Button("设置", systemImage: "gearshape") { companion.noteInteraction(); showConnection.toggle(); if showConnection { showCare = false; companion.placementEditing = false } }
        }
    }

    private var interactionMenu: some View {
        Menu("互动", systemImage: "figure.wave") {
            gestureActions
            if companion.isSpatial { Divider(); spatialMovementActions }
            Divider()
            Menu("表情") {
                expressionActions
            }
            if companion.canLook {
                Menu("视线") {
                    lookActions
                }
            }
        }.disabled(!companion.modelReady)
    }

    @ViewBuilder private var gestureActions: some View {
        if controlsOnly { Button("挥手") { companion.wave() } }
        Button("点头") { companion.gesture("nod", label: "点头") }
        Button("比耶") { companion.gesture("peace", label: "比耶") }
        Button("比心") { companion.gesture("finger_heart", label: "比心") }
        Button("双臂交叉") { companion.gesture("crossed_arms", label: "双臂交叉") }
        Button("跑步（半速）") { companion.gesture("treadmill_running", label: "跑步") }
            .disabled(!companion.canRun)
        Button(companion.wantsLying ? "站起来" : "侧躺休息") {
            companion.requestPosture(lying: !companion.wantsLying)
        }.disabled(!companion.canChangePosture)
    }

    private var spatialCompanionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("跟随我", systemImage: "figure.walk") { Task { await companion.startFollowing() } }.disabled(!companion.canMoveSpatially)
                Button("巡游", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { Task { await companion.startPatrol() } }.disabled(!companion.canMoveSpatially)
                Button("停止", systemImage: "stop.fill") { companion.stopSpatialMovement() }
            }
            Text(companion.followStatus).font(.caption).foregroundStyle(.secondary)
            if companion.spatialModelCapability == nil {
                Text(companion.spatialModelNotice).font(.caption).foregroundStyle(.secondary)
            }
            Toggle("允许 AI 控制空间动作", isOn: $companion.allowAISpatialControl)
            Text(companion.spatialAIStatus).font(.caption).foregroundStyle(.secondary)
            Stepper(value: $companion.followDistance, in: 1...3, step: 0.25) {
                Text("保持距离 \(companion.followDistance, specifier: "%.2f") 米")
            }
            DisclosureGroup("活动范围与停留点") {
                VStack(alignment: .leading, spacing: 10) {
                    Stepper(value: $companion.activityWidth, in: 2...8, step: 1) {
                        Text("范围边长 \(companion.activityWidth, specifier: "%.0f") 米")
                    }
                    Button("以当前位置设为活动中心") { companion.selectActivityArea() }.disabled(!companion.canMoveSpatially)
                    Text(companion.activitySummary).font(.caption).foregroundStyle(.secondary)
                    Text("边框显示活动范围，只会走到已确认能通行的位置。").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("记录当前位置") { companion.recordPatrolStop() }.disabled(!companion.canMoveSpatially)
                        Button("自动选点") { companion.selectAutomaticPatrolStops() }.disabled(!companion.canMoveSpatially)
                        Button("清空") { companion.clearPatrolStops() }
                    }
                    Text("已记录 \(companion.patrolStops.count) 个停留点（最多 6 个）").font(.caption)
                    Stepper(value: $companion.patrolDwell, in: 1...10, step: 1) {
                        Text("每处停留 \(companion.patrolDwell, specifier: "%.0f") 秒")
                    }
                    Text("可先在摆放面板移动角色，再记录下一处位置。巡游不会自动开始。").font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 8)
            }
        }
    }

    @ViewBuilder private var spatialMovementActions: some View {
        Button("走近一点") { companion.moveSpatially(near: true) }.disabled(!companion.canMoveSpatially)
        Button("回到远处") { companion.moveSpatially(near: false) }.disabled(!companion.canMoveSpatially)
        Button("往返演示") { companion.runSpatialDemo() }.disabled(!companion.canMoveSpatially)
        Button("去休息处") { companion.restInVirtualSpace() }.disabled(!companion.canMoveSpatially || !companion.fullEnvironment)
        Button("停止移动") { companion.stopSpatialMovement() }
        Button("回到起点") { companion.resetSpatialMovement() }
        Toggle("虚拟环境", isOn: $companion.fullEnvironment)
    }

    private var spatialInteractionPanel: some View {
        // Keep spatial actions in the attachment: a presented system Menu captures
        // outside input, preventing the separate world-space drag handle from working.
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("互动").font(.headline)
                spatialCompanionControls
                Divider()
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    gestureActions
                }
                Divider()
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    spatialMovementActions
                }
                DisclosureGroup("表情") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        expressionActions
                    }
                }
                if companion.canLook {
                    DisclosureGroup("视线") { lookActions }
                }
            }.buttonStyle(.bordered)
        }.frame(maxHeight: 320)
    }

    @ViewBuilder private var expressionActions: some View {
        ForEach(companion.availableExpressions, id: \.self) { name in
            Button(expressionLabel(name)) { companion.setExpression(name) }
        }
    }

    @ViewBuilder private var lookActions: some View {
        Button("向左看") { companion.look("look_left") }
        Button("向右看") { companion.look("look_right") }
        Button("向上看") { companion.look("look_up") }
        Button("向下看") { companion.look("look_down") }
        Button("回正") { companion.look("center") }
    }

    private var voiceButton: some View {
            Button(companion.voiceControlLabel, systemImage: companion.voiceControlIcon) {
                companion.noteInteraction()
                if companion.voiceSessionActive { companion.stopSpeech() }
                else if companion.busy { companion.stopSpeech() }
                else { companion.toggleRecording() }
            }
    }

    /// The spatial shell reuses feature panels, with only one panel expanded at a time.
    private var spatialControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                voiceButton.labelStyle(.iconOnly)
                    .tint(companion.voiceSessionActive ? Color.accentColor : Color.gray)
                    .help(companion.voiceControlLabel)
                Button("对话", systemImage: "text.bubble") {
                    companion.noteInteraction()
                    let opening = !showChat
                    collapseSpatialPanels(); showChat = opening
                }
                Button("互动", systemImage: "figure.wave") {
                    companion.noteInteraction()
                    let opening = !showInteraction
                    collapseSpatialPanels(); showInteraction = opening
                }.disabled(!companion.modelReady)
                Button("摆放", systemImage: "move.3d") {
                    let opening = !companion.placementEditing
                    collapseSpatialPanels(); companion.placementEditing = opening
                }.disabled(!companion.modelReady)
                Button("停止移动", systemImage: "stop.fill") { companion.stopSpatialMovement() }
                    .labelStyle(.iconOnly).tint(.orange)
                    .help("停止跟随、巡游或当前移动")
                Menu("更多", systemImage: "ellipsis") {
                    Button("角色与设置", systemImage: "gearshape") {
                        collapseSpatialPanels(); showConnection = true
                    }
                    Button("陪伴阶段", systemImage: "heart") {
                        collapseSpatialPanels(); showCare = true
                    }
                    Button("界面大小与位置", systemImage: "rectangle.expand.vertical") {
                        collapseSpatialPanels(); showPanelLayout = true
                    }
                    Button("召回面板", systemImage: "arrow.uturn.backward") { companion.recallSpatialPanel() }
                    Button("重置界面布局", systemImage: "arrow.counterclockwise") { companion.resetSpatialPanel() }
                    Divider()
                    SpatialModeButton()
                }
            }.buttonStyle(.bordered)
            if companion.voiceSessionActive && companion.busy {
                Button("打断回复", systemImage: "hand.raised") { companion.interruptVoiceTurn() }
            }
            if showInteraction { spatialInteractionPanel }
            if showChat { chatPanel }
            if companion.placementEditing { PlacementPanel(companion: companion) }
            if showConnection { ScrollView { connectionPanel }.frame(maxHeight: 360) }
            if showCare { CompanionCareView(care: companion.care, expanded: true) }
            if showPanelLayout { spatialLayoutPanel }
            if !companion.caption.isEmpty && !showChat {
                Text(companion.caption).font(.callout).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 6) {
                Circle().fill(companion.isListening ? Color.green : Color.secondary).frame(width: 6, height: 6)
                Text(companion.spatialPanelStatus).font(.caption).lineLimit(1)
                if companion.roomTracking.state.simulated { Text("测试平面 · 模拟数据").font(.caption2).foregroundStyle(.orange) }
                Spacer()
                if showInteraction || showChat || showConnection || showCare || showPanelLayout || companion.placementEditing {
                    Button("收起", systemImage: "chevron.up") { collapseSpatialPanels() }.font(.caption)
                }
            }.foregroundStyle(.secondary)
        }
        .padding(14).frame(width: 540).glassBackgroundEffect(in: .rect(cornerRadius: 24))
    }

    @State private var showPanelLayout = false
    private func collapseSpatialPanels() {
        showInteraction = false; showChat = false; showConnection = false; showCare = false; showPanelLayout = false
        companion.placementEditing = false
    }

    private var spatialLayoutPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("界面摆放").font(.headline)
            Toggle("随身面板", isOn: $companion.spatialPanelFollowing.enabled)
            Text(companion.spatialPanelFollowing.enabled ? "走动时平滑跟随，并朝向你；拖动时暂停，松手记住相对位置。" : "固定在房间中的当前位置；捏合上方把手可以移动。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("大小")
                Slider(value: $companion.spatialPanelLayout.scale, in: 0.7...1.4)
                Text("\(Int(companion.spatialPanelLayout.scale * 100))%").monospacedDigit().frame(width: 48)
            }
            if companion.spatialPanelFollowing.enabled {
                HStack {
                    Text("距离")
                    Slider(value: $companion.spatialPanelFollowing.distance, in: 0.8...4)
                    Text(String(format: "%.1f m", companion.spatialPanelFollowing.distance)).monospacedDigit().frame(width: 48)
                }
            }
            Text(companion.spatialPanelFollowingNotice).font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button("召回面板") { companion.recallSpatialPanel() }
                Button("恢复默认布局") { companion.resetSpatialPanel() }
            }
            Text("随身模式召回到你当前前方偏左，保留大小；固定模式恢复原先的默认位置。")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }

    private var chatPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !companion.historyError.isEmpty { Text(companion.historyError).font(.caption2).foregroundStyle(.secondary) }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(companion.conversationMessages) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.role == "user" ? "你" : companion.characterName)
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(message.text).textSelection(.enabled)
                                if message.state == .interrupted {
                                    Text("已中断").font(.caption2).foregroundStyle(.secondary)
                                }
                            }.id(message.id)
                        }
                    }
                }.frame(maxHeight: 220)
                .onChange(of: companion.conversationMessages) { _, messages in
                    if let last = messages.last { scroll.scrollTo(last.id, anchor: .bottom) }
                }
            }
            HStack {
                TextField("输入对话", text: $companion.inputText).onSubmit { companion.sendText() }
                Button("发送", systemImage: "arrow.up") { companion.sendText() }
                    .labelStyle(.iconOnly).disabled(companion.busy)
            }
        }
    }

    private func expressionLabel(_ name: String) -> String {
        ["normal": "自然", "happy": "开心", "sad": "难过", "angry": "生气", "surprised": "惊讶",
         "wink": "眨单眼", "sleepy": "困倦", "relaxed": "放松", "blush": "害羞",
         "content": "微笑", "star_eyes": "星星眼", "heart_eyes": "爱心眼"][name] ?? name
    }

    private var connectionPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("角色", selection: $companion.selectedCharacter) {
                Text("心").tag("hsin")
                Text("爱弥斯").tag("aemeath")
            }.pickerStyle(.segmented)
            if companion.selectedCharacter == "hsin" {
                Picker("形态", selection: $companion.selectedForm) {
                    Text("一阶段").tag("first")
                    Text("二阶段").tag("second")
                }.pickerStyle(.segmented)
            }
            Picker("聊天后端", selection: $companion.chatProvider) {
                Text(companion.selectedCharacter == "hsin" ? "角色默认 · PC Hermes" : "角色默认 · OpenClaw").tag("default")
                Text("DeepSeek").tag("deepseek")
                Text("OpenClaw").tag("openclaw")
                Text("Hermes").tag("hermes")
                Text("Ollama").tag("ollama")
            }
            Toggle("持续语音（停顿后自动发送）", isOn: $companion.continuousSpeech)
            Text("开启一次麦克风，停顿后发送；回复播放结束再继续收音。")
                .font(.caption2).foregroundStyle(.secondary)
            Picker("断句停顿", selection: $companion.speechPause) {
                Text("快速 · 0.45 秒").tag(0.45)
                Text("标准 · 0.55 秒").tag(0.55)
                Text("宽松 · 0.8 秒").tag(0.8)
            }
            Picker("识别方式", selection: $companion.sttProvider) {
                Text("PC 桥接").tag("remote")
                Text("智谱").tag("zhipu")
            }.pickerStyle(.segmented)
            HStack {
                Picker("语言", selection: $companion.language) {
                    Text("中文").tag("zh")
                    Text("日本語").tag("ja")
                }
                Button("测试音色") { companion.speakTest() }.disabled(companion.busy)
            }
            DisclosureGroup("显示设置") {
                Picker("角色大小", selection: $companion.displaySize) {
                    Text("80%").tag(0.8); Text("100%").tag(1.0); Text("125%").tag(1.25)
                }
                Picker("取景", selection: $companion.viewMode) {
                    Text("全身").tag("full"); Text("近景正面").tag("head_front")
                    Text("近景左侧").tag("head_left"); Text("近景右侧").tag("head_right")
                }
            }
            DisclosureGroup("互动设置") {
                Toggle("待机呼吸", isOn: $companion.breathing)
                Toggle("随机环顾", isOn: $companion.randomLook).disabled(!companion.canLook)
                Toggle("实时衣发／胸部物理", isOn: $companion.clothPhysics)
                Text(companion.physicsStatus).font(.caption2).foregroundStyle(.secondary)
                Toggle("触摸反馈", isOn: $companion.touchEnabled)
                Toggle("触摸语音", isOn: $companion.touchSpeechEnabled)
                Text("对话与收音期间暂停触摸播报；侧躺时也可回应。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("闲置十分钟后休息", isOn: $companion.automaticRest).disabled(!companion.canChangePosture)
            }
            DisclosureGroup("动作调试") {
                HStack {
                    Button("A 姿势") { companion.previewReferencePose("a_pose") }
                    Button("T 姿势") { companion.previewReferencePose("t_pose") }
                    Button("恢复待机") { companion.restoreDebugIdle() }
                }.disabled(!companion.modelReady || companion.selectedCharacter != "hsin")
                MotionLibrarySection(companion: companion)
                Toggle("接收 Mac 动作", isOn: $companion.motionDebugEnabled)
                Text(companion.motionDebugStatus).font(.caption2)
                if companion.motionDebugEnabled {
                    Text("配对码：" + companion.motionPairingCode).font(.caption2).textSelection(.enabled)
                    Text("Mac 使用头显的局域网地址连接，端口 18767。关闭面板所在窗口后停止接收。")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            DisclosureGroup("连接详情") {
                TextField("PC HTTPS 地址", text: $companion.bridgeURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("PC 访问令牌", text: $companion.bridgeToken)
                Button("保存 PC 连接") { companion.saveConnection() }
                TextField("Mac 对话网关地址", text: $companion.gatewayURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Mac 访问令牌", text: $companion.gatewayToken)
                Button("保存 Mac 连接") { companion.saveGatewayConnection() }
                Divider()
                Toggle("使用统一新网关（Pinned-HTTPS）", isOn: $companion.useUnifiedGateway)
                TextField("统一网关地址 (Host/IP)", text: $companion.unifiedGatewayHost)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("端口 (默认 8765)", text: $companion.unifiedGatewayPort)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("证书 SHA-256 指纹 (64 位 hex)", text: $companion.unifiedGatewayCertPin)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("8 位配对码", text: $companion.unifiedGatewayPairCode)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                HStack {
                    Button("粘贴链接并配对") { companion.pasteAndPairUnifiedGateway() }
                    PhotosPicker(selection: $selectedPairPhoto, matching: .images, photoLibrary: .shared()) {
                        Text("从照片扫码")
                    }
                    Button("手动配对") { companion.pairUnifiedGateway() }
                    Button("检查能力") { companion.checkUnifiedGatewayCapabilities() }
                }
                .onChange(of: selectedPairPhoto) { _, item in
                    guard let item else { return }
                    Task { @MainActor in
                        defer { selectedPairPhoto = nil }
                        guard let data = try? await item.loadTransferable(type: Data.self) else {
                            companion.unifiedGatewayStatus = "无法读取所选照片"
                            return
                        }
                        guard let decoded = UnifiedGatewayQRCodeDecoder.decode(from: data) else {
                            companion.unifiedGatewayStatus = "照片中未识别到二维码，请换清晰的照片或使用粘贴链接"
                            return
                        }
                        companion.applyPairingURI(decoded, autoPair: true)
                    }
                }
                if !companion.unifiedGatewayStatus.isEmpty {
                    Text(companion.unifiedGatewayStatus).font(.caption2).foregroundStyle(.secondary)
                }
                Button(companion.checkingConnections ? "正在检查连接…" : "检查连接") { companion.checkConnections() }
                    .disabled(companion.checkingConnections)
                if !companion.connectionDiagnostics.isEmpty { Text(companion.connectionDiagnostics).font(.caption2) }
                if !companion.recognitionTiming.isEmpty { Text(companion.recognitionTiming).font(.caption2) }
                Text("HTTP 仅用于可信局域网，跨网请使用 HTTPS。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }.frame(width: 400)
    }
}

/// 内置动作库列表：点播与 Mac 桥接发送共用同一条指纹／骨架验证与渲染路径；
/// 库内片段只匹配烘焙所用的一阶段试验 PMX，其他形态或角色点播会显示具体拒绝原因。
struct MotionLibrarySection: View {
    @ObservedObject var companion: CompanionStore

    var body: some View {
        let groups = Dictionary(grouping: companion.motionLibrary, by: \.category)
        ForEach(["loop", "climax", "pose"], id: \.self) { category in
            if let entries = groups[category], !entries.isEmpty {
                DisclosureGroup(entries.first?.label ?? category) {
                    ForEach(entries) { entry in
                        Button {
                            companion.playMotionLibraryEntry(entry)
                        } label: {
                            HStack {
                                Text(entry.title)
                                Spacer()
                                Text(entry.loops ? "循环" : "单次")
                                    .font(.caption2).foregroundStyle(.secondary)
                                if companion.activeExternalPoseName == entry.name {
                                    Image(systemName: "play.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!companion.modelReady || companion.selectedCharacter != "hsin")
                    }
                }
            }
        }
    }
}
