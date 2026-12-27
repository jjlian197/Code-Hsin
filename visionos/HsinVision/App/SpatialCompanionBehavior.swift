import Foundation
import simd

/// An activity region is a budgeted calculation domain, not evidence of floor support.
struct SpatialActivityRegion: Equatable {
    let lower: SIMD2<Float>
    let upper: SIMD2<Float>
    // The manual 1.5m near target needs room for the measured body footprint.
    // This is only the computation domain; observed floor support is still required.
    static let legacy = SpatialActivityRegion(lower: SIMD2<Float>(-3, -6), upper: SIMD2<Float>(3, 0))
    var valid: Bool {
        [lower.x, lower.y, upper.x, upper.y].allSatisfy { $0.isFinite && abs($0) <= 10_000 } &&
            upper.x > lower.x && upper.y > lower.y && upper.x - lower.x <= 12 && upper.y - lower.y <= 12
    }
    func contains(_ position: SIMD3<Float>, margin: Float = 0) -> Bool {
        valid && margin.isFinite && margin >= 0 && position.x.isFinite && position.y.isFinite && position.z.isFinite &&
            position.x >= lower.x + margin && position.x < upper.x - margin &&
            position.z >= lower.y + margin && position.z < upper.y - margin
    }
    static func around(_ position: SIMD3<Float>, radius: Float = 4) -> SpatialActivityRegion {
        let centre = SIMD2<Float>(floorf(position.x * 5) / 5, floorf(position.z * 5) / 5)
        return SpatialActivityRegion(lower: centre - SIMD2<Float>(repeating: radius), upper: centre + SIMD2<Float>(repeating: radius))
    }
}

struct SpatialUserPose {
    let position: SIMD3<Float>
    let forward: SIMD2<Float>
    let timestamp: Double
    func fresh(at now: Double) -> Bool {
        now.isFinite && timestamp.isFinite && now >= timestamp - 0.05 && now - timestamp <= 0.25 &&
            [position.x, position.y, position.z, forward.x, forward.y].allSatisfy(\.isFinite) && simd_length(forward) > 0.5
    }
    func distance(toSegmentFrom start: SIMD3<Float>, to end: SIMD3<Float>) -> Float {
        let first = SIMD2<Float>(start.x, start.z), last = SIMD2<Float>(end.x, end.z)
        let user = SIMD2<Float>(position.x, position.z), delta = last - first
        let lengthSquared = simd_length_squared(delta)
        let fraction = lengthSquared > 1e-8 ? min(1, max(0, simd_dot(user - first, delta) / lengthSquared)) : 0
        return simd_distance(user, first + delta * fraction)
    }
}

/// Produces high-level proposals only. Navigation and the per-frame collision gate
/// must accept them before the locomotion controller can move the rendered model.
struct SpatialCompanionBehavior {
    enum Mode: String { case stopped, follow, patrol, moveTo }
    enum Phase: String { case stopped, waiting, planning, moving, blocked, paused, completed }
    struct Ticket: Equatable { let generation: Int; let serial: Int }
    enum Action { case none, halt, plan(SIMD3<Float>, Ticket) }
    private(set) var mode: Mode = .stopped
    private(set) var phase: Phase = .stopped
    private(set) var generation = 0
    private(set) var reason = "陪伴移动已停止"
    private(set) var plans = 0
    private(set) var distance: Float = 1.5
    private var pending: Ticket?
    private var stableUser: SIMD2<Float>?
    private var stableSince = 0.0
    private var lastPlan = -Double.infinity
    private var destination: SIMD3<Float>?
    private var destinationUser: SIMD2<Float>?
    private var patrolPoints: [SIMD3<Float>] = []
    private var patrolIndex = 0
    private var dwellUntil = 0.0
    private var dwellSeconds = 2.0
    private(set) var patrolVisits = 0

    mutating func go(to point: SIMD3<Float>) {
        stop()
        guard [point.x, point.y, point.z].allSatisfy(\.isFinite) else { reason = "目标无效"; return }
        mode = .moveTo; phase = .waiting; destination = point; reason = "等待规划目标路线"
    }

    @discardableResult
    mutating func patrol(points: [SIMD3<Float>], dwell: Double) -> Bool {
        stop()
        guard (2...6).contains(points.count), points.allSatisfy({ point in
            [point.x, point.y, point.z].allSatisfy(\.isFinite)
        }), points.enumerated().allSatisfy({ index, point in
            abs(point.y - points[0].y) <= 0.02 && points.prefix(index).allSatisfy { simd_distance($0, point) >= 0.5 }
        }), dwell.isFinite, dwell >= 0.5, dwell <= 10 else {
            reason = "巡游需要 2–6 个有效停留点和有效停留时间"; return false
        }
        patrolPoints = points; dwellSeconds = dwell; patrolVisits = 0
        mode = .patrol; phase = .waiting; reason = "巡游已准备"
        return true
    }

    mutating func follow(distance: Float) {
        stop()
        self.distance = distance.isFinite ? min(3, max(1, distance)) : 1.5
        mode = .follow; phase = .waiting; reason = "等待用户位置稳定"
    }
    mutating func stop(reason: String = "陪伴移动已停止") {
        generation += 1; mode = .stopped; phase = .stopped; self.reason = reason
        pending = nil; stableUser = nil; destination = nil; destinationUser = nil; lastPlan = -.infinity
        patrolPoints = []; patrolIndex = 0; dwellUntil = 0
    }
    mutating func pause(_ reason: String) {
        generation += 1; pending = nil; phase = .paused; self.reason = reason
    }
    private mutating func cancelPending() {
        if pending != nil { generation += 1; pending = nil }
    }
    @discardableResult
    mutating func complete(_ ticket: Ticket, accepted: Bool) -> Bool {
        guard mode != .stopped, pending == ticket, ticket.generation == generation else { return false }
        pending = nil
        phase = accepted ? .moving : .blocked
        if mode == .moveTo { reason = accepted ? "正在前往停留点" : "没有前往目标的安全路线" }
        else if mode == .patrol { reason = accepted ? "正在巡游" : "巡游路线受阻，请重新开始" }
        else { reason = accepted ? "正在跟随" : "没有安全路线，请换个位置后重新跟随" }
        return true
    }
    mutating func update(now: Double, user: SpatialUserPose?, position: SIMD3<Float>, moving: Bool,
                         bodyRadius: Float) -> Action {
        guard mode != .stopped, phase != .paused, phase != .blocked, phase != .completed else { return .none }
        guard let user, user.fresh(at: now), [position.x, position.y, position.z, bodyRadius].allSatisfy(\.isFinite), bodyRadius >= 0 else {
            pause("头显位置不可用，已暂停；恢复后请重新开启陪伴移动"); return .halt
        }
        let horizontal = SIMD2<Float>(position.x - user.position.x, position.z - user.position.z)
        let separation = simd_length(horizontal)
        if mode == .moveTo {
            guard separation >= max(0.75, bodyRadius + 0.35) else { pause("用户靠近，移动已暂停"); return .halt }
            guard !moving, pending == nil, let destination else { return .none }
            if phase == .moving {
                guard simd_distance(destination, position) <= 0.06 else { pause("未到达目标，移动已暂停"); return .halt }
                phase = .completed; reason = "已实际到达停留点"; return .none
            }
            plans += 1
            let ticket = Ticket(generation: generation, serial: plans)
            pending = ticket; phase = .planning; reason = "正在规划目标路线"
            return .plan(destination, ticket)
        }
        if mode == .patrol {
            if separation < max(0.75, bodyRadius + 0.35) {
                pause("用户靠近，巡游已暂停"); return .halt
            }
            guard !moving, pending == nil else { return .none }
            if phase == .moving {
                guard let destination, simd_distance(destination, position) <= 0.06 else {
                    pause("未到达停留点，巡游已暂停"); return .halt
                }
                patrolVisits += 1; patrolIndex = (patrolIndex + 1) % patrolPoints.count
                dwellUntil = now + dwellSeconds; phase = .waiting; reason = "巡游停留中"
                return .none
            }
            guard now >= dwellUntil else { return .none }
            plans += 1; destination = patrolPoints[patrolIndex]
            let ticket = Ticket(generation: generation, serial: plans)
            pending = ticket; phase = .planning; reason = "正在规划下一停留点"
            return .plan(patrolPoints[patrolIndex], ticket)
        }
        let userPosition = SIMD2<Float>(user.position.x, user.position.z)
        if stableUser == nil || simd_distance(stableUser!, userPosition) > 0.15 {
            stableUser = userPosition; stableSince = now
        }
        // A user approaching the model always wins over a previously safe route.
        // Never back blindly into unobserved space to preserve a numerical distance.
        if separation < max(0.75, bodyRadius + 0.35) || separation <= distance - 0.15 {
            cancelPending()
            phase = .waiting; reason = "距离已合适，保持原位"; destination = nil
            return moving ? .halt : .none
        }
        if !moving && separation <= distance + 0.35 {
            cancelPending()
            phase = .waiting; reason = "距离已合适，保持原位"; return .none
        }
        // Taking a detour changes the model-to-user vector. Keep the accepted
        // stand point until the user moves, or the route would chase its own arc.
        if moving, let destinationUser, simd_distance(destinationUser, userPosition) < 0.3 { return .none }
        guard pending == nil, now - stableSince >= 0.3, now - lastPlan >= 0.8 else { return .none }
        let direction = separation > 1e-5 ? horizontal / separation : simd_normalize(user.forward)
        let point = userPosition + direction * max(distance, bodyRadius + 0.5)
        let goal = SIMD3<Float>(point.x, position.y, point.y)
        if moving, let destination, simd_distance(destination, goal) < 0.3 { return .none }
        plans += 1; lastPlan = now; destination = goal; destinationUser = userPosition
        let ticket = Ticket(generation: generation, serial: plans)
        pending = ticket; phase = .planning; reason = "正在规划跟随路线"
        return .plan(goal, ticket)
    }
}
