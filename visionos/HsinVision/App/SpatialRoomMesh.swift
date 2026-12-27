import Foundation
import simd

/// Local triangles and an explicit world transform are shared by rendering and navigation.
struct SpatialRoomMesh: Equatable {
    let id: UUID
    let vertices: [SIMD3<Float>]
    let indices: [UInt32]
    let transform: simd_float4x4
    var valid: Bool {
        !vertices.isEmpty && vertices.count <= 50_000 && !indices.isEmpty && indices.count <= 300_000 && indices.count % 3 == 0 &&
        vertices.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } &&
        indices.allSatisfy { Int($0) < vertices.count } &&
        (0..<4).allSatisfy { axis in (0..<4).allSatisfy { transform[axis][$0].isFinite } } &&
        abs(simd_determinant(transform)) > 1e-6 &&
        vertices.allSatisfy { vertex in
            let world = transform * SIMD4<Float>(vertex, 1)
            return world.x.isFinite && world.y.isFinite && world.z.isFinite
        }
    }
}

/// Per-mesh revisions prevent late generation from reviving removed or replaced room geometry.
struct SpatialRoomMeshState {
    enum Phase: String { case stopped, searching, ready, unsupported, lost, denied, failed }
    struct Ticket: Equatable { let id: UUID; let revision: Int; let generation: Int }
    private(set) var phase: Phase = .stopped
    private(set) var generation = 0
    private(set) var meshes: [UUID: SpatialRoomMesh] = [:]
    private var revisions: [UUID: Int] = [:]
    private(set) var simulated = false
    private(set) var mapRevision = 0
    private var pending = Set<UUID>()
    var canNavigate: Bool { phase == .ready && pending.isEmpty }
    mutating func start(enabled: Bool, supported: Bool, simulated: Bool = false) {
        generation += 1; mapRevision += 1; pending = []; meshes = [:]; revisions = [:]; self.simulated = simulated
        phase = !enabled ? .stopped : supported ? .searching : .unsupported
    }
    var acceptsUpdates: Bool { phase == .searching || phase == .ready }
    mutating func begin(_ id: UUID) -> Ticket? {
        guard acceptsUpdates else { return nil }
        guard revisions[id] != nil || revisions.count < 64 else { interrupt(.failed); return nil }
        let revision = (revisions[id] ?? 0) + 1
        revisions[id] = revision; pending.insert(id); mapRevision += 1
        return Ticket(id: id, revision: revision, generation: generation)
    }
    func accepts(_ ticket: Ticket) -> Bool {
        acceptsUpdates && ticket.generation == generation && revisions[ticket.id] == ticket.revision
    }
    @discardableResult mutating func commit(_ mesh: SpatialRoomMesh, ticket: Ticket) -> Bool {
        guard accepts(ticket), ticket.id == mesh.id, mesh.valid else { return false }
        let total = meshes.filter { $0.key != mesh.id }.values.reduce(mesh.indices.count) { $0 + $1.indices.count }
        let vertices = meshes.filter { $0.key != mesh.id }.values.reduce(mesh.vertices.count) { $0 + $1.vertices.count }
        guard total <= 600_000, vertices <= 200_000 else { interrupt(.failed); return false }
        meshes[mesh.id] = mesh; pending.remove(mesh.id); mapRevision += 1; phase = .ready
        return true
    }
    mutating func remove(_ id: UUID) {
        // Preserve a tombstone revision until session exit so an old ticket cannot match again.
        if let revision = revisions[id] { revisions[id] = revision + 1 }
        meshes.removeValue(forKey: id); pending.remove(id); mapRevision += 1
        if phase == .ready && meshes.isEmpty { phase = .searching }
    }
    mutating func interrupt(_ interruption: Phase) {
        guard [.lost, .denied, .failed].contains(interruption), acceptsUpdates || phase == .lost || phase == .failed || phase == .denied else { return }
        guard phase != .failed || interruption != .lost else { return }
        generation += 1; mapRevision += 1
        if phase != .denied || interruption == .denied { phase = interruption }
    }
    mutating func resume() {
        guard phase == .lost else { return }
        // New sensing must rebuild the map; retained geometry is not proof of recovery.
        start(enabled: true, supported: true, simulated: simulated)
    }
    mutating func stop() { start(enabled: false, supported: true) }
}
