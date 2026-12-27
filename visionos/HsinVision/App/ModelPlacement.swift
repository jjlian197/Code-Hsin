import Foundation
import simd

/// User placement stays outside the animation/cloth coordinate system.
struct ModelPlacement: Codable, Equatable {
    var scale: Double = 1
    var yaw: Double = 0
    var x: Double = 0
    var y: Double = 0
    var z: Double = 0

    static func normalizedAngle(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let remainder = degrees.truncatingRemainder(dividingBy: 360)
        return remainder < 0 ? remainder + 360 : remainder
    }

    /// Top is forward; a drag through the centre has no meaningful direction.
    static func dialAngle(x: Double, y: Double, centre: Double) -> Double? {
        let horizontal = x - centre, vertical = centre - y
        guard horizontal.isFinite, vertical.isFinite, hypot(horizontal, vertical) >= 12 else { return nil }
        return normalizedAngle(atan2(horizontal, vertical) * 180 / .pi)
    }

    var sanitized: ModelPlacement { constrained(spatial: false) }

    func constrained(spatial: Bool) -> ModelPlacement {
        func bounded(_ value: Double, _ lower: Double, _ upper: Double, fallback: Double = 0) -> Double {
            value.isFinite ? min(upper, max(lower, value)) : fallback
        }
        return ModelPlacement(scale: bounded(scale, 0.5, 1.5, fallback: 1), yaw: Self.normalizedAngle(yaw),
                              x: bounded(x, spatial ? -3 : -0.25, spatial ? 3 : 0.25),
                              y: bounded(y, spatial ? 0 : -0.2, spatial ? 1.5 : 0.2),
                              z: bounded(z, spatial ? -6 : -0.2, spatial ? -1 : 0.2, fallback: spatial ? -2.5 : 0))
    }

    func transform(floorY: Float, spatial: Bool = false) -> (position: SIMD3<Float>, rotation: simd_quatf, scale: Float) {
        let selected = constrained(spatial: spatial)
        let factor = Float(selected.scale)
        // With +Z as forward, clockwise dial rotation turns forward toward +X.
        let rotation = simd_quatf(angle: Float(selected.yaw) * .pi / 180, axis: SIMD3<Float>(0, 1, 0))
        let pivot = SIMD3<Float>(0, floorY, 0)
        let offset = SIMD3<Float>(Float(selected.x), Float(selected.y), Float(selected.z))
        return (offset + pivot - rotation.act(pivot * factor), rotation, factor)
    }

    static func load(role: String, defaults: UserDefaults = .standard, spatial: Bool = false) -> ModelPlacement {
        guard let bytes = defaults.data(forKey: "placement." + (spatial ? "space." : "") + role),
              let saved = try? JSONDecoder().decode(Self.self, from: bytes) else { return Self(z: spatial ? -2.5 : 0) }
        return saved.constrained(spatial: spatial)
    }

    func save(role: String, defaults: UserDefaults = .standard, spatial: Bool = false) {
        guard let bytes = try? JSONEncoder().encode(constrained(spatial: spatial)) else { return }
        defaults.set(bytes, forKey: "placement." + (spatial ? "space." : "") + role)
    }
}
