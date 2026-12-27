import Combine
import RealityKit
import ARKit
import SwiftUI

struct SpatialModeButton: View {
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.openImmersiveSpace) private var openSpace
    @Environment(\.dismissImmersiveSpace) private var dismissSpace
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Button(companion.isSpatial ? "返回窗口" : "进入空间模式", systemImage: "vision.pro") {
            Task { await changeMode() }
        }.disabled(companion.spatialScene.transitioning)
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--immersive-check"), !companion.isSpatial, companion.consumeSpatialAutostart() {
                Task {
                    await changeMode()
                    if ProcessInfo.processInfo.arguments.contains("--immersive-cycle-check") { await runCycle() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-gait-inspection") { await runGaitInspection() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-route-check") { await runRouteCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-room-check") { await runRoomCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-mesh-check") { await runMeshCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-environment-check") { await runEnvironmentCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-anchor-motion-check") { await runAnchorMotionCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-follow-check") { await runFollowCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-patrol-check") { await runPatrolCheck() }
                    if ProcessInfo.processInfo.arguments.contains("--spatial-live-intent-check") { await runLiveIntentCheck() }
                    if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--spatial-intent-check-port=") }),
                       let port = Int(argument.split(separator: "=").last ?? ""),
                       let legacy = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--spatial-intent-legacy-port=") }),
                       let legacyPort = Int(legacy.split(separator: "=").last ?? "") {
                        await runIntentCheck(port: port, legacyPort: legacyPort)
                    }
                }
            }
            #endif
        }
    }

    private func changeMode() async {
        if companion.isSpatial {
            guard companion.beginSpatialClose() else { return }
            let generation = companion.spatialScene.generation
            await dismissSpace()
            if companion.spatialScene.generation == generation { companion.returnToVolume() }
        } else {
            guard companion.beginSpatialOpen() else { return }
            let generation = companion.spatialScene.generation
            let outcome = await openSpace(id: "hsin-immersive")
            guard companion.spatialScene.generation == generation else { return }
            switch outcome {
            case .opened:
                companion.spatialOpened(generation: generation)
                dismissWindow(id: "companion")
            case .userCancelled: companion.returnToVolume(message: "已取消空间模式")
            case .error: companion.returnToVolume(message: "空间打开失败，可重试")
            @unknown default: companion.returnToVolume(message: "空间暂不可用")
            }
        }
    }
    #if DEBUG
    private func waitReady() async -> Bool {
        for _ in 0..<900 {
            if companion.modelReady {
                try? await Task.sleep(for: .milliseconds(300))
                return true
            }
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func runAnchorMotionCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.loadRoomFixtures()
        companion.placement = ModelPlacement(z: -4)
        let tracking = companion.roomTracking
        guard let floor = tracking.surfaces.first(where: { $0.kind == .floor }),
              let originalTable = tracking.surfaces.first(where: { $0.kind == .table }) else { return }
        await companion.placeOnRoomSurface(floor.id)
        try? await Task.sleep(for: .milliseconds(300))
        let initial = companion.spatialMotionReadback
        companion.moveSpatially(near: true)
        let started = companion.locomotion.active
        for _ in 0..<100 {
            if companion.locomotion.travelled > 0.45 || !companion.locomotion.active { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let moved = companion.spatialMotionReadback
        tracking.simulateTracking(tracked: false)
        let interrupted = companion.spatialMotionReadback
        try? await Task.sleep(for: .milliseconds(400))
        let held = companion.spatialMotionReadback
        companion.moveSpatially(near: true)
        let refusedLost = !companion.locomotion.active
        tracking.simulateTracking(tracked: true)
        let recovered = companion.spatialMotionReadback
        tracking.simulateSurfaceUpdate(floor)
        tracking.simulateSurfaceUpdate(originalTable)
        await tracking.releaseAnchor()
        try? await Task.sleep(for: .milliseconds(300))
        let released = companion.spatialMotionReadback
        guard let table = tracking.surfaces.first(where: { $0.kind == .table }) else { return }
        await companion.placeOnRoomSurface(table.id)
        try? await Task.sleep(for: .milliseconds(300))
        let smallTableRefused = tracking.state.anchorID == nil
        tracking.loadSimulatorFixtures(tableExtent: SIMD2<Float>(2.4, 2.4))
        guard let largeTable = tracking.surfaces.first(where: { $0.kind == .table }) else { return }
        await companion.placeOnRoomSurface(largeTable.id)
        try? await Task.sleep(for: .milliseconds(300))
        let largeTableAnchored = tracking.isAnchored && tracking.state.anchorID != nil &&
            abs(companion.spatialRenderedPosition.y - 0.75) < 0.001
        companion.moveSpatially(near: true)
        let tableEdgeRefused = !companion.locomotion.active
        let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "role": companion.selectedCharacter, "form": companion.selectedForm, "fixtureInput": true,
            "started": started, "initial": initial, "moved": moved, "interrupted": interrupted,
            "held": held, "refusedLost": refusedLost, "recovered": recovered, "released": released,
            "smallTableRefused": smallTableRefused, "largeTableAnchored": largeTableAnchored,
            "tableEdgeRefused": tableEdgeRefused, "table": companion.spatialMotionReadback]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialAnchorMotionCheck.json"), options: .atomic)
        }
    }

    private func prepareIntentCheckRoom() async -> SIMD3<Float> {
        companion.loadRoomFixtures()
        await companion.roomTracking.loadRoomMeshFixtures(navigation: true, frontSupport: 0.5)
        companion.placement = ModelPlacement(z: -4)
        companion.selectActivityArea()
        let target = SIMD3<Float>(-1.3, 0, -1.6)
        companion.placement = ModelPlacement(x: Double(target.x), z: Double(target.z))
        companion.recordPatrolStop()
        companion.placement = ModelPlacement(x: -1.3, z: -3.8)
        companion.recordPatrolStop()
        companion.placement = ModelPlacement(z: -4)
        companion.roomTracking.simulateUserPose(SpatialUserPose(position: SIMD3<Float>(0, 1.6, 0),
            forward: SIMD2<Float>(0, -1), timestamp: ProcessInfo.processInfo.systemUptime), continuouslyTracked: true)
        return target
    }

    private func runLiveIntentCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        let target = await prepareIntentCheckRoom()
        let connectionReady = companion.configureSpatialAILiveCheck()
        let initial = companion.spatialRenderedPosition
        var samples: [[String: Any]] = []
        var completionObservedAt: Date?
        if connectionReady {
            companion.allowAISpatialControl = true
            companion.inputText = "这是空间执行联调，不要调用工具、发送消息或修改文件。请用本轮空间协议提出 move_to 到 patrol_stop_1；请简短回复，不要声称已经到达。"
            companion.sendText()
            for _ in 0..<1800 {
                samples.append(companion.spatialMotionReadback)
                let completed = companion.spatialAIEventSnapshot.contains { $0.status == .completed }
                if completed {
                    completionObservedAt = completionObservedAt ?? Date()
                    if companion.spatialAILiveCompletionAcknowledged || Date().timeIntervalSince(completionObservedAt!) > 5 { break }
                } else {
                    if companion.spatialAIEventSnapshot.contains(where: { [.failed, .rejected].contains($0.status) }) { break }
                    if !companion.busy && !companion.spatialAIOwnsTask { break }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let finalPosition = companion.spatialRenderedPosition
        let completed = companion.spatialAIEventSnapshot.contains { $0.status == .completed }
        let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "role": companion.selectedCharacter, "form": companion.selectedForm,
            "realGateway": true, "simulatedRoom": true, "simulatedUser": true,
            "gatewayURL": companion.gatewayURL,
            "turnSubmitted": companion.spatialAILiveTurnSubmitted,
            "spatialContextSubmitted": companion.spatialAILiveContextSubmitted,
            "turnErrorObserved": companion.spatialAILiveTurnError,
            "completionAcknowledged": companion.spatialAILiveCompletionAcknowledged,
            "connectionReady": connectionReady, "listening": companion.isListening, "audioPlayed": false,
            "audioChunks": companion.spatialAILiveAudioChunks,
            "initial": [initial.x, initial.y, initial.z], "target": [target.x, target.y, target.z],
            "finalPosition": [finalPosition.x, finalPosition.y, finalPosition.z],
            "actualArrival": completed && simd_distance(finalPosition, target) <= 0.06,
            "motionUnchanged": simd_distance(initial, finalPosition) < 0.001,
            "final": companion.spatialAIReadback, "samples": samples]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialLiveIntentCheck.json"), options: .atomic)
        }
        companion.stopSpatialMovement()
        companion.stopSpeech(disconnect: true)
    }

    private func runIntentCheck(port: Int, legacyPort: Int) async {
        guard companion.isSpatial, await waitReady() else { return }
        let target = await prepareIntentCheckRoom()
        companion.configureSpatialAITransportFixture(port: port)
        let defaultOff = !companion.allowAISpatialControl
        companion.allowAISpatialControl = true
        func wait(_ predicate: () -> Bool, ticks: Int = 200) async -> Bool {
            for _ in 0..<ticks {
                if predicate() { return true }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return predicate()
        }
        func send(_ text: String, finish: Bool = true) async {
            _ = await wait({ !companion.busy })
            let prior = companion.spatialAITurnID
            companion.inputText = text; companion.sendText()
            _ = await wait({ (companion.spatialAITurnID != prior && companion.spatialAITurnID != nil) || !companion.busy })
            if finish { _ = await wait({ !companion.busy }) }
        }
        let beforeError = companion.spatialRenderedPosition
        await send("fixture-turn-error")
        let backendErrorDisplayed = companion.spatialAIStatus == "对话后端出错，AI 动作已取消" &&
            !companion.spatialAIOwnsTask && simd_distance(beforeError, companion.spatialRenderedPosition) < 0.001
        let beforeMove = companion.spatialAIEventSnapshot.count
        await send("fixture-move", finish: false)
        _ = await wait({ companion.spatialAIEventSnapshot.count > beforeMove })
        let acceptedBeforeArrival = companion.spatialAIEventSnapshot.dropFirst(beforeMove).contains { $0.status == .accepted } &&
            !companion.spatialAIEventSnapshot.dropFirst(beforeMove).contains { $0.status == .completed } &&
            simd_distance(companion.spatialRenderedPosition, target) > 0.2
        let arrived = await wait({ companion.spatialAIEventSnapshot.dropFirst(beforeMove).contains { $0.status == .completed } }, ticks: 350)
        let arrival = companion.spatialAIReadback
        let actualArrival = arrived && simd_distance(companion.spatialRenderedPosition, target) <= 0.06
        await companion.roomTracking.addRoomMeshFixtureObstacle(centre: SIMD2<Float>(target.x, target.z))
        companion.placement = ModelPlacement(z: -4)
        let beforeBlocked = companion.spatialAIEventSnapshot.count
        await send("fixture-move")
        let blockedRefused = await wait({ companion.spatialAIEventSnapshot.dropFirst(beforeBlocked).contains { $0.status == .failed } })
        let blockedHeld = blockedRefused && !companion.spatialAIEventSnapshot.dropFirst(beforeBlocked).contains { $0.status == .completed } &&
            simd_distance(companion.spatialRenderedPosition, SIMD3<Float>(0, 0, -4)) < 0.001
        await companion.roomTracking.loadRoomMeshFixtures(navigation: true, frontSupport: 0.5)
        companion.roomTracking.simulateUserPose(SpatialUserPose(position: SIMD3<Float>(0, 1.6, 0),
            forward: SIMD2<Float>(0, -1), timestamp: ProcessInfo.processInfo.systemUptime), continuouslyTracked: true)
        let beforeInvalid = companion.spatialAIEventSnapshot.count, invalidPosition = companion.spatialRenderedPosition
        await send("fixture-invalid")
        let invalidRefused = companion.spatialAIStatus.contains("目标") && companion.spatialAIEventSnapshot.count == beforeInvalid &&
            simd_distance(invalidPosition, companion.spatialRenderedPosition) < 0.001
        let beforeExpiry = companion.spatialAIEventSnapshot.count
        await send("fixture-expired")
        let expiredRefused = companion.spatialAIEventSnapshot.dropFirst(beforeExpiry).contains { $0.status == .rejected && $0.reason.contains("过期") } &&
            simd_distance(invalidPosition, companion.spatialRenderedPosition) < 0.001
        let beforeDelay = companion.spatialAIEventSnapshot.count
        await send("fixture-delay", finish: false)
        companion.stopSpatialMovement()
        let stoppedPosition = companion.spatialRenderedPosition
        _ = await wait({ !companion.busy })
        let delayedRefused = companion.spatialAIEventSnapshot.dropFirst(beforeDelay).contains { $0.status == .rejected } &&
            simd_distance(stoppedPosition, companion.spatialRenderedPosition) < 0.001 && !companion.locomotion.active
        await send("fixture-patrol")
        let patrolPosition = companion.spatialRenderedPosition
        let agentPatrol = await wait({ companion.companionBehavior.mode == .patrol && companion.spatialAIOwnsTask &&
            simd_distance(patrolPosition, companion.spatialRenderedPosition) > 0.2 }, ticks: 100)
        let beforeStop = companion.spatialAIEventSnapshot.count
        await send("fixture-stop")
        let agentStop = await wait({ companion.spatialAIEventSnapshot.dropFirst(beforeStop).contains { $0.status == .completed } &&
            !companion.locomotion.active && !companion.spatialAIOwnsTask })
        companion.clearPatrolStops()
        await send("fixture-patrol")
        let agentAutomaticPatrol = await wait({ companion.companionBehavior.mode == .patrol && companion.spatialAIOwnsTask &&
            companion.patrolStops.count >= 2 })
        await send("fixture-stop")
        _ = await wait({ !companion.spatialAIOwnsTask && !companion.locomotion.active })
        companion.placement = ModelPlacement(z: -4)
        await send("fixture-distance")
        let agentDistance = await wait({ companion.followDistance == 2 && companion.companionBehavior.distance == 2 &&
            companion.companionBehavior.mode == .follow && companion.spatialAIOwnsTask &&
            simd_distance(companion.spatialRenderedPosition, SIMD3<Float>(0, 0, -4)) > 0.1 })
        await send("fixture-stop")
        _ = await wait({ !companion.spatialAIOwnsTask && !companion.locomotion.active })
        companion.placement = ModelPlacement(z: -4)
        await send("fixture-follow")
        let followed = await wait({ simd_distance(companion.spatialRenderedPosition, SIMD3<Float>(0, 0, -4)) > 0.25 })
        await send("fixture-drop", finish: false)
        _ = await wait({ !companion.spatialAIConnected })
        let disconnected = companion.spatialAIReadback, lostPosition = companion.spatialRenderedPosition
        try? await Task.sleep(for: .milliseconds(500))
        let disconnectHeld = followed && !companion.locomotion.active && companion.companionBehavior.mode == .stopped &&
            simd_distance(lostPosition, companion.spatialRenderedPosition) < 0.001
        companion.placement = ModelPlacement(z: -4)
        await companion.startFollowing()
        _ = await wait({ companion.locomotion.active })
        await send("fixture-drop", finish: false)
        _ = await wait({ !companion.spatialAIConnected })
        let manualPosition = companion.spatialRenderedPosition
        _ = await wait({ simd_distance(manualPosition, companion.spatialRenderedPosition) > 0.1 }, ticks: 40)
        let manualSurvived = companion.companionBehavior.mode == .follow && !companion.spatialAIOwnsTask && simd_distance(manualPosition, companion.spatialRenderedPosition) > 0.1
        companion.stopSpatialMovement(); companion.placement = ModelPlacement(z: -4)
        await send("fixture-follow")
        _ = await wait({ companion.companionBehavior.mode == .follow })
        await send("fixture-mute")
        let heartbeatStopped = await wait({ companion.spatialAIStatus.contains("心跳超时") && !companion.locomotion.active }, ticks: 140)
        let heartbeat = companion.spatialAIReadback
        companion.configureSpatialAITransportFixture(port: legacyPort)
        companion.allowAISpatialControl = true
        await send("fixture-legacy")
        let legacyFallback = !companion.allowAISpatialControl && companion.spatialAIStatus.contains("需更新") &&
            companion.fullReply == "旧版网关测试" && !companion.locomotion.active
        let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "role": companion.selectedCharacter, "form": companion.selectedForm, "fixtureInput": true,
            "defaultOff": defaultOff, "acceptedBeforeArrival": acceptedBeforeArrival, "actualArrival": actualArrival, "blockedHeld": blockedHeld,
            "arrival": arrival, "invalidRefused": invalidRefused, "expiredRefused": expiredRefused,
            "agentPatrol": agentPatrol, "agentAutomaticPatrol": agentAutomaticPatrol,
            "agentDistance": agentDistance, "agentStop": agentStop,
            "delayedRefused": delayedRefused, "disconnectHeld": disconnectHeld, "disconnected": disconnected,
            "manualSurvived": manualSurvived, "heartbeatStopped": heartbeatStopped, "heartbeat": heartbeat,
            "legacyFallback": legacyFallback, "backendErrorDisplayed": backendErrorDisplayed,
            "final": companion.spatialAIReadback, "listening": companion.isListening]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialIntentCheck.json"), options: .atomic)
        }
        companion.stopSpeech(disconnect: true)
    }

    private func runPatrolCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.loadRoomFixtures()
        await companion.roomTracking.loadRoomMeshFixtures(navigation: true, frontSupport: 0.5)
        companion.placement = ModelPlacement(z: -4)
        companion.activityWidth = 8; companion.patrolDwell = 2
        companion.selectActivityArea()
        companion.placement = ModelPlacement(x: -1.3, z: -3.8)
        companion.recordPatrolStop()
        companion.placement = ModelPlacement(x: -1.3, z: -1.6)
        companion.recordPatrolStop()
        let recorded = companion.patrolStops.count == 2
        companion.placement = ModelPlacement(z: -4)
        let tracking = companion.roomTracking
        let user = SIMD3<Float>(0, 1.6, 0)
        func setUser(_ position: SIMD3<Float>) {
            tracking.simulateUserPose(SpatialUserPose(position: position, forward: SIMD2<Float>(0, -1),
                timestamp: ProcessInfo.processInfo.systemUptime), continuouslyTracked: true)
        }
        var samples: [[String: Any]] = []
        func pump(_ position: SIMD3<Float>, ticks: Int) async {
            for _ in 0..<ticks {
                setUser(position); samples.append(companion.spatialMotionReadback)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        setUser(user)
        await companion.startPatrol()
        let started = companion.companionBehavior.mode == .patrol
        var arrivals: [[String: Any]] = [], lastVisits = 0, firstArrivalTime: Double?
        var observedDwell = -1.0
        for _ in 0..<400 {
            await pump(user, ticks: 1)
            if companion.companionBehavior.patrolVisits > lastVisits {
                lastVisits = companion.companionBehavior.patrolVisits
                arrivals.append(companion.spatialMotionReadback)
                if firstArrivalTime == nil { firstArrivalTime = ProcessInfo.processInfo.systemUptime }
            }
            if lastVisits == 1, companion.locomotion.active, observedDwell < 0, let firstArrivalTime {
                observedDwell = ProcessInfo.processInfo.systemUptime - firstArrivalTime
            }
            if lastVisits >= 2 || [.blocked, .paused].contains(companion.companionBehavior.phase) { break }
        }
        let close = companion.spatialRenderedPosition + SIMD3<Float>(0, 1.6, 0.3)
        await pump(close, ticks: 4)
        let closePaused = companion.companionBehavior.phase == .paused && !companion.locomotion.active
        let held = companion.spatialRenderedPosition
        await pump(user, ticks: 5)
        let noAutomaticResume = !companion.locomotion.active && simd_distance(held, companion.spatialRenderedPosition) < 0.001
        await companion.startPatrol()
        let resumedAt = companion.spatialRenderedPosition
        for _ in 0..<60 {
            await pump(user, ticks: 1)
            if simd_distance(resumedAt, companion.spatialRenderedPosition) > 0.2 { break }
        }
        let movingBeforeUpdate = companion.locomotion.active && simd_distance(resumedAt, companion.spatialRenderedPosition) > 0.15
        await tracking.addRoomMeshFixtureObstacle()
        let updatePosition = companion.spatialRenderedPosition
        await pump(user, ticks: 5)
        let updateStopped = companion.companionBehavior.mode == .stopped && !companion.locomotion.active &&
            simd_distance(updatePosition, companion.spatialRenderedPosition) < 0.001
        await companion.startPatrol()
        await pump(user, ticks: 3)
        let activeBeforeStop = companion.locomotion.active
        companion.stopSpatialMovement()
        let stoppedPosition = companion.spatialRenderedPosition
        await pump(user, ticks: 5)
        let manualStopHeld = companion.companionBehavior.mode == .stopped && !companion.locomotion.active &&
            simd_distance(stoppedPosition, companion.spatialRenderedPosition) < 0.001
        companion.activityWidth = 4
        let resized = companion.activityPreview == nil && companion.patrolStops.isEmpty && !companion.locomotion.active &&
            simd_distance(stoppedPosition, companion.spatialRenderedPosition) < 0.001
        companion.selectActivityArea(); companion.selectAutomaticPatrolStops()
        let autoSelected = (2...4).contains(companion.patrolStops.count)
        let automatic = companion.spatialMotionReadback
        companion.clearPatrolStops(); tracking.removeRoomMeshFixtures()
        companion.selectAutomaticPatrolStops()
        let unknownRefused = companion.patrolStops.isEmpty && !companion.locomotion.active
        let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "role": companion.selectedCharacter, "form": companion.selectedForm, "fixtureInput": true,
            "recorded": recorded, "started": started, "arrivals": arrivals, "observedDwell": observedDwell,
            "closePaused": closePaused, "noAutomaticResume": noAutomaticResume, "movingBeforeUpdate": movingBeforeUpdate,
            "updateStopped": updateStopped, "activeBeforeStop": activeBeforeStop, "manualStopHeld": manualStopHeld,
            "resized": resized, "autoSelected": autoSelected, "automatic": automatic,
            "unknownRefused": unknownRefused, "samples": samples, "final": companion.spatialMotionReadback]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialPatrolCheck.json"), options: .atomic)
        }
    }

    private func runFollowCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.loadRoomFixtures()
        await companion.roomTracking.loadRoomMeshFixtures(navigation: true)
        companion.placement = ModelPlacement(z: -4)
        let tracking = companion.roomTracking
        var samples: [[String: Any]] = []
        func setUser(_ position: SIMD3<Float>) {
            tracking.simulateUserPose(SpatialUserPose(position: position, forward: SIMD2<Float>(0, -1),
                timestamp: ProcessInfo.processInfo.systemUptime), continuouslyTracked: true)
        }
        func pump(_ position: SIMD3<Float>, ticks: Int) async {
            for _ in 0..<ticks {
                setUser(position)
                samples.append(companion.spatialMotionReadback)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let origin = SIMD3<Float>(0, 1.6, 0)
        // The measured body no longer fits the old floor's narrow front margin.
        // Keep that refusal as a regression, then provide enough observed support
        // for the unchanged navigator and all normal follow/cancel checks.
        setUser(origin)
        await companion.startFollowing()
        await pump(origin, ticks: 8)
        let narrowSupportRefused = companion.companionBehavior.phase == .blocked && !companion.locomotion.active
        await tracking.loadRoomMeshFixtures(navigation: true, frontSupport: 0.5)
        companion.placement = ModelPlacement(z: -4)
        setUser(origin)
        await companion.startFollowing()
        let started = companion.companionBehavior.mode == .follow
        var arrived = false
        for _ in 0..<350 {
            await pump(origin, ticks: 1)
            let position = companion.spatialRenderedPosition
            if companion.companionBehavior.plans > 0, !companion.locomotion.active,
               hypotf(position.x, position.z) <= 1.86 { arrived = true; break }
            if [.blocked, .paused].contains(companion.companionBehavior.phase) { break }
        }
        let arrival = companion.spatialMotionReadback
        let plansBeforeJitter = companion.companionBehavior.plans
        await pump(SIMD3<Float>(0.03, 1.6, 0), ticks: 6)
        let jitterHeld = companion.companionBehavior.plans == plansBeforeJitter && !companion.locomotion.active
        let nextUser = SIMD3<Float>(2, 1.6, -2)
        for _ in 0..<40 {
            await pump(nextUser, ticks: 1)
            if companion.locomotion.active { break }
        }
        let replanned = companion.locomotion.active
        tracking.simulateUserPose(SpatialUserPose(position: nextUser, forward: SIMD2<Float>(0, -1),
            timestamp: ProcessInfo.processInfo.systemUptime - 1))
        try? await Task.sleep(for: .milliseconds(400))
        let staleStopped = !companion.locomotion.active && companion.companionBehavior.phase == .paused
        let paused = companion.spatialRenderedPosition
        await pump(nextUser, ticks: 6)
        let freshDidNotResume = !companion.locomotion.active && simd_distance(paused, companion.spatialRenderedPosition) < 0.001
        await companion.startFollowing()
        for _ in 0..<40 {
            await pump(nextUser, ticks: 1)
            if companion.locomotion.active { break }
        }
        let explicitResume = companion.locomotion.active
        let close = companion.spatialRenderedPosition + SIMD3<Float>(0, 1.6, 0.3)
        await pump(close, ticks: 5)
        let closeStopped = !companion.locomotion.active && companion.companionBehavior.phase == .waiting
        companion.stopSpatialMovement()
        let cancelled = companion.spatialRenderedPosition
        await pump(nextUser, ticks: 8)
        let manualStopHeld = companion.companionBehavior.mode == .stopped && !companion.locomotion.active &&
            simd_distance(cancelled, companion.spatialRenderedPosition) < 0.001
        await companion.startFollowing()
        await pump(SIMD3<Float>(20, 1.6, 20), ticks: 10)
        let outsideRefused = companion.companionBehavior.phase == .blocked && !companion.locomotion.active
        let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "role": companion.selectedCharacter, "form": companion.selectedForm, "fixtureInput": true,
            "started": started, "narrowSupportRefused": narrowSupportRefused,
            "arrived": arrived, "arrival": arrival, "jitterHeld": jitterHeld,
            "replanned": replanned, "staleStopped": staleStopped, "freshDidNotResume": freshDidNotResume,
            "explicitResume": explicitResume, "closeStopped": closeStopped, "manualStopHeld": manualStopHeld,
            "outsideRefused": outsideRefused, "samples": samples, "final": companion.spatialMotionReadback]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialFollowCheck.json"), options: .atomic)
        }
    }

    private func runEnvironmentCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.fullEnvironment = false; companion.resetSpatialMovement(); companion.loadRoomFixtures()
        let tracking = companion.roomTracking
        await tracking.loadRoomMeshFixtures(navigation: true, frontSupport: 0.5)
        tracking.loadOverlappingFloorFixtures()
        guard let startingFloor = tracking.surfaces.first(where: { $0.transform.columns.3.z == -4 }) else { return }
        await companion.placeOnRoomSurface(startingFloor.id)
        let overlappingFloorsAnchored = tracking.isAnchored && tracking.surfaces.count == 2
        tracking.showRoomMesh = true
        companion.moveSpatially(near: true)
        let overlappingRouteStarted = companion.locomotion.active
        var maximumX: Float = 0
        for _ in 0..<500 {
            maximumX = max(maximumX, abs(companion.locomotion.position.x))
            if !companion.locomotion.active { break }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let arrived = simd_distance(companion.locomotion.position, SIMD3<Float>(0, 0, -1.5)) < 0.02
        companion.moveSpatially(near: false)
        try? await Task.sleep(for: .seconds(1))
        let updateInterruptedMotion = companion.locomotion.active
        await tracking.addRoomMeshFixtureObstacle()
        let updatedPosition = companion.placement
        let updateStopped = !companion.locomotion.active
        try? await Task.sleep(for: .seconds(1))
        let updateHeld = companion.placement == updatedPosition
        companion.moveSpatially(near: false)
        let replanned = companion.locomotion.active
        tracking.interruptRoomMeshFixtures()
        let lostPosition = companion.placement
        let lostStopped = !companion.locomotion.active
        try? await Task.sleep(for: .seconds(1))
        let lostHeld = companion.placement == lostPosition
        companion.moveSpatially(near: false)
        let lostRefused = !companion.locomotion.active
        tracking.resumeRoomMeshFixtures()
        companion.moveSpatially(near: false)
        let noFreshMeshRefused = !companion.locomotion.active && !tracking.reconstruction.canNavigate
        await tracking.loadRoomMeshFixtures(navigation: true, frontSupport: 0.5)
        companion.moveSpatially(near: false)
        let freshMeshAllowsMove = companion.locomotion.active
        companion.stopSpatialMovement()
        tracking.simulateInterruption(.denied)
        companion.moveSpatially(near: false)
        let deniedRefused = !companion.locomotion.active && tracking.reconstruction.phase == .denied
        let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "role": companion.selectedCharacter, "form": companion.selectedForm, "fixtureInput": true,
            "listening": companion.isListening, "arrived": arrived, "maximumX": maximumX,
            "overlappingFloorsAnchored": overlappingFloorsAnchored, "overlappingRouteStarted": overlappingRouteStarted,
            "updateInterruptedMotion": updateInterruptedMotion, "updateStopped": updateStopped, "updateHeld": updateHeld,
            "replanned": replanned, "lostStopped": lostStopped, "lostHeld": lostHeld, "lostRefused": lostRefused,
            "noFreshMeshRefused": noFreshMeshRefused, "freshMeshAllowsMove": freshMeshAllowsMove, "deniedRefused": deniedRefused]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialEnvironmentCheck.json"), options: .atomic)
        }
        tracking.stop()
    }

    private func runMeshCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.fullEnvironment = false
        companion.resetSpatialMovement()
        companion.loadRoomFixtures()
        let tracking = companion.roomTracking
        await tracking.loadRoomMeshFixtures()
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var stages: [[String: Any]] = []
        func record(_ stage: String) {
            stages.append(["stage": stage, "phase": tracking.reconstruction.phase.rawValue, "simulated": tracking.reconstruction.simulated,
                "meshCount": tracking.reconstruction.meshes.count, "debug": tracking.showRoomMesh])
            let receipt: [String: Any] = ["build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                "role": companion.selectedCharacter, "form": companion.selectedForm,
                "listening": companion.isListening, "fixtureInput": true,
                "nativeSupported": SceneReconstructionProvider.isSupported, "stages": stages]
            if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
                try? bytes.write(to: documents.appendingPathComponent("SpatialMeshCheck.json"), options: .atomic)
            }
        }
        try? await Task.sleep(for: .seconds(1))
        record("occlusion")
        try? await Task.sleep(for: .seconds(4))
        tracking.showRoomMesh = true
        try? await Task.sleep(for: .milliseconds(400))
        record("debug")
        try? await Task.sleep(for: .seconds(4))
        tracking.removeRoomMeshFixtures()
        try? await Task.sleep(for: .milliseconds(400))
        record("removed")
        try? await Task.sleep(for: .seconds(4))
        await tracking.loadRoomMeshFixtures()
        tracking.interruptRoomMeshFixtures(); record("lost")
        tracking.resumeRoomMeshFixtures(); record("resumedNeedsFreshMesh")
        tracking.stop(); record("stopped")
    }

    private func runGaitInspection() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.fullEnvironment = true
        companion.prepareGaitInspection()
        var completed: [Bool] = []
        for near in [false, true, false] {
            companion.moveSpatially(near: near)
            for _ in 0..<400 {
                if !companion.locomotion.active { break }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let target = SIMD3<Float>(0, 0, near ? -1.5 : -4)
            completed.append(!companion.locomotion.active && simd_distance(companion.locomotion.position, target) < 0.02)
            try? await Task.sleep(for: .milliseconds(600))
        }
        let receipt: [String: Any] = ["build": Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0,
            "role": companion.selectedCharacter, "form": companion.selectedForm, "legsCompleted": completed,
            "listening": companion.isListening, "scale": companion.placement.scale,
            "scope": "Debug visual inspection; hidden furniture retains collision/navigation"]
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("GaitInspectionCheck.json"), options: .atomic)
        }
    }

    private func runRouteCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        companion.fullEnvironment = true
        try? await Task.sleep(for: .seconds(1))
        companion.runSpatialDemo()
        var checkpoints: [[String: Any]] = []
        var previousPhase = ""
        for _ in 0..<700 {
            let movement = companion.locomotion
            let phase = movement.phase.rawValue
            if phase != previousPhase {
                checkpoints.append(["phase": phase, "position": [movement.position.x, movement.position.y, movement.position.z],
                                    "yaw": movement.yaw, "scale": companion.placement.scale])
                previousPhase = phase
            }
            if !movement.active { break }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let end = companion.locomotion
        let returned = !end.active && simd_distance(end.position, SIMD3<Float>(0, 0, -4)) < 0.02
        companion.moveSpatially(near: true)
        try? await Task.sleep(for: .seconds(1))
        companion.stopSpatialMovement()
        let stopped = companion.placement
        try? await Task.sleep(for: .seconds(1))
        let stopHeld = companion.placement == stopped
        companion.resetSpatialMovement()
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let receipt: [String: Any] = ["build": Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0, "role": companion.selectedCharacter, "form": companion.selectedForm,
            "checkpoints": checkpoints, "returned": returned, "stopHeld": stopHeld,
            "travelled": end.travelled, "listening": companion.isListening,
            "resetZ": companion.placement.z, "fullEnvironment": companion.fullEnvironment]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialRouteCheck.json"), options: .atomic)
        }
    }

    private func runRoomCheck() async {
        guard companion.isSpatial, await waitReady() else { return }
        let restChecked = !ProcessInfo.processInfo.arguments.contains("--spatial-room-only")
        var reachedRest = false
        var refusedWhileLying = false
        if restChecked {
            companion.fullEnvironment = true
            companion.resetSpatialMovement()
            companion.restInVirtualSpace()
            for _ in 0..<600 {
                if companion.posture.phase == .sideLying { break }
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(100))
            }
            reachedRest = companion.posture.phase == .sideLying
            companion.moveSpatially(near: true)
            refusedWhileLying = !companion.locomotion.active
            companion.requestPosture(lying: false)
            for _ in 0..<180 {
                if companion.posture.phase == .standing { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        companion.fullEnvironment = false
        await companion.startRoomTracking()
        let nativeCapabilityPhase = companion.roomTracking.state.phase.rawValue
        companion.loadRoomFixtures()
        let tracking = companion.roomTracking
        guard let floor = tracking.surfaces.first(where: { $0.kind == .floor }),
              let table = tracking.surfaces.first(where: { $0.kind == .table }) else { return }
        tracking.simulateInterruption(.lost)
        let selectionSuspended = !tracking.state.canPlace && tracking.surfaces.isEmpty
        tracking.simulateSurfaceUpdate(floor)
        let interruptedUpdateRefused = tracking.surfaces.isEmpty
        tracking.simulateProviderResume()
        let resumeNeedsFreshSurface = tracking.surfaces.isEmpty
        await companion.placeOnRoomSurface(floor.id)
        let stalePlacementRefused = tracking.state.anchorID == nil
        // These are explicitly new fixture observations after provider recovery.
        tracking.simulateSurfaceUpdate(floor)
        tracking.simulateSurfaceUpdate(table)
        let selectionRecovered = selectionSuspended && tracking.state.canPlace
        await companion.placeOnRoomSurface(floor.id)
        try? await Task.sleep(for: .seconds(1))
        let floorAnchored = tracking.isAnchored
        tracking.simulateTracking(tracked: false)
        let trackingLost = tracking.state.phase == .lost
        companion.moveSpatially(near: true)
        let refusedWhileAnchored = !companion.locomotion.active
        tracking.simulateTracking(tracked: true)
        let recovered = tracking.isAnchored
        companion.moveSpatially(near: true)
        let recoveredNeedsFreshSupport = tracking.surfaces.isEmpty && !companion.locomotion.active
        tracking.simulateSurfaceUpdate(floor)
        tracking.simulateSurfaceUpdate(table)
        let frozenTransform = tracking.state.anchorTransform
        let failedReplacementRestored = await tracking.simulateInterruptedReplacementFailure()
        tracking.simulateInterruption(.failed)
        tracking.simulateTracking(tracked: true)
        await companion.placeOnRoomSurface(table.id)
        let deniedRetained = tracking.state.phase == .denied && !tracking.state.canPlace && tracking.state.anchorTransform == frozenTransform
        await tracking.releaseAnchor()
        let releaseRetainedDenial = tracking.state.phase == .denied && tracking.state.anchorID == nil
        companion.loadRoomFixtures()
        guard let retryTable = tracking.surfaces.first(where: { $0.kind == .table }) else { return }
        await companion.placeOnRoomSurface(retryTable.id)
        let undersizedTableRefused = tracking.state.anchorID == nil
        tracking.loadSimulatorFixtures(tableExtent: SIMD2<Float>(2.4, 2.4))
        guard let supportedTable = tracking.surfaces.first(where: { $0.kind == .table }) else { return }
        await companion.placeOnRoomSurface(supportedTable.id)
        try? await Task.sleep(for: .seconds(1))
        let tableAnchored = tracking.isAnchored
        let tableHeight = tracking.state.anchorTransform?.columns.3.y ?? -99
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let tableSnapshot = (try? Data(contentsOf: documents.appendingPathComponent("SpatialProbe.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        await tracking.releaseAnchor()
        let anchorReleased = tracking.state.anchorID == nil
        companion.stopRoomTracking()
        let stopped = tracking.state.phase == .stopped
        companion.loadRoomFixtures()
        let reopened = tracking.surfaces.count == 2
        let receipt: [String: Any] = ["build": Int(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0") ?? 0, "role": companion.selectedCharacter, "form": companion.selectedForm,
            "restChecked": restChecked, "restArrived": reachedRest, "refusedWhileLying": refusedWhileLying,
            "nativeCapabilityPhase": nativeCapabilityPhase, "simulatedPlanes": true,
            "floorAnchored": floorAnchored, "trackingLost": trackingLost,
            "refusedWhileAnchored": refusedWhileAnchored, "recovered": recovered,
            "interruptedUpdateRefused": interruptedUpdateRefused, "resumeNeedsFreshSurface": resumeNeedsFreshSurface,
            "stalePlacementRefused": stalePlacementRefused, "recoveredNeedsFreshSupport": recoveredNeedsFreshSupport,
            "undersizedTableRefused": undersizedTableRefused,
            "failedReplacementRestored": failedReplacementRestored, "selectionRecovered": selectionRecovered, "deniedRetained": deniedRetained, "releaseRetainedDenial": releaseRetainedDenial,
            "tableAnchored": tableAnchored, "tableHeight": tableHeight, "tableSnapshot": tableSnapshot,
            "anchorReleased": anchorReleased, "stopped": stopped, "reopened": reopened,
            "listening": companion.isListening]
        if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]) {
            try? bytes.write(to: documents.appendingPathComponent("SpatialRoomCheck.json"), options: .atomic)
        }
        if ProcessInfo.processInfo.arguments.contains("--spatial-room-table-preview") {
            tracking.loadSimulatorFixtures(tableExtent: SIMD2<Float>(2.4, 2.4))
            if let previewTable = tracking.surfaces.first(where: { $0.kind == .table }) {
                await companion.placeOnRoomSurface(previewTable.id)
            }
        }
    }

    private func runCycle() async {
        guard companion.isSpatial, await waitReady() else { return }
        _ = companion.recordSpatialCheckpoint("aemeath-open")
        companion.requestPosture(lying: true, preserveGesture: true)
        for _ in 0..<200 {
            if companion.posture.phase == .sideLying { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .seconds(1))
        _ = companion.recordSpatialCheckpoint("aemeath-lying")
        companion.selectedForm = "first"
        companion.selectedCharacter = "hsin"
        guard await waitReady() else { return }
        _ = companion.recordSpatialCheckpoint("hsin-first")
        companion.selectedForm = "second"
        guard await waitReady() else { return }
        _ = companion.recordSpatialCheckpoint("hsin-second")
        await changeMode()
        guard !companion.isSpatial, await waitReady() else { return }
        _ = companion.recordSpatialCheckpoint("window-return")
        await changeMode()
        guard companion.isSpatial, await waitReady() else { return }
        _ = companion.recordSpatialCheckpoint("space-reopen")
        await changeMode()
        guard !companion.isSpatial, await waitReady() else { return }
        _ = companion.recordSpatialCheckpoint("window-final")
    }
    #endif
}

struct SpatialPanelHandleComponent: Component {}
struct RoomSurfaceTargetComponent: Component { let id: UUID; let extent: SIMD2<Float> }
struct ActivityAreaPreviewComponent: Component, Equatable {
    let region: SpatialActivityRegion
    let floor: Float
    let stops: [SIMD3<Float>]
}

@MainActor
private final class SpatialPanelEntities {
    var root: Entity?
    var controls: Entity?
    var handle: Entity?
    private var lastBoundsCheck = 0.0
    var follower = SpatialPanelFollower()
    private var lastFollowingMode: Bool?
    private var lastRecallRevision: Int?
    private func synchronize(companion: CompanionStore) {
        let enabled = companion.spatialPanelFollowing.enabled
        if let lastFollowingMode, lastFollowingMode != enabled {
            self.lastFollowingMode = enabled
            if !enabled, let position = follower.position {
                companion.spatialPanelLayout = SpatialPanelLayout(x: Double(position.x), y: Double(position.y),
                    z: Double(position.z), scale: companion.spatialPanelLayout.scale).constrained
            }
            follower.reset(at: follower.position)
        }
        lastFollowingMode = enabled
        if let lastRecallRevision, lastRecallRevision != companion.spatialPanelRecallRevision {
            if enabled { follower.recallWhenTracked() } else { follower.reset() }
        }
        lastRecallRevision = companion.spatialPanelRecallRevision
    }
    func configure(root: Entity, companion: CompanionStore) {
        self.root = root
        synchronize(companion: companion)
        if !companion.spatialPanelFollowing.enabled && !follower.dragging { follower.drag(to: companion.spatialPanelLayout.position) }
        root.position = follower.position ?? companion.spatialPanelLayout.position
        root.orientation = follower.orientation
        root.scale = SIMD3<Float>(repeating: Float(companion.spatialPanelLayout.constrained.scale))
    }
    func advance(companion: CompanionStore, delta: Double) {
        guard let root else { return }
        synchronize(companion: companion)
        let now = ProcessInfo.processInfo.systemUptime
        let tracked = follower.update(layout: companion.spatialPanelLayout, following: companion.spatialPanelFollowing,
            viewer: companion.roomTracking.userPose(at: now), now: now, delta: delta)
        if let position = follower.position { root.position = position }
        root.orientation = follower.orientation
        let notice = follower.dragging ? "正在拖动，随行已暂停" :
            (!tracked ? "等待头显定位，面板保持当前位置" :
                (companion.spatialPanelFollowing.enabled ? "随身面板已开启" : "已固定在房间中，朝向你"))
        companion.updatePanelFollowingNotice(notice)
    }
    func alignTop() {
        guard let controls, let root, controls.parent === root else { return }
        // Attachments settle asynchronously; poll gently instead of computing bounds
        // at every face tick, while keeping the drag handle's world position fixed.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastBoundsCheck >= 0.15 else { return }
        lastBoundsCheck = now
        let height = controls.visualBounds(relativeTo: controls).extents.y
        let position = SIMD3<Float>(0, -height / 2 - 0.035, 0)
        if controls.position != position { controls.position = position }
    }
}

struct ImmersiveCompanionView: View {
    @EnvironmentObject private var companion: CompanionStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var panelEntities = SpatialPanelEntities()
    @State private var panelDragOrigin: SIMD3<Float>?
    @State private var panelDragPoint: SIMD3<Float>?
    @GestureState private var panelGestureActive = false
    @State private var roomRevision = 0
    private let clock = Timer.publish(every: 1.0 / 30, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
        RealityView { content, attachments in
            // The reference disc is a visual aid, not an ARKit-detected room floor.
            let ground = ModelEntity(mesh: .generateCylinder(height: 0.002, radius: 0.65),
                                     materials: [SimpleMaterial(color: .white.withAlphaComponent(0.15), roughness: 1, isMetallic: false)])
            ground.name = "SpatialGroundReference"
            ground.position = SIMD3<Float>(0, -0.003, -2.5)
            content.add(ground)
            attachEnvironment(content)
            attachRoomPlanes(content)
            attachRoomMeshes(content)
            attachActivityPreview(content)
            attachControls(content, attachments)
            await companion.load(into: content, mode: .immersive)
            attachControls(content, attachments)
            await companion.preparePanelTracking()
        } update: { content, attachments in
            let _ = roomRevision
            attachEnvironment(content)
            attachRoomPlanes(content)
            attachRoomMeshes(content)
            attachActivityPreview(content)
            attachControls(content, attachments)
        } attachments: {
            Attachment(id: "controls") { CompanionView(controlsOnly: true) }
            Attachment(id: "panel-handle") {
                HStack(spacing: 6) {
                    Image(systemName: "hand.draw")
                    Text("拖动面板")
                }.font(.caption).padding(.horizontal, 16).padding(.vertical, 8)
                    .glassBackgroundEffect(in: .capsule)
                    .accessibilityLabel("拖动空间控制面板")
            }
        }
        .id(companion.modelResource)
        .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded {
            if let surface = $0.entity.components[RoomSurfaceTargetComponent.self] {
                Task { await companion.placeOnRoomSurface(surface.id) }
            } else if !$0.entity.components.has(SpatialPanelHandleComponent.self) { companion.touch($0.entity) }
        })
        .simultaneousGesture(panelDragGesture)
        }
        .onChange(of: panelGestureActive) { _, active in if !active { finishPanelDrag() } }
        .onChange(of: companion.spatialPanelFollowing.enabled) { _, _ in
            Task { await companion.preparePanelTracking() }
        }
        .task(id: companion.fullEnvironment) { await companion.preparePanelTracking() }
        .onReceive(companion.roomTracking.$reconstruction) { _ in roomRevision += 1 }
        .onReceive(companion.roomTracking.$showRoomMesh) { _ in roomRevision += 1 }
        .onReceive(companion.roomTracking.$state) { _ in roomRevision += 1 }
        .onReceive(clock) { _ in
            if companion.isSpatial {
                companion.advanceFace()
                // Attachment geometry settles after SwiftUI state changes; keep its top
                // anchored even when expansion did not trigger a RealityView update.
                panelEntities.alignTop()
                #if DEBUG
                writePanelProbe()
                #endif
            }
        }
        .task {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--spatial-panel-follow-check") { await runPanelFollowCheck() }
            #endif
        }
        .onAppear { companion.setSceneVisible(scenePhase == .active) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { finishPanelDrag() }
            if companion.isSpatial { companion.setSceneVisible(phase == .active) }
        }
        .onChange(of: companion.modelResource) { _, _ in finishPanelDrag() }
        .onDisappear {
            finishPanelDrag()
            companion.onSpatialPanelFrame = nil
            panelEntities.root = nil; panelEntities.controls = nil; panelEntities.handle = nil
            companion.returnToVolume()
            openWindow(id: "companion")
        }
    }
    private func attachActivityPreview(_ content: RealityViewContent) {
        let root: Entity
        if let existing = content.entities.first(where: { $0.name == "ActivityAreaPreview" }) { root = existing }
        else { root = Entity(); root.name = "ActivityAreaPreview"; content.add(root) }
        guard let preview = companion.activityPreview else { root.isEnabled = false; return }
        root.isEnabled = true
        let signature = ActivityAreaPreviewComponent(region: preview.region, floor: preview.floor, stops: preview.stops)
        guard root.components[ActivityAreaPreviewComponent.self] != signature else { return }
        root.components.set(signature)
        for child in root.children { child.removeFromParent() }
        let lower = preview.region.lower, upper = preview.region.upper, centre = (lower + upper) / 2
        let material = UnlitMaterial(color: .cyan.withAlphaComponent(0.65))
        for z in [lower.y, upper.y] {
            let edge = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(upper.x - lower.x, 0.006, 0.012)), materials: [material])
            edge.position = SIMD3<Float>(centre.x, preview.floor + 0.006, z); root.addChild(edge)
        }
        for x in [lower.x, upper.x] {
            let edge = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(0.012, 0.006, upper.y - lower.y)), materials: [material])
            edge.position = SIMD3<Float>(x, preview.floor + 0.006, centre.y); root.addChild(edge)
        }
        for point in preview.stops {
            let marker = ModelEntity(mesh: .generateCylinder(height: 0.005, radius: 0.09), materials: [material])
            marker.position = point + SIMD3<Float>(0, 0.008, 0); root.addChild(marker)
        }
        // Markers are purely visual; no collision/input components can steal a
        // pinch from the independent panel handle or the character's touch targets.
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--spatial-patrol-check") {
            let receipt: [String: Any] = ["enabled": root.isEnabled, "children": root.children.count,
                "stops": preview.stops.count, "inputTargets": root.children.filter { $0.components.has(InputTargetComponent.self) }.count,
                "floor": preview.floor]
            if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? bytes.write(to: documents.appendingPathComponent("ActivityPreviewCheck.json"), options: .atomic)
            }
        }
        #endif
    }

    private func attachRoomMeshes(_ content: RealityViewContent) {
        let root: Entity
        if let existing = content.entities.first(where: { $0.name == "ReconstructedRoom" }) { root = existing }
        else { root = Entity(); root.name = "ReconstructedRoom"; content.add(root) }
        let tracking = companion.roomTracking
        root.isEnabled = !companion.fullEnvironment && tracking.reconstruction.phase == .ready
        let current = tracking.roomMeshEntities.filter { tracking.reconstruction.meshes[$0.key] != nil }
        for child in root.children {
            guard let id = UUID(uuidString: child.name), current[id] === child else { child.removeFromParent(); continue }
        }
        for entity in current.values {
            if entity.parent !== root { root.addChild(entity) }
            if (entity.model?.materials.first is OcclusionMaterial) == tracking.showRoomMesh {
                entity.model?.materials = [SpatialRoomMeshLoader.material(debug: tracking.showRoomMesh)]
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--spatial-mesh-check") {
            let receipt: [String: Any] = ["enabled": root.isEnabled, "count": root.children.count,
                "inputTargets": root.children.filter { $0.components.has(InputTargetComponent.self) }.count,
                "occlusionMaterials": root.children.filter { ($0 as? ModelEntity)?.model?.materials.first is OcclusionMaterial }.count]
            if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try? bytes.write(to: documents.appendingPathComponent("SpatialMeshRender.json"), options: .atomic)
            }
        }
        #endif
    }

    private func attachRoomPlanes(_ content: RealityViewContent) {
        let root: Entity
        if let existing = content.entities.first(where: { $0.name == "DetectedRoomSurfaces" }) { root = existing }
        else { root = Entity(); root.name = "DetectedRoomSurfaces"; content.add(root) }
        root.isEnabled = !companion.fullEnvironment && companion.roomTracking.state.canPlace
        let surfaces = companion.roomTracking.surfaces
        let identifiers = Set(surfaces.map { $0.id.uuidString })
        for child in root.children where !identifiers.contains(child.name) { child.removeFromParent() }
        for surface in surfaces {
            let marker: ModelEntity
            if let existing = root.children.first(where: { $0.name == surface.id.uuidString }) as? ModelEntity { marker = existing }
            else { marker = ModelEntity(); marker.name = surface.id.uuidString; root.addChild(marker) }
            let size = SIMD3<Float>(min(8, surface.extent.x), 0.003, min(8, surface.extent.y))
            guard size.x > 0, size.z > 0 else { continue }
            if marker.components[RoomSurfaceTargetComponent.self]?.extent != surface.extent {
                let tint = surface.kind == .floor ? UIColor.systemTeal : UIColor.systemOrange
                marker.model = ModelComponent(mesh: .generateBox(size: size), materials: [SimpleMaterial(
                    color: tint.withAlphaComponent(0.22), roughness: 1, isMetallic: false)])
                for child in marker.children { child.removeFromParent() }
                // A clear extent outline makes translucent support surfaces visible on
                // both light and dark real backgrounds without hiding the room.
                for sign: Float in [-1, 1] {
                    let horizontal = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(size.x, 0.008, 0.008)), materials: [UnlitMaterial(color: tint)])
                    horizontal.position.z = sign * size.z / 2; marker.addChild(horizontal)
                    let vertical = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(0.008, 0.008, size.z)), materials: [UnlitMaterial(color: tint)])
                    vertical.position.x = sign * size.x / 2; marker.addChild(vertical)
                }
                marker.components.set(RoomSurfaceTargetComponent(id: surface.id, extent: surface.extent))
                marker.components.set(InputTargetComponent())
                marker.components.set(CollisionComponent(shapes: [.generateBox(size: SIMD3<Float>(size.x, 0.02, size.z))]))
                marker.components.set(HoverEffectComponent())
            }
            marker.transform = Transform(matrix: surface.transform)
            marker.position.y += 0.003
        }
    }

    private func attachEnvironment(_ content: RealityViewContent) {
        if let environment = content.entities.first(where: { $0.name == "VirtualEnvironment" }) {
            environment.isEnabled = companion.fullEnvironment
            return
        }
        let environment = Entity(); environment.name = "VirtualEnvironment"
        let floor = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(12, 0.02, 12)),
                                materials: [SimpleMaterial(color: .init(white: 0.22, alpha: 1), roughness: 1, isMetallic: false)])
        floor.position = SIMD3<Float>(0, -0.012, -3)
        environment.addChild(floor)
        for distance: Float in [1.5, 4] {
            let marker = ModelEntity(mesh: .generateCylinder(height: 0.003, radius: 0.16),
                materials: [SimpleMaterial(color: .cyan.withAlphaComponent(0.25), roughness: 1, isMetallic: false)])
            marker.position = SIMD3<Float>(0, 0, -distance); environment.addChild(marker)
        }
        for (index, obstacle) in SpatialNavigation.furniture.enumerated() {
            let size = SIMD3<Float>(obstacle.halfSize.x * 2, index == 0 ? 0.72 : 0.5, obstacle.halfSize.y * 2)
            let furniture = ModelEntity(mesh: .generateBox(size: size, cornerRadius: 0.04),
                materials: [SimpleMaterial(color: index == 0 ? .brown : .darkGray, roughness: 0.9, isMetallic: false)])
            furniture.name = index == 0 ? "VirtualTable" : "VirtualSeat"
            furniture.position = SIMD3<Float>(obstacle.centre.x, size.y / 2, obstacle.centre.y)
            furniture.components.set(CollisionComponent(shapes: [.generateBox(size: size)]))
            furniture.components.set(PhysicsBodyComponent(mode: .static))
            #if DEBUG
            // Inspection needs unobstructed legs while exercising the same collision route.
            if ProcessInfo.processInfo.arguments.contains("--spatial-gait-inspection") { furniture.model = nil }
            #endif
            environment.addChild(furniture)
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--spatial-gait-inspection") {
            let items = environment.children.filter { $0.name == "VirtualTable" || $0.name == "VirtualSeat" }
            let evidence: [String: Any] = ["modelsHidden": items.allSatisfy { ($0 as? ModelEntity)?.model == nil },
                "collisionsRetained": items.allSatisfy { $0.components[CollisionComponent.self] != nil && $0.components[PhysicsBodyComponent.self] != nil },
                "count": items.count, "scope": "Debug inspection only; collision/navigation unchanged"]
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            if let bytes = try? JSONSerialization.data(withJSONObject: evidence, options: [.sortedKeys]) {
                try? bytes.write(to: documents.appendingPathComponent("GaitInspectionScene.json"), options: .atomic)
            }
        }
        #endif
        let mat = ModelEntity(mesh: .generateBox(size: SIMD3<Float>(2.5, 0.004, 1.3), cornerRadius: 0.04),
            materials: [SimpleMaterial(color: .systemTeal, roughness: 1, isMetallic: false)])
        mat.name = "VirtualRestMat"; mat.position = SIMD3<Float>(-1.8, -0.001, -2.7)
        environment.addChild(mat)
        environment.isEnabled = companion.fullEnvironment
        content.add(environment)
    }

    private var panelDragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .targetedToEntity(where: .has(SpatialPanelHandleComponent.self))
            .onChanged { value in
                // Convert the picked point to scene coordinates before moving its parent.
                // Absolute scene deltas avoid accumulating the moving handle's local offset.
                let point = value.convert(value.location3D, from: .local, to: .scene)
                if panelDragOrigin == nil {
                    panelDragOrigin = panelEntities.root?.position; panelDragPoint = point
                    panelEntities.follower.dragging = true
                }
                guard let origin = panelDragOrigin, let start = panelDragPoint else { return }
                panelEntities.follower.drag(to: origin + point - start)
                panelEntities.root?.position = panelEntities.follower.position ?? origin
            }
            .updating($panelGestureActive) { _, active, _ in active = true }
            .onEnded { _ in finishPanelDrag() }
    }

    private func finishPanelDrag() {
        guard panelDragOrigin != nil else { return }
        defer {
            panelDragOrigin = nil; panelDragPoint = nil; panelEntities.follower.dragging = false
        }
        guard let position = panelEntities.follower.position else { return }
        if companion.spatialPanelFollowing.enabled {
            if let viewer = panelEntities.follower.viewer, viewer.fresh(at: ProcessInfo.processInfo.systemUptime) {
                companion.spatialPanelFollowing = companion.spatialPanelFollowing.capturing(position, relativeTo: viewer)
            }
        } else {
            companion.spatialPanelLayout = SpatialPanelLayout(x: Double(position.x), y: Double(position.y),
                z: Double(position.z), scale: companion.spatialPanelLayout.scale).constrained
        }
    }

    private func attachControls(_ content: RealityViewContent, _ attachments: RealityViewAttachments) {
        let root: Entity
        if let existing = content.entities.first(where: { $0.name == "SpatialPanelRoot" }) { root = existing }
        else { root = Entity(); root.name = "SpatialPanelRoot"; content.add(root) }
        panelEntities.configure(root: root, companion: companion)
        let runtime = panelEntities
        companion.onSpatialPanelFrame = { [weak runtime, weak companion] delta in
            guard let runtime, let companion else { return }
            runtime.advance(companion: companion, delta: delta)
        }
        if let controls = attachments.entity(for: "controls") {
            if controls.parent !== root { root.addChild(controls) }
            panelEntities.root = root; panelEntities.controls = controls
            panelEntities.alignTop()
        }
        if let handle = attachments.entity(for: "panel-handle") {
            if handle.parent !== root {
                root.addChild(handle)
                handle.name = "SpatialPanelHandle"
                handle.components.set(SpatialPanelHandleComponent())
                handle.components.set(InputTargetComponent())
                handle.components.set(CollisionComponent(shapes: [.generateBox(size: SIMD3<Float>(0.19, 0.05, 0.02))]))
                handle.components.set(HoverEffectComponent())
            }
            panelEntities.handle = handle
        }
    }

    #if DEBUG
    @MainActor
    private func runPanelFollowCheck() async {
        for _ in 0..<250 {
            if companion.modelReady, panelEntities.root != nil { break }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard companion.modelReady, let root = panelEntities.root else { return }
        let savedLayout = companion.spatialPanelLayout, savedFollowing = companion.spatialPanelFollowing
        defer { companion.spatialPanelLayout = savedLayout; companion.spatialPanelFollowing = savedFollowing }
        companion.loadRoomFixtures()
        let characterPosition = companion.spatialRenderedPosition
        let tracking = companion.roomTracking
        func viewer(_ position: SIMD3<Float>, _ forward: SIMD2<Float> = SIMD2<Float>(0, -1)) {
            tracking.simulateUserPose(SpatialUserPose(position: position, forward: forward,
                timestamp: ProcessInfo.processInfo.systemUptime), continuouslyTracked: true)
        }
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        var checks: [String: Bool] = [:]
        var observations: [[String: Any]] = []
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        func record(_ stage: String) {
            observations.append(["stage": stage, "position": [root.position.x, root.position.y, root.position.z],
                "orientation": [root.orientation.vector.x, root.orientation.vector.y, root.orientation.vector.z, root.orientation.vector.w],
                "scale": root.scale.x, "notice": companion.spatialPanelFollowingNotice])
            let receipt: [String: Any] = ["stage": stage, "checks": checks, "observations": observations,
                "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                "role": companion.selectedCharacter, "form": companion.selectedForm,
                "fixtureInput": true, "gestureInputVerified": false, "listening": companion.isListening]
            if let bytes = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
                try? bytes.write(to: documents.appendingPathComponent("SpatialPanelFollowCheck.json"), options: .atomic)
            }
        }
        viewer(SIMD3<Float>(0, 1.6, 0))
        companion.spatialPanelFollowing = SpatialPanelFollowing()
        companion.recallSpatialPanel()
        await wait(1.5)
        checks["initialViewerRelative"] = simd_distance(root.position, SIMD3<Float>(-0.65, 1.05, -1.8)) < 0.08
        checks["separateRoot"] = panelEntities.controls?.parent === root && panelEntities.handle?.parent === root
        checks["handleInputTarget"] = panelEntities.handle?.components.has(InputTargetComponent.self) == true
        let initialPosition = root.position
        viewer(SIMD3<Float>(0.6, 1.6, 0.1))
        await wait(2)
        checks["walkFollowed"] = simd_distance(root.position, SIMD3<Float>(-0.05, 1.05, -1.7)) < 0.08 &&
            simd_distance(initialPosition, root.position) > 0.45
        record("walking")
        await wait(0.7)
        viewer(SIMD3<Float>(0.6, 1.6, 0.1), SIMD2<Float>(1, 0))
        await wait(2)
        let towards = simd_normalize(SIMD3<Float>(0.6 - root.position.x, 0, 0.1 - root.position.z))
        checks["facesViewer"] = simd_dot(root.orientation.act(SIMD3<Float>(0, 0, 1)), towards) > 0.995
        checks["upright"] = simd_distance(root.orientation.act(SIMD3<Float>(0, 1, 0)), SIMD3<Float>(0, 1, 0)) < 1e-5
        record("turned")
        panelDragOrigin = root.position; panelDragPoint = .zero; panelEntities.follower.dragging = true
        panelEntities.follower.drag(to: root.position + SIMD3<Float>(0.1, 0.1, 0.2))
        root.position = panelEntities.follower.position!
        let draggedPosition = root.position
        await wait(0.5)
        checks["dragHeld"] = simd_distance(draggedPosition, root.position) < 1e-5
        finishPanelDrag()
        await wait(0.7)
        checks["dragOffsetRetained"] = simd_distance(draggedPosition, root.position) < 0.08 && !panelEntities.follower.dragging
        companion.spatialPanelFollowing.enabled = false
        await wait(0.2)
        let fixedPosition = root.position
        viewer(SIMD3<Float>(1.2, 1.6, 0.1))
        await wait(0.5)
        checks["fixedPositionHeld"] = simd_distance(fixedPosition, root.position) < 1e-5
        companion.spatialPanelFollowing.enabled = true
        await wait(2)
        tracking.simulateUserPose(nil)
        let frozen = root.position, frozenOrientation = root.orientation
        await wait(0.6)
        companion.recallSpatialPanel()
        await wait(0.2)
        checks["lostTrackingHeld"] = simd_distance(frozen, root.position) < 1e-5 &&
            simd_length(frozenOrientation.vector - root.orientation.vector) < 1e-5
        viewer(SIMD3<Float>(0, 1.6, 0))
        companion.recallSpatialPanel()
        await wait(0.5)
        checks["recallAtViewer"] = simd_distance(root.position, SIMD3<Float>(-0.65, 1.05, -1.8)) < 0.08
        checks["characterUnchanged"] = simd_distance(characterPosition, companion.spatialRenderedPosition) < 1e-5
        checks["scalePreserved"] = abs(root.scale.x - Float(companion.spatialPanelLayout.scale)) < 1e-5
        record("completed")
        await wait(1.5)
    }

    private func writePanelProbe() {
        guard let root = panelEntities.root, let controls = panelEntities.controls,
              let handle = panelEntities.handle else { return }
        if ProcessInfo.processInfo.arguments.contains("--spatial-panel-check") {
            let panelBounds = controls.visualBounds(relativeTo: root)
            let receipt: [String: Any] = ["position": [root.position.x, root.position.y, root.position.z],
                "scale": root.scale.x, "panelHeight": panelBounds.extents.y,
                "panelTop": panelBounds.max.y, "handleY": handle.position.y,
                "inputTarget": handle.components.has(InputTargetComponent.self),
                "dragTarget": handle.components.has(SpatialPanelHandleComponent.self),
                "separateRoot": controls.parent === root && handle.parent === root,
                "role": companion.selectedCharacter, "listening": companion.isListening]
            if let bytes = try? JSONSerialization.data(withJSONObject: receipt) {
                try? bytes.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("SpatialPanelCheck.json"), options: .atomic)
            }
        }
    }
    #endif

}
