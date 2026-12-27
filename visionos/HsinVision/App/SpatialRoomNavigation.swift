import Foundation
import simd

/// A bounded occupancy grid avoids the cubic cost of a visibility graph over mesh triangles.
/// Unknown support is blocked, and triangle bounds deliberately overestimate obstacles.
struct SpatialRoomNavigation {
    struct Cell: Hashable { let x: Int; let z: Int }
    static let resolution: Float = 0.2
    let region: SpatialActivityRegion
    private var width: Int { Int(ceilf((region.upper.x - region.lower.x) / Self.resolution)) }
    private var depth: Int { Int(ceilf((region.upper.y - region.lower.y) / Self.resolution)) }
    private(set) var walkable: Set<Cell> = []
    private(set) var valid = false
    let floor: Float
    private func cell(_ point: SIMD3<Float>) -> Cell? {
        guard point.x.isFinite, point.y.isFinite, point.z.isFinite,
              region.contains(point) else { return nil }
        let x = Int(floorf((point.x - region.lower.x) / Self.resolution)), z = Int(floorf((point.z - region.lower.y) / Self.resolution))
        guard (0..<width).contains(x), (0..<depth).contains(z) else { return nil }
        return Cell(x: x, z: z)
    }
    private func centre(_ cell: Cell) -> SIMD2<Float> {
        region.lower + SIMD2<Float>(Float(cell.x) + 0.5, Float(cell.z) + 0.5) * Self.resolution
    }
    init(meshes: [SpatialRoomMesh], floor: Float, radius: Float, height: Float, region: SpatialActivityRegion = .legacy) {
        self.floor = floor; self.region = region
        guard region.valid, floor.isFinite, radius.isFinite, height.isFinite, radius >= 0, radius <= 1,
              height > 0.2, height <= 4, !meshes.isEmpty, meshes.allSatisfy({ $0.valid }) else { return }
        var supportCoverage: [Cell: UInt8] = [:], obstacles = Set<Cell>(), work = 0
        for mesh in meshes {
            let positions = mesh.vertices.map { vertex -> SIMD3<Float> in
                let world = mesh.transform * SIMD4<Float>(vertex, 1)
                return SIMD3<Float>(world.x, world.y, world.z)
            }
            for index in stride(from: 0, to: mesh.indices.count, by: 3) {
                let first = positions[Int(mesh.indices[index])], second = positions[Int(mesh.indices[index + 1])], third = positions[Int(mesh.indices[index + 2])]
                let minimumY = min(first.y, min(second.y, third.y)), maximumY = max(first.y, max(second.y, third.y))
                let isFloor = minimumY >= floor - 0.08 && maximumY <= floor + 0.08
                guard isFloor || (maximumY >= floor + 0.1 && minimumY <= floor + height) else { continue }
                let a = SIMD2<Float>(first.x, first.z), b = SIMD2<Float>(second.x, second.z), c = SIMD2<Float>(third.x, third.z)
                let minimum = simd_min(a, simd_min(b, c)), maximum = simd_max(a, simd_max(b, c))
                guard maximum.x >= region.lower.x, maximum.y >= region.lower.y,
                      minimum.x < region.upper.x, minimum.y < region.upper.y else { continue }
                let beginX = max(0, Int(floorf((max(minimum.x, region.lower.x) - region.lower.x) / Self.resolution)))
                let endX = min(width - 1, Int(floorf((min(maximum.x, region.upper.x) - region.lower.x) / Self.resolution)))
                let beginZ = max(0, Int(floorf((max(minimum.y, region.lower.y) - region.lower.y) / Self.resolution)))
                let endZ = min(depth - 1, Int(floorf((min(maximum.y, region.upper.y) - region.lower.y) / Self.resolution)))
                guard beginX <= endX, beginZ <= endZ else { continue }
                for x in beginX...endX {
                    for z in beginZ...endZ {
                        work += isFloor ? 4 : 1
                        guard work <= 200_000 else { return }
                        let cell = Cell(x: x, z: z)
                        if isFloor {
                            // Corners can belong to different neighbouring triangles.
                            // Checking only a centre would invent support across an edge.
                            let centre = centre(cell)
                            for (corner, offset) in [SIMD2<Float>(-0.5, -0.5), SIMD2<Float>(0.5, -0.5),
                                SIMD2<Float>(0.5, 0.5), SIMD2<Float>(-0.5, 0.5)].enumerated() {
                                if Self.contains(centre + offset * Self.resolution, triangle: (a, b, c)) {
                                    supportCoverage[cell, default: 0] |= UInt8(1 << corner)
                                }
                            }
                        } else { obstacles.insert(cell) }
                    }
                }
            }
        }
        // Require the entire body footprint, with an extra cell diagonal for raster uncertainty.
        let supported = Set(supportCoverage.filter { $0.value == 15 }.keys)
        let reach = Int(ceilf((radius + Self.resolution * 0.71) / Self.resolution))
        for cell in supported where !obstacles.contains(cell) {
            var clear = true
            for xOffset in -reach...reach {
                for zOffset in -reach...reach {
                    if hypotf(Float(xOffset), Float(zOffset)) * Self.resolution > radius + Self.resolution * 0.71 { continue }
                    let neighbour = Cell(x: cell.x + xOffset, z: cell.z + zOffset)
                    if !supported.contains(neighbour) || obstacles.contains(neighbour) { clear = false }
                }
            }
            if clear { walkable.insert(cell) }
        }
        valid = !walkable.isEmpty
    }
    private static func contains(_ point: SIMD2<Float>, triangle: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)) -> Bool {
        func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }
        let (a, b, c) = triangle
        guard abs(cross(b - a, c - a)) > 1e-7 else { return false }
        let sides = [cross(b - a, point - a), cross(c - b, point - b), cross(a - c, point - c)]
        return sides.allSatisfy { $0 >= -1e-5 } || sides.allSatisfy { $0 <= 1e-5 }
    }
    func clear(from start: SIMD3<Float>, to goal: SIMD3<Float>) -> Bool {
        guard valid, abs(start.y - floor) < 0.08, abs(goal.y - floor) < 0.08,
              let startCell = cell(start), let goalCell = cell(goal),
              walkable.contains(startCell), walkable.contains(goalCell) else { return false }
        let steps = max(1, Int(ceilf(simd_distance(start, goal) / (Self.resolution / 4))))
        for step in 0...steps {
            guard let sampled = cell(start + (goal - start) * Float(step) / Float(steps)), walkable.contains(sampled) else { return false }
        }
        return true
    }
    func route(from start: SIMD3<Float>, to goal: SIMD3<Float>) -> [SIMD3<Float>]? {
        guard valid, abs(start.y - floor) < 0.08, abs(goal.y - floor) < 0.08,
              let origin = cell(start), let target = cell(goal), walkable.contains(origin), walkable.contains(target) else { return nil }
        if clear(from: start, to: goal) { return [goal] }
        var frontier: Set<Cell> = [origin], cost = [origin: 0], parent: [Cell: Cell] = [:], closed = Set<Cell>()
        func estimate(_ cell: Cell) -> Int { abs(cell.x - target.x) + abs(cell.z - target.z) }
        while let current = frontier.min(by: { (cost[$0] ?? Int.max / 2) + estimate($0) < (cost[$1] ?? Int.max / 2) + estimate($1) }) {
            if current == target { break }
            frontier.remove(current); closed.insert(current)
            for (xOffset, zOffset) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let next = Cell(x: current.x + xOffset, z: current.z + zOffset)
                guard walkable.contains(next), !closed.contains(next) else { continue }
                let candidate = (cost[current] ?? 0) + 1
                if candidate < (cost[next] ?? Int.max) { cost[next] = candidate; parent[next] = current; frontier.insert(next) }
            }
        }
        guard cost[target] != nil else { return nil }
        var cells = [target], current = target
        while current != origin { guard let previous = parent[current] else { return nil }; current = previous; cells.append(current) }
        var points = [start] + cells.reversed().dropFirst().map { cell -> SIMD3<Float> in
            let centre = centre(cell); return SIMD3<Float>(centre.x, floor, centre.y)
        }
        points.append(goal)
        var simplified: [SIMD3<Float>] = [], index = 0
        while index < points.count - 1 {
            var next = points.count - 1
            while next > index + 1 && !clear(from: points[index], to: points[next]) { next -= 1 }
            guard clear(from: points[index], to: points[next]) else { return nil }
            simplified.append(points[next]); index = next
        }
        return simplified
    }
}
