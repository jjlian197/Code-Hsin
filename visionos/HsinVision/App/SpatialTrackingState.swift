import Foundation
import simd

struct SpatialSurface: Identifiable {
    enum Kind: String { case floor, table }
    let id: UUID
    let kind: Kind
    let transform: simd_float4x4
    let extent: SIMD2<Float>
    /// Stable identity ordering avoids reshuffling hit targets while ARKit refines extents.
    func precedes(_ other: SpatialSurface) -> Bool {
        if kind != other.kind { return kind.rawValue < other.kind.rawValue }
        return id.uuidString < other.id.uuidString
    }
    func supports(radius: Float) -> Bool {
        radius.isFinite && radius >= 0 && extent.x.isFinite && extent.y.isFinite &&
        extent.x > radius * 2 && extent.y > radius * 2 &&
        (0..<4).allSatisfy({ axis in (0..<4).allSatisfy { transform[axis][$0].isFinite } }) &&
        abs(simd_determinant(transform)) > 1e-6
    }
    /// Each accepted interval keeps the entire body inside one observed rectangle.
    /// Joining overlapping intervals permits fragmented scans without filling unknown gaps.
    static func supportsSegment(from start: SIMD3<Float>, to goal: SIMD3<Float>,
                                radius: Float, surfaces: [SpatialSurface]) -> Bool {
        guard [start.x, start.y, start.z, goal.x, goal.y, goal.z].allSatisfy(\.isFinite),
              abs(start.y - goal.y) < 0.02 else { return false }
        for kind in [Kind.floor, .table] {
            let intervals = surfaces.filter { $0.kind == kind }.compactMap {
                $0.supportedInterval(from: start, to: goal, radius: radius)
            }.sorted { $0.lowerBound < $1.lowerBound }
            var covered: Float = 0
            for interval in intervals {
                guard interval.lowerBound <= covered + 1e-6 else { break }
                covered = max(covered, interval.upperBound)
                if covered >= 1 { return true }
            }
        }
        return false
    }
    private func supportedInterval(from start: SIMD3<Float>, to goal: SIMD3<Float>,
                                   radius: Float) -> ClosedRange<Float>? {
        guard supports(radius: radius) else { return nil }
        let inverse = simd_inverse(transform)
        let localStart = inverse * SIMD4<Float>(start, 1)
        let localGoal = inverse * SIMD4<Float>(goal, 1)
        guard abs(localStart.y) < 0.02, abs(localGoal.y) < 0.02 else { return nil }
        let half = extent / 2 - SIMD2<Float>(repeating: radius)
        var entry: Float = 0, exit: Float = 1
        for (origin, destination, bound) in [(localStart.x, localGoal.x, half.x),
                                            (localStart.z, localGoal.z, half.y)] {
            let direction = destination - origin
            if abs(direction) < 1e-7 {
                guard abs(origin) <= bound else { return nil }
            } else {
                let first = (-bound - origin) / direction
                let second = (bound - origin) / direction
                entry = max(entry, min(first, second))
                exit = min(exit, max(first, second))
                guard entry <= exit else { return nil }
            }
        }
        return entry...exit
    }
    /// Choose the closest supported point, keeping the standing body inside the extent.
    func placement(near position: SIMD3<Float>, radius: Float) -> simd_float4x4? {
        guard supports(radius: radius), position.x.isFinite, position.y.isFinite,
              position.z.isFinite else { return nil }
        let local = simd_inverse(transform) * SIMD4<Float>(position, 1)
        let half = extent / 2 - SIMD2<Float>(repeating: radius)
        let selected = SIMD4<Float>(min(half.x, max(-half.x, local.x)), 0,
                                   min(half.y, max(-half.y, local.z)), 1)
        var placement = matrix_identity_float4x4
        placement.columns.3 = transform * selected
        // Keep the character upright; the plane's in-plane yaw must not tip the body.
        let forward = transform.columns.2
        let yaw = atan2(forward.x, forward.z)
        let rotation = simd_float4x4(simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0)))
        placement.columns.0 = rotation.columns.0; placement.columns.1 = rotation.columns.1; placement.columns.2 = rotation.columns.2
        return placement
    }
}

/// Shared state for real ARKit updates and explicitly labelled simulator fixtures.
struct SpatialTrackingState {
    enum Phase: String { case stopped, requesting, searching, anchored, lost, denied, unsupported, failed }
    private(set) var phase: Phase = .stopped
    private(set) var surfaces: [UUID: SpatialSurface] = [:]
    private(set) var otherHorizontalSurfaceIDs: Set<UUID> = []
    private(set) var anchorID: UUID?
    private(set) var anchorTransform: simd_float4x4?
    private(set) var simulated = false
    private(set) var generation = 0
    mutating func start(simulated: Bool = false) {
        generation += 1; self.simulated = simulated; phase = .requesting; clearSurfaceObservations(); anchorTransform = nil; anchorID = nil
    }
    private var acceptsSurfaceUpdates: Bool { [.requesting, .searching, .anchored].contains(phase) }
    private mutating func clearSurfaceObservations() {
        surfaces = [:]; otherHorizontalSurfaceIDs = []
    }
    mutating func setPhase(_ phase: Phase) {
        self.phase = phase
        // A recovered anchor validates position, not pre-interruption support geometry.
        // Require a new plane observation before placement or walking can use it again.
        if !acceptsSurfaceUpdates { clearSurfaceObservations() }
    }
    var canPlace: Bool { phase == .searching || phase == .anchored }
    private var rejectsAnchorUpdates: Bool { [.denied, .failed, .stopped, .unsupported].contains(phase) }
    /// Revocation outranks later provider failures; every interruption invalidates pending writes.
    @discardableResult
    mutating func interrupt(_ interruption: Phase, mutations: inout SpatialAnchorMutationGate) -> Bool {
        guard [.denied, .failed, .lost].contains(interruption) else { return false }
        mutations.invalidate()
        guard phase != .stopped, phase != .unsupported,
              phase != .denied || interruption == .denied,
              phase != .failed || interruption == .denied || interruption == .failed else { return false }
        setPhase(interruption)
        return true
    }
    /// Without an owned anchor, resumed providers restore plane selection.
    /// An owned anchor still waits for an explicitly tracked anchor update.
    @discardableResult
    mutating func resumeProvider() -> Bool {
        guard phase == .lost, anchorID == nil else { return false }
        phase = .searching
        return true
    }
    var surfaceSummary: String {
        let floors = surfaces.values.filter { $0.kind == .floor }.count
        let tables = surfaces.count - floors
        let total = surfaces.count + otherHorizontalSurfaceIDs.count
        guard total > 0 else { return "尚未检测到水平面，请缓慢环顾地面和桌面" }
        return "已检测到水平面 \(total) 个：地面 \(floors)、桌面 \(tables)、其他或待分类 \(otherHorizontalSurfaceIDs.count)"
    }
    mutating func update(_ surface: SpatialSurface) {
        guard acceptsSurfaceUpdates else { return }
        otherHorizontalSurfaceIDs.remove(surface.id)
        surfaces[surface.id] = surface
    }
    /// Count unknown/other classifications without granting them placement or navigation support.
    mutating func observeOtherHorizontalSurface(_ id: UUID) {
        guard acceptsSurfaceUpdates else { return }
        surfaces.removeValue(forKey: id)
        otherHorizontalSurfaceIDs.insert(id)
    }
    mutating func removeSurface(_ id: UUID) {
        surfaces.removeValue(forKey: id)
        otherHorizontalSurfaceIDs.remove(id)
    }
    mutating func expectAnchor(_ id: UUID, preserveTransform: Bool = false) {
        guard !rejectsAnchorUpdates else { return }
        anchorID = id
        if !preserveTransform { anchorTransform = nil }
        phase = .searching
    }
    mutating func restoreAnchor(from previous: SpatialTrackingState) {
        anchorID = previous.anchorID; anchorTransform = previous.anchorTransform
        // A rollback restores ownership, never clears a newer interruption.
        if !rejectsAnchorUpdates { phase = previous.phase }
    }
    /// A late failed add owns only its still-pending placeholder, never a newer operation.
    @discardableResult
    mutating func restoreAbandonedReplacement(from previous: SpatialTrackingState, pendingID: UUID,
                                             expectedGeneration: Int, mutations: SpatialAnchorMutationGate) -> Bool {
        guard generation == expectedGeneration, !mutations.busy, anchorID == pendingID else { return false }
        let interruption = phase
        restoreAnchor(from: previous)
        phase = interruption
        return true
    }
    mutating func updateAnchor(id: UUID, transform: simd_float4x4, tracked: Bool) {
        guard id == anchorID, !rejectsAnchorUpdates else { return }
        if tracked { anchorTransform = transform; phase = .anchored }
        else { setPhase(.lost) } // Retain the last transform without claiming it is currently tracked.
    }
    mutating func removeAnchor(_ id: UUID) {
        guard anchorID == id else { return }
        anchorID = nil; anchorTransform = nil
        if !rejectsAnchorUpdates { phase = .searching }
    }
    mutating func stop() {
        generation += 1; phase = .stopped; clearSurfaceObservations(); anchorID = nil; anchorTransform = nil; simulated = false
    }
}

/// ARKit mutations can finish after permission, scene, or profile changes.
/// Serial admission plus unique tickets keeps those completions from owning new state.
struct SpatialAnchorMutationGate {
    private(set) var activeTicket: UUID?
    var busy: Bool { activeTicket != nil }
    mutating func begin() -> UUID? {
        guard !busy else { return nil }
        let ticket = UUID(); activeTicket = ticket; return ticket
    }
    func accepts(_ ticket: UUID) -> Bool { ticket == activeTicket }
    mutating func finish(_ ticket: UUID) {
        if accepts(ticket) { activeTicket = nil }
    }
    mutating func invalidate() { activeTicket = nil }
}
