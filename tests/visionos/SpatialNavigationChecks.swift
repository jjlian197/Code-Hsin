import Foundation
import simd
@main struct SpatialNavigationChecks {
    static func main() {
        let navigation = SpatialNavigation(obstacles: SpatialNavigation.furniture, clearance: 0.35)
        let start = SIMD3<Float>(0, 0, -4), goal = SIMD3<Float>(0, 0, -1.5)
        precondition(!navigation.clear(from: start, to: goal))
        let route = navigation.route(from: start, to: goal)!
        precondition(route.count > 1 && route.last == goal)
        var previous = start
        for waypoint in route { precondition(navigation.clear(from: previous, to: waypoint)); previous = waypoint }
        precondition(navigation.route(from: start, to: SIMD3<Float>(0, 0, -2.8)) == nil)
        precondition(navigation.route(from: SIMD3<Float>(0, 0, -2.8), to: goal) == nil)
        let barrier = SpatialNavigation(obstacles: [SpatialObstacle(centre: SIMD2<Float>(0, -2.8), halfSize: SIMD2<Float>(4, 0.3))], clearance: 0.35)
        precondition(barrier.route(from: start, to: goal) == nil)
        let unobstructed = SpatialNavigation(obstacles: [], clearance: 0.35)
        precondition(unobstructed.route(from: start, to: goal) == [goal])
        precondition(navigation.route(from: start, to: SIMD3<Float>(.nan, 0, -1.5)) == nil)
        for radius: Float in [0.72, 0.74] {
            let measured = SpatialNavigation(obstacles: SpatialNavigation.furniture, clearance: radius)
            precondition(measured.region.contains(goal, margin: radius))
            let measuredRoute = measured.route(from: start, to: goal)!
            precondition(measuredRoute.last == goal)
            var previous = start
            for waypoint in measuredRoute {
                precondition(measured.clear(from: previous, to: waypoint))
                previous = waypoint
            }
        }
        var movement = SpatialLocomotionController()
        _ = movement.move(to: goal, standing: true, waypoints: Array(route.dropLast()))
        for _ in 0..<1200 {
            let before = movement.position
            movement.advance(delta: 1.0 / 30)
            precondition(navigation.clear(from: before, to: movement.position))
        }
        precondition(!movement.active && simd_distance(movement.position, goal) < 0.02)
        print("PASS: clearance around furniture, every moving segment collision-free, blocked target/start, unreachable route, direct route and invalid coordinates")
    }
}
