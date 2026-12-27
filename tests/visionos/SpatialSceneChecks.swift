import Foundation
import simd

@main
struct SpatialSceneChecks {
    static func main() {
        var lifecycle = SpatialSceneState()
        precondition(lifecycle.mode == .volume && !lifecycle.transitioning)
        precondition(!lifecycle.beginClose())
        precondition(lifecycle.beginOpen() && !lifecycle.beginOpen())
        precondition(lifecycle.mode == .immersive && lifecycle.transitioning)
        let cancelledGeneration = lifecycle.generation
        lifecycle.returned() // cancelled / failed opening
        lifecycle.opened(generation: cancelledGeneration) // late completion cannot re-open a cancelled request
        precondition(lifecycle.mode == .volume)
        precondition(lifecycle.beginOpen())
        lifecycle.opened(generation: cancelledGeneration)
        precondition(lifecycle.phase == .opening)
        lifecycle.opened(generation: lifecycle.generation)
        precondition(!lifecycle.transitioning && lifecycle.phase == .opened)
        precondition(lifecycle.beginClose() && !lifecycle.beginClose())
        lifecycle.returned(); lifecycle.returned() // system exit and explicit exit may both complete
        precondition(lifecycle.mode == .volume)
        let suite = "HsinSpatialChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let window = ModelPlacement(scale: 1.2, yaw: 90, x: 0.08)
        window.save(role: "hsin", defaults: defaults)
        precondition(ModelPlacement.load(role: "hsin", defaults: defaults, spatial: true).z == -2.5)
        let space = ModelPlacement(scale: 0.8, yaw: 180, x: 2, y: 0.5, z: -4)
        space.save(role: "hsin", defaults: defaults, spatial: true)
        precondition(ModelPlacement.load(role: "hsin", defaults: defaults) == window)
        precondition(ModelPlacement.load(role: "hsin", defaults: defaults, spatial: true) == space)
        precondition(ModelPlacement.load(role: "aemeath", defaults: defaults, spatial: true).z == -2.5)
        let transformed = space.transform(floorY: 0, spatial: true)
        precondition(simd_distance(transformed.position, SIMD3<Float>(2, 0.5, -4)) < 1e-5)
        let constrained = ModelPlacement(x: 10, y: -2, z: 3).constrained(spatial: true)
        precondition(constrained.x == 3 && constrained.y == 0 && constrained.z == -1)
        print("PASS: opening/cancel/failure/exit lifecycle, independent role/mode persistence and metre transforms")
    }
}
