import Foundation
import simd

@main struct SpatialLocomotionChecks {
    static func main() {
        var movement = SpatialLocomotionController()
        precondition(!movement.move(to: .zero, standing: false))
        precondition(!movement.move(to: SIMD3<Float>(.nan, 0, 0), standing: true))
        precondition(movement.startDemo(standing: true))
        var reachedNear = false, turnedBack = false
        for _ in 0..<1500 {
            movement.advance(delta: 1.0 / 30)
            if simd_distance(movement.position, SIMD3<Float>(0, 0, -1.5)) < 0.02 { reachedNear = true }
            if reachedNear && abs(abs(movement.yaw) - .pi) < 0.035 { turnedBack = true }
        }
        precondition(reachedNear && turnedBack && !movement.active)
        precondition(simd_distance(movement.position, SIMD3<Float>(0, 0, -4)) < 0.02)
        precondition(abs(movement.travelled - 5) < 0.001)
        movement.reset()
        _ = movement.move(to: SIMD3<Float>(0, 0, -1.5), standing: true)
        movement.advance(delta: 10)
        precondition(simd_distance(movement.position, SIMD3<Float>(0, 0, -4)) < 0.04)
        movement.stop()
        let stopped = movement.position
        for _ in 0..<100 { movement.advance(delta: 1) }
        precondition(movement.position == stopped)
        _ = movement.move(to: SIMD3<Float>(2, 0, -4), standing: true)
        _ = movement.move(to: SIMD3<Float>(-1, 0, -4), standing: true)
        for _ in 0..<400 { movement.advance(delta: 1.0 / 30) }
        precondition(simd_distance(movement.position, SIMD3<Float>(-1, 0, -4)) < 0.02)
        movement.reset()
        _ = movement.move(to: SIMD3<Float>(0, 0, -2), standing: true,
                          waypoints: [SIMD3<Float>(1, 0, -4), SIMD3<Float>(1, 0, -2)])
        for _ in 0..<1000 { movement.advance(delta: 1.0 / 30) }
        precondition(!movement.active && simd_distance(movement.position, SIMD3<Float>(0, 0, -2)) < 0.02)
        for angle: Float in [.pi / 12, -.pi / 4, .pi / 2, -.pi / 2, .pi] {
            movement.reset()
            precondition(movement.turn(to: angle, standing: true))
            let origin = movement.position
            var previousYaw: Float = 0
            var segments: Set<Int> = []
            var maximumGain: Float = 0
            for _ in 0..<180 {
                movement.advance(delta: 1.0 / 60)
                precondition(movement.position == origin)
                precondition(abs(SpatialLocomotionController.wrap(movement.yaw - previousYaw)) < 0.05)
                previousYaw = movement.yaw
                if movement.phase == .turning {
                    segments.insert(movement.turnSegment)
                    maximumGain = max(maximumGain, movement.turnPoseGain)
                }
            }
            precondition(!movement.active && abs(SpatialLocomotionController.wrap(movement.yaw - angle)) < 1e-5)
            precondition(segments.count == (abs(angle) > .pi / 2 + 0.001 ? 2 : 1))
            precondition(abs(maximumGain - min(1, abs(angle) / (.pi / 2))) < 1e-5)
        }
        movement.reset(); _ = movement.turn(to: .pi, standing: true)
        movement.advance(delta: 1.0 / 30); movement.stop()
        let stoppedYaw = movement.yaw
        movement.advance(delta: 1)
        precondition(movement.yaw == stoppedYaw)
        print("PASS: arbitrary signed turns, quarter-turn segmentation, pose gain, no root travel, turn cancellation; near/turn/return, arrival, stop, reset, invalid targets, posture guard, delayed frame, replacement and waypoint route")
    }
}
