import Foundation
import simd

@main
struct SpatialPanelChecks {
    static func main() {
        let suite = "HsinPanelChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = SpatialPanelLayout()
        precondition(SpatialPanelLayout.load(defaults: defaults) == initial)
        let selected = SpatialPanelLayout(x: 0.4, y: 1.2, z: -2.4, scale: 1.15)
        let moved = selected.translated(by: SIMD3<Float>(0.2, -0.3, -0.4))
        precondition(abs(moved.x - 0.6) < 1e-6 && abs(moved.y - 0.9) < 1e-6 && abs(moved.z + 2.8) < 1e-6)
        precondition(moved.scale == selected.scale)
        let bounded = selected.translated(by: SIMD3<Float>(1000, -1000, 1000))
        precondition(bounded.x == 100 && bounded.y == -5 && bounded.z == 100)
        let invalid = SpatialPanelLayout(x: .nan, y: .infinity, z: -.infinity, scale: .nan).constrained
        precondition(invalid == initial)
        let window = ModelPlacement(scale: 1.3, yaw: 90)
        window.save(role: "hsin", defaults: defaults)
        selected.save(defaults: defaults)
        precondition(SpatialPanelLayout.load(defaults: defaults) == selected)
        precondition(ModelPlacement.load(role: "hsin", defaults: defaults) == window)
        let recalled = selected.recalled
        precondition(recalled.position == initial.position && recalled.scale == selected.scale)
        initial.save(defaults: defaults)
        precondition(SpatialPanelLayout.load(defaults: defaults) == initial)
        defaults.set(Data("broken".utf8), forKey: SpatialPanelLayout.storageKey)
        precondition(SpatialPanelLayout.load(defaults: defaults) == initial)
        let roomFixed = SpatialPanelLayout(x: 12, y: 1.1, z: 8)
        precondition(roomFixed.position == SIMD3<Float>(12, 1.1, 8))
        let following = SpatialPanelFollowing()
        precondition(SpatialPanelFollowing.load(defaults: defaults) == following)
        var selectedFollowing = SpatialPanelFollowing(x: 0.3, y: -0.4, distance: 2.1)
        selectedFollowing.save(defaults: defaults)
        precondition(SpatialPanelFollowing.load(defaults: defaults) == selectedFollowing)
        precondition(SpatialPanelLayout.load(defaults: defaults) == initial)
        selectedFollowing.enabled = false; selectedFollowing.save(defaults: defaults)
        precondition(!SpatialPanelFollowing.load(defaults: defaults).enabled)
        defaults.set(Data("broken".utf8), forKey: SpatialPanelFollowing.storageKey)
        precondition(SpatialPanelFollowing.load(defaults: defaults) == following)
        let viewer = SpatialUserPose(position: SIMD3<Float>(5, 1.6, 5), forward: SIMD2<Float>(0, -1), timestamp: 100)
        let target = following.target(for: viewer)
        precondition(simd_distance(target, SIMD3<Float>(4.35, 1.05, 3.2)) < 1e-5)
        var follower = SpatialPanelFollower()
        precondition(follower.update(layout: initial, following: following, viewer: viewer, now: 100, delta: 1.0 / 60))
        precondition(simd_distance(follower.position!, target) < 1e-5)
        let movedViewer = SpatialUserPose(position: SIMD3<Float>(6, 1.6, 5), forward: viewer.forward, timestamp: 100)
        let beforeStep = follower.position!
        follower.update(layout: initial, following: following, viewer: movedViewer, now: 100, delta: 1.0 / 60)
        precondition(simd_distance(follower.position!, beforeStep) <= 2.0 / 60 + 1e-5)
        for _ in 0..<180 { follower.update(layout: initial, following: following, viewer: movedViewer, now: 100, delta: 1.0 / 60) }
        precondition(simd_distance(follower.position!, following.target(for: movedViewer)) <= 0.061)
        let panelForward = follower.orientation.act(SIMD3<Float>(0, 0, 1))
        let towardsViewer = simd_normalize(SIMD3<Float>(movedViewer.position.x - follower.position!.x, 0,
            movedViewer.position.z - follower.position!.z))
        precondition(simd_dot(panelForward, towardsViewer) > 0.999)
        precondition(simd_distance(follower.orientation.act(SIMD3<Float>(0, 1, 0)), SIMD3<Float>(0, 1, 0)) < 1e-5)
        let heldPosition = follower.position!, heldOrientation = follower.orientation
        precondition(!follower.update(layout: initial, following: following, viewer: movedViewer, now: 101, delta: 1.0 / 60))
        precondition(follower.position == heldPosition && follower.orientation.vector == heldOrientation.vector)
        precondition(!follower.update(layout: initial, following: following, viewer: nil, now: 101, delta: 1.0 / 60))
        follower.recallWhenTracked()
        precondition(!follower.update(layout: initial, following: following, viewer: nil, now: 101, delta: 1.0 / 60))
        precondition(follower.position == heldPosition && follower.orientation.vector == heldOrientation.vector)
        follower.reset(at: heldPosition)
        follower.dragging = true
        let turnedViewer = SpatialUserPose(position: SIMD3<Float>(6, 1.6, 5), forward: SIMD2<Float>(1, 0), timestamp: 102)
        follower.update(layout: initial, following: following, viewer: turnedViewer, now: 102, delta: 1.0 / 60)
        precondition(follower.position == heldPosition && follower.orientation.vector == heldOrientation.vector)
        let draggedPosition = following.target(for: turnedViewer) + SIMD3<Float>(0.2, 0.1, 0.1)
        follower.drag(to: draggedPosition)
        let captured = following.capturing(draggedPosition, relativeTo: turnedViewer)
        precondition(simd_distance(captured.target(for: turnedViewer), draggedPosition) < 1e-5)
        follower.dragging = false
        follower.update(layout: initial, following: captured, viewer: turnedViewer, now: 102, delta: 1.0 / 60)
        precondition(simd_distance(follower.position!, draggedPosition) < 1e-5)
        let recoveryStart = follower.position!
        let farViewer = SpatialUserPose(position: SIMD3<Float>(20, 1.6, 20), forward: viewer.forward, timestamp: 103)
        follower.update(layout: initial, following: captured, viewer: farViewer, now: 103, delta: 10)
        precondition(simd_distance(recoveryStart, follower.position!) <= 0.10001)
        var fixed = following; fixed.enabled = false
        follower.update(layout: roomFixed, following: fixed, viewer: farViewer, now: 103, delta: 1.0 / 60)
        precondition(follower.position == roomFixed.position)
        follower.reset()
        follower.update(layout: initial, following: following, viewer: farViewer, now: 103, delta: 1.0 / 60)
        precondition(simd_distance(follower.position!, following.target(for: farViewer)) < 1e-5)
        print("PASS: viewer-relative following, world-offset migration, speed cap/convergence, facing/upright, stale freeze, drag capture, recovery, fixed mode/recall, isolated settings persistence; scene drag deltas, bounds, finite defaults, layout persistence/isolation, recall preserving size, reset and corrupt recovery")
    }
}
