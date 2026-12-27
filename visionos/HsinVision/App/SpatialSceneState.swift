import Foundation

/// Opening can fail or be cancelled; the previous window must remain recoverable.
struct SpatialSceneState {
    enum Mode: String { case volume, immersive }
    enum Phase: String { case window, opening, opened, closing }
    private(set) var generation = 0
    private(set) var phase: Phase = .window
    var mode: Mode { phase == .window ? .volume : .immersive }
    var transitioning: Bool { phase == .opening || phase == .closing }
    mutating func beginOpen() -> Bool {
        guard phase == .window else { return false }
        generation += 1; phase = .opening; return true
    }
    mutating func opened(generation expected: Int) {
        if expected == generation && phase == .opening { phase = .opened }
    }
    mutating func beginClose() -> Bool {
        guard phase == .opened else { return false }
        generation += 1; phase = .closing; return true
    }
    mutating func returned() { generation += 1; phase = .window }
}
