import Foundation
import simd

/// Anchors own the reference frame; walking owns only the offset inside it.
/// World navigation must use reference * offset, never the child's local position.
struct SpatialAnchorMotion {
    let id: UUID
    private(set) var reference: simd_float4x4
    private(set) var offset: simd_float4x4
    var world: simd_float4x4 { reference * offset }

    init?(id: UUID, reference: simd_float4x4, offset: simd_float4x4 = matrix_identity_float4x4) {
        guard Self.valid(reference), Self.valid(offset) else { return nil }
        self.id = id; self.reference = reference; self.offset = offset
    }
    mutating func updateReference(_ reference: simd_float4x4) {
        guard Self.valid(reference) else { return }
        self.reference = reference
    }
    mutating func move(to world: simd_float4x4) {
        guard Self.valid(world) else { return }
        offset = simd_inverse(reference) * world
    }
    private static func valid(_ transform: simd_float4x4) -> Bool {
        (0..<4).allSatisfy { column in (0..<4).allSatisfy { transform[column][$0].isFinite } }
            && abs(simd_determinant(transform)) > 1e-6
    }

    private struct SavedOffset: Codable {
        let id: UUID
        let columns: [[Float]]
    }
    func save(profile: String, defaults: UserDefaults = .standard) {
        let columns = (0..<4).map { index in (0..<4).map { offset[index][$0] } }
        guard let bytes = try? JSONEncoder().encode(SavedOffset(id: id, columns: columns)) else { return }
        defaults.set(bytes, forKey: "spatial.motionOffset." + profile)
    }
    static func restore(id: UUID, reference: simd_float4x4, profile: String,
                        defaults: UserDefaults = .standard) -> SpatialAnchorMotion? {
        let identity = SpatialAnchorMotion(id: id, reference: reference)
        guard let bytes = defaults.data(forKey: "spatial.motionOffset." + profile),
              let saved = try? JSONDecoder().decode(SavedOffset.self, from: bytes), saved.id == id,
              saved.columns.count == 4, saved.columns.allSatisfy({ $0.count == 4 }) else { return identity }
        var offset = matrix_identity_float4x4
        for column in 0..<4 { for row in 0..<4 { offset[column][row] = saved.columns[column][row] } }
        return SpatialAnchorMotion(id: id, reference: reference, offset: offset) ?? identity
    }
}
