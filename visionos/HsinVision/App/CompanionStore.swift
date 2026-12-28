import AudioToolbox
import AVFoundation
import Foundation
import RealityKit
import QuartzCore
import Security
import SwiftUI

@MainActor
final class CompanionStore: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var spatialPanelLayout = SpatialPanelLayout.load() {
        didSet { spatialPanelLayout.save() }
    }
    @Published var spatialPanelFollowing = SpatialPanelFollowing.load() {
        didSet { spatialPanelFollowing.save() }
    }
    @Published private(set) var spatialPanelFollowingNotice = "等待头显定位"
    private(set) var spatialPanelRecallRevision = 0
    var onSpatialPanelFrame: ((Double) -> Void)?
    func updatePanelFollowingNotice(_ notice: String) {
        if spatialPanelFollowingNotice != notice { spatialPanelFollowingNotice = notice }
    }
    func preparePanelTracking() async {
        // Reuse a running room session; a tracking interruption must not restart it
        // or discard an owned world anchor merely to recover the UI.
        guard isSpatial, roomTracking.state.phase == .stopped else { return }
        await roomTracking.startHeadTracking()
    }
    func recallSpatialPanel() {
        spatialPanelLayout = spatialPanelLayout.recalled
        let enabled = spatialPanelFollowing.enabled
        spatialPanelFollowing = SpatialPanelFollowing(enabled: enabled)
        spatialPanelRecallRevision += 1
        Task { [weak self] in await self?.preparePanelTracking() }
    }
    func resetSpatialPanel() { spatialPanelLayout = SpatialPanelLayout(); recallSpatialPanel() }

    @Published var allowAISpatialControl = false {
        didSet { if allowAISpatialControl != oldValue { configureSpatialAI() } }
    }
    @Published private(set) var spatialAIStatus = "AI 空间控制已关闭"
    private var spatialAIGate = SpatialIntentGate()
    private var configuringSpatialAI = false
    private var applyingAISettings = false
    private var gatewaySpatialProtocol: Int?
    private var lastSpatialHeartbeat = 0.0
    private var spatialIntentTask: Task<Void, Never>?
    private var spatialReceiptTask: Task<Void, Never>?
    private var preparedAICommandID: String?
    private var lastAIPhase = ""
    private var spatialAIResults: [SpatialIntentResult] = []
    private var spatialTargets: [String: SIMD3<Float>] {
        Dictionary(uniqueKeysWithValues: patrolStops.enumerated().map { ("patrol_stop_\($0.offset + 1)", $0.element) })
    }
    private var spatialAIActions: Set<SpatialIntent.Action> {
        guard canMoveSpatially, hasCompanionSupport, selectedActivityRegion != nil else { return [.stop] }
        var actions: Set<SpatialIntent.Action> = [.stop, .follow, .patrol, .keepDistance]
        if !patrolStops.isEmpty { actions.insert(.moveTo) }
        return actions
    }
    private func configureSpatialAI() {
        guard !configuringSpatialAI else { return }
        configuringSpatialAI = true
        defer { configuringSpatialAI = false }
        revokeSpatialAI(reason: "AI 空间控制设置已变化", halt: true)
        if allowAISpatialControl && (!isSpatial || !canMoveSpatially || selectedActivityRegion == nil || !hasCompanionSupport) {
            allowAISpatialControl = false; spatialAIStatus = "请先确认支撑并设置活动范围"
        } else if allowAISpatialControl && gatewaySocket != nil && gatewaySpatialProtocol != 1 {
            allowAISpatialControl = false; spatialAIStatus = "当前网关需更新后才能使用 AI 空间控制"
        } else { spatialAIStatus = allowAISpatialControl ? "已允许本次空间会话的 AI 动作" : "AI 空间控制已关闭" }
        let events = spatialAIGate.configure(enabled: allowAISpatialControl, character: selectedCharacter,
            form: selectedCharacter == "hsin" ? selectedForm : "first", now: Date().timeIntervalSince1970)
        publishSpatialAI(events)
    }
    private func publishSpatialAI(_ events: [SpatialIntentResult]) {
        guard !events.isEmpty else { return }
        spatialAIResults.append(contentsOf: events)
        if spatialAIResults.count > 128 { spatialAIResults.removeFirst(spatialAIResults.count - 128) }
        spatialAIStatus = events.last?.reason ?? spatialAIStatus
        if useUnifiedGateway {
            let previous = spatialReceiptTask
            spatialReceiptTask = Task { [weak self] in
                await previous?.value
                guard let self,
                      let (session, builder) = try? self.makeUnifiedSession() else { return }
                defer { session.invalidateAndCancel() }
                do {
                    for event in events {
                        guard let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(event)) as? [String: Any],
                              let req = builder.spatialReceiptRequest(obj) else { continue }
                        _ = try await session.data(for: req)
                    }
                } catch {
                    self.spatialAIStatus = "空间回执上报失败，请检查统一网关"
                }
            }
            return
        }
        guard let socket = gatewaySocket else { return }
        let previous = spatialReceiptTask
        spatialReceiptTask = Task { [weak self] in
            await previous?.value
            guard let self, gatewaySocket === socket else { return }
            do {
                for event in events {
                    let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(event))
                    let bytes = try JSONSerialization.data(withJSONObject: ["type": "spatial_result", "result": result])
                    try await socket.send(.string(String(decoding: bytes, as: UTF8.self)))
                }
            } catch {
                guard gatewaySocket === socket else { return }
                stopSpeech(disconnect: true)
                spatialAIStatus = "空间回执连接中断，AI 动作已取消"
            }
        }
    }
    private func revokeSpatialAI(reason: String, halt: Bool) {
        let owned = spatialAIGate.active != nil
        let enabled = spatialAIGate.enabled
        spatialIntentTask?.cancel(); spatialIntentTask = nil; preparedAICommandID = nil
        publishSpatialAI(spatialAIGate.revoke(reason: reason, phase: "stopped", now: Date().timeIntervalSince1970))
        // Failure can arrive before any intent is admitted, so there is no result
        // event to publish its reason. Keep the panel truthful in that case too.
        if enabled || owned { spatialAIStatus = reason }
        if halt && owned {
            companionBehavior.stop(); latestUserPose = nil; haltSpatialTravel()
        }
    }
    private func failSpatialAI(_ identity: String, reason: String) {
        guard spatialAIGate.active?.commandID == identity else { return }
        spatialIntentTask?.cancel(); spatialIntentTask = nil; preparedAICommandID = nil
        publishSpatialAI(spatialAIGate.report(commandID: identity, status: .failed, reason: reason,
            phase: companionBehavior.phase.rawValue, now: Date().timeIntervalSince1970))
        companionBehavior.pause(reason); haltSpatialTravel()
    }
    private func receiveSpatialAI(_ intent: SpatialIntent) {
        guard let turn = gatewayTurn, gatewaySpatialProtocol == 1 else { return }
        let admission = spatialAIGate.admit(intent, turnID: turn, actions: spatialAIActions,
            targets: Set(spatialTargets.keys), now: Date().timeIntervalSince1970)
        publishSpatialAI(admission.events)
        guard admission.accepted else { spatialAIStatus = admission.reason; return }
        spatialIntentTask?.cancel(); preparedAICommandID = nil; lastAIPhase = ""
        // Halt the replaced route synchronously before a frame can attribute its
        // old motion/completion to the newly admitted command.
        stopSpatialMovement(origin: .agent(intent.commandID))
        spatialIntentTask = Task { [weak self] in await self?.executeSpatialAI(intent) }
    }
    private func executeSpatialAI(_ intent: SpatialIntent) async {
        let origin = SpatialMotionOrigin.agent(intent.commandID)
        guard validMotionOrigin(origin), !Task.isCancelled else { return }
        if intent.action == .stop {
            stopSpatialMovement(origin: origin)
            publishSpatialAI(spatialAIGate.report(commandID: intent.commandID, status: .completed,
                reason: "已实际停止移动", phase: "stopped", now: Date().timeIntervalSince1970))
            return
        }
        guard selectedActivityRegion != nil else { failSpatialAI(intent.commandID, reason: "请先设置活动范围"); return }
        switch intent.action {
        case .follow: await startFollowing(origin: origin)
        case .keepDistance:
            // This synchronous assignment cannot overlap a manual edit; only the
            // setting's manual-cancellation observer is suppressed, never an await.
            applyingAISettings = true; followDistance = intent.distance ?? followDistance; applyingAISettings = false
            await startFollowing(origin: origin)
        case .patrol: await startPatrol(origin: origin)
        case .moveTo:
            guard let target = intent.targetID.flatMap({ spatialTargets[$0] }) else { failSpatialAI(intent.commandID, reason: "停留点已失效"); return }
            guard await prepareCompanionMovement(origin: origin) else { break }
            guard validMotionOrigin(origin), !Task.isCancelled else { return }
            companionBehavior.go(to: target)
        case .stop: break
        }
        guard validMotionOrigin(origin), !Task.isCancelled else { return }
        guard companionBehavior.mode != .stopped else {
            failSpatialAI(intent.commandID, reason: roomNavigationNotice.isEmpty ? "本地移动未能启动" : roomNavigationNotice); return
        }
        preparedAICommandID = intent.commandID
    }
    private func monitorSpatialAI() {
        guard let intent = spatialAIGate.active else { return }
        guard gatewaySocket != nil, gatewaySpatialProtocol == 1 else {
            revokeSpatialAI(reason: "网关断开，AI 动作已取消", halt: true); return
        }
        guard uptime - lastSpatialHeartbeat <= 10 else {
            revokeSpatialAI(reason: "网关心跳超时，AI 动作已取消", halt: true); return
        }
        guard preparedAICommandID == intent.commandID else { return }
        if [.blocked, .paused].contains(companionBehavior.phase) {
            failSpatialAI(intent.commandID, reason: companionBehavior.reason); return
        }
        if companionBehavior.mode == .moveTo && companionBehavior.phase == .completed {
            guard let target = intent.targetID.flatMap({ spatialTargets[$0] }), let root = placementRoot,
                  simd_distance(root.position(relativeTo: nil), target) <= 0.06 else {
                failSpatialAI(intent.commandID, reason: "角色实体尚未实际到达目标"); return
            }
            publishSpatialAI(spatialAIGate.report(commandID: intent.commandID, status: .completed,
                reason: "已实际到达停留点", phase: "completed", now: Date().timeIntervalSince1970))
            companionBehavior.stop(reason: "已实际到达停留点"); preparedAICommandID = nil; return
        }
        guard companionBehavior.mode != .stopped else { failSpatialAI(intent.commandID, reason: "本地移动已结束"); return }
        if companionBehavior.mode == .moveTo && companionBehavior.phase == .waiting { return }
        let phase = companionBehavior.phase.rawValue + "." + String(companionBehavior.patrolVisits)
        if phase != lastAIPhase {
            lastAIPhase = phase
            publishSpatialAI(spatialAIGate.report(commandID: intent.commandID, status: .executing,
                reason: companionBehavior.reason, phase: companionBehavior.phase.rawValue, now: Date().timeIntervalSince1970))
        }
    }

    @Published var bridgeURL = UserDefaults.standard.string(forKey: "bridgeURL") ?? "https://bridge.oieasklja.icu" {
        didSet { if bridgeURL != oldValue { stopSpeech(disconnect: true); bridgeToken = credential(for: bridgeURL) ?? "" } }
    }
    @Published var bridgeToken = "" { didSet { if bridgeToken != oldValue { stopSpeech() } } }
    @Published var gatewayURL = UserDefaults.standard.string(forKey: "gatewayURL") ?? "" {
        didSet { if gatewayURL != oldValue { stopSpeech(disconnect: true); gatewayToken = credential(for: gatewayURL) ?? "" } }
    }
    @Published var useUnifiedGateway = UserDefaults.standard.object(forKey: "useUnifiedGateway") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useUnifiedGateway, forKey: "useUnifiedGateway") }
    }
    @Published var unifiedGatewayHost = UserDefaults.standard.string(forKey: "unifiedGatewayHost") ?? ""
    @Published var unifiedGatewayPort = UserDefaults.standard.string(forKey: "unifiedGatewayPort") ?? "8765"
    @Published var unifiedGatewayCertPin = UserDefaults.standard.string(forKey: "unifiedGatewayCertPin") ?? ""
    @Published var unifiedGatewayPairCode = ""
    @Published var unifiedGatewayStatus = ""
    private var unifiedSessionIdByCharacter: [String: String] = [:]
    @Published var gatewayToken = ""
    @Published var inputText = ""
    @Published var selectedCharacter = UserDefaults.standard.string(forKey: "selectedCharacter") ?? "aemeath" {
        didSet { if selectedCharacter != oldValue { changeCharacter(); UserDefaults.standard.set(selectedCharacter, forKey: "selectedCharacter") } }
    }
    @Published var selectedForm = UserDefaults.standard.string(forKey: "selectedForm") ?? "first" {
        didSet { if selectedForm != oldValue { changeCharacter(); UserDefaults.standard.set(selectedForm, forKey: "selectedForm") } }
    }
    @Published var chatProvider = "default" {
        didSet { if chatProvider != oldValue { stopSpeech(); selectHistory(); UserDefaults.standard.set(chatProvider, forKey: "chatProvider." + selectedCharacter) } }
    }
    var characterName: String { selectedCharacter == "hsin" ? "心" : "爱弥斯" }
    var resourceDirectory: String? { selectedCharacter == "hsin" ? "Characters/Hsin" + (selectedForm == "second" ? "Second" : "First") : nil }
    var modelResource: String { resourceDirectory ?? "Aemeath" }
    private var motionResourceDirectory: String { resourceDirectory.map { $0 + "/Motions" } ?? "Motions" }
    @Published private(set) var spatialModelCapability: SpatialModelCapability?
    @Published private(set) var spatialModelNotice = "移动资源正在检查"
    var spatialBodyRadius: Float { Float(spatialModelCapability?.bodyRadius ?? 0.32) * Float(placement.scale) }
    private var spatialClearanceHeight: Float { Float(spatialModelCapability?.clearanceHeight ?? 2.3) * Float(placement.scale) }

    private var turnWatchdog: Task<Void, Never>?
    @Published var sttProvider = UserDefaults.standard.string(forKey: "sttProvider") ?? "remote" { didSet { if sttProvider != oldValue { stopSpeech(); UserDefaults.standard.set(sttProvider, forKey: "sttProvider") } } }
    @Published private(set) var transcript = ""
    @Published private(set) var fullReply = ""
    @Published private(set) var isListening = false
    @Published var continuousSpeech = UserDefaults.standard.object(forKey: "continuousSpeech") as? Bool ?? true {
        didSet { if continuousSpeech != oldValue { stopSpeech(); UserDefaults.standard.set(continuousSpeech, forKey: "continuousSpeech") } }
    }
    @Published private(set) var voiceSessionActive = false
    private var resumeListeningTask: Task<Void, Never>?
    var voiceControlLabel: String { voiceSessionActive ? "关闭语音" : busy ? "打断" : isListening ? "结束说话" : "和" + characterName + "说话" }
    var voiceControlIcon: String { voiceSessionActive ? "mic.slash.fill" : busy ? "hand.raised.fill" : isListening ? "stop.fill" : "mic.fill" }
    private let recorder = MicrophoneRecorder()
    private var recordingTask: Task<Void, Never>?
    private var gatewayReader: Task<Void, Never>?
    private var gatewaySocket: URLSessionWebSocketTask?
    private var gatewayInterrupt: Task<Void, Error>?
    private var gatewayTurn: String?
    private var turnFinished = true
    private struct AudioClip { let audio: Data; let text: String; let index: Int; let mouth: SpeechMouthTimeline }
    private var mouthTimeline: SpeechMouthTimeline?
    private var mouthSmoother = SpeechMouthSmoother()
    private var lastFaceUpdate = Date()
    #if DEBUG
    private var mouthProbeCounts: [String: Int] = [:]
    #endif
    private var pendingAudio: [AudioClip] = []
    @Published var language = UserDefaults.standard.string(forKey: "language") ?? "zh" { didSet { if language != oldValue { stopSpeech(); UserDefaults.standard.set(language, forKey: "language") } } }
    @Published private(set) var status = "正在加载角色"
    @Published private(set) var caption = ""
    @Published private(set) var busy = false
    @Published private(set) var modelReady = false
    private var character: Entity?
    private var characterLighting: Entity?
    private var faces: [Entity] = []
    private var motionRoot: Entity?
    private var motions: [String: AnimationResource] = [:]
    private var motionDurations: [String: Double] = [:]
    private var motionPlayback: AnimationPlaybackController?
    @Published private(set) var posture = PostureState()
    var canChangePosture: Bool { ["lie_down", "side_lying", "get_up"].allSatisfy { motions[$0] != nil } }
    private var motionCompletion: EventSubscription?
    private var physicsSubscription: EventSubscription?
    private var staticPhysicsSubscription: EventSubscription?
    private var realtimeCloth: RealityCloth?
    @Published var clothPhysics = UserDefaults.standard.object(forKey: "clothPhysics") as? Bool ?? true {
        didSet { if clothPhysics != oldValue { realtimeCloth?.reset(); UserDefaults.standard.set(clothPhysics, forKey: "clothPhysics") } }
    }
    @Published private(set) var physicsStatus = "实时衣发未加载"
    private var lastPhysicsReport = 0.0
    #if DEBUG
    private var physicsProbeFrames = 0
    private var physicsProbeTask: Task<Void, Never>?
    private var physicsToggleStates: [[String: Any]] = []
    private var lyingInteractionChecks: [String] = []
    #endif
    @Published var motionDebugEnabled = false {
        didSet { if motionDebugEnabled != oldValue { configureMotionDebug() } }
    }
    @Published private(set) var motionDebugStatus = "动作调试已关闭"
    @Published private(set) var motionPairingCode = ""
    @Published private(set) var motionLibrary: [MotionLibraryEntry] = []
    private let motionDebugServer = MotionDebugServer()
    // 单帧姿势与时间轴片段都通过 HeldExternalPose 写回场景循环。
    private var externalPose: (any HeldExternalPose)?
    /// 当前接管渲染的外部姿势／片段名，供动作库列表高亮正在播放的条目。
    var activeExternalPoseName: String? { externalPose?.name }
    private var activeMotion = "idle"
    var wantsLying: Bool { pendingPosture ?? posture.wantsLying }
    @Published private var pendingPosture: Bool?
    private var pendingGesture: (name: String, label: String)?
    private var modelGeneration = 0
    #if DEBUG
    private var postureProbeTask: Task<Void, Never>?
    private var postureProbeHistory: [String] = []
    private var interactionProbeHistory: [String] = []
    #endif
    @Published private(set) var historyError = ""
    @Published private(set) var conversationMessages: [ConversationMessage] = []
    private var history = ConversationHistory(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Conversations"))
    let care = CompanionCare()
    @Published var displaySize = min(1.25, max(0.8, UserDefaults.standard.object(forKey: "displaySize") as? Double ?? 1)) {
        didSet { UserDefaults.standard.set(displaySize, forKey: "displaySize") }
    }
    @Published var viewMode = UserDefaults.standard.string(forKey: "viewMode") ?? "full" {
        didSet { UserDefaults.standard.set(viewMode, forKey: "viewMode") }
    }
    @Published var speechPause = min(1.2, max(0.4, UserDefaults.standard.object(forKey: "speechPause") as? Double ?? 0.55)) {
        didSet { if speechPause != oldValue { stopSpeech(); UserDefaults.standard.set(speechPause, forKey: "speechPause") } }
    }
    @Published private(set) var recognitionTiming = ""
    @Published private(set) var connectionDiagnostics = ""
    @Published private(set) var checkingConnections = false
    private var diagnosticTask: Task<Void, Never>?
    private var recognitionStarted: Double?
    #if DEBUG
    private var spatialAutostartConsumed = false
    func consumeSpatialAutostart() -> Bool {
        guard !spatialAutostartConsumed else { return false }
        spatialAutostartConsumed = true
        return true
    }
    func recordSpatialCheckpoint(_ label: String) -> Bool {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let bytes = try? Data(contentsOf: documents.appendingPathComponent("SpatialProbe.json")),
              var snapshot = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] else { return false }
        snapshot["checkpoint"] = label
        let file = documents.appendingPathComponent("SpatialCycle18.json")
        var checkpoints = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]]) ?? []
        checkpoints.append(snapshot)
        if let encoded = try? JSONSerialization.data(withJSONObject: checkpoints) { try? encoded.write(to: file, options: .atomic) }
        return true
    }
    #endif
    @Published private(set) var spatialScene = SpatialSceneState()
    @Published private(set) var spatialStatus = "窗口模式"
    @Published private(set) var roomNavigationNotice = ""
    var spatialPanelStatus: String {
        if !roomNavigationNotice.isEmpty { return roomNavigationNotice }
        if companionBehavior.mode != .stopped, [.paused, .blocked].contains(companionBehavior.phase) { return companionBehavior.reason }
        if isListening || busy || voiceSessionActive { return status }
        if !fullEnvironment && roomTracking.reconstruction.phase != .stopped {
            if roomTracking.reconstruction.phase != .ready { return roomTracking.reconstructionMessage }
            if !roomNavigationNotice.isEmpty { return roomNavigationNotice }
        }
        if companionBehavior.mode != .stopped { return companionBehavior.reason }
        return locomotion.active ? spatialStatus : status
    }
    var isSpatial: Bool { spatialScene.mode == .immersive }
    let roomTracking = SpatialTrackingController()
    func startRoomTracking(reconstruct: Bool = false) async {
        guard isSpatial, !fullEnvironment else { spatialStatus = "请先切回真实空间"; return }
        stopSpatialMovement(); configureRoomCallbacks()
        await roomTracking.start(key: selectedCharacter + "." + selectedForm, reconstruct: reconstruct)
    }
    func stopRoomTracking() { stopSpatialMovement(); roomTracking.stop(); updatePlacement() }
    private func configureRoomCallbacks() {
        roomTracking.onPlacement = { [weak self] transform in self?.acceptSpatialAnchor(transform) }
        roomTracking.onRoomMeshChanged = { [weak self] in
            guard let self else { return }
            if self.locomotion.active || self.companionBehavior.mode != .stopped { self.roomNavigationNotice = "房间环境变化，已停止，请重新选择目的地" }
            self.roomNavigation = nil; self.stopSpatialMovement(); self.objectWillChange.send()
        }
        roomTracking.onTrackingLost = { [weak self] in
            guard let self else { return }
            if self.locomotion.active || self.companionBehavior.mode != .stopped { self.roomNavigationNotice = "路线已取消，请恢复跟踪后重新选择目的地" }
            self.stopSpatialMovement(); self.objectWillChange.send()
        }
    }
    func placeOnRoomSurface(_ id: UUID) async {
        guard isSpatial, modelReady, posture.phase == .standing, !fullEnvironment else { return }
        stopSpatialMovement()
        let selected = placement.constrained(spatial: true)
        await roomTracking.place(on: id, near: SIMD3<Float>(Float(selected.x), Float(selected.y), Float(selected.z)),
                                 radius: spatialBodyRadius, yaw: Float(selected.yaw) * .pi / 180)
    }
    #if DEBUG
    private var spatialAITransportFixture = false
    private var spatialAILiveDiagnostic = false
    private(set) var spatialAILiveAudioChunks = 0
    private(set) var spatialAILiveTurnSubmitted = false
    private(set) var spatialAILiveContextSubmitted = false
    private(set) var spatialAILiveTurnError = false
    private var spatialAILiveAcknowledgements: [String: Int] = [:]
    var spatialAILiveCompletionAcknowledged: Bool {
        spatialAIResults.contains { $0.status == .completed &&
            (spatialAILiveAcknowledgements[$0.commandID] ?? 0) >= $0.sequence }
    }
    var spatialAILiveConnectionReady: Bool { !gatewayURL.isEmpty && !gatewayToken.isEmpty && chatProvider == "default" }
    var spatialAIEventSnapshot: [SpatialIntentResult] { spatialAIResults }
    var spatialAITurnID: String? { gatewayTurn }
    var spatialAIConnected: Bool { gatewaySocket != nil }
    var spatialAIOwnsTask: Bool { spatialAIGate.active != nil }
    var spatialAIReadback: [String: Any] {
        let events = spatialAIResults.compactMap { result -> [String: Any]? in
            guard let bytes = try? JSONEncoder().encode(result) else { return nil }
            return (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
        }
        return ["enabled": allowAISpatialControl, "epoch": spatialAIGate.epoch,
            "active": spatialAIGate.active?.commandID ?? "", "turn": gatewayTurn ?? "",
            "busy": busy, "connected": gatewaySocket != nil, "status": spatialAIStatus,
            "events": events, "motion": spatialMotionReadback]
    }
    func configureSpatialAITransportFixture(port: Int) {
        guard (1024...65535).contains(port) else { return }
        prepareSpatialAIDiagnosticHistory()
        gatewayURL = "http://127.0.0.1:\(port)"
        gatewayToken = "hsin-spatial-intent-local-fixture-only"
    }
    private func prepareSpatialAIDiagnosticHistory() {
        spatialAITransportFixture = true
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("HsinSpatialIntentFixture-" + UUID().uuidString)
        history = ConversationHistory(directory: directory)
        selectHistory()
        stopSpeech(disconnect: true)
        allowAISpatialControl = false
    }
    func configureSpatialAILiveCheck() -> Bool {
        guard selectedCharacter == "hsin", selectedForm == "first", spatialAILiveConnectionReady, !isListening else { return false }
        prepareSpatialAIDiagnosticHistory()
        spatialAILiveDiagnostic = true
        spatialAILiveAudioChunks = 0
        spatialAILiveTurnSubmitted = false
        spatialAILiveContextSubmitted = false
        spatialAILiveTurnError = false
        spatialAILiveAcknowledgements = [:]
        return true
    }
    var spatialRenderedPosition: SIMD3<Float> { placementRoot?.position(relativeTo: nil) ?? .zero }
    var spatialMotionReadback: [String: Any] {
        let world = placementRoot?.position(relativeTo: nil) ?? .zero
        let local = placementRoot?.position ?? .zero
        return ["world": [world.x, world.y, world.z], "local": [local.x, local.y, local.z],
            "anchorID": roomTracking.state.anchorID?.uuidString ?? "", "active": locomotion.active,
            "referenceParent": placementRoot?.parent === anchorReferenceRoot,
            "modelCapability": ["ready": spatialModelCapability != nil, "notice": spatialModelNotice,
                "hash": spatialModelCapability?.sourceSHA256 ?? "", "clips": gaitCommands.count],
            "frameTiming": spatialFrameTiming.snapshot, "listening": isListening,
            "companion": ["mode": companionBehavior.mode.rawValue, "phase": companionBehavior.phase.rawValue,
                "reason": companionBehavior.reason, "generation": companionBehavior.generation, "plans": companionBehavior.plans, "visits": companionBehavior.patrolVisits],
            "activity": ["selected": selectedActivityRegion != nil, "stops": patrolStops.count,
                "lower": [navigationRegion.lower.x, navigationRegion.lower.y], "upper": [navigationRegion.upper.x, navigationRegion.upper.y]]]
    }
    func loadRoomFixtures() {
        stopSpatialMovement(); fullEnvironment = false; configureRoomCallbacks(); roomTracking.loadSimulatorFixtures()
    }
    #endif
    @Published var immersionStyle: ImmersionStyle = .mixed
    @Published var fullEnvironment = false {
        didSet { stopSpatialMovement(); stopRoomTracking(); clearActivitySelection(); roomNavigationNotice = ""; immersionStyle = fullEnvironment ? .full : .mixed }
    }
    private(set) var locomotion = SpatialLocomotionController()
    private(set) var companionBehavior = SpatialCompanionBehavior()
    @Published var followDistance = 1.5 {
        didSet {
            if followDistance != oldValue && !applyingAISettings {
                stopSpatialMovement(); spatialStatus = "距离已调整，请重新开启跟随"
            }
        }
    }
    var followStatus: String { companionBehavior.reason }
    @Published var activityWidth = 8.0 {
        didSet { if activityWidth != oldValue { stopSpatialMovement(); clearActivitySelection() } }
    }
    @Published var patrolDwell = 2.0 {
        didSet { if patrolDwell != oldValue { stopSpatialMovement() } }
    }
    private(set) var patrolStops: [SIMD3<Float>] = []
    private var selectedActivityRegion: SpatialActivityRegion?
    private var selectedActivityFloor: Float?
    var activityPreview: (region: SpatialActivityRegion, floor: Float, stops: [SIMD3<Float>])? {
        guard let region = selectedActivityRegion, let floor = selectedActivityFloor else { return nil }
        return (region, floor, patrolStops)
    }
    var activitySummary: String {
        guard let region = selectedActivityRegion else { return "尚未设置活动范围" }
        return String(format: "活动范围 %.1f × %.1f 米", region.upper.x - region.lower.x, region.upper.y - region.lower.y)
    }
    private func clearActivitySelection() {
        allowAISpatialControl = false
        selectedActivityRegion = nil; selectedActivityFloor = nil; activityRegion = nil; patrolStops = []; roomNavigation = nil
    }
    private func makeActivityRegion(at position: SIMD3<Float>) -> SpatialActivityRegion {
        var region = SpatialActivityRegion.around(position, radius: Float(activityWidth / 2))
        if fullEnvironment {
            // The virtual ground is a 12 m square centred at (0, -3).
            region = SpatialActivityRegion(lower: simd_max(region.lower, SIMD2<Float>(-6, -9)),
                upper: simd_min(region.upper, SIMD2<Float>(6, 3)))
        }
        return region
    }
    enum SpatialMotionOrigin { case manual, agent(String) }
    private func validMotionOrigin(_ origin: SpatialMotionOrigin) -> Bool {
        switch origin {
        case .manual: return true
        case .agent(let identity): return spatialAIGate.enabled && spatialAIGate.active?.commandID == identity
        }
    }
    func selectActivityArea(origin: SpatialMotionOrigin = .manual) {
        guard validMotionOrigin(origin) else { return }
        guard canMoveSpatially else { roomNavigationNotice = movementUnavailableMessage; return }
        stopSpatialMovement(origin: origin); alignLocomotionToPlacement()
        let region = makeActivityRegion(at: locomotion.position)
        guard region.valid, region.contains(locomotion.position, margin: spatialBodyRadius) else {
            roomNavigationNotice = "当前范围无效，请调整位置或范围大小"; return
        }
        selectedActivityRegion = region; selectedActivityFloor = locomotion.position.y
        activityRegion = region; patrolStops = []; roomNavigation = nil
        roomNavigationNotice = ""; objectWillChange.send()
    }
    private var hasCompanionSupport: Bool {
        if fullEnvironment { return abs((renderedPlacement ?? placement).y) <= 0.02 }
        return roomTracking.reconstruction.canNavigate || roomTracking.isAnchored
    }
    func recordPatrolStop() {
        guard hasCompanionSupport else { roomNavigationNotice = "请先确认地面支撑，再记录停留点"; return }
        guard canMoveSpatially else { roomNavigationNotice = movementUnavailableMessage; return }
        stopSpatialMovement(); alignLocomotionToPlacement()
        guard let region = selectedActivityRegion, let floor = selectedActivityFloor,
              abs(locomotion.position.y - floor) <= 0.02,
              region.contains(locomotion.position, margin: spatialBodyRadius) else {
            roomNavigationNotice = "请先设置活动范围，并把角色放在范围内"; return
        }
        guard patrolStops.count < 6 else { roomNavigationNotice = "最多记录六个停留点"; return }
        guard !patrolStops.contains(where: { simd_distance($0, locomotion.position) < 0.5 }),
              spatialRoute(from: locomotion.position, to: locomotion.position) != nil else {
            roomNavigationNotice = "此处太靠近已有停留点，或支撑尚未确认"; return
        }
        patrolStops.append(locomotion.position); roomNavigationNotice = ""; objectWillChange.send()
    }
    func clearPatrolStops() { stopSpatialMovement(); patrolStops = []; roomNavigationNotice = ""; objectWillChange.send() }
    func selectAutomaticPatrolStops(origin: SpatialMotionOrigin = .manual) {
        guard validMotionOrigin(origin) else { return }
        guard hasCompanionSupport else { roomNavigationNotice = "请先确认地面支撑，再自动选点"; return }
        guard canMoveSpatially else { roomNavigationNotice = movementUnavailableMessage; return }
        stopSpatialMovement(origin: origin)
        if selectedActivityRegion == nil { selectActivityArea(origin: origin) }
        guard let region = selectedActivityRegion else { return }
        alignLocomotionToPlacement()
        guard let floor = selectedActivityFloor, abs(locomotion.position.y - floor) <= 0.02 else {
            roomNavigationNotice = "脚下高度已变化，请重新设置活动中心"; return
        }
        let centre = (region.lower + region.upper) / 2, half = (region.upper - region.lower) / 2
        let offsets: [SIMD2<Float>] = [SIMD2(-0.55, 0), SIMD2(-0.55, 0.55), SIMD2(0.55, 0.55), SIMD2(0.55, 0),
            SIMD2(0.55, -0.55), SIMD2(0, -0.55), SIMD2(-0.55, -0.55), SIMD2(0, 0.55)]
        var selected: [SIMD3<Float>] = []
        // Eight fixed candidates bound work and keep failures reproducible. A region
        // is only a calculation domain; every candidate still needs a real route.
        for offset in offsets {
            let horizontal = centre + half * offset
            let point = SIMD3<Float>(horizontal.x, locomotion.position.y, horizontal.y)
            guard region.contains(point, margin: spatialBodyRadius),
                  simd_distance(point, locomotion.position) >= 0.5,
                  !selected.contains(where: { simd_distance($0, point) < 0.5 }),
                  spatialRoute(from: locomotion.position, to: point) != nil else { continue }
            selected.append(point)
            if selected.count == 4 { break }
        }
        guard selected.count >= 2 else { roomNavigationNotice = "范围内没有足够的可达停留点，请继续扫描或调整范围"; return }
        patrolStops = selected; roomNavigationNotice = ""; objectWillChange.send()
    }
    func startPatrol(origin: SpatialMotionOrigin = .manual) async {
        guard validMotionOrigin(origin) else { return }
        if patrolStops.isEmpty { selectAutomaticPatrolStops(origin: origin) }
        guard await prepareCompanionMovement(origin: origin) else { return }
        guard patrolStops.count >= 2, let user = latestUserPose else { roomNavigationNotice = "请先准备至少两个有效停留点"; return }
        var previous = locomotion.position
        for point in patrolStops + [patrolStops[0]] {
            guard let route = spatialRoute(from: previous, to: point), routeAvoidsUser(route, from: previous, user: user) else {
                roomNavigationNotice = "停留点之间没有安全路线，请调整停留点后重试"; return
            }
            previous = point
        }
        _ = companionBehavior.patrol(points: patrolStops, dwell: patrolDwell)
        roomNavigationNotice = ""; objectWillChange.send()
    }
    private var latestUserPose: SpatialUserPose?
    private var activityRegion: SpatialActivityRegion?
    private var navigationRegion: SpatialActivityRegion { activityRegion ?? .legacy }

    func startFollowing(origin: SpatialMotionOrigin = .manual) async {
        guard validMotionOrigin(origin) else { return }
        guard await prepareCompanionMovement(origin: origin) else { return }
        companionBehavior.follow(distance: Float(followDistance)); objectWillChange.send()
    }
    private func prepareCompanionMovement(origin: SpatialMotionOrigin = .manual) async -> Bool {
        guard validMotionOrigin(origin) else { return false }
        roomNavigationNotice = ""
        guard canMoveSpatially else { roomNavigationNotice = movementUnavailableMessage; return false }
        stopSpatialMovement(origin: origin)
        let request = companionBehavior.generation, model = modelGeneration
        configureRoomCallbacks()
        if fullEnvironment { await roomTracking.startHeadTracking() }
        guard validMotionOrigin(origin), request == companionBehavior.generation, model == modelGeneration, isSpatial else { return false }
        guard hasCompanionSupport else {
            spatialStatus = "请先确认脚下支撑、完成扫描或锚定地面，再开启陪伴移动"; roomNavigationNotice = spatialStatus; return false
        }
        var observedUser: SpatialUserPose?
        // A newly running provider can need a few frames before its first anchor.
        // A stop or manual edit during this bounded wait invalidates the request.
        for _ in 0..<15 {
            guard validMotionOrigin(origin), !Task.isCancelled, request == companionBehavior.generation, model == modelGeneration, isSpatial else { return false }
            let now = CACurrentMediaTime()
            if let user = roomTracking.userPose(at: now), user.fresh(at: now) { observedUser = user; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let user = observedUser else {
            spatialStatus = "头显位置尚未就绪，请恢复空间跟踪后重试"; roomNavigationNotice = spatialStatus; return false
        }
        alignLocomotionToPlacement()
        if let floor = selectedActivityFloor, abs(locomotion.position.y - floor) > 0.02 {
            roomNavigationNotice = "脚下高度已变化，请重新设置活动中心"; return false
        }
        let region = selectedActivityRegion ?? makeActivityRegion(at: locomotion.position)
        guard region.valid, region.contains(locomotion.position, margin: spatialBodyRadius) else {
            roomNavigationNotice = "角色已离开活动范围，请重新设置中心"; return false
        }
        activityRegion = region; roomNavigation = nil
        latestUserPose = user; roomNavigationNotice = ""
        return true
    }
    private func routeAvoidsUser(_ route: [SIMD3<Float>], from start: SIMD3<Float>, user: SpatialUserPose) -> Bool {
        var previous = start
        for point in route {
            guard user.distance(toSegmentFrom: previous, to: point) >= spatialBodyRadius + 0.35 else { return false }
            previous = point
        }
        return true
    }
    private func advanceCompanionBehavior() {
        guard companionBehavior.mode != .stopped else { return }
        guard canMoveSpatially else {
            if companionBehavior.phase != .paused {
                companionBehavior.pause("空间或角色状态已变化，陪伴移动已暂停")
                haltSpatialTravel()
            }
            return
        }
        let now = CACurrentMediaTime()
        let user = roomTracking.userPose(at: now)
        latestUserPose = user
        switch companionBehavior.update(now: now, user: user, position: locomotion.position,
            moving: locomotion.active, bodyRadius: spatialBodyRadius) {
        case .none: break
        case .halt: haltSpatialTravel()
        case .plan(let goal, let ticket):
            haltSpatialTravel(); alignLocomotionToPlacement()
            guard let user, let route = spatialRoute(from: locomotion.position, to: goal),
                  routeAvoidsUser(route, from: locomotion.position, user: user) else {
                _ = companionBehavior.complete(ticket, accepted: false); return
            }
            guard companionBehavior.complete(ticket, accepted: true) else { return }
            locomotion.speed = 0.55 * Float(placement.scale)
            _ = locomotion.move(to: goal, standing: true, waypoints: Array(route.dropLast()))
            lastLocomotionTick = uptime
        }
    }
    private var spatialFrameSubscription: EventSubscription?
    private var renderedPlacement: ModelPlacement?
    private var lastSpatialPublication = 0.0
    private(set) var spatialFrameTiming = SpatialFrameTiming()

    // Render transforms must not invalidate the SwiftUI attachment tree every frame.
    private func publishSpatialMotion(force: Bool = false) {
        guard force || uptime - lastSpatialPublication >= 0.1 else { return }
        lastSpatialPublication = uptime
        if let renderedPlacement, placement != renderedPlacement {
            applyingLocomotion = true
            placement = renderedPlacement
            applyingLocomotion = false
        } else { objectWillChange.send() }
        if spatialStatus != locomotion.reason && locomotion.active { spatialStatus = locomotion.reason }
    }

    private func advanceSpatialFrame(delta: Double) {
        guard isSpatial, sceneVisible, modelReady else { return }
        onSpatialPanelFrame?(delta)
        let started = uptime
        advanceCompanionBehavior()
        let moving = locomotion.active || gait.phase != .idle
        advanceLocomotion()
        monitorSpatialAI()
        spatialFrameTiming.record(interval: delta, motionSeconds: uptime - started, moving: moving)
        if moving && !locomotion.active && gait.phase == .idle {
            anchorMotion?.save(profile: anchorMotionProfile)
            publishSpatialMotion(force: true)
        }
    }
    private var locomotionClip: RuntimeMotionClip?
    private var gait = SpatialGaitState()
    private var lastTurnSegment = -1
    private var locomotionBlendTime = 0.0
    private var gaitCommands: [String: MotionDebugCommand] = [:]
    private var gaitDistanceOrigin: Float = 0
    private var gaitStartTravel: Double = 0
    private var gaitStopTravel: Double = 0
    private var gaitStartLimit: Double = 0
    private var gaitStoppingTravel: Double = 0
    private var gaitBraking = false
    private var gaitShortLeg = false
    private var lastLocomotionTick: Double?
    private var locomotionSamplingTime = 0.0
    private var applyingLocomotion = false
    private var spatialRestRequested = false
    private var navigation: SpatialNavigation { SpatialNavigation(obstacles: fullEnvironment ? SpatialNavigation.furniture : [], clearance: spatialBodyRadius, region: navigationRegion) }
    private var roomNavigation: SpatialRoomNavigation?
    private var roomNavigationRevision = -1
    private var roomNavigationScale: Double = 0
    private var usesRoomNavigation: Bool { !fullEnvironment && roomTracking.reconstruction.phase != .stopped }
    private func spatialRoute(from start: SIMD3<Float>, to goal: SIMD3<Float>) -> [SIMD3<Float>]? {
        guard navigationRegion.contains(start), navigationRegion.contains(goal), anchoredSupport(from: start, to: goal) else { return nil }
        guard usesRoomNavigation else { return navigation.route(from: start, to: goal) }
        guard roomTracking.reconstruction.canNavigate else { return nil }
        if roomNavigation == nil || roomNavigationRevision != roomTracking.reconstruction.mapRevision ||
            roomNavigationScale != placement.scale || roomNavigation?.floor != start.y || roomNavigation?.region != navigationRegion {
            roomNavigation = SpatialRoomNavigation(meshes: Array(roomTracking.reconstruction.meshes.values), floor: start.y,
                radius: spatialBodyRadius, height: spatialClearanceHeight, region: navigationRegion)
            roomNavigationRevision = roomTracking.reconstruction.mapRevision; roomNavigationScale = placement.scale
        }
        return roomNavigation?.route(from: start, to: goal)
    }
    private func spatialPathClear(from start: SIMD3<Float>, to goal: SIMD3<Float>) -> Bool {
        guard navigationRegion.contains(start), navigationRegion.contains(goal), anchoredSupport(from: start, to: goal) else { return false }
        if companionBehavior.mode != .stopped, let user = latestUserPose,
           !routeAvoidsUser([goal], from: start, user: user) { return false }
        if usesRoomNavigation { return roomTracking.reconstruction.canNavigate && (roomNavigation?.clear(from: start, to: goal) ?? false) }
        return navigation.clear(from: start, to: goal)
    }
    private var scaleRoot: Entity?
    private var anchorReferenceRoot: Entity?
    private var anchorMotion: SpatialAnchorMotion?
    private var anchorMotionProfile = ""
    private var anchorProfile: String { selectedCharacter + "." + selectedForm }
    private func worldPlacement(_ transform: simd_float4x4) -> ModelPlacement {
        ModelPlacement(scale: placement.scale, yaw: Double(atan2(transform.columns.2.x, transform.columns.2.z)) * 180 / .pi,
            x: Double(transform.columns.3.x), y: Double(transform.columns.3.y), z: Double(transform.columns.3.z))
    }
    private func applyAnchoredWorldPlacement(_ placement: ModelPlacement) {
        guard var frame = anchorMotion else { return }
        var world = simd_float4x4(simd_quatf(angle: Float(placement.yaw) * .pi / 180, axis: SIMD3<Float>(0, 1, 0)))
        world.columns.3 = SIMD4<Float>(Float(placement.x), Float(placement.y), Float(placement.z), 1)
        frame.move(to: world); anchorMotion = frame
    }
    private func acceptSpatialAnchor(_ transform: simd_float4x4) {
        guard let id = roomTracking.state.anchorID else { return }
        if let current = anchorMotion, current.id == id, current.reference == transform { return }
        stopSpatialMovement()
        clearActivitySelection()
        if anchorMotion?.id == id { anchorMotion?.updateReference(transform) }
        else {
            anchorMotionProfile = anchorProfile
            anchorMotion = SpatialAnchorMotion.restore(id: id, reference: transform, profile: anchorMotionProfile)
        }
        if let anchorMotion { renderedPlacement = worldPlacement(anchorMotion.world) }
        publishSpatialMotion(force: true)
        updatePlacement()
        objectWillChange.send()
    }
    /// Known support may span overlapping observations of the same floor/table.
    /// Every point still needs a complete body footprint; no bounding-box gap filling.
    private func anchoredSupport(from start: SIMD3<Float>, to goal: SIMD3<Float>) -> Bool {
        guard roomTracking.state.anchorID != nil else { return true }
        guard roomTracking.state.phase == .anchored else { return false }
        return SpatialSurface.supportsSegment(from: start, to: goal, radius: spatialBodyRadius,
                                              surfaces: roomTracking.surfaces)
    }
    private var movementUnavailableMessage: String {
        if roomTracking.state.anchorID != nil, roomTracking.state.phase != .anchored { return "请等待位置锚定恢复跟踪" }
        if let anchorMotion, !anchoredSupport(from: SIMD3<Float>(anchorMotion.world.columns.3.x, anchorMotion.world.columns.3.y, anchorMotion.world.columns.3.z),
            to: SIMD3<Float>(anchorMotion.world.columns.3.x, anchorMotion.world.columns.3.y, anchorMotion.world.columns.3.z)) { return "等待确认脚下支撑平面" }
        if usesRoomNavigation && !roomTracking.reconstruction.canNavigate { return roomTracking.reconstructionMessage }
        return posture.phase == .standing ? spatialModelNotice : "请先切换到站立姿态"
    }
    var canMoveSpatially: Bool { isSpatial && modelReady && posture.phase == .standing && spatialModelCapability != nil && (roomTracking.state.anchorID == nil || roomTracking.state.phase == .anchored) && (!usesRoomNavigation || roomTracking.reconstruction.canNavigate) }
    private var modelFloor: Float = 0

    private func alignLocomotionToPlacement() {
        let selected = renderedPlacement ?? placement
        locomotion.synchronize(position: SIMD3<Float>(Float(selected.x), Float(selected.y), Float(selected.z)),
                               yaw: Float(selected.yaw) * .pi / 180)
    }
    func moveSpatially(near: Bool) {
        roomNavigationNotice = ""
        guard canMoveSpatially else { spatialStatus = movementUnavailableMessage; return }
        stopSpatialMovement()
        alignLocomotionToPlacement()
        locomotion.speed = 0.55 * Float(placement.scale)
        let destination = SIMD3<Float>(0, Float(placement.y), near ? -1.5 : -4)
        guard let route = spatialRoute(from: locomotion.position, to: destination) else { spatialStatus = "没有确认可通行的路线，请扫描地面或换个位置"; roomNavigationNotice = spatialStatus; return }
        _ = locomotion.move(to: destination, standing: true, waypoints: Array(route.dropLast()))
        lastLocomotionTick = uptime
    }
    #if DEBUG
    func prepareGaitInspection() {
        stopSpatialMovement()
        // A clear long first leg exposes start/stop before the normal near/far route.
        placement.x = -1.8; placement.y = 0; placement.z = -5; placement.yaw = 0
    }
    #endif
    func runSpatialDemo() {
        roomNavigationNotice = ""
        guard canMoveSpatially else { spatialStatus = movementUnavailableMessage; return }
        stopSpatialMovement()
        if !usesRoomNavigation && anchorMotion == nil { placement = ModelPlacement(scale: placement.scale, z: -4) }
        alignLocomotionToPlacement()
        locomotion.speed = 0.55 * Float(placement.scale)
        let far = SIMD3<Float>(0, locomotion.position.y, -4), near = SIMD3<Float>(0, locomotion.position.y, -1.5)
        guard let outbound = spatialRoute(from: locomotion.position, to: near), let returning = spatialRoute(from: near, to: far) else { spatialStatus = "没有可通行的路线"; roomNavigationNotice = spatialStatus; return }
        _ = locomotion.startDemo(standing: true, startPosition: usesRoomNavigation || anchorMotion != nil ? locomotion.position : nil, outbound: Array(outbound.dropLast()), returning: Array(returning.dropLast()))
        lastLocomotionTick = uptime
    }
    func stopSpatialMovement(origin: SpatialMotionOrigin = .manual) {
        guard validMotionOrigin(origin) else { return }
        if case .manual = origin { revokeSpatialAI(reason: "本地操作或空间变化已取消指令", halt: false) }
        companionBehavior.stop(); latestUserPose = nil
        haltSpatialTravel()
    }
    private func haltSpatialTravel() {
        publishSpatialMotion(force: true)
        anchorMotion?.save(profile: anchorMotionProfile)
        locomotion.stop(); spatialRestRequested = false
        // Explicit stop owns immediate world cancellation; blend to idle rather
        // than replaying a metre-long stopping action after travel has halted.
        gaitBraking = false
        gait.cancel(); lastLocomotionTick = nil
        if locomotionClip != nil { locomotionClip = nil; _ = playMotion("idle", transitionDuration: 0.18) }
    }
    func restInVirtualSpace() {
        guard canMoveSpatially, fullEnvironment else { spatialStatus = "请在虚拟环境中站立后休息"; return }
        alignLocomotionToPlacement()
        let destination = SIMD3<Float>(-1.8, 0, -2.7)
        guard let route = navigation.route(from: locomotion.position, to: destination) else { spatialStatus = "休息处的路被挡住了"; return }
        _ = locomotion.move(to: destination, standing: true, waypoints: Array(route.dropLast()))
        spatialRestRequested = true; lastLocomotionTick = uptime
    }
    func resetSpatialMovement() {
        guard roomTracking.state.anchorID == nil else { spatialStatus = "请先解除位置锚定"; return }
        stopSpatialMovement()
        if usesRoomNavigation {
            let destination = SIMD3<Float>(0, Float(placement.y), -4)
            guard spatialRoute(from: destination, to: destination) != nil else { spatialStatus = "起点尚未确认安全，请重新扫描"; roomNavigationNotice = spatialStatus; return }
            locomotion.synchronize(position: destination, yaw: 0)
            placement = ModelPlacement(scale: placement.scale, y: placement.y, z: -4)
        } else {
            locomotion.reset(); placement = ModelPlacement(scale: placement.scale, z: -4)
        }
    }
    /// Validate every clip before opening movement controls. A partial or mismatched
    /// bundle must never advance the world root while leaving the legs in idle.
    private func prepareSpatialModelCapability(character: Entity) {
        spatialModelCapability = nil; gaitCommands = [:]
        do {
            guard let hash = realtimeCloth?.sourceSHA256,
                  let url = Bundle.main.url(forResource: "spatial_capability", withExtension: "json", subdirectory: motionResourceDirectory) else {
                throw MotionDebugError.invalid("当前角色尚未准备完整的移动资源")
            }
            let capability = try JSONDecoder().decode(SpatialModelCapability.self, from: Data(contentsOf: url))
            guard capability.matches(character: selectedCharacter, form: selectedCharacter == "hsin" ? selectedForm : "first",
                                     hash: hash, floor: Double(modelFloor)) else {
                throw MotionDebugError.invalid("移动配置与当前角色、形态或支撑高度不匹配")
            }
            var commands: [String: MotionDebugCommand] = [:]
            for name in SpatialModelCapability.requiredClips {
                guard let clipURL = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: motionResourceDirectory) else {
                    throw MotionDebugError.invalid("移动片段缺失：" + name)
                }
                let command = try JSONDecoder().decode(MotionDebugCommand.self, from: Data(contentsOf: clipURL))
                guard command.name == name, command.loops == (name == "locomotion_walk"),
                      command.frameTimes?.allSatisfy({ $0.isFinite }) == true,
                      command.contactJointNames?.count == 2,
                      Set(command.contactJointNames ?? []).count == 2,
                      (command.contactJointNames ?? []).allSatisfy({ command.jointNames?.contains($0) == true }) else {
                    throw MotionDebugError.invalid("移动片段标记或双脚关节无效")
                }
                let clip = try RuntimeMotionClip(character: character, command: command, expectedHash: hash, uptime: uptime)
                if name == "locomotion_walk" {
                    guard clip.cycleDistanceMeters.isFinite, (0.1...3).contains(clip.cycleDistanceMeters) else {
                        throw MotionDebugError.invalid("步长校准无效")
                    }
                } else if !name.contains("turn") {
                    guard clip.travelDistance.isFinite, clip.travelDistance > 0 else { throw MotionDebugError.invalid("起停距离无效") }
                }
                commands[name] = command
            }
            func turnCurve(_ name: String) throws -> SpatialTravelCurve {
                guard let command = commands[name], let values = command.turnProgress, let times = command.frameTimes else {
                    throw MotionDebugError.invalid("转身曲线缺失")
                }
                let curve = SpatialTravelCurve(distances: values, times: times)
                guard curve.valid, values.first == 0, values.last == 1 else { throw MotionDebugError.invalid("转身曲线无效") }
                return curve
            }
            locomotion.leftTurnCurve = try turnCurve("locomotion_turn_left")
            locomotion.rightTurnCurve = try turnCurve("locomotion_turn_right")
            gaitStartTravel = commands["locomotion_start"]?.travelDistances?.last ?? 0
            gaitStopTravel = commands["locomotion_stop"]?.travelDistances?.last ?? 0
            gaitCommands = commands; spatialModelCapability = capability
            roomNavigation = nil
            spatialModelNotice = "当前角色移动资源已匹配"
        } catch { spatialModelNotice = error.localizedDescription }
    }

    private func advanceLocomotion() {
        let now = uptime
        let elapsed = lastLocomotionTick.map { now - $0 } ?? 0
        lastLocomotionTick = now
        guard isSpatial, sceneVisible, modelReady else { return }
        guard locomotion.active || gait.phase != .idle else { return }
        guard posture.phase == .standing else { stopSpatialMovement(); return }
        guard spatialModelCapability != nil, !gaitCommands.isEmpty else {
            stopSpatialMovement(); spatialStatus = spatialModelNotice; return
        }
        let movementStarted = uptime
        defer { spatialFrameTiming.recordPhase(.movement, seconds: uptime - movementStarted) }
        let previousPosition = locomotion.position
        let travelledBefore = locomotion.travelled
        locomotion.advance(delta: elapsed)
        if !spatialPathClear(from: previousPosition, to: locomotion.position) {
            locomotion.synchronize(position: previousPosition, yaw: locomotion.yaw)
            stopSpatialMovement(); spatialStatus = "前方被挡住，已停止"; roomNavigationNotice = spatialStatus; return
        }
        renderedPlacement = ModelPlacement(scale: placement.scale, yaw: Double(locomotion.yaw) * 180 / .pi,
            x: Double(locomotion.position.x), y: Double(locomotion.position.y), z: Double(locomotion.position.z))
        if let renderedPlacement { applyAnchoredWorldPlacement(renderedPlacement) }
        updatePlacement()
        if locomotion.phase == .moving {
            if gait.phase == .idle {
                gaitDistanceOrigin = travelledBefore; gaitBraking = false
                gaitShortLeg = Double(locomotion.remainingDistance) < gaitStopTravel * placement.scale + 0.2 * placement.scale
                gaitStartLimit = min(gaitStartTravel * placement.scale, max(0, Double(locomotion.remainingDistance) - gaitStopTravel * placement.scale) * 0.5)
                gait.request(moving: true)
                gait.startDuration = .infinity
                if gaitShortLeg || gaitStartLimit < 0.15 { gait.walk() }
            }
            if !gaitShortLeg && !gaitBraking && Double(locomotion.remainingDistance) <= gaitStopTravel * placement.scale {
                gait.request(moving: false); gait.stopDuration = .infinity
                gaitBraking = true; gaitDistanceOrigin = locomotion.travelled
                gaitStoppingTravel = Double(locomotion.remainingDistance)
            } else if gait.phase == .starting && Double(locomotion.travelled - gaitDistanceOrigin) >= gaitStartLimit {
                gait.walk()
            }
        } else {
            // Arrival clamps world travel before any next-leg turn. The stopping
            // sample is already at its final travelled distance, so idle can take over.
            if gait.phase != .idle { gait.cancel(); gaitBraking = false }
        }
        gait.advance(delta: elapsed)
        let turning = locomotion.phase == .turning && locomotion.turnMagnitude > 0.02
        let clipName = turning ? (locomotion.turnDirection > 0 ? "locomotion_turn_left" : "locomotion_turn_right") : gait.clipName
        if let clipName {
            if locomotionClip?.name != clipName || (turning && lastTurnSegment != locomotion.turnSegment) {
                do {
                    guard let character, let hash = realtimeCloth?.sourceSHA256, let command = gaitCommands[clipName] else {
                        throw MotionDebugError.invalid("起停步行资源未准备")
                    }
                    let candidate = try RuntimeMotionClip(character: character, command: command, expectedHash: hash, uptime: 0)
                    motionPlayback?.stop(); motionPlayback = nil; externalPose = nil
                    locomotionSamplingTime = candidate.entryTimeSeconds; locomotionBlendTime = 0; locomotionClip = candidate; activeMotion = clipName
                    lastTurnSegment = turning ? locomotion.turnSegment : -1
                } catch { stopSpatialMovement(); spatialStatus = error.localizedDescription }
            }
            locomotionBlendTime += min(max(0, elapsed), 1.0 / 15)
            if turning { locomotionSamplingTime = locomotion.turnSampleTime }
            else if gait.phase == .walking, let clip = locomotionClip, clip.cycleDistanceMeters > 0 {
                let sourceSpeed = clip.cycleDistanceMeters * placement.scale / clip.durationSeconds
                locomotionSamplingTime += min(max(0, elapsed), 1.0 / 15) * Double(locomotion.speed) / sourceSpeed
            } else if let clip = locomotionClip {
                let distance = Double(locomotion.travelled - gaitDistanceOrigin)
                let phaseDistance = gaitBraking ? gaitStoppingTravel :
                    (clip.travelDistance - clip.entryTravelDistance) * placement.scale
                locomotionSamplingTime = SpatialPhaseClock.time(distance: distance, totalDistance: phaseDistance,
                    start: clip.entryTimeSeconds, end: clip.durationSeconds)
            }
        } else if locomotionClip != nil {
            locomotionClip = nil; _ = playMotion("idle", transitionDuration: 0.18)
        }
        if !locomotion.active, gait.phase == .idle, spatialRestRequested {
            spatialRestRequested = false
            requestPosture(lying: true)
            spatialStatus = "已到休息处"
        }
    }

    func beginSpatialOpen() -> Bool {
        guard spatialScene.beginOpen() else { return false }
        invalidateScene()
        placement = ModelPlacement.load(role: selectedCharacter, spatial: true)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--locomotion-preview") {
            placement = ModelPlacement(scale: 0.85, y: 0.2, z: -3.5)
        }
        #endif
        spatialStatus = "正在打开空间模式"
        return true
    }

    func spatialOpened(generation: Int) { spatialScene.opened(generation: generation); spatialStatus = "空间模式 · 参考地面" }

    func beginSpatialClose() -> Bool {
        guard spatialScene.beginClose() else { return false }
        spatialStatus = "正在返回窗口"
        stopSpeech()
        return true
    }

    func returnToVolume(message: String = "窗口模式") {
        guard isSpatial else { return }
        invalidateScene()
        spatialScene.returned()
        placement = ModelPlacement.load(role: selectedCharacter)
        spatialStatus = message
    }

    private func invalidateScene() {
        allowAISpatialControl = false
        roomTracking.stop()
        stopSpatialMovement(); clearActivitySelection(); scaleRoot = nil; renderedPlacement = nil; anchorMotion = nil
        anchorReferenceRoot?.removeFromParent(); anchorReferenceRoot = nil
        spatialFrameSubscription?.cancel(); spatialFrameSubscription = nil
        modelGeneration += 1
        modelReady = false
        stopSpeech()
        resetPosture()
        physicsSubscription?.cancel(); physicsSubscription = nil
        staticPhysicsSubscription?.cancel(); staticPhysicsSubscription = nil
        realtimeCloth?.reset(); realtimeCloth = nil
        placementRoot?.removeFromParent(); placementRoot = nil
        characterLighting?.removeFromParent(); characterLighting = nil
        character = nil; faces = []; touchTargets = []; motionRoot = nil
        sceneVisible = true
    }

    @Published var placement = ModelPlacement() {
        didSet {
            var persist = true
            #if DEBUG
            persist = !ProcessInfo.processInfo.arguments.contains("--locomotion-preview") && !ProcessInfo.processInfo.arguments.contains("--spatial-gait-inspection")
            #endif
            persist = persist && !applyingLocomotion
            if !applyingLocomotion {
                // A manual edit owns its new value; do not commit stale motion over it.
                renderedPlacement = nil
                if locomotion.active || companionBehavior.mode != .stopped { stopSpatialMovement() }
                else { companionBehavior.stop() }
                applyAnchoredWorldPlacement(placement)
                anchorMotion?.save(profile: anchorMotionProfile)
            }
            if persist { placement.save(role: selectedCharacter, spatial: isSpatial) }
            noteInteraction(); updatePlacement()
        }
    }
    @Published var placementEditing = false {
        didSet { noteInteraction() }
    }
    private var placementRoot: Entity?

    private var presentation = CharacterPresentation()
    private var presentationBaseOrientation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
    private var manualExpressionUntil = 0.0
    @Published var expression = "normal"
    @Published var breathing = UserDefaults.standard.object(forKey: "breathing") as? Bool ?? true {
        didSet { UserDefaults.standard.set(breathing, forKey: "breathing"); if modelReady && isIdle && posture.phase == .standing { _ = playMotion("idle") } }
    }
    @Published var randomLook = UserDefaults.standard.object(forKey: "randomLook") as? Bool ?? true {
        didSet { UserDefaults.standard.set(randomLook, forKey: "randomLook"); if !randomLook { behavior.look("center", at: uptime) } }
    }
    @Published var touchEnabled = UserDefaults.standard.object(forKey: "touchEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(touchEnabled, forKey: "touchEnabled"); touchTargets.forEach { $0.isEnabled = touchEnabled }; if !touchEnabled && touchSpeechActive { stopSpeech() } }
    }
    @Published var touchSpeechEnabled = UserDefaults.standard.object(forKey: "touchSpeechEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(touchSpeechEnabled, forKey: "touchSpeechEnabled")
            if !touchSpeechEnabled && touchSpeechActive { stopSpeech() }
        }
    }
    private var touchSpeechActive = false
    private var lastTouchSpeech = -Double.infinity
    @Published var automaticRest = UserDefaults.standard.object(forKey: "automaticRest") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automaticRest, forKey: "automaticRest"); noteInteraction() }
    }
    private var behavior = CompanionBehavior()
    private var behaviorResources: SpatialBehaviorResources?
    private var faceOverlay: [String: Float] = [:]
    private var touchTargets: [Entity] = []
    private var sceneVisible = true
    private var uptime: Double { ProcessInfo.processInfo.systemUptime }
    private var isIdle: Bool { ["idle", "idle_breathing"].contains(activeMotion) }
    var canRun: Bool { modelReady && motions["treadmill_running"] != nil }
    var availableExpressions: [String] { ["normal"] + (behaviorResources?.expressions.keys.map { $0 } ?? ["content"]).filter { $0 != "normal" }.sorted() }
    var canLook: Bool { faces.contains { $0.components[BlendShapeWeightsComponent.self]?.weightSet.contains { $0.weightNames.contains("look_left") } == true } }
    private var speechTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var generation = 0
    private var activeRequest: String?
    private var nextBlink = Date().addingTimeInterval(3)
    private var blinkStart: Date?

    override init() {
        super.init()
        placement = ModelPlacement.load(role: selectedCharacter)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--physics-probe") { clothPhysics = true }
        if ProcessInfo.processInfo.arguments.contains("--character-aemeath") { selectedCharacter = "aemeath" }
        if ProcessInfo.processInfo.arguments.contains("--form-first") { selectedForm = "first" }
        if ProcessInfo.processInfo.arguments.contains("--character-hsin") { selectedCharacter = "hsin" }
        if ProcessInfo.processInfo.arguments.contains("--form-second") { selectedForm = "second" }
        #endif
        bridgeToken = credential(for: bridgeURL) ?? ""
        gatewayToken = credential(for: gatewayURL) ?? ""
        importInstalledConnection()
        chatProvider = UserDefaults.standard.string(forKey: "chatProvider." + selectedCharacter) ?? "default"
        selectHistory()
        care.select(selectedCharacter, uptime: uptime)
        care.onNotice = { [weak self] _, sound in
            guard let self else { return }
            // A notification sound must not become another utterance in a voice session.
            if sound && !self.voiceSessionActive && !self.busy && !self.isListening { AudioServicesPlaySystemSound(1013) }
        }
        behavior.interact(at: uptime)
        recorder.onLimit = { [weak self] in self?.finishRecording() }
        recorder.onSpeech = { [weak self] in self?.noteInteraction() }
        recorder.onFailure = { [weak self] message in self?.stopSpeech(); self?.status = message }
    }

    private func changeCharacter() {
        allowAISpatialControl = false
        modelGeneration += 1
        modelReady = false
        motionLibrary = []
        placement = ModelPlacement.load(role: selectedCharacter, spatial: isSpatial)
        externalPose = nil
        care.select(selectedCharacter, uptime: uptime)
        stopSpeech()
        resetPosture()
        expression = "normal"
        faceOverlay = [:]
        behavior.interact(at: uptime)
        transcript = ""
        caption = ""
        fullReply = ""
        chatProvider = UserDefaults.standard.string(forKey: "chatProvider." + selectedCharacter) ?? "default"
        selectHistory()
        status = "正在加载" + characterName
    }

    private struct InstalledConnection: Decodable {
        let bridgeURL: String
        let gatewayURL: String
        let token: String
    }

    private func importInstalledConnection() {
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HsinConnection.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let connection = try JSONDecoder().decode(InstalledConnection.self, from: Data(contentsOf: file))
            _ = try endpoint(connection.bridgeURL)
            _ = try endpoint(connection.gatewayURL, allowLocal: true)
            guard connection.token.count >= 32,
                  !connection.token.contains(where: { $0.isWhitespace }) else {
                throw BridgeError.message("安装连接配置无效")
            }
            try storeCredential(connection.token, for: connection.bridgeURL)
            try storeCredential(connection.token, for: connection.gatewayURL)
            bridgeURL = connection.bridgeURL
            gatewayURL = connection.gatewayURL
            bridgeToken = connection.token
            gatewayToken = connection.token
            UserDefaults.standard.set(bridgeURL, forKey: "bridgeURL")
            UserDefaults.standard.set(gatewayURL, forKey: "gatewayURL")
            // This installer-owned file is consumed only after Keychain writes succeed.
            try FileManager.default.removeItem(at: file)
            let receipt: [String: Any] = ["credentialsStored":
                credential(for: bridgeURL) == connection.token && credential(for: gatewayURL) == connection.token,
                "bridgeURL": bridgeURL, "gatewayURL": gatewayURL]
            try JSONSerialization.data(withJSONObject: receipt).write(
                to: file.deletingLastPathComponent().appendingPathComponent("HsinConnectionReceipt.json"),
                options: [.atomic, .completeFileProtection])
        } catch { status = "安装连接配置导入失败，请检查连接设置" }
    }

    private func credentialQuery(for address: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.hsin.spatial.bridge",
         kSecAttrAccount as String: address]
    }

    private func credential(for address: String) -> String? {
        var query = credentialQuery(for: address)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    private func storeCredential(_ token: String, for address: String) throws {
        guard !token.isEmpty else { throw BridgeError.message("请填写访问令牌") }
        let query = credentialQuery(for: address)
        let attributes: [String: Any] = [kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var saved = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if saved == errSecItemNotFound {
            saved = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard saved == errSecSuccess else { throw BridgeError.message("钥匙串保存失败（\(saved)）") }
    }

    func saveConnection() {
        do {
            _ = try endpoint()
            try storeCredential(bridgeToken, for: bridgeURL)
            UserDefaults.standard.set(bridgeURL, forKey: "bridgeURL")
            status = "连接已保存"
        } catch { status = error.localizedDescription }
    }

    func load(into content: RealityViewContent, mode: SpatialSceneState.Mode = .volume) async {
        guard mode == spatialScene.mode else { return }
        modelGeneration += 1
        let requestedGeneration = modelGeneration
        let requestedResource = modelResource
        let requestedMode = spatialScene.mode
        let directory = resourceDirectory
        stopSpatialMovement(); roomTracking.stop(); gaitCommands = [:]
        modelReady = false
        spatialModelCapability = nil; spatialModelNotice = "移动资源正在检查"
        externalPose = nil
        physicsSubscription?.cancel(); physicsSubscription = nil; staticPhysicsSubscription?.cancel(); staticPhysicsSubscription = nil; realtimeCloth = nil
        #if DEBUG
        physicsProbeTask?.cancel(); physicsProbeTask = nil; physicsToggleStates = []
        #endif
        physicsStatus = "实时衣发正在加载"
        resetPosture()
        motionRoot = nil
        faces = []
        touchTargets = []
        behaviorResources = nil
        motions.removeAll()
        motionDurations.removeAll()
        guard let url = Bundle.main.url(forResource: selectedCharacter == "hsin" ? "Hsin" : "Aemeath", withExtension: "usdz", subdirectory: directory) else {
            status = "缺少开发模型，请先运行资源准备工具"
            return
        }
        do {
            let loaded = try await Entity(contentsOf: url)
            guard requestedResource == modelResource, requestedGeneration == modelGeneration, requestedMode == spatialScene.mode else { return }
            loaded.scale = SIMD3<Float>(repeating: 0.35)
            loaded.position = SIMD3<Float>(0, -0.53, 0)
            let motionDirectory = directory.map { $0 + "/Motions" } ?? "Motions"
            presentation = CharacterPresentation()
            modelFloor = 0
            presentationBaseOrientation = loaded.orientation
            if let envelopeURL = Bundle.main.url(forResource: "posture", withExtension: "json", subdirectory: motionDirectory),
               let envelope = try? JSONDecoder().decode(PostureEnvelope.self, from: Data(contentsOf: envelopeURL)) {
                if envelope.floor.isFinite { modelFloor = envelope.floor }
                if envelope.bounds.min.count == 3 && envelope.bounds.max.count == 3 && (envelope.bounds.min + envelope.bounds.max).allSatisfy({ $0.isFinite }) {
                    presentation.minimum = SIMD3<Float>(envelope.bounds.min[0], envelope.bounds.min[1], envelope.bounds.min[2])
                    presentation.maximum = SIMD3<Float>(envelope.bounds.max[0], envelope.bounds.max[1], envelope.bounds.max[2])
                }
            }
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--face-closeup") {
                loaded.scale = SIMD3<Float>(repeating: 1.15)
                loaded.position = SIMD3<Float>(0, -1.65, 0)
            }
            #endif
            anchorReferenceRoot?.removeFromParent()
            placementRoot?.removeFromParent()
            character?.removeFromParent()
            characterLighting?.removeFromParent()
            // Directional fill covers the complete standing/lying envelope without
            // distance falloff. Keep lights outside the animated/scaled model.
            let lighting = Entity()
            lighting.name = "CharacterFullBodyLighting"
            for (name, position, intensity) in [
                ("Key", SIMD3<Float>(-1, 1.2, 2), Float(650)),
                ("Fill", SIMD3<Float>(1.5, 0.3, 1.5), Float(400)),
                ("BackFill", SIMD3<Float>(0, 0.5, -2), Float(250))
            ] {
                let light = Entity()
                light.name = name
                light.components.set(DirectionalLightComponent(color: .white, intensity: intensity))
                light.look(at: .zero, from: position, relativeTo: nil)
                lighting.addChild(light)
            }
            content.add(lighting)
            characterLighting = lighting
            let placementContainer = Entity()
            placementContainer.name = "CharacterPlacement"
            let physicalScale = Entity()
            physicalScale.name = "CharacterPhysicalScale"
            placementContainer.addChild(physicalScale)
            physicalScale.addChild(loaded)
            scaleRoot = physicalScale
            let referenceRoot = Entity()
            referenceRoot.name = "CharacterAnchorReference"
            referenceRoot.addChild(placementContainer)
            content.add(referenceRoot)
            anchorReferenceRoot = referenceRoot
            placementRoot = placementContainer
            spatialFrameSubscription?.cancel()
            spatialFrameTiming = SpatialFrameTiming()
            spatialFrameSubscription = content.subscribe(to: SceneEvents.Update.self) { [weak self] event in
                let delta = event.deltaTime
                // Match the existing physics callback's actor bridge without queueing
                // extra work when RealityKit is already updating on the main actor.
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        guard let self, requestedGeneration == self.modelGeneration else { return }
                        self.advanceSpatialFrame(delta: delta)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        guard let self, requestedGeneration == self.modelGeneration else { return }
                        self.advanceSpatialFrame(delta: delta)
                    }
                }
            }
            character = loaded
            faces = facialEntities(in: loaded)
            NSLog("[HsinVision] Facial entities %@", faces.map { $0.name }.joined(separator: ","))
            NSLog("[HsinVision] Facial groups %@", faces.flatMap { $0.components[BlendShapeWeightsComponent.self]?.weightSet.map { $0.weightNames.joined(separator: ",") } ?? [] }.joined(separator: " | "))
            // Top-level "global scene animation" is a container animation, not the skinned target.
            // Match the imported bone clip, as the reference's findWaveAnimation does.
            motionRoot = animationBinding(in: loaded, name: "wave")?.entity
            NSLog("[HsinVision] Model animations %@", animationInventory(in: loaded))
            if let manifestURL = Bundle.main.url(forResource: "manifest", withExtension: "json", subdirectory: motionDirectory),
               let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: [String: Any]] {
                motionDurations = manifest.compactMapValues { $0["duration"] as? Double }
            }
            if let behaviorURL = Bundle.main.url(forResource: "behavior", withExtension: "json", subdirectory: motionDirectory) {
                let resources = try JSONDecoder().decode(SpatialBehaviorResources.self, from: Data(contentsOf: behaviorURL))
                behaviorResources = resources
                for region in resources.touchRegions {
                    let target = Entity()
                    target.name = "HsinTouch_" + region.name
                    target.components.set(CollisionComponent(shapes: [.generateSphere(radius: region.radius)]))
                    target.components.set(InputTargetComponent())
                    target.isEnabled = touchEnabled
                    loaded.addChild(target)
                    touchTargets.append(target)
                }
            }
            for name in motionDurations.keys.sorted() {
                if let clipURL = Bundle.main.url(forResource: name, withExtension: "usdz", subdirectory: motionDirectory) {
                    let clip = try await Entity(contentsOf: clipURL)
                    guard requestedResource == modelResource, requestedGeneration == modelGeneration else { return }
                    NSLog("[HsinVision] %@ animations %@", name, animationInventory(in: clip))
                    motions[name] = animationBinding(in: clip, name: name)?.animation
                }
            }
            NSLog("[HsinVision] Model root %@, motions %@", motionRoot?.name ?? "missing", motions.keys.sorted().joined(separator: ","))
            motionCompletion = content.subscribe(to: AnimationEvents.PlaybackCompleted.self, on: motionRoot) { [weak self] event in
                let completed = event.playbackController
                // Restore after event dispatch; a late event must not interrupt a newer controller.
                Task { @MainActor [weak self] in self?.finishMotion(completed) }
            }
            guard motions["wave"] != nil, playMotion("idle") else {
                status = "骨骼动作未加载，请检查模型与动作资源"
                return
            }
            if let physicsURL = Bundle.main.url(forResource: "physics", withExtension: "json", subdirectory: motionDirectory) {
                let configuration = try JSONDecoder().decode(ClothConfiguration.self, from: Data(contentsOf: physicsURL))
                realtimeCloth = RealityCloth(character: loaded, configuration: configuration)
                physicsStatus = realtimeCloth == nil ? "衣发骨架或配置不匹配，未启用物理" : "实时衣发已就绪"
                let receivePhysics: @Sendable (Float, Bool) -> Void = { [weak self] delta, staticFrame in
                    let apply: @MainActor () -> Void = { [weak self] in
                        guard let self, requestedGeneration == self.modelGeneration else { return }
                        if staticFrame { self.advanceStaticPhysics(delta: Double(delta)) }
                        else { self.advancePhysics(delta: delta) }
                    }
                    // Keep pose writes in the current rendering phase when already on main.
                    if Thread.isMainThread { MainActor.assumeIsolated { apply() } }
                    else { Task { @MainActor in apply() } }
                }
                physicsSubscription = content.subscribe(to: AnimationEvents.SkeletalPoseUpdateComplete.self) { event in
                    receivePhysics(event.deltaTime, false)
                }
                staticPhysicsSubscription = content.subscribe(to: SceneEvents.Update.self) { event in
                    receivePhysics(Float(event.deltaTime), true)
                }
            } else { physicsStatus = "当前资源未包含实时衣发配置" }
            prepareSpatialModelCapability(character: loaded)
            modelReady = true
            // 动作库随当前角色/形态资源解析；挂在这里保证目录与指纹都已就绪。
            loadMotionLibrary()
            updatePresentation()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--motion-debug-check") {
                motionDebugEnabled = true
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? Data(motionPairingCode.utf8).write(to: documents.appendingPathComponent("motion-debug-pairing.txt"), options: .atomic)
            }
            #endif
            behavior.interact(at: uptime)
            updateTouchTargets()
            status = characterName + "已就位；麦克风关闭"
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--touch-voice-check") {
                Task { [weak self] in
                    guard let self else { return }
                    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    bridgeToken = (try? String(contentsOf: documents.appendingPathComponent("TouchVoiceToken.txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
                    touchSpeechEnabled = true
                    language = ProcessInfo.processInfo.arguments.contains("--touch-ja") ? "ja" : "zh"
                    requestPosture(lying: true, preserveGesture: true)
                    for _ in 0..<200 {
                        if posture.phase == .sideLying { break }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    for attempt in 0..<2 {
                        guard let target = touchTargets.first(where: { $0.name == "HsinTouch_body" }) else { return }
                        touch(target)
                        var playing = false
                        for _ in 0..<1800 {
                            playing = playing || player?.isPlaying == true
                            if !busy { break }
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                        let receipt: [String: Any] = ["role": selectedCharacter, "language": language, "attempt": attempt,
                            "played": playing, "phase": posture.phase.rawValue, "listening": isListening, "status": status]
                        if let encoded = try? JSONSerialization.data(withJSONObject: receipt) {
                            try? encoded.write(to: documents.appendingPathComponent("TouchVoiceCheck" + String(attempt) + ".json"), options: .atomic)
                        }
                        try? await Task.sleep(for: .seconds(3.1))
                    }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--speech-probe") {
                let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("SpeechProbe.wav")
                let selectedLanguage = language
                let text = ProcessInfo.processInfo.arguments.contains("--speech-probe-ja") ? "父さん、エイメスはそばにいるよ。" : "父亲，这是外网桥接测试，爱弥斯已经准备好了。"
                speechTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let audio = try Data(contentsOf: file)
                        let timeline = await Task.detached { SpeechMouthTimeline(audio: audio, text: text, language: ProcessInfo.processInfo.arguments.contains("--speech-probe-ja") ? "ja" : selectedLanguage) }.value
                        try Task.checkCancellation()
                        mouthTimeline = timeline
                        mouthSmoother.reset()
                        let next = try AVAudioPlayer(data: audio)
                        next.volume = 0
                        next.delegate = self
                        player = next
                        busy = true
                        guard next.play() else { throw BridgeError.message("测试音频未播放") }
                        NSLog("[HsinVision] Speech probe started duration %.3f cues %@", next.duration, Set(timeline.cues).sorted().joined(separator: ","))
                    } catch { status = "测试音频失败" }
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--physics-probe-toggle") || ProcessInfo.processInfo.arguments.contains("--physics-probe-rest-toggle") {
                physicsProbeTask = Task { [weak self] in
                    if ProcessInfo.processInfo.arguments.contains("--physics-probe-rest-toggle") {
                        while !Task.isCancelled, let self, self.posture.phase != .sideLying {
                            try? await Task.sleep(for: .milliseconds(100))
                        }
                    }
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, requestedGeneration == self.modelGeneration else { return }
                    self.clothPhysics = false
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, requestedGeneration == self.modelGeneration else { return }
                    self.physicsToggleStates.append(self.realtimeCloth?.snapshot ?? [:])
                    self.clothPhysics = true
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, requestedGeneration == self.modelGeneration else { return }
                    self.physicsToggleStates.append(self.realtimeCloth?.snapshot ?? [:])
                }
            }
            startPostureProbe()
            startInteractionProbe()
            #endif
        } catch {
            guard requestedGeneration == modelGeneration, requestedMode == spatialScene.mode else { return }
            status = "模型加载失败：\(error.localizedDescription)"
        }
    }

    private func facialEntities(in entity: Entity) -> [Entity] {
        let current = entity.components[BlendShapeWeightsComponent.self] == nil ? [] : [entity]
        return current + entity.children.flatMap { facialEntities(in: $0) }
    }

    private func animationBinding(in entity: Entity, name: String) -> (entity: Entity, animation: AnimationResource)? {
        if let animation = entity.availableAnimations.first(where: {
            ($0.name ?? "").lowercased().contains("/" + name.lowercased())
        }) { return (entity, animation) }
        for child in entity.children {
            if let binding = animationBinding(in: child, name: name) { return binding }
        }
        return nil
    }

    private func animationInventory(in entity: Entity, path: String = "") -> String {
        let currentPath = path + "/" + entity.name
        let names = entity.availableAnimations.map { $0.name ?? "unnamed" }.joined(separator: ",")
        return ([names.isEmpty ? "" : currentPath + ":" + names] + entity.children.map {
            animationInventory(in: $0, path: currentPath)
        }).filter { !$0.isEmpty }.joined(separator: " | ")
    }

    @discardableResult
    private func playMotion(_ requestedName: String, transitionDuration: TimeInterval = 0) -> Bool {
        let name = requestedName == "idle" && breathing && motions["idle_breathing"] != nil ? "idle_breathing" : requestedName
        guard let root = motionRoot, let animation = motions[name] else {
            status = "动作不可用：\(name)"
            return false
        }
        externalPose = nil
        if name == "side_lying" { realtimeCloth?.beginStaticPose() }
        else { realtimeCloth?.leaveStaticPose() }
        // Separately imported skeleton clips need the direct handoff used by the reference renderer.
        // Stopping the previous controller after starting the new one can restore the bind pose.
        motionPlayback = root.playAnimation(["idle", "idle_breathing", "side_lying"].contains(name) ? animation.repeat() : animation,
                                             transitionDuration: transitionDuration, startsPaused: false)
        activeMotion = name
        NSLog("[HsinVision] Motion playback %@", name)
        return true
    }

    private func configureMotionDebug() {
        if !motionDebugEnabled {
            motionDebugServer.stop(); motionPairingCode = ""; motionDebugStatus = "动作调试已关闭"
            if externalPose != nil { _ = playMotion("idle") }
            return
        }
        motionDebugServer.onState = { [weak self] message in self?.motionDebugStatus = message }
        motionDebugServer.onCommand = { [weak self] command in
            guard let self else { throw MotionDebugError.invalid("角色已关闭") }
            return try self.handleMotionDebug(command)
        }
        do {
            try motionDebugServer.start()
            motionPairingCode = motionDebugServer.pairingCode
        } catch {
            motionDebugStatus = error.localizedDescription; motionDebugEnabled = false
        }
    }

    func previewReferencePose(_ name: String) {
        do {
            guard let directory = resourceDirectory,
                  let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: directory + "/Motions") else {
                throw MotionDebugError.invalid("当前角色缺少参考姿势")
            }
            let command = try JSONDecoder().decode(MotionDebugCommand.self, from: Data(contentsOf: url))
            _ = try handleMotionDebug(command)
        } catch { motionDebugStatus = error.localizedDescription }
    }

    func restoreDebugIdle() {
        _ = try? handleMotionDebug(MotionDebugCommand(type: "reset"))
    }

    /// 外部姿势／片段的统一接管入口：先完整验证再停止旧播放，拒绝时可见姿势保持不变。
    /// Mac 调试发送与内置动作库点播共用这条路径，库内命令同样按当前形态指纹校验。
    @discardableResult
    func applyExternalPoseCommand(_ command: MotionDebugCommand) throws -> [String: Any] {
        guard selectedCharacter == "hsin", let character,
              let hash = realtimeCloth?.sourceSHA256 else {
            throw MotionDebugError.invalid("当前角色不支持心模型姿势调试")
        }
        let candidate: any HeldExternalPose
        if command.type == "clip" {
            candidate = try RuntimeMotionClip(character: character, command: command, expectedHash: hash, uptime: uptime)
        } else {
            candidate = try RuntimeMotionPose(character: character, command: command, expectedHash: hash)
        }
        suspendRenderedPlayback()
        externalPose = candidate; activeMotion = command.type == "clip" ? "debug_clip" : "debug_pose"
        candidate.write(at: uptime); behavior.interact(at: uptime)
        motionDebugStatus = (command.type == "clip" ? "正在播放片段：" : "正在预览：") + candidate.name
        return candidate.snapshot
    }

    /// 内置动作库：Library/index.json 与命令文件由 build_vision_motion_library 烘焙打包。
    func loadMotionLibrary() {
        guard resourceDirectory != nil,
              let url = Bundle.main.url(forResource: "index", withExtension: "json",
                                        subdirectory: motionResourceDirectory + "/Library"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([MotionLibraryEntry].self, from: data) else {
            motionLibrary = []
            return
        }
        motionLibrary = entries
    }

    func playMotionLibraryEntry(_ entry: MotionLibraryEntry) {
        guard let url = Bundle.main.url(forResource: entry.name, withExtension: "json",
                                        subdirectory: motionResourceDirectory + "/Library") else {
            motionDebugStatus = "动作库缺少文件：" + entry.name
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let command = try JSONDecoder().decode(MotionDebugCommand.self, from: data)
            try applyExternalPoseCommand(command)
        } catch {
            motionDebugStatus = "动作库播放失败：" + error.localizedDescription
        }
    }

    /// Stop built-in motion and cloth physics before an external pose or clip takes over;
    /// rejected packets never reach this, so the visible state stays intact.
    private func suspendRenderedPlayback() {
        stopSpatialMovement()
        motionPlayback?.stop(); motionPlayback = nil
        pendingGesture = nil; pendingPosture = nil; posture = PostureState()
        realtimeCloth?.leaveStaticPose(); realtimeCloth?.reset()
    }

    private func handleMotionDebug(_ command: MotionDebugCommand) throws -> [String: Any] {
        if command.type == "status" {
            return ["ready": modelReady, "character": selectedCharacter, "form": selectedForm,
                    "sourceSHA256": realtimeCloth?.sourceSHA256 ?? "",
                    "motions": motions.keys.sorted(), "activeMotion": activeMotion,
                    "externalPose": externalPose?.snapshot ?? [:]]
        }
        guard modelReady, sceneVisible else { throw MotionDebugError.invalid("角色尚未显示或加载完成") }
        switch command.type {
        #if DEBUG
        case "spatial":
            switch command.name {
            case "near": moveSpatially(near: true)
            case "far": moveSpatially(near: false)
            case "demo": runSpatialDemo()
            case "stop": stopSpatialMovement()
            case "reset": resetSpatialMovement()
            case "rest": restInVirtualSpace()
            default: throw MotionDebugError.invalid("未知空间测试动作")
            }
            return ["phase": locomotion.phase.rawValue, "status": spatialStatus]
        #endif
        case "pose", "clip":
            return try applyExternalPoseCommand(command)
        case "motion", "reset":
            let name = command.type == "reset" ? "idle" : command.name ?? ""
            guard motions[name] != nil else { throw MotionDebugError.invalid("动作不存在：" + name) }
            if ["side_lying", "lie_down", "get_up"].contains(name) {
                if externalPose != nil { _ = playMotion("idle") }
                requestPosture(lying: name != "get_up")
                return ["requestedMotion": name, "activeMotion": activeMotion]
            }
            motionPlayback?.stop(); motionPlayback = nil
            pendingGesture = nil; pendingPosture = nil; posture = PostureState()
            guard playMotion(name) else { throw MotionDebugError.invalid("动作播放失败") }
            behavior.interact(at: uptime); motionDebugStatus = "正在播放：" + name
            return ["activeMotion": activeMotion]
        default: throw MotionDebugError.invalid("不支持的调试指令")
        }
    }

    func wave() { gesture("wave", label: "挥手") }

    func gesture(_ name: String, label: String) {
        stopSpatialMovement()
        guard modelReady, motions[name] != nil else { return }
        noteInteraction()
        if posture.phase != .standing {
            pendingGesture = (name, label)
            requestPosture(lying: false, preserveGesture: true)
            return
        }
        if activeMotion == "treadmill_running" && name != activeMotion {
            pendingPosture = nil
            pendingGesture = (name, label)
            if !busy && !isListening { status = "跑步结束后" + label }
            return
        }
        guard activeMotion != name, playMotion(name) else { return }
        if !busy && !isListening { status = label + "中" }
    }

    func requestPosture(lying: Bool, preserveGesture: Bool = false) {
        stopSpatialMovement()
        guard modelReady, canChangePosture else { return }
        if externalPose != nil { _ = playMotion("idle") }
        if !preserveGesture { pendingGesture = nil; behavior.interact(at: uptime) }
        if !isIdle && posture.phase == .standing {
            pendingPosture = lying
            if !busy && !isListening { status = lying ? "当前动作结束后侧躺" : "当前动作结束后保持站立" }
            return
        }
        if let next = posture.request(lying: lying) { _ = playMotion(next) }
        updatePostureStatus()
        #if DEBUG
        writePostureProbeReceipt()
        #endif
    }

    private func finishMotion(_ completed: AnimationPlaybackController) {
        guard completed == motionPlayback, completed.isComplete else { return }
        let finished = activeMotion
        if let next = posture.completed(finished) {
            _ = playMotion(next)
            if next == "idle", let queued = pendingGesture {
                pendingGesture = nil
                gesture(queued.name, label: queued.label)
            } else { updatePostureStatus() }
        } else if posture.phase == .standing, !isIdle {
            _ = playMotion("idle")
            behavior.interact(at: uptime)
            if let destination = pendingPosture {
                pendingPosture = nil
                requestPosture(lying: destination)
            } else if let queued = pendingGesture {
                pendingGesture = nil
                gesture(queued.name, label: queued.label)
            } else if !busy && !isListening { status = "动作完成" }
        }
        NSLog("[HsinVision] Motion completed %@, posture %@, next %@", finished, posture.phase.rawValue, activeMotion)
        #if DEBUG
        writePostureProbeReceipt()
        #endif
    }

    private func updatePostureStatus() {
        guard !busy && !isListening else { return }
        switch posture.phase {
        case .standing: status = "已站立"
        case .lyingDown: status = posture.wantsLying ? "正在躺下" : "躺稳后起身"
        case .sideLying: status = "侧躺休息中"
        case .gettingUp: status = posture.wantsLying ? "站稳后侧躺" : "正在起身"
        }
    }

    private func resetPosture() {
        motionCompletion?.cancel()
        motionCompletion = nil
        motionPlayback = nil
        posture = PostureState()
        activeMotion = "idle"
        pendingGesture = nil
        pendingPosture = nil
        #if DEBUG
        postureProbeTask?.cancel()
        postureProbeTask = nil
        postureProbeHistory = []; lyingInteractionChecks = []
        interactionProbeHistory = []
        #endif
    }

    private struct PostureEnvelope: Decodable {
        struct Bounds: Decodable { let min: [Float]; let max: [Float] }
        let floor: Float
        let bounds: Bounds

    }

    #if DEBUG
    private func writePhysicsInventory(delta: Float) {
        physicsProbeFrames += 1
        guard physicsProbeFrames % 30 == 0, let character else { return }
        var entries: [[String: Any]] = []
        func inspect(_ entity: Entity) {
            if let component = entity.components[SkeletalPosesComponent.self] {
                entries.append(["entity": entity.name, "poses": Array(component.poses).map { ["id": $0.id, "joints": $0.jointNames, "transforms": $0.jointTransforms.count] }])
            }
            if let model = entity as? ModelEntity, !model.jointNames.isEmpty { entries.append(["model": model.name, "joints": model.jointNames]) }
            for child in entity.children { inspect(child) }
        }
        inspect(character)
        let receipt: [String: Any] = ["events": physicsProbeFrames, "delta": delta, "rigs": entries, "isListening": isListening, "physics": realtimeCloth?.snapshot ?? [:], "toggleStates": physicsToggleStates]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
            try? bytes.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("PhysicsProbe.json"), options: .atomic)
        }
    }

    private func writePostureProbeReceipt() {
        guard ProcessInfo.processInfo.arguments.contains("--posture-probe") else { return }
        let state = posture.phase.rawValue + ":" + activeMotion
        if postureProbeHistory.last != state { postureProbeHistory.append(state) }
        let receipt: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "history": postureProbeHistory, "phase": posture.phase.rawValue, "motion": activeMotion,
                                    "wantsLying": posture.wantsLying, "lyingInteractionChecks": lyingInteractionChecks, "time": motionPlayback?.time ?? 0]
        if let encoded = try? JSONSerialization.data(withJSONObject: receipt) {
            try? encoded.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PostureProbe.json"), options: .atomic)
        }
    }

    private func startInteractionProbe() {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("--interaction-probe") else { return }
        setExpression("happy")
        look("look_right")
        if arguments.contains("--interaction-probe-running") {
            gesture("treadmill_running", label: "跑步")
            if let marker = arguments.first(where: { $0.hasPrefix("--interaction-probe-running-phase=") }),
               let fraction = Double(marker.dropFirst("--interaction-probe-running-phase=".count)) {
                postureProbeTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let self, let playback = self.motionPlayback else { return }
                    playback.pause(); playback.time = playback.duration * min(1, max(0, fraction))
                }
            }
        } else if arguments.contains("--interaction-probe-rest") {
            behavior.interact(at: uptime - 600)
            postureProbeTask = Task { [weak self] in
                while !Task.isCancelled, let self, self.posture.phase != .sideLying {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, let self, let target = self.touchTargets.first else { return }
                self.touch(target)
            }
        }
    }

    private func writeInteractionProbeReceipt() {
        guard ProcessInfo.processInfo.arguments.contains("--interaction-probe") else { return }
        let state = posture.phase.rawValue + ":" + activeMotion
        guard interactionProbeHistory.last != state else { return }
        interactionProbeHistory.append(state)
        let weights = faces.flatMap { $0.components[BlendShapeWeightsComponent.self]?.weightSet.map { entry in
            Dictionary(uniqueKeysWithValues: zip(entry.weightNames, entry.weights))
        } ?? [] }
        let receipt: [String: Any] = ["pid": ProcessInfo.processInfo.processIdentifier, "history": interactionProbeHistory,
            "phase": posture.phase.rawValue, "motion": activeMotion, "faceWeights": weights, "isListening": isListening,
            "touchPositions": touchTargets.map { [$0.position.x, $0.position.y, $0.position.z] }]
        if let encoded = try? JSONSerialization.data(withJSONObject: receipt) {
            try? encoded.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("InteractionProbe.json"), options: .atomic)
        }
    }

    private func startPostureProbe() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--motion-smoke-test"), !arguments.contains("--posture-probe") {
            wave()
            let playback = motionPlayback
            postureProbeTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                playback?.pause()
                playback?.time = (motionDurations["wave"] ?? 3) * 0.4
            }
            return
        }
        guard arguments.contains("--posture-probe"), canChangePosture else { return }
        if arguments.contains("--posture-probe-keep-lying") {
            _ = behavior.shouldRest(at: uptime + 601, enabled: true, visible: true, ready: true, busy: false, idle: true, standing: true)
            requestPosture(lying: true, preserveGesture: true)
        } else { requestPosture(lying: true) }
        writePostureProbeReceipt()
        postureProbeTask = Task { [weak self] in
            if let marker = arguments.first(where: { $0.hasPrefix("--posture-probe-phase=") }),
               let phase = Double(marker.dropFirst("--posture-probe-phase=".count)) {
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self else { return }
                self.motionPlayback?.pause()
                self.motionPlayback?.time = (self.motionDurations["lie_down"] ?? 7) * min(0.99, max(0, phase))
                self.writePostureProbeReceipt()
            } else if let command = arguments.first(where: { $0.hasPrefix("--posture-probe-gesture=") }) {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                let name = String(command.dropFirst("--posture-probe-gesture=".count))
                self?.gesture(name, label: name)
            } else if arguments.contains("--posture-probe-keep-lying") {
                while !Task.isCancelled, let self, self.posture.phase != .sideLying {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, let self else { return }
                if let target = self.touchTargets.first { self.touch(target) }
                self.lyingInteractionChecks.append("touch:" + self.posture.phase.rawValue)
                for source in ["chat_panel", "text_input", "microphone_activity", "transcript"] {
                    self.noteInteraction()
                    self.lyingInteractionChecks.append(source + ":" + self.posture.phase.rawValue)
                }
                self.setExpression("happy"); self.look("look_right")
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self.lyingInteractionChecks.append("settled:" + self.posture.phase.rawValue)
                self.writePostureProbeReceipt()
            } else if arguments.contains("--posture-probe-reverse") {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.requestPosture(lying: false)
            } else if arguments.contains("--posture-probe-roundtrip") || arguments.contains(where: { $0.hasPrefix("--posture-probe-getup-phase=") }) {
                while !Task.isCancelled, let self, self.posture.phase != .sideLying {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.requestPosture(lying: false)
                if let marker = arguments.first(where: { $0.hasPrefix("--posture-probe-getup-phase=") }),
                   let phase = Double(marker.dropFirst("--posture-probe-getup-phase=".count)) {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled, let self else { return }
                    self.motionPlayback?.pause()
                    self.motionPlayback?.time = (self.motionDurations["get_up"] ?? 7.7) * min(0.99, max(0, phase))
                    self.writePostureProbeReceipt()
                }
            }
        }
    }
    #endif

    func advanceFace() {
        if isSpatial { publishSpatialMotion() }
        externalPose?.write(at: uptime)
        if let playback = motionPlayback, !isIdle, activeMotion != "side_lying", playback.isComplete {
            finishMotion(playback)
        }
        updateTouchTargets()
        updatePresentation()
        care.tick(uptime: uptime, engaged: busy)
        let monotonic = uptime
        if behavior.shouldRest(at: monotonic, enabled: automaticRest, visible: sceneVisible, ready: modelReady && canChangePosture,
                               busy: busy, idle: isIdle, standing: posture.phase == .standing) {
            // A timer requests the transition once; actual animation completion owns its advancement.
            requestPosture(lying: true, preserveGesture: true)
        }
        behavior.tickLook(at: monotonic, enabled: randomLook && canLook, idle: isIdle && !busy && posture.phase == .standing)
        let now = Date()
        if now >= nextBlink && blinkStart == nil { blinkStart = now }
        var blink: Float = 0
        if let start = blinkStart {
            let elapsed = now.timeIntervalSince(start)
            blink = Float(max(0, 1 - abs(elapsed - 0.12) / 0.12))
            if elapsed > 0.24 { blinkStart = nil; nextBlink = now.addingTimeInterval(.random(in: 2...6)) }
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--face-probe-blink") { blink = 1 }
        if ProcessInfo.processInfo.arguments.contains("--face-probe-neutral") { blink = 0 }
        if ProcessInfo.processInfo.arguments.contains("--face-probe-half-blink") { blink = 0.5 }
        #endif
        let elapsed = now.timeIntervalSince(lastFaceUpdate)
        lastFaceUpdate = now
        var target: [String: Float] = [:]
        if let player, player.isPlaying {
            target = mouthTimeline?.weights(at: player.currentTime) ?? [:]
            if mouthTimeline?.levels.isEmpty != false {
                player.updateMeters()
                target = ["a": Float(max(0, min(0.8, (player.averagePower(forChannel: 0) + 48) / 45)))]
            }
        } else { mouthSmoother.reset() }
        var mouthWeights = mouthSmoother.update(target, elapsed: elapsed)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--speech-probe"), let player, player.isPlaying,
           let dominant = mouthWeights.max(by: { $0.value < $1.value }), dominant.value > 0.01 {
            mouthProbeCounts[dominant.key, default: 0] += 1
        }
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--face-probe-") }),
           SpeechMouthTimeline.vowels.contains(String(argument.dropFirst("--face-probe-".count))) {
            mouthWeights = [String(argument.dropFirst("--face-probe-".count)): 0.8]
            blink = 0
        }
        #endif
        let chosenExpression = care.mood.autoExpression && uptime >= manualExpressionUntil ? care.mood.expression : expression
        var overlay = behaviorResources?.expressions[chosenExpression] ?? (chosenExpression == "content" ? ["smile": 0.65] : [:])
        if monotonic < behavior.touchUntil {
            for (name, value) in behaviorResources?.expressions[behavior.touchPart == "chest" ? "blush" : "happy"] ?? ["smile": 0.5] {
                overlay[name] = max(overlay[name] ?? 0, value)
            }
        }
        for (name, value) in behavior.gaze { overlay[name] = value }
        for name in Set(faceOverlay.keys).union(overlay.keys) {
            faceOverlay[name, default: 0] += ((overlay[name] ?? 0) - (faceOverlay[name] ?? 0)) * Float(1 - exp(-max(0, min(elapsed, 0.1)) * 10))
        }
        for face in faces {
            guard var component = face.components[BlendShapeWeightsComponent.self] else { continue }
            for entry in component.weightSet {
                var updated = entry
                for (index, name) in entry.weightNames.enumerated() {
                    let manual = faceOverlay[name] ?? 0
                    if name == "blink" {
                        updated.weights[index] = max(manual, (chosenExpression == "wink" ? 0 : blink) * (selectedCharacter == "hsin" ? 1 : 1.12))
                    } else if SpeechMouthTimeline.vowels.contains(name), player != nil {
                        updated.weights[index] = mouthWeights[name] ?? 0
                    } else { updated.weights[index] = max(manual, mouthWeights[name] ?? 0) }
                }
                _ = component.weightSet.set(updated)
            }
            face.components.set(component)
        }
        #if DEBUG
        writeInteractionProbeReceipt()
        #endif
    }

    private func updateHistory(_ operation: (inout ConversationHistory) throws -> Void) {
        do { try operation(&history); conversationMessages = history.messages; historyError = "" }
        catch { conversationMessages = history.messages; historyError = "聊天记录读写失败；当前对话仍可继续" }
    }

    private func selectHistory() {
        guard ["hsin", "aemeath"].contains(selectedCharacter),
              ["default", "deepseek", "openclaw", "hermes", "ollama"].contains(chatProvider) else { return }
        updateHistory { try $0.select(character: selectedCharacter, provider: chatProvider) }
    }

    func setSceneVisible(_ visible: Bool) {
        sceneVisible = visible
        if !visible { stopSpatialMovement(); roomTracking.stop() }
        behavior.interact(at: uptime)
        if !visible {
            motionDebugEnabled = false
            if externalPose != nil { _ = playMotion("idle") }
            realtimeCloth?.reset(); stopSpeech()
        }
    }

    func noteInteraction() {
        // Chat, speech and touch renew activity without changing the requested posture.
        // Only explicit posture/full-body gesture commands may leave a resting pose.
        behavior.interact(at: uptime)
    }

    func setExpression(_ name: String) {
        guard availableExpressions.contains(name) else { return }
        noteInteraction()
        expression = name
        manualExpressionUntil = uptime + 45
    }

    func look(_ direction: String) {
        guard canLook else { return }
        noteInteraction()
        behavior.look(direction, at: uptime)
    }

    func touch(_ entity: Entity) {
        guard !placementEditing, touchEnabled, modelReady, entity.name.hasPrefix("HsinTouch_") else { return }
        let part = String(entity.name.dropFirst("HsinTouch_".count))
        guard behavior.touch(part, at: uptime) else { return }
        care.interact("touch", part: part, uptime: uptime)
        // A touch never forces a manually selected full-body pose to exit.
        if posture.phase == .standing && !busy && activeMotion != "treadmill_running" {
            let motion = part == "head" ? "finger_heart" : part == "chest" ? "crossed_arms" : part.contains("hand") ? "peace" : "wave"
            gesture(motion, label: "互动")
        }
        #if DEBUG
        // Motion probes must remain silent and independent of network availability.
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasSuffix("-probe") }) { return }
        #endif
        guard TouchSpeech.eligible(enabled: touchSpeechEnabled, visible: sceneVisible, busy: busy,
                                  listening: isListening, voiceSession: voiceSessionActive, playing: player != nil,
                                  queued: !pendingAudio.isEmpty, now: uptime, last: lastTouchSpeech),
              (useUnifiedGateway || !bridgeToken.isEmpty), let text = TouchSpeech.phrase(role: selectedCharacter, language: language, part: part) else { return }
        lastTouchSpeech = uptime
        speakPhrase(text, touch: true)
    }

    private func updateTouchTargets() {
        guard externalPose == nil && locomotionClip == nil && !locomotion.active else { touchTargets.forEach { $0.isEnabled = false }; return }
        touchTargets.forEach { $0.isEnabled = touchEnabled }
        guard let resources = behaviorResources, let frames = resources.touchFrames[activeMotion], !frames.isEmpty else { return }
        let duration = motionDurations[activeMotion] ?? 0
        let time = max(0, motionPlayback?.time ?? 0)
        let seconds = isIdle || activeMotion == "side_lying" ? (duration > 0 ? time.truncatingRemainder(dividingBy: duration) : 0) : time
        let frame = frames[min(frames.count - 1, Int(seconds * 30))]
        for (target, position) in zip(touchTargets, frame) where position.count == 3 {
            target.position = SIMD3<Float>(position[0], position[1], position[2])
        }
    }

    private func advancePhysics(delta: Float) {
        if let locomotionClip {
            let gaitStarted = uptime
            locomotionClip.write(at: locomotionSamplingTime, poseGain: locomotion.phase == .turning ? locomotion.turnPoseGain : 1, blendElapsed: locomotionBlendTime)
            spatialFrameTiming.recordPhase(.gait, seconds: uptime - gaitStarted)
        }
        guard externalPose == nil else { externalPose?.write(at: uptime); return }
        let physicsStarted = uptime
        realtimeCloth?.update(delta: delta, enabled: clothPhysics && sceneVisible && modelReady, staticPose: activeMotion == "side_lying")
        spatialFrameTiming.recordPhase(.physics, seconds: uptime - physicsStarted)
        reportPhysics(delta: delta)
    }
    private func advanceStaticPhysics(delta: Double) {
        if let externalPose { externalPose.write(at: uptime); return }
        guard activeMotion == "side_lying" else { realtimeCloth?.leaveStaticPose(); return }
        let physicsStarted = uptime
        realtimeCloth?.advanceStaticFrame(delta: delta, enabled: clothPhysics && sceneVisible && modelReady)
        spatialFrameTiming.recordPhase(.physics, seconds: uptime - physicsStarted)
        reportPhysics(delta: Float(delta))
    }
    private func reportPhysics(delta: Float) {
        if uptime - lastPhysicsReport >= 1 {
            physicsStatus = realtimeCloth?.status ?? physicsStatus; lastPhysicsReport = uptime
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--physics-probe") { writePhysicsInventory(delta: delta) }
        #endif
    }

    private func updatePresentation() {
        guard let character, modelReady else { return }
        if isSpatial {
            // Exported USDZ geometry uses metres. Keep source size and the baked
            // support plane; window fit/close-up must never alter spatial height.
            character.scale = SIMD3<Float>(repeating: 1)
            character.position = SIMD3<Float>(0, -modelFloor, 0)
            character.orientation = presentationBaseOrientation
            updatePlacement()
            return
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--face-closeup") { return }
        #endif
        presentation.size = Float(displaySize)
        // Show the full support path during transitions, then restore the chosen close view.
        presentation.mode = placementEditing || posture.phase == .lyingDown || posture.phase == .gettingUp ? "full" :
            (["full", "head_front", "head_left", "head_right"].contains(viewMode) ? viewMode : "full")
        let head = touchTargets.first?.position
        let desired = presentation.pose(head: head)
        let fraction: Float = 0.12
        character.scale += (SIMD3<Float>(repeating: desired.scale) - character.scale) * fraction
        character.position += (desired.position - character.position) * fraction
        character.orientation = simd_slerp(character.orientation, simd_quatf(angle: desired.yaw, axis: SIMD3<Float>(0, 1, 0)) * presentationBaseOrientation, fraction)
        updatePlacement()
    }

    private func updatePlacement() {
        guard modelReady, let placementRoot, let character else { return }
        // Use the common motion envelope, never per-frame garment or pose bounds.
        // Scale about its support height so standing/lying share the same plane.
        let floorY = isSpatial ? Float(0) : character.position.y + presentation.minimum.y * character.scale.y
        if roomTracking.state.anchorID == nil, let previous = anchorMotion {
            // Removing the reference must preserve the last visible world pose.
            anchorMotion = nil
            renderedPlacement = worldPlacement(previous.world)
            publishSpatialMotion(force: true)
        }
        var selected = (renderedPlacement ?? placement).transform(floorY: floorY, spatial: isSpatial)
        if isSpatial, let renderedPlacement {
            // Navigation has already validated world coordinates; UI slider bounds
            // must not clamp a tracked anchor's height or a released world pose.
            selected.position = SIMD3<Float>(Float(renderedPlacement.x), Float(renderedPlacement.y), Float(renderedPlacement.z))
        }
        let world = isSpatial ? anchorMotion?.world : nil
        let reference = isSpatial ? anchorMotion?.reference ?? matrix_identity_float4x4 : matrix_identity_float4x4
        anchorReferenceRoot?.transform = Transform(matrix: reference)
        let desired = world ?? Transform(scale: .one, rotation: selected.rotation, translation: selected.position).matrix
        placementRoot.transform = Transform(matrix: simd_inverse(reference) * desired)
        placementRoot.scale = .one
        scaleRoot?.scale = SIMD3<Float>(repeating: selected.scale)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--immersive-check"), modelReady {
            let snapshot: [String: Any] = ["role": selectedCharacter, "form": selectedForm,
                "mode": spatialScene.mode.rawValue, "phase": spatialScene.phase.rawValue,
                "posture": posture.phase.rawValue, "worldPosition": [placementRoot.position(relativeTo: nil).x, placementRoot.position(relativeTo: nil).y, placementRoot.position(relativeTo: nil).z],
                "frameTiming": spatialFrameTiming.snapshot,
                "worldScale": scaleRoot?.scale.x ?? 0, "visualScale": character.scale.x,
                "visualY": character.position.y, "sourceFloor": modelFloor, "listening": isListening,
                "parentAttached": character.parent === scaleRoot && scaleRoot?.parent === placementRoot, "modelGeneration": modelGeneration,
                "panelLayout": ["x": spatialPanelLayout.x, "y": spatialPanelLayout.y,
                    "z": spatialPanelLayout.z, "scale": spatialPanelLayout.scale],
                "locomotion": ["phase": locomotion.phase.rawValue, "gait": gait.phase.rawValue, "reason": locomotion.reason, "generation": locomotion.generation,
                    "travelled": locomotion.travelled, "yaw": locomotion.yaw, "turnSegment": locomotion.turnSegment, "turnGain": locomotion.turnPoseGain, "clip": locomotionClip?.snapshot ?? [:]],
                "roomReconstruction": ["phase": roomTracking.reconstruction.phase.rawValue,
                    "simulated": roomTracking.reconstruction.simulated, "meshCount": roomTracking.reconstruction.meshes.count,
                    "canNavigate": roomTracking.reconstruction.canNavigate, "mapRevision": roomTracking.reconstruction.mapRevision],
                "roomTracking": ["phase": roomTracking.state.phase.rawValue, "simulated": roomTracking.state.simulated,
                    "surfaces": roomTracking.state.surfaces.count, "anchored": roomTracking.state.anchorID != nil],
                "fullEnvironment": fullEnvironment,
                "physics": realtimeCloth?.snapshot ?? [:]]
            if let bytes = try? JSONSerialization.data(withJSONObject: snapshot) {
                try? bytes.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("SpatialProbe.json"), options: .atomic)
            }
        }
        #endif
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--placement-check"), modelReady {
            let support = placementRoot.position(relativeTo: nil) + placementRoot.orientation(relativeTo: nil).act(SIMD3<Float>(0, floorY, 0) * SIMD3<Float>(repeating: scaleRoot?.scale.x ?? 1))
            let receipt: [String: Any] = ["role": selectedCharacter, "phase": posture.phase.rawValue,
                "scale": scaleRoot?.scale.x ?? 0, "support": [support.x, support.y, support.z], "floorY": floorY,
                "yaw": placement.yaw, "editing": placementEditing, "listening": isListening,
                "parentAttached": character.parent === scaleRoot && scaleRoot?.parent === placementRoot, "motion": activeMotion]
            if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
                try? bytes.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("PlacementCheck.json"), options: .atomic)
            }
        }
        #endif
    }

    func checkConnections() {
        if useUnifiedGateway {
            guard !checkingConnections else { return }
            checkingConnections = true
            connectionDiagnostics = "正在检查统一新网关…"
            diagnosticTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { checkingConnections = false; diagnosticTask = nil }
                let started = uptime
                do {
                    let (session, builder) = try self.makeUnifiedSession()
                    defer { session.invalidateAndCancel() }
                    guard builder.bearerToken?.isEmpty == false else {
                        throw UnifiedGatewayError.unauthorized("尚未配对统一新网关")
                    }
                    guard let req = builder.capabilitiesRequest() else {
                        throw UnifiedGatewayError.invalidEndpoint
                    }
                    let (data, resp) = try await session.data(for: req)
                    guard let http = resp as? HTTPURLResponse else { throw UnifiedGatewayError.invalidResponse }
                    if http.statusCode == 401 {
                        throw UnifiedGatewayError.unauthorized("未授权或设备已被撤销，请重新配对")
                    }
                    guard http.statusCode == 200,
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let chars = obj["characters"] as? [[String: Any]] else {
                        throw UnifiedGatewayError.httpStatus(http.statusCode, "check_failed", "检查失败（HTTP \(http.statusCode)）")
                    }
                    let lines = chars.compactMap { entry -> String? in
                        guard let id = entry["id"] as? String else { return nil }
                        let label = id == "aemeath" ? "爱弥斯" : (id == "hsin" ? "心" : id)
                        let chat = (entry["chat_ready"] as? Bool ?? false) ? "对话就绪" : "对话未就绪"
                        let tts = (entry["tts_ready"] as? Bool ?? false) ? "语音就绪" : "语音未就绪"
                        return "\(label)：\(chat) · \(tts)"
                    }
                    let elapsed = String(format: "%.2f", uptime - started)
                    let msg = "统一新网关：已连接（\(elapsed) 秒）\n" + lines.joined(separator: "\n")
                    self.connectionDiagnostics = msg
                    self.unifiedGatewayStatus = msg
                } catch {
                    let msg = "统一新网关：\(error.localizedDescription)"
                    self.connectionDiagnostics = msg
                    self.unifiedGatewayStatus = msg
                }
            }
            return
        }
        guard !checkingConnections else { return }
        checkingConnections = true
        connectionDiagnostics = "正在检查连接"
        let pcAddress = bridgeURL, macAddress = gatewayURL, pcToken = bridgeToken, macToken = gatewayToken, role = selectedCharacter
        diagnosticTask = Task { [weak self] in
            guard let self else { return }
            defer { checkingConnections = false; diagnosticTask = nil }
            var lines: [String] = []
            for (label, address, token, service) in [("PC 语音", pcAddress, pcToken, "hsin-pc-voice"), ("Mac 对话", macAddress, macToken, "hsin-vision-gateway")] {
                let started = uptime
                do {
                    guard !token.isEmpty else { throw BridgeError.message("缺少访问令牌") }
                    let base = try endpoint(address, allowLocal: service == "hsin-vision-gateway")
                    var probe = try request(base, path: "health", token: token); probe.timeoutInterval = 8
                    let bytes = try await perform(probe)
                    guard let health = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], health["service"] as? String == service, health["protocol"] as? Int == 1 else { throw BridgeError.message("服务身份或协议不匹配") }
                    if service == "hsin-pc-voice" {
                        guard let voices = health["voices"] as? [String: Any], voices[role] != nil else { throw BridgeError.message("当前角色音色缺失") }
                    }
                    lines.append(String(format: "%@：已连接（%.2f 秒）", label, uptime - started))
                } catch {
                    if let known = error as? BridgeError { lines.append(label + "：" + known.localizedDescription) }
                    else { lines.append(label + "：连接失败或超时") }
                }
            }
            guard pcAddress == bridgeURL, macAddress == gatewayURL, pcToken == bridgeToken, macToken == gatewayToken, role == selectedCharacter else { connectionDiagnostics = "配置已改变，请重新检查"; return }
            connectionDiagnostics = lines.joined(separator: "\n") + "\n连接检查不代表推理或播放已验收"
        }
    }

    private enum BridgeError: LocalizedError {
        case message(String)
        var errorDescription: String? { if case let .message(text) = self { return text }; return nil }
    }
    private struct Health: Decodable {
        struct Voice: Decodable { let fingerprint: String }
        let service: String
        let `protocol`: Int
        let voices: [String: Voice]
    }

    private func endpoint(_ address: String? = nil, allowLocal: Bool = false) throws -> URL {
        let selected = address ?? bridgeURL
        let components = URLComponents(string: selected)
        let octets = components?.host?.split(separator: ".").compactMap { Int($0) } ?? []
        let local = components?.host == "localhost" || (octets.count == 4 && octets.allSatisfy { 0...255 ~= $0 } &&
            (octets[0] == 127 || octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) ||
             (octets[0] == 172 && 16...31 ~= octets[1])))
        guard let components, components.scheme == "https" || (allowLocal && local && components.scheme == "http"),
              components.host != nil, components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/", let url = components.url else {
            throw BridgeError.message("请填写 HTTPS 域名，不含路径或凭据")
        }
        return url
    }

    private func request(_ base: URL, path: String, token: String, payload: [String: Any]? = nil) throws -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.timeoutInterval = 180
        request.setValue("HsinVision/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let payload {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw BridgeError.message("桥接请求失败（HTTP \(code)）")
        }
        guard bytes.count <= 24 * 1024 * 1024 else { throw BridgeError.message("音频响应过大") }
        return bytes
    }

    func speakTest() {
        noteInteraction()
        stopSpeech()
        let text = selectedCharacter == "hsin"
            ? (language == "zh" ? "御者，心正在空间里陪伴你。" : "御者、心はそばにいるよ。")
            : (language == "zh" ? "父亲，爱弥斯正在空间里陪伴你。" : "父さん、エイメスはそばにいるよ。")
        speakPhrase(text, touch: false)
    }

    private func speakPhrase(_ text: String, touch: Bool) {
        let turn = generation
        let selectedLanguage = language
        let role = selectedCharacter
        if useUnifiedGateway {
            touchSpeechActive = touch
            turnFinished = true
            busy = true
            status = "正在合成"
            speechTask = Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let (session, builder) = try self.makeUnifiedSession()
                    defer { session.invalidateAndCancel() }
                    guard builder.bearerToken?.isEmpty == false else {
                        throw UnifiedGatewayError.unauthorized("请先配对统一新网关")
                    }
                    guard let req = builder.ttsRequest(text: text, characterId: role, language: selectedLanguage, purpose: touch ? "touch" : "chat") else {
                        throw UnifiedGatewayError.invalidEndpoint
                    }
                    let (audio, resp) = try await session.data(for: req)
                    guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        throw BridgeError.message("统一网关语音合成失败（HTTP \(code)）")
                    }
                    try Task.checkCancellation()
                    guard turn == self.generation else { return }
                    let timeline = await Task.detached(priority: .userInitiated) {
                        SpeechMouthTimeline(audio: audio, text: text, language: selectedLanguage)
                    }.value
                    try Task.checkCancellation()
                    guard turn == self.generation else { return }
                    let next = try AVAudioPlayer(data: audio)
                    next.isMeteringEnabled = true
                    next.delegate = self
                    guard next.play() else { throw BridgeError.message("音频播放失败") }
                    self.player = next
                    self.mouthTimeline = timeline
                    self.mouthSmoother.reset()
                    self.caption = text
                    self.status = "正在播放"
                } catch {
                    guard turn == self.generation else { return }
                    self.stopSpeech()
                    self.status = error.localizedDescription
                }
            }
            return
        }
        let token = bridgeToken
        guard !token.isEmpty else { status = "请填写桥接访问令牌"; return }
        touchSpeechActive = touch
        turnFinished = true
        busy = true
        status = "正在合成"
        speechTask = Task { [weak self] in
            guard let self else { return }
            do {
                let base = try endpoint()
                let health = try JSONDecoder().decode(Health.self, from: await perform(request(base, path: "health", token: token)))
                guard health.service == "hsin-pc-voice", health.protocol == 1,
                      let voice = health.voices[role] else { throw BridgeError.message("桥接音色或协议不匹配") }
                try Task.checkCancellation()
                guard turn == generation else { return }
                let cacheURL = touch ? try TouchSpeech.cacheURL(key: TouchSpeech.cacheKey(endpoint: base.absoluteString,
                    role: role, language: selectedLanguage, fingerprint: voice.fingerprint, text: text)) : nil
                let cachedAudio = cacheURL.flatMap { try? Data(contentsOf: $0) }
                let audio: Data
                if let cachedAudio, (try? AVAudioPlayer(data: cachedAudio)) != nil {
                    audio = cachedAudio
                    #if DEBUG
                    if ProcessInfo.processInfo.arguments.contains("--touch-voice-check") { NSLog("[HsinVision] Touch voice cache hit %@ %@", role, selectedLanguage) }
                    #endif
                } else {
                    let requestID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                    activeRequest = requestID
                    audio = try await perform(request(base, path: "v1/tts", token: token, payload: [
                        "request_id": requestID, "voice_id": role, "voice_fingerprint": voice.fingerprint,
                        "text": text, "language": selectedLanguage, "speed": 1.0]))
                    try Task.checkCancellation()
                    guard turn == generation else { return }
                    // Cache only decodable fixed responses, never private chat audio.
                    _ = try AVAudioPlayer(data: audio)
                    if let cacheURL { try? audio.write(to: cacheURL, options: .atomic) }
                }
                activeRequest = nil
                let timeline = await Task.detached(priority: .userInitiated) {
                    SpeechMouthTimeline(audio: audio, text: text, language: selectedLanguage)
                }.value
                try Task.checkCancellation()
                guard turn == generation else { return }
                let next = try AVAudioPlayer(data: audio)
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--touch-voice-check") { next.volume = 0 }
                #endif
                next.isMeteringEnabled = true
                next.delegate = self
                guard next.play() else { throw BridgeError.message("音频未能播放") }
                player = next
                mouthTimeline = timeline
                mouthSmoother.reset()
                caption = text
                status = "正在播放"
            } catch {
                guard turn == generation else { return }
                busy = false
                touchSpeechActive = false
                activeRequest = nil
                status = error.localizedDescription
            }
        }
    }


    func saveGatewayConnection() {
        do {
            _ = try endpoint(gatewayURL, allowLocal: true)
            try storeCredential(gatewayToken, for: gatewayURL)
            UserDefaults.standard.set(gatewayURL, forKey: "gatewayURL")
            status = "Mac 网关连接已保存"
        } catch { status = error.localizedDescription }
    }

    private var unifiedKeychainAccount: String {
        "unified://\(unifiedGatewayHost.trimmingCharacters(in: .whitespaces)):\(unifiedGatewayPort.trimmingCharacters(in: .whitespaces))"
    }

    private func makeUnifiedSession() throws -> (URLSession, UnifiedGatewayRequestBuilder) {
        guard let port = Int(unifiedGatewayPort.trimmingCharacters(in: .whitespaces)),
              let url = UnifiedGatewayPairing(
                  host: unifiedGatewayHost,
                  port: port,
                  certSHA256: unifiedGatewayCertPin,
                  deviceId: "",
                  deviceName: "Hsin Spatial"
              ).baseURL else {
            throw UnifiedGatewayError.invalidEndpoint
        }
        guard UnifiedGatewayPairing.isValidFingerprint(unifiedGatewayCertPin) else {
            throw UnifiedGatewayError.invalidFingerprint
        }
        let delegate = GatewayPinningDelegate(expectedSHA256: unifiedGatewayCertPin)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        let token = credential(for: unifiedKeychainAccount)
        return (session, UnifiedGatewayRequestBuilder(baseURL: url, bearerToken: token))
    }

    func applyPairingURI(_ raw: String, autoPair: Bool = true) {
        guard let parsed = UnifiedGatewayPairingURI.parse(raw) else {
            unifiedGatewayStatus = "配对链接无效（需要 aemeath://pair?host=...&port=...&pin=...&code=...）"
            return
        }
        unifiedGatewayHost = parsed.host
        unifiedGatewayPort = String(parsed.port)
        unifiedGatewayCertPin = parsed.certSHA256
        unifiedGatewayPairCode = parsed.code
        unifiedGatewayStatus = "已解析配对信息：\(parsed.host):\(parsed.port)"
        if autoPair {
            pairUnifiedGateway()
        }
    }

    func pasteAndPairUnifiedGateway() {
        #if os(visionOS) || os(iOS)
        guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else {
            unifiedGatewayStatus = "剪贴板为空，请先在 Mac 复制 aemeath://pair?... 链接"
            return
        }
        applyPairingURI(text, autoPair: true)
        #else
        unifiedGatewayStatus = "当前平台不支持剪贴板配对"
        #endif
    }

    func pairUnifiedGateway() {
        let code = unifiedGatewayPairCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { unifiedGatewayStatus = "请输入 Mac 生成的 8 位配对码"; return }
        unifiedGatewayStatus = "正在配对…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (session, builder) = try self.makeUnifiedSession()
                defer { session.invalidateAndCancel() }
                guard let req = builder.pairRequest(code: code, deviceName: "Hsin Spatial (AVP)") else {
                    throw UnifiedGatewayError.invalidEndpoint
                }
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw UnifiedGatewayError.invalidResponse }
                guard http.statusCode == 200,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let token = obj["token"] as? String, !token.isEmpty else {
                    throw UnifiedGatewayError.httpStatus(http.statusCode, "pair_failed", "配对失败（HTTP \(http.statusCode)）")
                }
                try self.storeCredential(token, for: self.unifiedKeychainAccount)
                UserDefaults.standard.set(self.unifiedGatewayHost, forKey: "unifiedGatewayHost")
                UserDefaults.standard.set(self.unifiedGatewayPort, forKey: "unifiedGatewayPort")
                UserDefaults.standard.set(self.unifiedGatewayCertPin.lowercased(), forKey: "unifiedGatewayCertPin")
                self.unifiedGatewayPairCode = ""
                self.useUnifiedGateway = true
                self.unifiedGatewayStatus = "配对成功，令牌已存入 Keychain"
            } catch {
                self.unifiedGatewayStatus = "配对失败：\(error.localizedDescription)"
            }
        }
    }

    func checkUnifiedGatewayCapabilities() {
        unifiedGatewayStatus = "正在检查统一网关…"
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (session, builder) = try self.makeUnifiedSession()
                defer { session.invalidateAndCancel() }
                guard let req = builder.capabilitiesRequest() else { throw UnifiedGatewayError.invalidEndpoint }
                let (data, resp) = try await session.data(for: req)
                guard let http = resp as? HTTPURLResponse else { throw UnifiedGatewayError.invalidResponse }
                if http.statusCode == 401 {
                    self.unifiedGatewayStatus = "未授权或设备已撤销，请重新配对"
                    return
                }
                guard http.statusCode == 200,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let chars = obj["characters"] as? [[String: Any]] else {
                    self.unifiedGatewayStatus = "检查失败（HTTP \(http.statusCode)）"
                    return
                }
                let summary = chars.compactMap { entry -> String? in
                    guard let id = entry["id"] as? String else { return nil }
                    let ready = (entry["chat_ready"] as? Bool ?? false) ? "就绪" : "未就绪"
                    return "\(id):\(ready)"
                }.joined(separator: " / ")
                self.unifiedGatewayStatus = "已连接 · \(summary)"
            } catch {
                self.unifiedGatewayStatus = "连接失败：\(error.localizedDescription)"
            }
        }
    }

    private func beginUnifiedConversation(_ fields: [String: Any]) {
        guard !busy else { return }
        busy = true
        turnFinished = false
        caption = ""
        fullReply = ""
        transcript = fields["text"] as? String ?? ""
        let turn = generation
        let character = selectedCharacter
        let lang = language
        let identity = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        gatewayTurn = identity
        status = fields["type"] as? String == "user_audio" ? "正在识别" : "正在回复"
        speechTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (session, builder) = try self.makeUnifiedSession()
                defer { session.invalidateAndCancel() }
                guard builder.bearerToken?.isEmpty == false else {
                    throw UnifiedGatewayError.unauthorized("请先配对统一新网关")
                }
                var promptText = self.transcript
                if fields["type"] as? String == "user_audio",
                   let encoded = fields["audio_base64"] as? String,
                   let wavData = Data(base64Encoded: encoded) {
                    let sttProviderId = self.sttProvider == "remote" ? "pc_bridge" : self.sttProvider
                    guard let sttReq = builder.transcribeRequest(wavData: wavData, provider: sttProviderId, language: lang, characterId: character) else {
                        throw UnifiedGatewayError.invalidEndpoint
                    }
                    let (sttData, sttResp) = try await session.data(for: sttReq)
                    guard let sttHttp = sttResp as? HTTPURLResponse, sttHttp.statusCode == 200,
                          let sttObj = try? JSONSerialization.jsonObject(with: sttData) as? [String: Any],
                          let recognized = sttObj["text"] as? String, !recognized.isEmpty else {
                        throw BridgeError.message("统一网关语音识别失败")
                    }
                    promptText = recognized
                    self.transcript = recognized
                    self.status = "正在回复"
                }
                guard turn == self.generation else { return }
                self.updateHistory { try $0.user(promptText, turn: identity) }
                let spatialPayload: [String: Any]?
                if self.allowAISpatialControl,
                   let ctx = self.spatialAIGate.context(targets: Set(self.spatialTargets.keys), actions: self.spatialAIActions),
                   let obj = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(ctx)) as? [String: Any] {
                    spatialPayload = obj
                } else {
                    spatialPayload = nil
                }
                guard let req = builder.chatStreamRequest(
                    text: promptText,
                    characterId: character,
                    language: lang,
                    turnId: identity,
                    sessionId: self.unifiedSessionIdByCharacter[character],
                    wantAudio: true,
                    spatialControl: spatialPayload
                ) else { throw UnifiedGatewayError.invalidEndpoint }
                let (bytes, resp) = try await session.bytes(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    throw UnifiedGatewayError.httpStatus(code, "stream_failed", "统一网关请求失败（HTTP \(code)）")
                }
                self.gatewaySpatialProtocol = 1
                var parser = UnifiedGatewaySSEParser()
                var utf8Buffer = Data()
                for try await byte in bytes {
                    guard turn == self.generation, !Task.isCancelled else { return }
                    utf8Buffer.append(byte)
                    if byte == 0x0A {
                        let line = String(decoding: utf8Buffer, as: UTF8.self)
                        utf8Buffer.removeAll(keepingCapacity: true)
                        for ev in parser.feed(line) {
                            await self.applyUnifiedEvent(ev, turn: turn)
                        }
                    }
                }
            } catch {
                guard turn == self.generation else { return }
                self.stopSpeech()
                self.status = "统一网关失败：\(error.localizedDescription)"
            }
        }
    }

    private func applyUnifiedEvent(_ ev: UnifiedGatewaySSEEvent, turn: Int) async {
        guard turn == generation else { return }
        switch ev {
        case .delta(_, _, let text):
            fullReply += text
            if let turnId = gatewayTurn { updateHistory { try $0.reply(fullReply, turn: turnId, complete: false) } }
        case .segment(_, let index, let text, let audioB64, _, let audioError):
            if let audioB64, let audio = Data(base64Encoded: audioB64), !audio.isEmpty {
                let lang = self.language
                let timeline = await Task.detached(priority: .userInitiated) {
                    SpeechMouthTimeline(audio: audio, text: text, language: lang)
                }.value
                guard turn == generation else { return }
                pendingAudio.append(AudioClip(audio: audio, text: text, index: index, mouth: timeline))
                playNextSentence()
            } else {
                caption = text
                if let audioError { status = audioError }
            }
        case .spatialIntent(_, let rawJSON):
            if let data = rawJSON.data(using: .utf8),
               let intent = try? JSONDecoder().decode(SpatialIntent.self, from: data) {
                receiveSpatialAI(intent)
            }
        case .spatialIntentError(_, let err):
            spatialAIStatus = err
        case .done(_, let cid, let sessionId, let reply):
            if let cid { unifiedSessionIdByCharacter[cid] = sessionId }
            turnFinished = true
            fullReply = reply
            if let turnId = gatewayTurn { updateHistory { try $0.reply(fullReply, turn: turnId, complete: true) } }
            if player == nil && pendingAudio.isEmpty { busy = false; status = "回复完成"; resumeVoiceWhenReady() }
        case .error(_, let code, let message):
            if code != "cancelled" {
                revokeSpatialAI(reason: "对话后端出错，AI 动作已取消", halt: true)
                stopSpeech()
                status = message
            }
        }
    }

    private struct GatewayEvent: Decodable {
        let type: String
        let service: String?
        let `protocol`: Int?
        let turn_id: String?
        let index: Int?
        let text: String?
        let reply: String?
        let audio_base64: String?
        let audio_error: String?
        let error: String?
        let recognition_seconds: Double?
        let spatial_protocol: Int?
        let intent: OptionalSpatialIntent?
        #if DEBUG
        let command_id: String?
        let sequence: Int?
        #endif
    }

    private func connectGateway() async throws {
        try await gatewayInterrupt?.value
        gatewayInterrupt = nil
        if gatewaySocket != nil { return }
        guard !gatewayToken.isEmpty else { throw BridgeError.message("请配置 Mac 对话网关与令牌") }
        let base = try endpoint(gatewayURL, allowLocal: true)
        var components = URLComponents(url: base.appendingPathComponent("ws"), resolvingAgainstBaseURL: false)!
        components.scheme = base.scheme == "https" ? "wss" : "ws"
        var connection = URLRequest(url: components.url!)
        connection.timeoutInterval = 10
        connection.setValue("Bearer \(gatewayToken)", forHTTPHeaderField: "Authorization")
        connection.setValue("HsinVision/1.0", forHTTPHeaderField: "User-Agent")
        let socket = URLSession.shared.webSocketTask(with: connection)
        socket.maximumMessageSize = 24 * 1024 * 1024
        socket.resume()
        do {
            let welcome = try await decodeEvent(socket.receive())
            guard welcome.type == "welcome", welcome.service == "hsin-vision-gateway", welcome.protocol == 1 else {
                throw BridgeError.message("Mac 网关协议不匹配")
            }
            try Task.checkCancellation()
            gatewaySocket = socket
            gatewaySpatialProtocol = welcome.spatial_protocol
            lastSpatialHeartbeat = uptime
            gatewayReader = Task { [weak self] in
                guard let self else { return }
                do {
                    while !Task.isCancelled {
                        let event = try await decodeEvent(socket.receive())
                        guard gatewaySocket === socket else { return }
                        await applyGatewayEvent(event)
                    }
                } catch {
                    guard gatewaySocket === socket else { return }
                    stopSpeech(disconnect: true)
                    status = "Mac 网关连接中断，请重新连接"
                }
            }
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            throw error
        }
    }

    private func decodeEvent(_ message: URLSessionWebSocketTask.Message) throws -> GatewayEvent {
        let bytes: Data
        switch message {
        case .data(let content): bytes = content
        case .string(let text): bytes = Data(text.utf8)
        @unknown default: throw BridgeError.message("网关事件无效")
        }
        return try JSONDecoder().decode(GatewayEvent.self, from: bytes)
    }

    func sendText() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !text.isEmpty, text.count <= 4000 else { return }
        if isListening { recorder.cancel(); isListening = false }
        inputText = ""
        noteInteraction()
        beginConversation(["type": "user_text", "text": text])
    }

    private func beginConversation(_ fields: [String: Any]) {
        if useUnifiedGateway {
            beginUnifiedConversation(fields)
            return
        }
        guard !busy else { return }
        busy = true
        turnFinished = false
        caption = ""
        fullReply = ""
        transcript = fields["text"] as? String ?? ""
        let turn = generation
        status = fields["type"] as? String == "user_audio" ? "正在识别" : "正在回复"
        speechTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await connectGateway()
                // Deliver already observed action results before the next Agent
                // prompt, so it cannot answer from an older execution status.
                await spatialReceiptTask?.value
                guard turn == generation, let socket = gatewaySocket else { return }
                let identity = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
                gatewayTurn = identity
                updateHistory { try $0.user(self.transcript, turn: identity) }
                var payload = fields.merging(["turn_id": identity, "character_id": selectedCharacter,
                    "language": language, "stt_provider": sttProvider]) { _, value in value }
                if chatProvider != "default" { payload["chat_provider"] = chatProvider }
                if allowAISpatialControl {
                    if gatewaySpatialProtocol == 1, let context = spatialAIGate.context(targets: Set(spatialTargets.keys), actions: spatialAIActions) {
                        payload["spatial_control"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(context))
                        lastSpatialHeartbeat = uptime
                    } else {
                        allowAISpatialControl = false
                        spatialAIStatus = "当前网关需更新，普通聊天仍可使用"
                    }
                }
                let bytes = try JSONSerialization.data(withJSONObject: payload)
                try await socket.send(.string(String(decoding: bytes, as: UTF8.self)))
                #if DEBUG
                if spatialAILiveDiagnostic {
                    spatialAILiveTurnSubmitted = true
                    spatialAILiveContextSubmitted = payload["spatial_control"] != nil
                }
                #endif
                armTurnWatchdog(seconds: fields["type"] as? String == "user_audio" ? 105 : 260)
            } catch {
                guard turn == generation else { return }
                stopSpeech()
                status = "无法连接 Mac 网关，请检查地址与令牌"
            }
        }
    }

    private var rewardsRealConversation: Bool {
        #if DEBUG
        return !spatialAITransportFixture
        #else
        return true
        #endif
    }
    private func applyGatewayEvent(_ event: GatewayEvent) async {
        if event.type == "spatial_heartbeat" {
            if gatewaySpatialProtocol == 1 && event.spatial_protocol == 1 { lastSpatialHeartbeat = uptime }
            return
        }
        if event.type == "spatial_result_ack" {
            #if DEBUG
            if spatialAILiveDiagnostic, let identity = event.command_id, let sequence = event.sequence,
               spatialAIResults.contains(where: { $0.commandID == identity && $0.sequence == sequence }) {
                spatialAILiveAcknowledgements[identity] = max(sequence, spatialAILiveAcknowledgements[identity] ?? 0)
            }
            #endif
            return
        }
        guard event.turn_id == gatewayTurn, gatewayTurn != nil else { return }
        switch event.type {
        case "spatial_intent":
            lastSpatialHeartbeat = uptime
            if let intent = event.intent?.value { receiveSpatialAI(intent) }
            else { spatialAIStatus = "空间指令格式无效，未执行" }
        case "spatial_intent_error": spatialAIStatus = event.error ?? "空间指令已拒绝"
        case "transcript":
            if let started = recognitionStarted {
                let total = max(0, uptime - started)
                recognitionTiming = String(format: "提交到转写 %.2f 秒", total)
                if let server = event.recognition_seconds { recognitionTiming += String(format: " · 网关识别 %.2f 秒", server) }
                NSLog("[HsinVision] STT completion %.3f seconds, provider %@", total, sttProvider)
                recognitionStarted = nil
            }
            transcript = event.text ?? ""
            if let turn = gatewayTurn { updateHistory { try $0.user(transcript, turn: turn) } }
            noteInteraction()
            status = "正在回复"
            armTurnWatchdog(seconds: 260)
        case "reply_delta":
            fullReply += event.text ?? ""
            if let turn = gatewayTurn { updateHistory { try $0.reply(fullReply, turn: turn, complete: false) } }
        case "sentence_audio":
            #if DEBUG
            if spatialAILiveDiagnostic {
                if let encoded = event.audio_base64, let audio = Data(base64Encoded: encoded), !audio.isEmpty {
                    spatialAILiveAudioChunks += 1
                }
                acknowledgePlayback(event.index ?? -1, discarded: true)
                break
            }
            #endif
            if let encoded = event.audio_base64, let audio = Data(base64Encoded: encoded), !audio.isEmpty {
                let text = event.text ?? ""
                let language = self.language
                let timeline = await Task.detached(priority: .userInitiated) {
                    SpeechMouthTimeline(audio: audio, text: text, language: language)
                }.value
                guard event.turn_id == gatewayTurn, gatewayTurn != nil else { return }
                pendingAudio.append(AudioClip(audio: audio, text: text, index: event.index ?? -1, mouth: timeline))
                playNextSentence()
            } else {
                caption = event.text ?? ""
                status = event.audio_error ?? "本句音频无效"
            }
        case "speech_reset":
            pendingAudio.removeAll()
            player?.stop()
            player = nil
            mouthTimeline = nil
            mouthSmoother.reset()
            fullReply = event.reply ?? ""
            caption = fullReply
            if let turn = gatewayTurn { updateHistory { try $0.reply(fullReply, turn: turn, complete: false) } }
        case "turn_done":
            turnWatchdog?.cancel()
            turnWatchdog = nil
            turnFinished = true
            if rewardsRealConversation, let turn = gatewayTurn { care.interact("chat", turn: turn, uptime: uptime) }
            fullReply = event.reply ?? fullReply
            if let turn = gatewayTurn { updateHistory { try $0.reply(fullReply, turn: turn, complete: true) } }
            if player == nil && pendingAudio.isEmpty { busy = false; status = "回复完成"; resumeVoiceWhenReady() }
        case "turn_error":
            #if DEBUG
            if spatialAILiveDiagnostic { spatialAILiveTurnError = true }
            #endif
            revokeSpatialAI(reason: "对话后端出错，AI 动作已取消", halt: true)
            let message = event.error ?? "对话失败"
            stopSpeech()
            status = message
        default: break
        }
    }

    private func acknowledgePlayback(_ index: Int, discarded: Bool = false) {
        if let socket = gatewaySocket, let identity = gatewayTurn,
           let acknowledgement = try? JSONSerialization.data(withJSONObject: [
                "type": discarded ? "audio_discarded" : "playback_started", "turn_id": identity, "index": index]) {
            Task { try? await socket.send(.string(String(decoding: acknowledgement, as: UTF8.self))) }
        }
    }

    private func armTurnWatchdog(seconds: Double) {
        turnWatchdog?.cancel()
        let identity = gatewayTurn
        let recognition = status == "正在识别"
        turnWatchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, gatewayTurn == identity, !turnFinished else { return }
            stopSpeech()
            status = recognition ? "识别超时，请检查语音服务或切换识别方式" : "回复超时，请检查聊天后端"
        }
    }

    private func playNextSentence() {
        guard player == nil, !pendingAudio.isEmpty else { return }
        let clip = pendingAudio.removeFirst()
        do {
            let next = try AVAudioPlayer(data: clip.audio)
            next.isMeteringEnabled = true
            next.delegate = self
            guard next.play() else { throw BridgeError.message("音频播放失败") }
            player = next
            mouthTimeline = clip.mouth
            mouthSmoother.reset()
            acknowledgePlayback(clip.index)
            caption = clip.text
            status = "正在播放"
        } catch {
            acknowledgePlayback(clip.index, discarded: true)
            status = "本句音频播放失败"
            playNextSentence()
            if player == nil && pendingAudio.isEmpty && turnFinished {
                stopSpeech(); status = "音频播放失败，语音已关闭"
            }
        }
    }

    func toggleRecording() {
        if voiceSessionActive { stopSpeech(); return }
        if isListening { finishRecording(); return }
        guard !busy, recordingTask == nil else { return }
        voiceSessionActive = continuousSpeech
        startRecording()
    }

    private func startRecording() {
        guard !busy, !isListening, recordingTask == nil, sceneVisible else { return }
        noteInteraction()
        let turn = generation
        busy = true
        status = "正在准备麦克风"
        recordingTask = Task { [weak self] in
            guard let self else { return }
            defer { if turn == generation { recordingTask = nil } }
            do {
                if useUnifiedGateway {
                    let (_, builder) = try makeUnifiedSession()
                    guard builder.bearerToken?.isEmpty == false else {
                        throw UnifiedGatewayError.unauthorized("请先配对统一新网关")
                    }
                } else {
                    try await connectGateway()
                }
                try Task.checkCancellation()
                guard turn == generation else { return }
                try await recorder.start(continuous: voiceSessionActive, pauseSeconds: speechPause)
                // A stale completion must not cancel a newer capture after stop/switch.
                guard turn == generation else { return }
                busy = false
                isListening = true
                transcript = ""
                status = voiceSessionActive ? "语音已开启，等待说话；停顿后自动发送" : "正在收音，再按一次结束（最多 25 秒）"
            } catch {
                guard turn == generation else { return }
                stopSpeech()
                status = "麦克风或网关未就绪，请检查权限与连接"
            }
        }
    }

    private func resumeVoiceWhenReady() {
        guard voiceSessionActive, !busy, player == nil, pendingAudio.isEmpty, turnFinished, sceneVisible else { return }
        resumeListeningTask?.cancel()
        let turn = generation
        // Wait until the actual playback queue is empty and its acoustic tail has faded.
        resumeListeningTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self, voiceSessionActive, turn == generation, !busy, player == nil,
                  pendingAudio.isEmpty, turnFinished, sceneVisible else { return }
            startRecording()
        }
    }

    func interruptVoiceTurn() {
        guard voiceSessionActive else { stopSpeech(); return }
        stopSpeech(preserveVoiceSession: true)
        resumeVoiceWhenReady()
    }

    private func finishRecording() {
        guard isListening else { return }
        isListening = false
        do {
            let audio = try recorder.finish()
            recognitionStarted = uptime
            recognitionTiming = ""
            beginConversation(["type": "user_audio", "audio_base64": audio.base64EncodedString()])
        } catch { stopSpeech(); status = "未收到有效录音，请检查麦克风" }
    }

    func stopSpeech(disconnect: Bool = false, preserveVoiceSession: Bool = false) {
        if !preserveVoiceSession { voiceSessionActive = false }
        resumeListeningTask?.cancel()
        resumeListeningTask = nil
        updateHistory { try $0.interrupt() }
        generation += 1
        turnWatchdog?.cancel()
        turnWatchdog = nil
        recordingTask?.cancel()
        recordingTask = nil
        recorder.cancel()
        recognitionStarted = nil
        isListening = false
        let previousTurnId = gatewayTurn
        gatewayTurn = nil
        if useUnifiedGateway, let tid = previousTurnId,
           let (session, builder) = try? makeUnifiedSession(),
           let cancelReq = builder.cancelRequest(turnId: tid, characterId: selectedCharacter) {
            Task {
                defer { session.invalidateAndCancel() }
                _ = try? await session.data(for: cancelReq)
            }
        }
        if disconnect {
            revokeSpatialAI(reason: "网关断开，AI 动作已取消", halt: true)
            gatewaySpatialProtocol = nil; lastSpatialHeartbeat = 0
            gatewayInterrupt?.cancel()
            gatewayInterrupt = nil
            gatewayReader?.cancel()
            gatewayReader = nil
            gatewaySocket?.cancel(with: .goingAway, reason: nil)
            gatewaySocket = nil
        } else if let socket = gatewaySocket {
            let previous = gatewayInterrupt
            // Preserve character histories while ordering interruption before the next turn.
            gatewayInterrupt = Task {
                try await previous?.value
                try await socket.send(.string("{\"type\":\"interrupt\"}"))
            }
        }
        pendingAudio.removeAll()
        turnFinished = true
        touchSpeechActive = false
        speechTask?.cancel()
        speechTask = nil
        player?.stop()
        player = nil
        mouthTimeline = nil
        mouthSmoother.reset()
        busy = false
        caption = ""
        if let identity = activeRequest, let base = try? endpoint(),
           let cancellation = try? request(base, path: "v1/cancel", token: bridgeToken, payload: ["request_id": identity]) {
            Task { _ = try? await URLSession.shared.data(for: cancellation) }
        }
        activeRequest = nil
        status = modelReady ? "已停止；麦克风关闭" : status
        advanceFace()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            self.player = nil
            self.mouthTimeline = nil
            self.mouthSmoother.reset()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--speech-probe") { NSLog("[HsinVision] Speech probe finished success %d mouth reset, counts %@", flag, self.mouthProbeCounts.description) }
            #endif
            if !flag { self.stopSpeech(); self.status = "播放失败，语音已关闭"; return }
            self.playNextSentence()
            if self.player == nil && self.pendingAudio.isEmpty && self.turnFinished {
                self.busy = false
                self.touchSpeechActive = false
                self.status = flag ? "播放完成" : "播放失败"
                self.resumeVoiceWhenReady()
            }
            self.advanceFace()
        }
    }
}

/// Native format capture stays on the audio thread; only copied samples cross to the main actor.
@MainActor
private final class MicrophoneRecorder {
    private let engine = AVAudioEngine()
    private var capturedSamples: [Float] = []
    private var inputFormat: AVAudioFormat?
    private var captureGeneration = 0
    private var tapInstalled = false
    private var receivedInput = false
    private var deadline: Task<Void, Never>?
    var onLimit: (() -> Void)?
    var onSpeech: (() -> Void)?
    private var activity = SpeechActivity()
    private var continuous = false
    var onFailure: ((String) -> Void)?

    func start(continuous: Bool = false, pauseSeconds: Double = 0.55) async throws {
        cancel()
        self.continuous = continuous
        activity.pauseSeconds = pauseSeconds
        guard await AVAudioApplication.requestRecordPermission() else { throw CaptureError.permission }
        try Task.checkCancellation()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat == .pcmFormatFloat32 else {
            throw CaptureError.format
        }
        inputFormat = format
        let identity = captureGeneration
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let channels = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            var copied = [Float](repeating: 0, count: count)
            for index in 0..<count {
                for channel in 0..<channelCount { copied[index] += channels[channel][index] / Float(channelCount) }
            }
            Task { @MainActor [weak self] in
                guard let self, self.captureGeneration == identity else { return }
                self.receivedInput = true
                if self.continuous {
                    switch self.activity.consume(copied, sampleRate: format.sampleRate) {
                    case .waiting: break
                    case .began: self.onSpeech?()
                    case .utterance(let samples):
                        self.capturedSamples = samples
                        self.onLimit?()
                    }
                } else {
                    let remaining = max(0, Int(format.sampleRate * 25) - self.capturedSamples.count)
                    self.capturedSamples.append(contentsOf: copied.prefix(remaining))
                    if remaining <= copied.count { self.onLimit?() }
                }
            }
        }
        tapInstalled = true
        do { engine.prepare(); try engine.start() }
        catch { cancel(); throw error }
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.captureGeneration == identity else { return }
            if !self.receivedInput { self.onFailure?("未收到麦克风输入"); return }
            if self.continuous { return }
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, self.captureGeneration == identity else { return }
            self.onLimit?()
        }
    }

    func cancel() {
        captureGeneration += 1
        deadline?.cancel()
        deadline = nil
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        capturedSamples.removeAll(keepingCapacity: false)
        inputFormat = nil
        receivedInput = false
        activity = SpeechActivity()
        continuous = false
    }

    func finish() throws -> Data {
        let samples = capturedSamples
        let format = inputFormat
        cancel()
        guard let format, !samples.isEmpty,
              let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                       channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(samples.count)),
              let converter = AVAudioConverter(from: mono, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: 4096) else { throw CaptureError.format }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let pointer = source.baseAddress { input.floatChannelData![0].update(from: pointer, count: samples.count) }
        }
        var supplied = false
        var pcm = Data()
        // The input-block API drains the resampler; convenience conversion cannot change sample rates.
        while true {
            var conversionError: NSError?
            output.frameLength = 0
            let conversion = converter.convert(to: output, error: &conversionError) { _, state in
                if supplied { state.pointee = .endOfStream; return nil }
                supplied = true
                state.pointee = .haveData
                return input
            }
            guard conversionError == nil else { throw CaptureError.format }
            if output.frameLength > 0, let channel = output.int16ChannelData?[0] {
                pcm.append(Data(bytes: channel, count: Int(output.frameLength) * 2))
            }
            if conversion == .endOfStream { break }
            guard conversion == .haveData else { throw CaptureError.format }
        }
        guard !pcm.isEmpty, pcm.count <= 25 * 16000 * 2 else { throw CaptureError.format }
        var wav = Data("RIFF".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        append(UInt32(36 + pcm.count)); wav.append(Data("WAVEfmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(16000))
        append(UInt32(32000)); append(UInt16(2)); append(UInt16(16)); wav.append(Data("data".utf8))
        append(UInt32(pcm.count)); wav.append(pcm)
        return wav
    }

    private enum CaptureError: Error { case permission, format }
}
