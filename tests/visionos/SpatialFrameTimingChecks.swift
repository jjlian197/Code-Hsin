import Foundation

@main
struct SpatialFrameTimingChecks {
    static func main() {
        var timing = SpatialFrameTiming()
        timing.record(interval: .nan, motionSeconds: 0, moving: true)
        timing.record(interval: 0, motionSeconds: 0, moving: true)
        timing.record(interval: 1.0 / 90, motionSeconds: -.infinity, moving: true)
        precondition(timing.frames == 0)
        for _ in 0..<600 { timing.record(interval: 1.0 / 90, motionSeconds: 0.002, moving: true) }
        precondition(timing.frames == 600 && timing.movingFrames == 600)
        precondition(timing.snapshot["sampleCount"] as? Int == 512)
        precondition(abs((timing.snapshot["meanIntervalMilliseconds"] as! Double) - 1000.0 / 90) < 1e-8)
        timing.record(interval: 0.050, motionSeconds: 0.007, moving: false)
        precondition(timing.frames == 601 && timing.movingFrames == 600)
        precondition(timing.over25Milliseconds == 1)
        precondition(timing.maximumMotionMilliseconds == 7)
        // Replacing the entire ring must remove the old long frame from percentiles.
        for _ in 0..<512 { timing.record(interval: 1.0 / 60, motionSeconds: 0.001, moving: false) }
        precondition(abs((timing.snapshot["p95IntervalMilliseconds"] as! Double) - 1000.0 / 60) < 1e-8)
        timing.recordPhase(.movement, seconds: 0.002)
        timing.recordPhase(.movement, seconds: 0.004)
        timing.recordPhase(.gait, seconds: 0.003)
        timing.recordPhase(.physics, seconds: 0.006)
        timing.recordPhase(.physics, seconds: .nan)
        timing.recordPhase(.gait, seconds: -1)
        let phases = timing.snapshot["cpuPhases"] as! [String: [String: Any]]
        precondition(phases["movement"]?["samples"] as? Int == 2)
        precondition(abs((phases["movement"]?["meanMilliseconds"] as! Double) - 3) < 1e-8)
        precondition(phases["movement"]?["maximumMilliseconds"] as? Double == 4)
        precondition(phases["gait"]?["samples"] as? Int == 1)
        precondition(phases["physics"]?["samples"] as? Int == 1)
        precondition(phases["physics"]?["maximumMilliseconds"] as? Double == 6)
        print("PASS: bounded frame timing, invalid samples, cadence, long-frame count and ring replacement")
    }
}
