import Foundation
import simd

/// Owns world motion only. Pose playback and physical scale belong to separate layers.
struct SpatialLocomotionController {
    enum Phase: String { case idle, turning, moving }
    private(set) var phase: Phase = .idle
    private(set) var position = SIMD3<Float>(0, 0, -4)
    private(set) var yaw: Float = 0
    private(set) var generation = 0
    private(set) var reason = "已停止"
    private(set) var travelled: Float = 0
    var speed: Float = 0.55
    private var target: SIMD3<Float>?
    private var targetYaw: Float?
    private var route: [SIMD3<Float>] = []
    private var demoStep = 0
    private var returnRoute: [SIMD3<Float>] = []
    var leftTurnCurve = SpatialTravelCurve(distances: [0, 1], times: [0, 1.16667])
    var rightTurnCurve = SpatialTravelCurve(distances: [0, 1], times: [0, 1.16667])
    private var turnOrigin: Float = 0
    private var turnDelta: Float = 0
    private var turnElapsed: Double = 0
    private(set) var turnSegment = 0
    private(set) var turnSampleTime: Double = 0
    private(set) var turnPoseGain: Float = 1
    var turnDirection: Float { turnDelta >= 0 ? 1 : -1 }
    var turnMagnitude: Float { abs(turnDelta) }
    var remainingDistance: Float { target.map { simd_distance(position, $0) } ?? 0 }
    var active: Bool { phase != .idle }

    mutating func synchronize(position: SIMD3<Float>, yaw: Float) {
        stop(reason: "摆放已更新")
        self.position = position; self.yaw = Self.wrap(yaw)
    }
    @discardableResult
    mutating func move(to destination: SIMD3<Float>, standing: Bool, waypoints: [SIMD3<Float>] = []) -> Bool {
        guard standing else { reason = "请先站起来"; return false }
        guard Self.finite(destination), waypoints.allSatisfy(Self.finite) else { reason = "目标无效"; return false }
        stop(reason: "开始移动")
        route = waypoints + [destination]
        beginNextLeg()
        return true
    }
    @discardableResult
    mutating func turn(to angle: Float, standing: Bool) -> Bool {
        guard standing, angle.isFinite else { reason = "请先站起来"; return false }
        stop(reason: "正在转身")
        beginTurn(to: angle)
        return true
    }
    mutating func stop(reason: String = "已停止") {
        generation += 1; phase = .idle; target = nil; targetYaw = nil; route = []; demoStep = 0; returnRoute = []
        self.reason = reason
    }
    mutating func reset() {
        stop(reason: "已回到起点"); position = SIMD3<Float>(0, 0, -4); yaw = 0; travelled = 0
    }
    mutating func startDemo(standing: Bool, startPosition: SIMD3<Float>? = nil, outbound: [SIMD3<Float>] = [], returning: [SIMD3<Float>] = []) -> Bool {
        guard standing else { reason = "请先站起来"; return false }
        if let startPosition {
            guard Self.finite(startPosition) else { return false }
            synchronize(position: startPosition, yaw: yaw)
        } else { reset() }
        _ = move(to: SIMD3<Float>(0, position.y, -1.5), standing: true, waypoints: outbound)
        returnRoute = returning
        demoStep = 1
        return true
    }
    mutating func advance(delta: Double) {
        guard delta.isFinite, delta > 0, active else { return }
        // A delayed frame never makes the character jump across the room.
        let step = Float(min(delta, 1.0 / 15))
        if phase == .turning, let angle = targetYaw {
            let curve = turnDirection > 0 ? leftTurnCurve : rightTurnCurve
            let duration = curve.times.last ?? 1.16667
            turnElapsed += Double(step)
            let segments = max(1, Int(ceil(turnMagnitude / (.pi / 2))))
            turnSegment = min(segments - 1, Int(turnElapsed / duration))
            let completedAngle = Float(turnSegment) * .pi / 2
            let segmentAngle = min(.pi / 2, max(0, turnMagnitude - completedAngle))
            turnSampleTime = min(duration, max(0, turnElapsed - Double(turnSegment) * duration))
            turnPoseGain = segmentAngle / (.pi / 2)
            yaw = Self.wrap(turnOrigin + turnDirection * (completedAngle + segmentAngle * Float(curve.value(atTime: turnSampleTime))))
            if turnMagnitude < 0.001 || turnElapsed >= duration * Double(segments) {
                yaw = angle; targetYaw = nil
                if target != nil { phase = .moving; reason = "正在行走" }
                else { finishLeg() }
            }
        } else if phase == .moving, let destination = target {
            let displacement = destination - position
            let distance = simd_length(displacement)
            let increment = min(distance, max(0.05, speed) * step)
            if distance > 1e-6 { position += displacement * (increment / distance); travelled += increment }
            if distance <= increment + 1e-6 { position = destination; target = nil; finishLeg() }
        }
    }
    private mutating func beginTurn(to angle: Float) {
        targetYaw = Self.wrap(angle)
        turnOrigin = yaw; turnDelta = Self.wrap(angle - yaw)
        turnElapsed = 0; turnSampleTime = 0; turnSegment = 0
        turnPoseGain = min(1, turnMagnitude / (.pi / 2))
        phase = .turning
    }
    private mutating func beginNextLeg() {
        guard !route.isEmpty else { finishLeg(); return }
        let destination = route.removeFirst()
        let displacement = destination - position
        if simd_length(displacement) < 0.001 { beginNextLeg(); return }
        target = destination
        beginTurn(to: atan2(displacement.x, displacement.z))
        reason = "正在朝向目标"
    }
    private mutating func finishLeg() {
        if !route.isEmpty { beginNextLeg(); return }
        if demoStep == 1 {
            demoStep = 2; beginTurn(to: .pi); reason = "正在转身返回"
        } else if demoStep == 2 {
            demoStep = 3; route = returnRoute + [SIMD3<Float>(0, position.y, -4)]; beginNextLeg()
        } else {
            demoStep = 0; phase = .idle; reason = "已到达"; target = nil; targetYaw = nil
        }
    }
    static func wrap(_ angle: Float) -> Float { atan2(sin(angle), cos(angle)) }
    private static func finite(_ point: SIMD3<Float>) -> Bool { point.x.isFinite && point.y.isFinite && point.z.isFinite }
}
