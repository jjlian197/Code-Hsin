import Foundation
import simd

@main
struct SpatialAnchorMotionChecks {
    static func main() {
        let id = UUID()
        var reference = simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(0, 1, 0)))
        reference.columns.3 = SIMD4<Float>(1, 0.8, -3, 1)
        var frame = SpatialAnchorMotion(id: id, reference: reference)!
        var destination = reference
        destination.columns.3 = SIMD4<Float>(2, 0.8, -4, 1)
        frame.move(to: destination)
        precondition(simd_distance(frame.world.columns.3, destination.columns.3) < 1e-5)
        let offset = frame.offset
        reference.columns.3.x += 0.2
        frame.updateReference(reference)
        precondition(frame.offset == offset)
        precondition(abs(frame.world.columns.3.x - 2.2) < 1e-5)
        let suite = "HsinAnchorMotionChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        frame.save(profile: "hsin.first", defaults: defaults)
        precondition(SpatialAnchorMotion.restore(id: id, reference: reference, profile: "hsin.first", defaults: defaults)!.offset == offset)
        precondition(SpatialAnchorMotion.restore(id: UUID(), reference: reference, profile: "hsin.first", defaults: defaults)!.offset == matrix_identity_float4x4)
        precondition(SpatialAnchorMotion.restore(id: id, reference: reference, profile: "hsin.second", defaults: defaults)!.offset == matrix_identity_float4x4)
        var invalid = reference; invalid.columns.0.x = .nan
        frame.updateReference(invalid)
        precondition(frame.reference == reference)
        precondition(SpatialAnchorMotion(id: id, reference: simd_float4x4()) == nil)
        print("PASS: rotated anchor world/local conversion, reference correction, identity-bound offset persistence and invalid matrices")
    }
}
