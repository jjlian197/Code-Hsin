import Foundation
import simd

@main
struct SpatialRoomMeshChecks {
    static func main() {
        let id = UUID()
        let mesh = SpatialRoomMesh(id: id, vertices: [SIMD3<Float>(0, 0, 0), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0)],
                                   indices: [0, 1, 2], transform: matrix_identity_float4x4)
        precondition(mesh.valid)
        let invalid = SpatialRoomMesh(id: id, vertices: mesh.vertices, indices: [0, 1, 3], transform: mesh.transform)
        precondition(!invalid.valid)
        var state = SpatialRoomMeshState()
        state.start(enabled: true, supported: true)
        let initial = state.begin(id)!
        let replacement = state.begin(id)!
        precondition(!state.canNavigate)
        precondition(!state.commit(mesh, ticket: initial))
        precondition(state.commit(mesh, ticket: replacement) && state.phase == .ready)
        precondition(state.canNavigate)
        let pending = state.begin(id)!
        precondition(!state.canNavigate)
        state.remove(id)
        precondition(!state.commit(mesh, ticket: pending) && state.meshes.isEmpty)
        let removed = state.begin(id)!
        state.interrupt(.lost)
        precondition(!state.commit(mesh, ticket: removed))
        state.resume()
        precondition(state.meshes.isEmpty && state.phase == .searching)
        precondition(!state.commit(mesh, ticket: removed))
        let fresh = state.begin(id)!
        precondition(state.commit(mesh, ticket: fresh))
        state.interrupt(.denied); state.interrupt(.failed); state.interrupt(.lost)
        precondition(state.phase == .denied && state.begin(id) == nil)
        state.start(enabled: true, supported: true)
        state.interrupt(.failed); state.interrupt(.lost); state.resume()
        precondition(state.phase == .failed)
        state.stop()
        precondition(state.meshes.isEmpty && state.phase == .stopped && !state.commit(mesh, ticket: fresh))
        state.start(enabled: true, supported: false)
        precondition(state.phase == .unsupported && state.begin(id) == nil)
        state.start(enabled: true, supported: true)
        for _ in 0..<64 { precondition(state.begin(UUID()) != nil) }
        precondition(state.begin(UUID()) == nil && state.phase == .failed)
        state.start(enabled: true, supported: true)
        for _ in 0..<4 {
            let large = SpatialRoomMesh(id: UUID(), vertices: Array(repeating: SIMD3<Float>(0, 0, 0), count: 50_000),
                                       indices: [0, 1, 2], transform: matrix_identity_float4x4)
            precondition(state.commit(large, ticket: state.begin(large.id)!))
        }
        let overflow = state.begin(mesh.id)!
        precondition(!state.commit(mesh, ticket: overflow) && state.phase == .failed && !state.canNavigate)
        print("PASS: index validation, mesh revision/removed/session guards, fresh recovery, denial/error priority, provider capability and map budget failure")
    }
}
