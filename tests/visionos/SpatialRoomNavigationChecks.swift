import Foundation
import simd

@main
struct SpatialRoomNavigationChecks {
    static func main() {
        let floor = SpatialRoomMesh(id: UUID(), vertices: [SIMD3<Float>(-3, 0, -6), SIMD3<Float>(3, 0, -6), SIMD3<Float>(3, 0, -0.8), SIMD3<Float>(-3, 0, -0.8)],
                                    indices: [0, 1, 2, 0, 2, 3], transform: matrix_identity_float4x4)
        let wall = SpatialRoomMesh(id: UUID(), vertices: [SIMD3<Float>(-0.6, 0, -2.8), SIMD3<Float>(0.6, 0, -2.8), SIMD3<Float>(0.6, 1.5, -2.8), SIMD3<Float>(-0.6, 1.5, -2.8)],
                                   indices: [0, 1, 2, 0, 2, 3], transform: matrix_identity_float4x4)
        let start = SIMD3<Float>(0, 0, -4), goal = SIMD3<Float>(0, 0, -1.5)
        let clear = SpatialRoomNavigation(meshes: [floor], floor: 0, radius: 0.32, height: 1.7)
        precondition(clear.valid && clear.route(from: start, to: goal) == [goal])
        let blocked = SpatialRoomNavigation(meshes: [floor, wall], floor: 0, radius: 0.32, height: 1.7)
        precondition(!blocked.clear(from: start, to: goal))
        let route = blocked.route(from: start, to: goal)!
        precondition(route.contains { abs($0.x) > 0.7 })
        var previous = start
        for point in route { precondition(blocked.clear(from: previous, to: point)); previous = point }
        precondition(blocked.route(from: SIMD3<Float>(0, 0, -2.8), to: goal) == nil)
        precondition(blocked.route(from: start, to: SIMD3<Float>(2.9, 0, -1.5)) == nil)
        precondition(clear.route(from: SIMD3<Float>(0, 0.75, -4), to: goal) == nil)
        precondition(clear.route(from: SIMD3<Float>(1e30, 0, -4), to: goal) == nil)
        let unknown = SpatialRoomNavigation(meshes: [wall], floor: 0, radius: 0.32, height: 1.7)
        precondition(!unknown.valid && unknown.route(from: start, to: goal) == nil)
        let narrowSupport = SpatialRoomNavigation(meshes: [floor, wall], floor: 0, radius: 0.72, height: 2.3)
        precondition(narrowSupport.route(from: start, to: goal) == nil)
        var extendedVertices = floor.vertices
        extendedVertices[2].z = 0.5; extendedVertices[3].z = 0.5
        let extendedFloor = SpatialRoomMesh(id: UUID(), vertices: extendedVertices, indices: floor.indices, transform: floor.transform)
        let measuredRoom = SpatialRoomNavigation(meshes: [extendedFloor, wall], floor: 0, radius: 0.72, height: 2.3)
        let measuredRoute = measuredRoom.route(from: start, to: goal)!
        precondition(measuredRoute.last == goal)
        var measuredPrevious = start
        for waypoint in measuredRoute {
            precondition(measuredRoom.clear(from: measuredPrevious, to: waypoint))
            measuredPrevious = waypoint
        }
        let invalid = SpatialRoomNavigation(meshes: [floor], floor: .nan, radius: 0.32, height: 1.7)
        precondition(!invalid.valid)
        let huge = SpatialRoomNavigation(meshes: [floor], floor: 0, radius: 2, height: 1.7)
        precondition(!huge.valid)
        let repeated = SpatialRoomMesh(id: UUID(), vertices: floor.vertices,
            indices: Array(repeating: floor.indices, count: 100).flatMap { $0 }, transform: floor.transform)
        precondition(!SpatialRoomNavigation(meshes: [repeated], floor: 0, radius: 0.32, height: 1.7).valid)
        var shifted = matrix_identity_float4x4
        shifted.columns.3.x = 1.4
        let shiftedWall = SpatialRoomMesh(id: UUID(), vertices: wall.vertices, indices: wall.indices, transform: shifted)
        precondition(SpatialRoomNavigation(meshes: [floor, shiftedWall], floor: 0, radius: 0.32, height: 1.7).clear(from: start, to: goal))
        var elevated = matrix_identity_float4x4
        elevated.columns.3.y = 0.75
        let raisedFloor = SpatialRoomMesh(id: UUID(), vertices: floor.vertices, indices: floor.indices, transform: elevated)
        let raised = SpatialRoomNavigation(meshes: [raisedFloor], floor: 0.75, radius: 0.32, height: 1.7)
        precondition(raised.clear(from: SIMD3<Float>(0, 0.75, -4), to: SIMD3<Float>(0, 0.75, -1.5)))
        var relocated = matrix_identity_float4x4
        relocated.columns.3 = SIMD4<Float>(8, 0, 8, 1)
        let distantFloor = SpatialRoomMesh(id: UUID(), vertices: floor.vertices, indices: floor.indices, transform: relocated)
        let region = SpatialActivityRegion.around(SIMD3<Float>(8, 0, 4))
        let distantMap = SpatialRoomNavigation(meshes: [distantFloor], floor: 0, radius: 0.32, height: 1.7, region: region)
        precondition(distantMap.clear(from: SIMD3<Float>(8, 0, 4), to: SIMD3<Float>(8, 0, 6)))
        precondition(!distantMap.clear(from: SIMD3<Float>(8, 0, 4), to: SIMD3<Float>(8, 0, 9)))
        let invalidRegion = SpatialActivityRegion(lower: .zero, upper: SIMD2<Float>(.infinity, 10))
        precondition(!SpatialRoomNavigation(meshes: [floor], floor: 0, radius: 0.32, height: 1.7, region: invalidRegion).valid)
        print("PASS: supported direct route, body-clearance detour, every segment checked, occupied/unknown/unsupported-height refusal, relocated domain and budget bounds")
    }
}
