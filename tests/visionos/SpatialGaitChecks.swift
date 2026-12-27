import Foundation
import simd
@main struct SpatialGaitChecks {
    static func main() {
        var support = SpatialStanceLock()
        _ = support.update(feet: [SIMD3<Float>(0, 0, 0), SIMD3<Float>(0.2, 0.04, 0)], at: 0)
        _ = support.update(feet: [SIMD3<Float>(0, 0, 0.08), SIMD3<Float>(0.2, 0.04, 0.1)], at: 0.1)
        let beforeSwitch = support.correction
        let newPlant = [SIMD3<Float>(0, 0.04, 0.1), SIMD3<Float>(0.2, 0, 0.1)]
        _ = support.update(feet: newPlant, at: 0.2)
        precondition(support.switches == 1 && simd_distance(beforeSwitch, support.correction) < 1e-6)
        var lastMagnitude = simd_length(support.correction)
        for tick in 1...20 {
            _ = support.update(feet: newPlant, at: 0.2 + Double(tick) / 100)
            precondition(simd_length(support.correction) <= lastMagnitude + 1e-6)
            lastMagnitude = simd_length(support.correction)
        }
        // Build 41 retained the old 8cm offset forever even with the new foot held.
        precondition(simd_length(support.correction) < 1e-6)
        _ = support.update(feet: [SIMD3<Float>(0, 0.04, 10), SIMD3<Float>(0.2, 0, 10)], at: 0.5)
        precondition(simd_length(support.correction) <= 0.080001 && support.correction.y == 0)
        let beforeInvalid = support.correction
        _ = support.update(feet: [.zero, SIMD3<Float>(.nan, 0, 0)], at: 0.6)
        precondition(support.correction == beforeInvalid)
        _ = support.update(feet: newPlant, at: .nan)
        _ = support.update(feet: newPlant, at: 0.1)
        precondition(support.correction == beforeInvalid)
        if let fixture = CommandLine.arguments.dropFirst().first {
            let contactFrames = try! JSONDecoder().decode([[[Float]]].self, from: Data(contentsOf: URL(fileURLWithPath: fixture)))
            var actualSupport = SpatialStanceLock()
            for (index, pair) in contactFrames.enumerated() {
                _ = actualSupport.update(feet: pair.map { SIMD3<Float>($0[0], $0[1], $0[2]) }, at: Double(index) / 15)
                precondition(simd_length(actualSupport.correction) <= 0.080001)
            }
            precondition(actualSupport.switches >= 4 && actualSupport.maximumSwitchJump < 1e-5)
            print("PASS: actual first-form contacts, switches=\(actualSupport.switches), max switch jump meters=\(actualSupport.maximumSwitchJump)")
        }
        var gait = SpatialGaitState()
        gait.request(moving: true)
        precondition(gait.phase == .starting && gait.clipName == "locomotion_start")
        for _ in 0..<20 { gait.advance(delta: 1.0 / 30); gait.request(moving: true) }
        precondition(gait.phase == .starting && gait.elapsed > 0.6)
        for _ in 0..<50 { gait.advance(delta: 1.0 / 30) }
        precondition(gait.phase == .walking)
        gait.request(moving: false)
        precondition(gait.phase == .stopping)
        for _ in 0..<30 { gait.advance(delta: 1.0 / 30); gait.request(moving: false) }
        precondition(gait.phase == .stopping && gait.elapsed > 0.9)
        for _ in 0..<20 { gait.advance(delta: 1.0 / 30) }
        precondition(gait.phase == .idle && gait.clipName == nil)
        gait.request(moving: true); gait.advance(delta: 10)
        precondition(gait.elapsed <= 1.0 / 15)
        gait.request(moving: false); gait.request(moving: true)
        precondition(gait.phase == .starting && gait.elapsed == 0)
        gait.cancel(); precondition(gait.phase == .idle)
        let curve = SpatialTravelCurve(distances: [0, 0, 0.4, 0.4, 1], times: [0, 0.1, 0.5, 0.6, 1])
        let transfer = SpatialTravelCurve(distances: [0, 0.4, 0.4, 0.8], times: [0, 0.4, 0.8, 1.2])
        precondition(transfer.time(at: 0.400001) - transfer.time(at: 0.399999) > 0.39)
        let beforeTransfer = SpatialPhaseClock.time(distance: 0.399999, totalDistance: 0.8, start: 0, end: 1.2)
        let afterTransfer = SpatialPhaseClock.time(distance: 0.400001, totalDistance: 0.8, start: 0, end: 1.2)
        precondition(afterTransfer > beforeTransfer && afterTransfer - beforeTransfer < 0.00001)
        precondition(SpatialPhaseClock.time(distance: 2, totalDistance: 1, start: 0.2, end: 1.5) == 1.5)
        precondition(SpatialPhaseClock.time(distance: -1, totalDistance: 1, start: 0.2, end: 1.5) == 0.2)
        precondition(SpatialPhaseClock.time(distance: .nan, totalDistance: 1, start: 0, end: 1.5) == 0)
        precondition(curve.valid && curve.time(at: -1) == 0 && curve.time(at: 2) == 1)
        precondition(abs(curve.time(at: 0.2) - 0.3) < 1e-9)
        precondition(abs(curve.time(at: 0.7) - 0.8) < 1e-9)
        precondition(curve.time(at: .nan) == 0)
        precondition(!SpatialTravelCurve(distances: [0, 1, 0.5], times: [0, 1, 2]).valid)
        precondition(!SpatialTravelCurve(distances: [0, 1], times: [0, .infinity]).valid)
        gait.request(moving: true); gait.startDuration = .infinity
        for _ in 0..<200 { gait.advance(delta: 1.0 / 30) }
        precondition(gait.phase == .starting)
        gait.walk(); precondition(gait.phase == .walking && gait.elapsed == 0)
        gait.cancel(); precondition(gait.phase == .idle)
        let identity = SIMD4<Float>(0, 0, 0, 1)
        let bent = simd_quatf(angle: .pi / 3, axis: SIMD3<Float>(1, 0, 0)).vector
        let reference = [bent, identity]
        let wrongFoot = [identity, bent]
        precondition(SpatialGaitPoseMatcher.meanSquaredAngle(reference, reference.map { -$0 }) < 1e-6)
        precondition(SpatialGaitPoseMatcher.meanSquaredAngle(reference, wrongFoot) > 1)
        precondition(SpatialGaitPoseMatcher.meanSquaredAngle(reference, []).isInfinite)
        precondition(SpatialGaitPoseMatcher.meanSquaredAngle([.zero], [identity]).isInfinite)
        precondition(SpatialGaitPoseMatcher.meanSquaredAngle([SIMD4<Float>(.nan, 0, 0, 1)], [identity]).isInfinite)
        print("PASS: leg-phase mismatch and quaternion-sign invariance, invalid pose rejection; distance inversion and invalid curves, explicit distance phase completion; start/walk/stop/idle, repeated requests retain timeline, restart during stop, cancellation and delayed frame clamp")
    }
}
