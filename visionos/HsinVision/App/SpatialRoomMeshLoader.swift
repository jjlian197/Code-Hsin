import ARKit
import Metal
import RealityKit
import simd

@MainActor
enum SpatialRoomMeshLoader {
    enum InvalidGeometry: Error { case malformed }
    static func snapshot(_ anchor: MeshAnchor) throws -> SpatialRoomMesh {
        let vertices = anchor.geometry.vertices, faces = anchor.geometry.faces
        guard vertices.format == .float3, vertices.count > 0, vertices.count <= 50_000,
              vertices.stride >= 12, vertices.offset >= 0,
              vertices.offset <= vertices.buffer.length,
              vertices.stride <= vertices.buffer.length,
              vertices.count <= (vertices.buffer.length - vertices.offset) / vertices.stride,
              faces.primitive == .triangle, faces.count > 0, faces.count <= 100_000,
              [2, 4].contains(faces.bytesPerIndex), faces.count * 3 <= faces.buffer.length / faces.bytesPerIndex else {
            throw InvalidGeometry.malformed
        }
        let vertexPointer = vertices.buffer.contents()
        let positions = (0..<vertices.count).map { index -> SIMD3<Float> in
            let offset = vertices.offset + index * vertices.stride
            // float3 may have a 12-byte stride; loading SIMD3 would read a fourth float.
            return SIMD3<Float>(vertexPointer.loadUnaligned(fromByteOffset: offset, as: Float.self),
                vertexPointer.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                vertexPointer.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
        }
        let facePointer = faces.buffer.contents()
        let indices = (0..<(faces.count * 3)).map { index -> UInt32 in
            let offset = index * faces.bytesPerIndex
            return faces.bytesPerIndex == 2 ? UInt32(facePointer.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) :
                facePointer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
        let snapshot = SpatialRoomMesh(id: anchor.id, vertices: positions, indices: indices, transform: anchor.originFromAnchorTransform)
        guard snapshot.valid else { throw InvalidGeometry.malformed }
        return snapshot
    }
    static func entity(_ snapshot: SpatialRoomMesh) async throws -> ModelEntity {
        guard snapshot.valid else { throw InvalidGeometry.malformed }
        var descriptor = MeshDescriptor(name: snapshot.id.uuidString)
        descriptor.positions = MeshBuffers.Positions(snapshot.vertices)
        descriptor.primitives = .triangles(snapshot.indices)
        let mesh = try await MeshResource(from: [descriptor])
        let entity = ModelEntity(mesh: mesh, materials: [OcclusionMaterial()])
        entity.name = snapshot.id.uuidString
        entity.transform = Transform(matrix: snapshot.transform)
        // Occluders intentionally have no InputTargetComponent: controls and character
        // interaction targets must remain selectable through the invisible room mesh.
        return entity
    }
    static func material(debug: Bool) -> any Material {
        debug ? SimpleMaterial(color: .systemTeal.withAlphaComponent(0.3), roughness: 1, isMetallic: false) : OcclusionMaterial()
    }
}
