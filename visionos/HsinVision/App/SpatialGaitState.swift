import Foundation
import simd

/// Transfer support continuously, then release the previous step's compensation.
/// Carrying that offset into every new plant pins the body at its correction limit.
struct SpatialStanceLock {
    private var plantedFoot: Int?
    private var plantedPosition: SIMD3<Float>?
    private var handoffStarted: Double?
    private var handoffCorrection = SIMD3<Float>.zero
    private var lastTimestamp: Double?
    private static let handoffSeconds = 0.18
    private(set) var correction = SIMD3<Float>.zero
    private(set) var slip: Float = 0
    private(set) var switches = 0
    private(set) var maximumSwitchJump: Float = 0

    mutating func update(feet: [SIMD3<Float>], at timestamp: Double) -> SIMD3<Float> {
        guard timestamp.isFinite, timestamp >= (lastTimestamp ?? timestamp), feet.count == 2,
              feet.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return correction }
        lastTimestamp = timestamp
        var selected = plantedFoot ?? (feet[0].y < feet[1].y ? 0 : 1)
        if feet[1 - selected].y < feet[selected].y - 0.012 { selected = 1 - selected }
        let switched = plantedFoot != nil && plantedFoot != selected
        let previousCorrection = correction
        if plantedFoot != selected {
            plantedFoot = selected
            // The new foot plants at its authored position. Preserve continuity
            // only during handoff, rather than inheriting a permanent body offset.
            plantedPosition = feet[selected]
            handoffCorrection = correction
            handoffStarted = switched ? timestamp : nil
        }
        guard let plantedPosition else { return correction }
        correction = plantedPosition - feet[selected]
        correction.y = 0
        if let handoffStarted {
            let progress = Float(min(1, (timestamp - handoffStarted) / Self.handoffSeconds))
            let smooth = progress * progress * (3 - 2 * progress)
            correction += handoffCorrection * (1 - smooth)
            if progress >= 1 { self.handoffStarted = nil; handoffCorrection = .zero }
        }
        let length = simd_length(correction)
        if length > 0.08 { correction *= 0.08 / length }
        slip = simd_length(SIMD2<Float>(plantedPosition.x - feet[selected].x - correction.x,
                                      plantedPosition.z - feet[selected].z - correction.z))
        if switched {
            switches += 1
            maximumSwitchJump = max(maximumSwitchJump, simd_distance(previousCorrection, correction))
        }
        return correction
    }
}

/// Shared gait phases; distance-driven callers own phase boundaries and immediate cancellation.
struct SpatialGaitState {
    enum Phase: String { case idle, starting, walking, stopping }
    private(set) var phase: Phase = .idle
    private(set) var elapsed: Double = 0
    var startDuration = 1.86667
    var stopDuration = 1.53333
    var clipName: String? {
        switch phase {
        case .idle: return nil
        case .starting: return "locomotion_start"
        case .walking: return "locomotion_walk"
        case .stopping: return "locomotion_stop"
        }
    }
    mutating func request(moving: Bool) {
        if moving && (phase == .idle || phase == .stopping) { phase = .starting; elapsed = 0 }
        else if !moving && (phase == .starting || phase == .walking) { phase = .stopping; elapsed = 0 }
    }
    mutating func advance(delta: Double) {
        guard delta.isFinite && delta >= 0 else { return }
        elapsed += min(delta, 1.0 / 15)
        if phase == .starting && elapsed >= startDuration { phase = .walking; elapsed = 0 }
        else if phase == .stopping && elapsed >= stopDuration { phase = .idle; elapsed = 0 }
    }
    mutating func walk() { phase = .walking; elapsed = 0 }
    mutating func cancel() { phase = .idle; elapsed = 0 }
}

/// Invert cumulative travel without advancing stationary portions on a separate clock.
struct SpatialTravelCurve {
    let distances: [Double]
    let times: [Double]
    var valid: Bool {
        distances.count == times.count && times.count >= 2 && distances.first == 0 && times.first == 0 &&
        distances.allSatisfy { $0.isFinite && $0 >= 0 } && times.allSatisfy { $0.isFinite } &&
        zip(distances, distances.dropFirst()).allSatisfy { $0.1 >= $0.0 } &&
        zip(times, times.dropFirst()).allSatisfy { $0.1 > $0.0 }
    }
    func value(atTime time: Double) -> Double {
        guard valid, time.isFinite else { return 0 }
        let selected = min(times.last ?? 0, max(0, time))
        var upper = 1
        while upper < times.count - 1 && times[upper] < selected { upper += 1 }
        let lower = upper - 1
        let fraction = (selected - times[lower]) / (times[upper] - times[lower])
        return distances[lower] + (distances[upper] - distances[lower]) * fraction
    }
    func time(at distance: Double) -> Double {
        guard valid, distance.isFinite, let total = distances.last, total > 0 else { return 0 }
        let selected = min(total, max(0, distance))
        if selected >= total { return times.last ?? 0 }
        var upper = 1
        while upper < distances.count - 1 && distances[upper] < selected { upper += 1 }
        let lower = upper - 1, span = distances[upper] - distances[lower]
        return times[lower] + (times[upper] - times[lower]) * (span > 0 ? (selected - distances[lower]) / span : 0)
    }
}

/// Contact-distance plateaus describe a weight transfer, not missing animation.
/// Inverting them jumps over those poses. A phase clock traverses every pose while
/// retaining distance-based phase completion and exact stop endpoints.
enum SpatialPhaseClock {
    static func time(distance: Double, totalDistance: Double, start: Double, end: Double) -> Double {
        guard [distance, totalDistance, start, end].allSatisfy(\.isFinite),
              totalDistance > 0, start >= 0, end >= start else { return start.isFinite ? start : 0 }
        let progress = min(1, max(0, distance / totalDistance))
        return start + (end - start) * progress
    }
}

/// Compare both legs, treating q and -q as the same rotation.
/// Cloth and facial joints must not influence which foot phase is selected.
struct SpatialGaitPoseMatcher {
    static func meanSquaredAngle(_ reference: [SIMD4<Float>], _ candidate: [SIMD4<Float>]) -> Double {
        guard !reference.isEmpty, reference.count == candidate.count else { return .infinity }
        var squaredAngles = 0.0
        for (left, right) in zip(reference, candidate) {
            let leftLength = simd_length(left), rightLength = simd_length(right)
            guard leftLength.isFinite, rightLength.isFinite, leftLength > 0.0001, rightLength > 0.0001 else { return .infinity }
            let dot = min(1, abs(simd_dot(left / leftLength, right / rightLength)))
            let angle = 2 * acos(Double(dot))
            squaredAngles += angle * angle
        }
        return squaredAngles / Double(reference.count)
    }
}
