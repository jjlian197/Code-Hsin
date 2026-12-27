import Foundation
import simd

@main
struct SpatialCompanionChecks {
    static func user(_ timestamp: Double, x: Float = 0, z: Float = 0) -> SpatialUserPose {
        SpatialUserPose(position: SIMD3<Float>(x, 1.6, z), forward: SIMD2<Float>(0, -1), timestamp: timestamp)
    }
    static func main() {
        var behavior = SpatialCompanionBehavior()
        let start = SIMD3<Float>(0, 0, -4)
        behavior.follow(distance: 1.5)
        if case .none = behavior.update(now: 1, user: user(1), position: start, moving: false, bodyRadius: 0.32) {} else { preconditionFailure() }
        guard case .plan(let goal, let ticket) = behavior.update(now: 1.31, user: user(1.31), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        precondition(simd_distance(goal, SIMD3<Float>(0, 0, -1.5)) < 1e-5)
        precondition(behavior.complete(ticket, accepted: true))
        precondition(!behavior.complete(ticket, accepted: true))
        // Head rotation and small position jitter must not repeatedly restart walking.
        for index in 0..<10 {
            let now = 1.4 + Double(index) * 0.1
            _ = behavior.update(now: now, user: user(now, x: 0.03), position: start, moving: true, bodyRadius: 0.32)
        }
        precondition(behavior.plans == 1)
        _ = behavior.update(now: 2.5, user: user(2.5), position: SIMD3<Float>(1.3, 0, -3.8), moving: true, bodyRadius: 0.32)
        precondition(behavior.plans == 1)
        if case .halt = behavior.update(now: 3, user: user(3, z: -3.5), position: start, moving: true, bodyRadius: 0.32) {} else { preconditionFailure() }
        precondition(behavior.phase == .waiting)
        _ = behavior.update(now: 4, user: nil, position: start, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .paused)
        _ = behavior.update(now: 5, user: user(5), position: start, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .paused)
        behavior.follow(distance: 2)
        _ = behavior.update(now: 6, user: user(6), position: start, moving: false, bodyRadius: 0.32)
        guard case .plan(_, let cancelled) = behavior.update(now: 6.31, user: user(6.31), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        behavior.stop()
        precondition(!behavior.complete(cancelled, accepted: true) && behavior.mode == .stopped)
        behavior.follow(distance: 1.5)
        _ = behavior.update(now: 8, user: user(8), position: start, moving: false, bodyRadius: 0.32)
        guard case .plan(_, let superseded) = behavior.update(now: 8.31, user: user(8.31), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        _ = behavior.update(now: 8.4, user: user(8.4, z: -3.5), position: start, moving: false, bodyRadius: 0.32)
        precondition(!behavior.complete(superseded, accepted: true))
        precondition(!user(1).fresh(at: 2) && !user(2).fresh(at: 1))
        precondition(abs(user(1).distance(toSegmentFrom: SIMD3<Float>(-1, 0, 0), to: SIMD3<Float>(1, 0, 0))) < 1e-6)
        precondition(abs(user(1).distance(toSegmentFrom: SIMD3<Float>(0, 0, -4), to: SIMD3<Float>(0, 0, -1.5)) - 1.5) < 1e-6)
        let shifted = SpatialActivityRegion.around(SIMD3<Float>(8, 0, 3))
        precondition(shifted.valid && shifted.contains(SIMD3<Float>(8, 0, 4)))
        precondition(!SpatialActivityRegion.legacy.contains(SIMD3<Float>(8, 0, 4)))
        precondition(!SpatialActivityRegion(lower: .zero, upper: SIMD2<Float>(1000, 1000)).valid)
        print("PASS: follow hysteresis/stability, target distance, jitter, too-close halt, stale/missing pose pause, explicit resume, duplicate/late completion, user exclusion and bounded region")
    }
}
