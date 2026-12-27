import Foundation
import simd

@main
struct SpatialGoToChecks {
    static func user(_ now: Double) -> SpatialUserPose {
        SpatialUserPose(position: SIMD3<Float>(0, 1.6, 0), forward: SIMD2<Float>(0, -1), timestamp: now)
    }
    static func main() {
        var behavior = SpatialCompanionBehavior()
        let start = SIMD3<Float>(0, 0, -4), goal = SIMD3<Float>(-1.3, 0, -1.6)
        behavior.go(to: goal)
        precondition(behavior.phase == .waiting)
        guard case .plan(let target, let ticket) = behavior.update(now: 1, user: user(1), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        precondition(target == goal && behavior.complete(ticket, accepted: true))
        _ = behavior.update(now: 2, user: user(2), position: goal, moving: true, bodyRadius: 0.32)
        precondition(behavior.phase != .completed)
        _ = behavior.update(now: 3, user: user(3), position: start, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .paused)
        behavior.go(to: goal)
        guard case .plan(_, let next) = behavior.update(now: 4, user: user(4), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        _ = behavior.complete(next, accepted: true)
        _ = behavior.update(now: 5, user: user(5), position: goal, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .completed)
        _ = behavior.update(now: 6, user: user(6), position: goal, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .completed)
        behavior.stop()
        precondition(!behavior.complete(next, accepted: true) && behavior.mode == .stopped)
        print("PASS: named-goal planning, no acceptance-as-arrival, moving/unfinished refusal, actual completion and late cancellation")
    }
}
