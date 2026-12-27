import Foundation
import simd

@main
struct ModelPlacementChecks {
    static func main() throws {
        precondition(ModelPlacement.dialAngle(x: 88, y: 0, centre: 88) == 0)
        precondition(ModelPlacement.dialAngle(x: 176, y: 88, centre: 88) == 90)
        precondition(ModelPlacement.dialAngle(x: 88, y: 176, centre: 88) == 180)
        precondition(ModelPlacement.dialAngle(x: 0, y: 88, centre: 88) == 270)
        precondition(ModelPlacement.dialAngle(x: 88, y: 88, centre: 88) == nil)
        precondition(ModelPlacement.normalizedAngle(-1) == 359)
        precondition(ModelPlacement.normalizedAngle(721) == 1)
        let corrupted = ModelPlacement(scale: .nan, yaw: .infinity, x: .infinity, y: -4, z: 9).sanitized
        precondition(corrupted == ModelPlacement(scale: 1, yaw: 0, x: 0, y: -0.2, z: 0.2))
        for yaw in stride(from: 0.0, through: 360, by: 15) {
            for scale in [0.5, 1.0, 1.5] {
                let placement = ModelPlacement(scale: scale, yaw: yaw, x: 0.1, y: 0.05, z: -0.1)
                let transform = placement.transform(floorY: -0.4)
                let support = transform.position + transform.rotation.act(SIMD3<Float>(0, -0.4, 0) * transform.scale)
                precondition(simd_distance(support, SIMD3<Float>(0.1, -0.35, -0.1)) < 1e-5)
            }
        }
        let rotated = ModelPlacement(yaw: 90).transform(floorY: 0).rotation.act(SIMD3<Float>(0, 0, 1))
        precondition(simd_distance(rotated, SIMD3<Float>(1, 0, 0)) < 1e-5)
        let suite = "HsinPlacementChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let hsin = ModelPlacement(scale: 1.2, yaw: 270, x: 0.1)
        hsin.save(role: "hsin", defaults: defaults)
        precondition(ModelPlacement.load(role: "hsin", defaults: defaults) == hsin)
        precondition(ModelPlacement.load(role: "aemeath", defaults: defaults) == ModelPlacement())
        defaults.set(Data("broken".utf8), forKey: "placement.aemeath")
        precondition(ModelPlacement.load(role: "aemeath", defaults: defaults) == ModelPlacement())
        print("PASS: dial quadrants/wrap/dead zone, finite bounds, support pivot, role persistence and corrupted recovery")
    }
}
