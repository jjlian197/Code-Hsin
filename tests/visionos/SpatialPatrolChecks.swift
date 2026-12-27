import Foundation
import simd

@main
struct SpatialPatrolChecks {
    static func user(_ time: Double, at position: SIMD3<Float> = SIMD3<Float>(0, 1.6, 0)) -> SpatialUserPose {
        SpatialUserPose(position: position, forward: SIMD2<Float>(0, -1), timestamp: time)
    }
    static func main() {
        let first = SIMD3<Float>(-1, 0, -3), second = SIMD3<Float>(-1, 0, -2)
        let start = SIMD3<Float>(0, 0, -4)
        var behavior = SpatialCompanionBehavior()
        precondition(!behavior.patrol(points: [first], dwell: 2))
        precondition(!behavior.patrol(points: [first, first], dwell: 2))
        precondition(!behavior.patrol(points: [first, second + SIMD3<Float>(0, 0.75, 0)], dwell: 2))
        precondition(!behavior.patrol(points: Array(repeating: first, count: 7), dwell: 2))
        precondition(!behavior.patrol(points: [first, SIMD3<Float>(.nan, 0, 0)], dwell: 2))
        precondition(!behavior.patrol(points: [first, second], dwell: .infinity))
        precondition(behavior.patrol(points: [first, second], dwell: 2))
        guard case .plan(let target, let ticket) = behavior.update(now: 1, user: user(1), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        precondition(target == first && behavior.complete(ticket, accepted: true))
        _ = behavior.update(now: 2, user: user(2), position: first, moving: false, bodyRadius: 0.32)
        precondition(behavior.patrolVisits == 1 && behavior.phase == .waiting)
        if case .none = behavior.update(now: 3.99, user: user(3.99), position: first, moving: false, bodyRadius: 0.32) {} else { preconditionFailure() }
        guard case .plan(let next, let secondTicket) = behavior.update(now: 4.01, user: user(4.01), position: first, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        precondition(next == second && behavior.complete(secondTicket, accepted: true))
        _ = behavior.update(now: 5, user: user(5), position: second, moving: false, bodyRadius: 0.32)
        precondition(behavior.patrolVisits == 2)
        guard case .plan(let returning, let cancelled) = behavior.update(now: 7.01, user: user(7.01), position: second, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        precondition(returning == first)
        _ = behavior.update(now: 7.02, user: user(7.02, at: second + SIMD3<Float>(0, 1.6, 0.2)), position: second, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .paused && !behavior.complete(cancelled, accepted: true))
        _ = behavior.update(now: 8, user: user(8), position: second, moving: false, bodyRadius: 0.32)
        precondition(behavior.phase == .paused)
        precondition(behavior.patrol(points: [first, second], dwell: 1))
        guard case .plan(_, let blocked) = behavior.update(now: 9, user: user(9), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        precondition(behavior.complete(blocked, accepted: false) && behavior.phase == .blocked)
        let attempts = behavior.plans
        _ = behavior.update(now: 90, user: user(90), position: start, moving: false, bodyRadius: 0.32)
        precondition(behavior.plans == attempts && behavior.phase == .blocked)
        precondition(behavior.patrol(points: [first, second], dwell: 1))
        guard case .plan(_, let unfinished) = behavior.update(now: 91, user: user(91), position: start, moving: false, bodyRadius: 0.32) else { preconditionFailure() }
        _ = behavior.complete(unfinished, accepted: true)
        _ = behavior.update(now: 92, user: user(92), position: start, moving: false, bodyRadius: 0.32)
        precondition(behavior.patrolVisits == 0 && behavior.phase == .paused)
        behavior.stop()
        precondition(behavior.mode == .stopped && !behavior.complete(unfinished, accepted: true))
        print("PASS: patrol cycle, actual arrival, dwell deadline, bounded inputs, near-user pause, late-ticket refusal, blocked no-retry and manual cancellation")
    }
}
