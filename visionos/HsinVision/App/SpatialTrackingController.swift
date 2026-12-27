import ARKit
import Combine
import Foundation
import RealityKit
import QuartzCore
import simd

@MainActor
final class SpatialTrackingController: ObservableObject {
    @Published private(set) var state = SpatialTrackingState()
    @Published private(set) var anchorMutation = SpatialAnchorMutationGate()
    @Published private(set) var message = "尚未开启房间识别"
    @Published private(set) var reconstruction = SpatialRoomMeshState()
    @Published var showRoomMesh = false
    private(set) var roomMeshEntities: [UUID: ModelEntity] = [:]
    private var meshWorkers: [UUID: Task<Void, Never>] = [:]
    private var sceneReconstruction: SceneReconstructionProvider?
    var onRoomMeshChanged: (() -> Void)?
    var onPlacement: ((simd_float4x4) -> Void)?
    var onTrackingLost: (() -> Void)?
    private var session: ARKitSession?
    private var world: WorldTrackingProvider?
    private var planeDetection: PlaneDetectionProvider?
    private var workers: [Task<Void, Never>] = []
    private var persistenceProfile = ""
    private let persistence: SpatialAnchorPersistence
    init(defaults: UserDefaults = .standard) { persistence = SpatialAnchorPersistence(defaults: defaults) }
    var surfaces: [SpatialSurface] { state.surfaces.values.sorted { $0.precedes($1) } }
    var isAnchored: Bool { state.phase == .anchored }
    #if DEBUG
    private var simulatedUserPose: SpatialUserPose?
    private var simulatedPoseContinuous = false
    func simulateUserPose(_ pose: SpatialUserPose?, continuouslyTracked: Bool = false) {
        guard state.simulated else { return }
        simulatedUserPose = pose; simulatedPoseContinuous = continuouslyTracked
    }
    #endif
    func userPose(at timestamp: Double) -> SpatialUserPose? {
        guard [.searching, .anchored].contains(state.phase) else { return nil }
        #if DEBUG
        if state.simulated {
            guard let pose = simulatedUserPose else { return nil }
            // A held tracked fixture represents a provider producing a fresh pose
            // each query. Fixed timestamps remain available for stale-input tests.
            return simulatedPoseContinuous ? SpatialUserPose(position: pose.position, forward: pose.forward, timestamp: timestamp) : pose
        }
        #endif
        guard let world, world.state == .running,
              let anchor = world.queryDeviceAnchor(atTimestamp: timestamp), anchor.isTracked else { return nil }
        let transform = anchor.originFromAnchorTransform
        // ARKit cameras face -Z. Only the horizontal heading participates in walking.
        let forward = SIMD2<Float>(-transform.columns.2.x, -transform.columns.2.z)
        guard simd_length(forward) > 1e-5 else { return nil }
        return SpatialUserPose(position: SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z),
            forward: simd_normalize(forward), timestamp: anchor.timestamp)
    }

    /// Full immersion needs user tracking but no plane/mesh permission. Reuse this
    /// controller's single session, rather than creating a competing ARKit session.
    func startHeadTracking() async {
        if let world, world.state == .running, [.searching, .anchored].contains(state.phase) { return }
        stop(); state.start()
        guard WorldTrackingProvider.isSupported else { state.setPhase(.unsupported); message = "当前设备不支持头显位置跟踪"; return }
        let generation = state.generation
        let session = ARKitSession(), world = WorldTrackingProvider()
        self.session = session; self.world = world
        workers.append(Task { [weak self] in
            for await event in session.events {
                guard let self, !Task.isCancelled, generation == self.state.generation else { return }
                if case .dataProviderStateChanged(_, newState: let phase, error: let error) = event {
                    if error != nil { self.interrupt(.failed, message: "头显跟踪出错，陪伴移动已暂停") }
                    else if phase == .paused || phase == .stopped { self.interrupt(.lost, message: "头显跟踪中断，陪伴移动已暂停") }
                    else if phase == .running { _ = self.state.resumeProvider() }
                }
            }
        })
        do {
            try await session.run([world])
            guard generation == state.generation else { return }
            if state.phase == .requesting { state.setPhase(.searching); message = "头显位置跟踪已开启" }
        } catch {
            guard generation == state.generation else { return }
            interrupt(.failed, message: "头显位置跟踪未能启动")
        }
    }
    var reconstructionMessage: String {
        switch reconstruction.phase {
        case .stopped: return "物体遮挡尚未开启"
        case .searching: return "正在扫描房间，请看看四周"
        case .ready: return reconstruction.simulated ? "测试遮挡已就绪（模拟数据）" : "房间遮挡已就绪"
        case .unsupported: return "当前设备不支持房间遮挡"
        case .lost: return "房间扫描暂停，等待恢复"
        case .denied: return "空间感知许可已关闭"
        case .failed: return "房间扫描出错，请重新开启"
        }
    }

    func start(key: String, reconstruct: Bool = false) async {
        stop()
        state.start(); persistenceProfile = key
        reconstruction.start(enabled: reconstruct, supported: SceneReconstructionProvider.isSupported)
        let generation = state.generation
        guard WorldTrackingProvider.isSupported, PlaneDetectionProvider.isSupported else {
            reconstruction.start(enabled: reconstruct, supported: false)
            state.setPhase(.unsupported); message = "当前设备不支持房间识别，可使用手动摆放"
            return
        }
        let session = ARKitSession(), world = WorldTrackingProvider()
        let planes = PlaneDetectionProvider(alignments: [.horizontal])
        self.session = session; self.world = world; self.planeDetection = planes
        let roomProvider = reconstruct && SceneReconstructionProvider.isSupported ? SceneReconstructionProvider(modes: [.classification]) : nil
        sceneReconstruction = roomProvider
        message = "等待空间感知许可"
        let authorization = await session.requestAuthorization(for: [.worldSensing])
        guard generation == state.generation else { return }
        guard authorization[.worldSensing] == .allowed else {
            reconstruction.interrupt(.denied)
            state.setPhase(.denied); message = "未获空间感知许可，可在设置中开启或手动摆放"
            return
        }
        if let id = persistence.anchor(for: persistenceProfile) {
            state.expectAnchor(id)
        }
        workers.append(Task { [weak self] in
            for await update in planes.anchorUpdates {
                guard let self, !Task.isCancelled, generation == self.state.generation else { return }
                if update.event == .removed { self.state.removeSurface(update.anchor.id); continue }
                // Provider readiness and lifecycle state jointly reject queued updates
                // from before an interruption; a fresh observation is needed on resume.
                guard world.state == .running, planes.state == .running else { continue }
                let anchor = update.anchor
                guard anchor.alignment == .horizontal else { continue }
                let kind: SpatialSurface.Kind
                switch anchor.classification {
                case .floor: kind = .floor
                case .table: kind = .table
                default: self.state.observeOtherHorizontalSurface(anchor.id); continue
                }
                let extent = anchor.geometry.extent
                self.state.update(SpatialSurface(id: anchor.id, kind: kind,
                    transform: anchor.originFromAnchorTransform * extent.anchorFromExtentTransform,
                    extent: SIMD2<Float>(extent.width, extent.height)))
                if self.state.phase == .searching { self.message = "已发现 \(self.state.surfaces.count) 个地面／桌面，可选择摆放" }
            }
        })
        workers.append(Task { [weak self] in
            for await update in world.anchorUpdates {
                guard let self, !Task.isCancelled, generation == self.state.generation else { return }
                if update.event == .removed {
                    if update.anchor.id == self.state.anchorID {
                        let interruption = self.state.phase
                        self.state.removeAnchor(update.anchor.id)
                        self.persistence.remove(update.anchor.id, for: self.persistenceProfile)
                        if interruption == .denied || interruption == .failed {
                            self.state.setPhase(interruption)
                        } else { self.message = "锚点已移除，请重新选择位置" }
                        self.onTrackingLost?()
                    }
                    continue
                }
                self.consumeAnchor(id: update.anchor.id, transform: update.anchor.originFromAnchorTransform, tracked: update.anchor.isTracked)
            }
        })
        if let roomProvider {
            workers.append(Task { [weak self] in
                for await update in roomProvider.anchorUpdates {
                    guard let self, !Task.isCancelled, generation == self.state.generation else { return }
                    if update.event == .removed { self.removeRoomMesh(update.anchor.id); continue }
                    self.prepareRoomMesh(update.anchor, generation: generation)
                }
            })
        }
        workers.append(Task { [weak self] in
            for await event in session.events {
                guard let self, !Task.isCancelled, generation == self.state.generation else { return }
                switch event {
                case .authorizationChanged(type: .worldSensing, status: let authorization) where authorization != .allowed:
                    self.interrupt(.denied, message: "空间感知许可已关闭，已暂停空间跟踪")
                case .dataProviderStateChanged(let providers, newState: let providerState, error: let error):
                    if let roomProvider, !providers.isEmpty, providers.allSatisfy({ $0 === roomProvider }) {
                        if error != nil { self.reconstruction.interrupt(.failed) }
                        else if providerState == .paused || providerState == .stopped { self.reconstruction.interrupt(.lost) }
                        else if providerState == .running, world.state == .running { self.resumeRoomReconstruction() }
                        self.onRoomMeshChanged?()
                        continue
                    }
                    if error != nil { self.interrupt(.failed, message: "空间跟踪出错，可重新开启") }
                    else if providerState == .paused || providerState == .stopped {
                        self.interrupt(.lost, message: "空间跟踪暂停，位置保持；恢复后继续")
                    } else if providerState == .running {
                        if world.state == .running, roomProvider?.state == .running { self.resumeRoomReconstruction() }
                        if world.state == .running, planes.state == .running, self.state.resumeProvider() { self.message = "空间跟踪恢复，请环顾以重新确认地面或桌面" }
                    }
                default: break
                }
            }
        })
        do {
            var providers: [any DataProvider] = [world, planes]
            if let roomProvider { providers.append(roomProvider) }
            try await session.run(providers)
            guard generation == state.generation else { return }
            if state.phase == .requesting || state.phase == .searching {
                state.setPhase(.searching); message = "正在寻找地面／桌面和已保存的位置"
            }
            for identifier in persistence.pendingCleanup where identifier != state.anchorID {
                guard generation == state.generation else { return }
                await cleanAbandonedAnchor(identifier, world: world)
            }
        } catch {
            guard generation == state.generation else { return }
            interrupt(.failed, message: "房间识别未能启动，可重试或手动摆放")
        }
    }

    private func interrupt(_ phase: SpatialTrackingState.Phase, message: String) {
        guard state.interrupt(phase, mutations: &anchorMutation) else { return }
        if phase == .denied { reconstruction.interrupt(.denied) }
        else if phase == .failed { reconstruction.interrupt(.failed) }
        else { reconstruction.interrupt(.lost) }
        self.message = message
        onTrackingLost?()
    }

    func place(on surfaceID: UUID, near position: SIMD3<Float>, radius: Float, yaw: Float) async {
        guard state.canPlace else { message = "空间跟踪未就绪，请恢复许可或重新开启"; return }
        guard let surface = state.surfaces[surfaceID], var transform = surface.placement(near: position, radius: radius) else {
            message = "平面太小或已消失，请换一处"; return
        }
        let rotation = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        transform.columns.0 = rotation.columns.0; transform.columns.1 = rotation.columns.1; transform.columns.2 = rotation.columns.2
        #if DEBUG
        if state.simulated {
            let id = UUID(); state.expectAnchor(id)
            consumeAnchor(id: id, transform: transform, tracked: true)
            return
        }
        #endif
        guard let world, world.state == .running else { message = "空间跟踪尚未就绪"; return }
        guard let ticket = anchorMutation.begin() else { message = "正在更新位置，请稍候"; return }
        defer { anchorMutation.finish(ticket) }
        let generation = state.generation, oldID = state.anchorID
        let previousState = state
        var added = false
        let anchor = WorldAnchor(originFromAnchorTransform: transform)
        state.expectAnchor(anchor.id, preserveTransform: true)
        do {
            try await world.addAnchor(anchor)
            added = true
            guard generation == state.generation, anchorMutation.accepts(ticket) else {
                state.restoreAbandonedReplacement(from: previousState, pendingID: anchor.id,
                    expectedGeneration: generation, mutations: anchorMutation)
                await cleanAbandonedAnchor(anchor.id, world: world); return
            }
            persistence.save(anchor.id, for: persistenceProfile)
            if let oldID {
                persistence.queueCleanup(oldID, pending: true)
                try await world.removeAnchor(forID: oldID)
                persistence.queueCleanup(oldID, pending: false)
            }
            guard generation == state.generation, anchorMutation.accepts(ticket) else { return }
            message = isAnchored ? "位置已锚定" : "正在锚定，等待跟踪确认"
        } catch {
            guard generation == state.generation else { return }
            guard anchorMutation.accepts(ticket) else {
                // A rejected add has no new anchor to keep; an accepted add whose
                // old-anchor cleanup failed must keep its already-persisted new owner.
                if !added {
                    state.restoreAbandonedReplacement(from: previousState, pendingID: anchor.id,
                        expectedGeneration: generation, mutations: anchorMutation)
                }
                return
            }
            // A rejected replacement must leave the original visible anchor intact.
            // Cleanup failure after a successful add keeps the new anchor authoritative.
            if !added { state.restoreAnchor(from: previousState) }
            message = "锚点写入或旧锚点清理失败，请重试"
        }
    }

    func releaseAnchor() async {
        guard let id = state.anchorID else { return }
        let generation = state.generation
        #if DEBUG
        if state.simulated { state.removeAnchor(id); message = "已解除测试锚点"; return }
        #endif
        guard let world, let ticket = anchorMutation.begin() else { message = "正在更新位置，请稍候"; return }
        defer { anchorMutation.finish(ticket) }
        do {
            try await world.removeAnchor(forID: id)
            guard generation == state.generation, anchorMutation.accepts(ticket) else { return }
            state.removeAnchor(id); persistence.remove(id, for: persistenceProfile)
            if state.canPlace { message = "已解除锚定，可自由摆放" }
        } catch {
            guard generation == state.generation, anchorMutation.accepts(ticket) else { return }
            message = "解除锚定失败，请重试"
        }
    }
    func stop() {
        #if DEBUG
        simulatedUserPose = nil; simulatedPoseContinuous = false
        #endif
        meshWorkers.values.forEach { $0.cancel() }; meshWorkers = [:]
        roomMeshEntities = [:]; reconstruction.stop(); sceneReconstruction = nil
        anchorMutation.invalidate()
        workers.forEach { $0.cancel() }; workers = []
        session?.stop(); session = nil; world = nil; planeDetection = nil
        state.stop(); message = "房间识别已关闭"
    }
    private func resumeRoomReconstruction() {
        guard reconstruction.phase == .lost else { return }
        // Renderer caches must recover with the map, otherwise one fresh chunk
        // would re-enable occlusion from stale chunks that no longer exist.
        meshWorkers.values.forEach { $0.cancel() }; meshWorkers = [:]
        roomMeshEntities = [:]; reconstruction.resume(); onRoomMeshChanged?()
    }
    private func prepareRoomMesh(_ anchor: MeshAnchor, generation: Int) {
        guard reconstruction.acceptsUpdates else { return }
        let snapshot: SpatialRoomMesh
        do { snapshot = try SpatialRoomMeshLoader.snapshot(anchor) }
        catch { reconstruction.interrupt(.failed); onRoomMeshChanged?(); return }
        // ARKit can report an unchanged chunk; it must not repeatedly cancel walking.
        guard reconstruction.meshes[anchor.id] != snapshot else { return }
        guard let ticket = reconstruction.begin(anchor.id) else { onRoomMeshChanged?(); return }
        meshWorkers[anchor.id]?.cancel(); onRoomMeshChanged?()
        meshWorkers[anchor.id] = Task { [weak self] in
            guard let self else { return }
            do { _ = try await self.publishRoomMesh(snapshot, ticket: ticket, generation: generation) }
            catch {
                guard self.reconstruction.accepts(ticket) else { return }
                self.reconstruction.interrupt(.failed); self.onRoomMeshChanged?()
            }
            if self.reconstruction.accepts(ticket) { self.meshWorkers[anchor.id] = nil }
        }
    }
    private func publishRoomMesh(_ mesh: SpatialRoomMesh, ticket: SpatialRoomMeshState.Ticket, generation: Int) async throws -> Bool {
        let entity = try await SpatialRoomMeshLoader.entity(mesh)
        guard !Task.isCancelled, generation == state.generation, reconstruction.accepts(ticket) else { return false }
        roomMeshEntities[mesh.id] = entity
        guard reconstruction.commit(mesh, ticket: ticket) else {
            roomMeshEntities[mesh.id] = nil; reconstruction.interrupt(.failed); onRoomMeshChanged?(); return false
        }
        onRoomMeshChanged?()
        return true
    }
    private func removeRoomMesh(_ id: UUID) {
        meshWorkers[id]?.cancel(); meshWorkers[id] = nil
        roomMeshEntities[id] = nil; reconstruction.remove(id)
        onRoomMeshChanged?()
    }

    private func cleanAbandonedAnchor(_ id: UUID, world: WorldTrackingProvider) async {
        // Remember before awaiting: an interrupted session may be unable to remove
        // the anchor it just accepted, and ARKit persists accepted anchors.
        persistence.queueCleanup(id, pending: true)
        do { try await world.removeAnchor(forID: id); persistence.queueCleanup(id, pending: false) }
        catch { /* Retry this owned ID when a later session is running. */ }
    }

    private func consumeAnchor(id: UUID, transform: simd_float4x4, tracked: Bool) {
        guard id == state.anchorID, ![.denied, .failed, .stopped, .unsupported].contains(state.phase) else { return }
        let providersReady = state.simulated || (world?.state == .running && planeDetection?.state == .running)
        let positionTracked = tracked && providersReady
        state.updateAnchor(id: id, transform: transform, tracked: positionTracked)
        if positionTracked {
            onPlacement?(transform)
            message = state.simulated ? "测试锚点已就绪（模拟数据）" :
                (state.surfaces.isEmpty ? "位置已恢复，请环顾以重新确认脚下平面" : "位置已锚定")
        }
        else { message = "锚点跟踪中断，位置保持；恢复后继续"; onTrackingLost?() }
    }
    #if DEBUG
    func loadRoomMeshFixtures(navigation: Bool = false, frontSupport: Float = -0.8) async {
        loadSimulatorFixtures()
        reconstruction.start(enabled: true, supported: true, simulated: true)
        // Put the navigation obstacle mid-route; the close occlusion card can
        // invalidate the starting footprint after conservative grid inflation.
        let obstacleZ: Float = navigation ? -2.8 : -3.4
        var vertices = [SIMD3<Float>(-0.7, 0, obstacleZ), SIMD3<Float>(0.7, 0, obstacleZ),
            SIMD3<Float>(0.7, 1, obstacleZ), SIMD3<Float>(-0.7, 1, obstacleZ)]
        var indices: [UInt32] = [0, 1, 2, 0, 2, 3]
        if navigation {
            vertices += [SIMD3<Float>(-3, 0, -6), SIMD3<Float>(3, 0, -6), SIMD3<Float>(3, 0, frontSupport), SIMD3<Float>(-3, 0, frontSupport)]
            indices += [4, 5, 6, 4, 6, 7]
        }
        let mesh = SpatialRoomMesh(id: UUID(), vertices: vertices, indices: indices, transform: matrix_identity_float4x4)
        await installRoomMeshFixture(mesh)
        message = "测试房间网格（模拟数据，非房间扫描）"
    }
    private func installRoomMeshFixture(_ mesh: SpatialRoomMesh) async {
        guard let ticket = reconstruction.begin(mesh.id) else { return }
        onRoomMeshChanged?()
        do { _ = try await publishRoomMesh(mesh, ticket: ticket, generation: state.generation) }
        catch { reconstruction.interrupt(.failed); onRoomMeshChanged?() }
    }
    func addRoomMeshFixtureObstacle(centre: SIMD2<Float> = SIMD2<Float>(0, -2.5)) async {
        guard reconstruction.simulated else { return }
        let obstacle = SpatialRoomMesh(id: UUID(), vertices: [SIMD3<Float>(centre.x - 0.4, 0, centre.y), SIMD3<Float>(centre.x + 0.4, 0, centre.y),
            SIMD3<Float>(centre.x + 0.4, 1.5, centre.y), SIMD3<Float>(centre.x - 0.4, 1.5, centre.y)], indices: [0, 1, 2, 0, 2, 3], transform: matrix_identity_float4x4)
        await installRoomMeshFixture(obstacle)
    }
    func removeRoomMeshFixtures() {
        guard reconstruction.simulated else { return }
        for id in Array(roomMeshEntities.keys) { removeRoomMesh(id) }
    }
    func interruptRoomMeshFixtures() {
        guard reconstruction.simulated else { return }
        reconstruction.interrupt(.lost); onRoomMeshChanged?()
    }
    func resumeRoomMeshFixtures() {
        guard reconstruction.simulated else { return }
        resumeRoomReconstruction()
    }
    func loadSimulatorFixtures(tableExtent: SIMD2<Float> = SIMD2<Float>(1.2, 0.9)) {
        stop(); state.start(simulated: true); state.setPhase(.searching)
        var floor = matrix_identity_float4x4; floor.columns.3 = SIMD4<Float>(0, 0, -2.5, 1)
        var table = floor; table.columns.3 = SIMD4<Float>(1.2, 0.75, -2.5, 1)
        state.update(SpatialSurface(id: UUID(), kind: .floor, transform: floor, extent: SIMD2<Float>(5, 5)))
        state.update(SpatialSurface(id: UUID(), kind: .table, transform: table, extent: tableExtent))
        message = "测试地面／桌面（模拟数据，非房间识别）"
    }
    func simulateInterruptedReplacementFailure() async -> Bool {
        guard state.simulated, let oldID = state.anchorID, let ticket = anchorMutation.begin() else { return false }
        let previous = state, generation = state.generation, pendingID = UUID()
        state.expectAnchor(pendingID, preserveTransform: true)
        interrupt(.denied, message: "测试许可中断（模拟数据）")
        await Task.yield()
        let restored = state.restoreAbandonedReplacement(from: previous, pendingID: pendingID,
            expectedGeneration: generation, mutations: anchorMutation)
        anchorMutation.finish(ticket)
        return restored && state.anchorID == oldID && state.anchorTransform == previous.anchorTransform && state.phase == .denied
    }
    func simulateProviderResume() {
        guard state.simulated else { return }
        if state.resumeProvider() { message = "测试 provider 已恢复（模拟数据）" }
    }
    func loadOverlappingFloorFixtures() {
        guard state.simulated else { return }
        for id in Array(state.surfaces.keys) { state.removeSurface(id) }
        // Full-body insets overlap; neither observation covers the entire route.
        for centreZ: Float in [-4, -2] {
            var transform = matrix_identity_float4x4
            transform.columns.3.z = centreZ
            state.update(SpatialSurface(id: UUID(), kind: .floor, transform: transform,
                                        extent: SIMD2<Float>(6, 4)))
        }
        message = "重叠地面测试（模拟数据，非房间扫描）"
    }
    func simulateSurfaceUpdate(_ surface: SpatialSurface) {
        guard state.simulated else { return }
        state.update(surface)
    }
    func simulateInterruption(_ phase: SpatialTrackingState.Phase) {
        guard state.simulated else { return }
        interrupt(phase, message: "测试跟踪中断（模拟数据）")
    }
    func simulateTracking(tracked: Bool) {
        guard state.simulated, let id = state.anchorID, let transform = state.anchorTransform else { return }
        consumeAnchor(id: id, transform: transform, tracked: tracked)
    }
    #endif
}
