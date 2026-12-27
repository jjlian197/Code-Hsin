import Foundation
import simd

private func boundedPanelValue(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
    value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
}

/// UI placement is independent of role placement and animation coordinates.
struct SpatialPanelLayout: Codable, Equatable {
    var x: Double = -0.65
    var y: Double = 0.95
    var z: Double = -1.8
    var scale: Double = 0.85
    static let storageKey = "spatial.panel.layout.v1"

    var constrained: Self {
        // Room coordinates can be behind the entry origin after the user walks.
        return Self(x: boundedPanelValue(x, -100...100, -0.65),
                    y: boundedPanelValue(y, -5...20, 0.95),
                    z: boundedPanelValue(z, -100...100, -1.8),
                    scale: boundedPanelValue(scale, 0.7...1.4, 0.85))
    }
    var position: SIMD3<Float> {
        let safe = constrained
        return SIMD3(Float(safe.x), Float(safe.y), Float(safe.z))
    }
    /// Only the position is recalled; the user's readable size is preserved.
    var recalled: Self { Self(scale: constrained.scale) }
    func translated(by translation: SIMD3<Float>) -> Self {
        Self(x: x + Double(translation.x), y: y + Double(translation.y),
             z: z + Double(translation.z), scale: scale).constrained
    }
    static func load(defaults: UserDefaults = .standard) -> Self {
        guard let bytes = defaults.data(forKey: storageKey),
              let saved = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self() }
        return saved.constrained
    }
    func save(defaults: UserDefaults = .standard) {
        guard let bytes = try? JSONEncoder().encode(constrained) else { return }
        defaults.set(bytes, forKey: Self.storageKey)
    }
}

/// Follow offsets use the viewer's horizontal frame, not the room's entry origin.
struct SpatialPanelFollowing: Codable, Equatable {
    var enabled = true
    var x: Double = -0.65
    var y: Double = -0.55
    var distance: Double = 1.8
    static let storageKey = "spatial.panel.following.v1"
    var constrained: Self {
        return Self(enabled: enabled, x: boundedPanelValue(x, -3...3, -0.65), y: boundedPanelValue(y, -1.5...0.4, -0.55),
                    distance: boundedPanelValue(distance, 0.8...4, 1.8))
    }
    func target(for viewer: SpatialUserPose) -> SIMD3<Float> {
        let safe = constrained, forward = simd_normalize(viewer.forward)
        let right = SIMD3<Float>(-forward.y, 0, forward.x)
        return viewer.position + right * Float(safe.x) + SIMD3<Float>(0, Float(safe.y), 0) +
            SIMD3<Float>(forward.x, 0, forward.y) * Float(safe.distance)
    }
    func capturing(_ position: SIMD3<Float>, relativeTo viewer: SpatialUserPose) -> Self {
        let delta = position - viewer.position, forward = simd_normalize(viewer.forward)
        let right = SIMD3<Float>(-forward.y, 0, forward.x)
        return Self(enabled: enabled, x: Double(simd_dot(delta, right)), y: Double(delta.y),
                    distance: Double(simd_dot(delta, SIMD3<Float>(forward.x, 0, forward.y)))).constrained
    }
    static func load(defaults: UserDefaults = .standard) -> Self {
        guard let bytes = defaults.data(forKey: storageKey), let saved = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self() }
        return saved.constrained
    }
    func save(defaults: UserDefaults = .standard) {
        guard let bytes = try? JSONEncoder().encode(constrained) else { return }
        defaults.set(bytes, forKey: Self.storageKey)
    }
}

/// Render-only state: following must not publish SwiftUI state or save every frame.
struct SpatialPanelFollower {
    private(set) var position: SIMD3<Float>?
    private(set) var orientation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
    private(set) var viewer: SpatialUserPose?
    private var waitingForInitialViewer = true
    var dragging = false
    mutating func reset(at position: SIMD3<Float>? = nil) { self.position = position; waitingForInitialViewer = position == nil }
    mutating func recallWhenTracked() { waitingForInitialViewer = true }
    mutating func drag(to position: SIMD3<Float>) {
        guard [position.x, position.y, position.z].allSatisfy(\.isFinite) else { return }
        self.position = position
    }
    @discardableResult
    mutating func update(layout: SpatialPanelLayout, following: SpatialPanelFollowing,
                         viewer: SpatialUserPose?, now: Double, delta: Double) -> Bool {
        if position == nil { position = layout.position }
        if !following.enabled && !dragging { position = layout.position }
        guard let viewer, viewer.fresh(at: now) else { return false }
        self.viewer = viewer
        if following.enabled && waitingForInitialViewer && !dragging {
            position = following.target(for: viewer); waitingForInitialViewer = false
        }
        guard !dragging, delta.isFinite, delta > 0, var position else { return true }
        let step = Float(min(delta, 0.05))
        if following.enabled {
            let target = following.target(for: viewer)
            let displacement = target - position, length = simd_length(displacement)
            // A small dead zone filters walking bob; capped catch-up avoids a jump
            // after a tracking gap or a large movement of the viewer.
            if length > 0.06 {
                let fraction = min(1 - expf(-step / 0.25), 2 * step / length)
                position += displacement * fraction
                self.position = position
            }
        }
        let towardsViewer = SIMD2<Float>(viewer.position.x - position.x, viewer.position.z - position.z)
        if simd_length(towardsViewer) > 0.05 {
            let facing = simd_quatf(angle: atan2(towardsViewer.x, towardsViewer.y), axis: SIMD3<Float>(0, 1, 0))
            orientation = simd_slerp(orientation, facing, 1 - expf(-step / 0.10))
        }
        return true
    }
}
