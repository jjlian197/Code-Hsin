import Foundation
import simd

struct SpatialObstacle: Equatable {
    let centre: SIMD2<Float>
    let halfSize: SIMD2<Float>
    func blocks(_ from: SIMD2<Float>, _ to: SIMD2<Float>, clearance: Float) -> Bool {
        let lower = centre - halfSize - SIMD2<Float>(repeating: clearance)
        let upper = centre + halfSize + SIMD2<Float>(repeating: clearance)
        var entry: Float = 0, exit: Float = 1
        let direction = to - from
        for axis in 0..<2 {
            if abs(direction[axis]) < 1e-6 {
                if from[axis] < lower[axis] || from[axis] > upper[axis] { return false }
            } else {
                let first = (lower[axis] - from[axis]) / direction[axis]
                let second = (upper[axis] - from[axis]) / direction[axis]
                entry = max(entry, min(first, second)); exit = min(exit, max(first, second))
                if entry > exit { return false }
            }
        }
        return true
    }
}

/// A visibility graph is sufficient for a few static rectangular pieces of furniture.
/// Clearance represents the character body radius, not just the root point.
struct SpatialNavigation {
    static let furniture = [SpatialObstacle(centre: SIMD2<Float>(0, -2.8), halfSize: SIMD2<Float>(0.45, 0.3)),
                            SpatialObstacle(centre: SIMD2<Float>(1.7, -4.3), halfSize: SIMD2<Float>(0.4, 0.4))]
    var obstacles: [SpatialObstacle]
    var clearance: Float
    var region: SpatialActivityRegion = .legacy
    private func point(_ position: SIMD3<Float>) -> SIMD2<Float> { SIMD2<Float>(position.x, position.z) }
    func clear(from: SIMD3<Float>, to: SIMD3<Float>) -> Bool {
        region.contains(from, margin: clearance) && region.contains(to, margin: clearance) &&
            !obstacles.contains { $0.blocks(point(from), point(to), clearance: clearance) }
    }
    func route(from start: SIMD3<Float>, to goal: SIMD3<Float>) -> [SIMD3<Float>]? {
        guard (start.x.isFinite && start.y.isFinite && start.z.isFinite && goal.x.isFinite && goal.y.isFinite && goal.z.isFinite),
              region.contains(start, margin: clearance), region.contains(goal, margin: clearance),
              !obstacles.contains(where: { $0.blocks(point(start), point(start), clearance: clearance) || $0.blocks(point(goal), point(goal), clearance: clearance) }) else { return nil }
        if clear(from: start, to: goal) { return [goal] }
        var nodes = [start, goal]
        for obstacle in obstacles {
            // Keep vertices outside the inflated collision boundary, including rounding error.
            let extent = obstacle.halfSize + SIMD2<Float>(repeating: clearance + 0.025)
            for xSign: Float in [-1, 1] {
                for zSign: Float in [-1, 1] {
                    let corner = obstacle.centre + extent * SIMD2<Float>(xSign, zSign)
                    if region.contains(SIMD3<Float>(corner.x, start.y, corner.y), margin: clearance) {
                        nodes.append(SIMD3<Float>(corner.x, start.y, corner.y))
                    }
                }
            }
        }
        var distances = Array(repeating: Float.infinity, count: nodes.count)
        var parents = Array(repeating: -1, count: nodes.count)
        var visited = Set<Int>(); distances[0] = 0
        while let current = nodes.indices.filter({ !visited.contains($0) }).min(by: { distances[$0] < distances[$1] }), distances[current].isFinite {
            if current == 1 { break }
            visited.insert(current)
            for next in nodes.indices where !visited.contains(next) && clear(from: nodes[current], to: nodes[next]) {
                let candidate = distances[current] + simd_distance(nodes[current], nodes[next])
                if candidate < distances[next] { distances[next] = candidate; parents[next] = current }
            }
        }
        guard distances[1].isFinite else { return nil }
        var indices = [1], current = 1
        while current != 0 {
            current = parents[current]
            guard current >= 0 else { return nil }
            indices.append(current)
        }
        return indices.reversed().dropFirst().map { nodes[$0] }
    }
}
