import Foundation

/// Bounded update-cadence telemetry; these samples do not measure GPU presentation.
struct SpatialFrameTiming {
    enum Phase { case movement, gait, physics }

    private struct PhaseTiming {
        var samples = 0
        var totalSeconds = 0.0
        var maximumSeconds = 0.0

        mutating func record(_ seconds: Double) {
            samples += 1
            totalSeconds += seconds
            maximumSeconds = max(maximumSeconds, seconds)
        }

        var snapshot: [String: Any] {
            ["samples": samples,
             "meanMilliseconds": samples == 0 ? 0 : totalSeconds * 1000 / Double(samples),
             "maximumMilliseconds": maximumSeconds * 1000]
        }
    }

    private var movement = PhaseTiming()
    private var gait = PhaseTiming()
    private var physics = PhaseTiming()
    private static let capacity = 512
    private var intervals: [Double] = []
    private var cursor = 0
    private(set) var frames = 0
    private(set) var movingFrames = 0
    private(set) var over25Milliseconds = 0
    private(set) var maximumMotionMilliseconds = 0.0

    // Animation and scene callbacks can have different frequencies. Count each phase
    // independently rather than implying that their averages sum to a frame time.
    mutating func recordPhase(_ phase: Phase, seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        switch phase {
        case .movement: movement.record(seconds)
        case .gait: gait.record(seconds)
        case .physics: physics.record(seconds)
        }
    }

    mutating func record(interval: Double, motionSeconds: Double, moving: Bool) {
        guard interval.isFinite, interval > 0, motionSeconds.isFinite, motionSeconds >= 0 else { return }
        frames += 1
        if moving { movingFrames += 1 }
        if interval > 0.025 { over25Milliseconds += 1 }
        maximumMotionMilliseconds = max(maximumMotionMilliseconds, motionSeconds * 1000)
        if intervals.count < Self.capacity { intervals.append(interval) }
        else { intervals[cursor] = interval }
        cursor = (cursor + 1) % Self.capacity
    }

    var snapshot: [String: Any] {
        let sorted = intervals.sorted()
        let mean = intervals.isEmpty ? 0 : intervals.reduce(0, +) / Double(intervals.count)
        let percentile = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
        return ["source": "SceneEvents.Update", "frames": frames, "movingFrames": movingFrames,
            "sampleCount": intervals.count, "meanIntervalMilliseconds": mean * 1000,
            "p95IntervalMilliseconds": percentile * 1000, "over25Milliseconds": over25Milliseconds,
            "maximumMotionMilliseconds": maximumMotionMilliseconds,
            "cpuPhases": ["movement": movement.snapshot, "gait": gait.snapshot, "physics": physics.snapshot]]
    }
}
