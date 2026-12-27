import Foundation
import simd
@main struct SpatialTrackingChecks {
    static func main() {
        let suite = "HsinAnchorChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = SpatialAnchorPersistence(defaults: defaults)
        let hsinFirst = UUID(), hsinSecond = UUID(), aemeath = UUID()
        persistence.save(hsinFirst, for: "hsin.first")
        persistence.save(hsinSecond, for: "hsin.second")
        persistence.save(aemeath, for: "aemeath.first")
        let reopenedPersistence = SpatialAnchorPersistence(defaults: UserDefaults(suiteName: suite)!)
        precondition(reopenedPersistence.anchor(for: "hsin.first") == hsinFirst)
        precondition(reopenedPersistence.anchor(for: "hsin.second") == hsinSecond)
        precondition(reopenedPersistence.anchor(for: "aemeath.first") == aemeath)
        let replacementID = UUID()
        persistence.save(replacementID, for: "hsin.first")
        persistence.remove(hsinFirst, for: "hsin.first")
        precondition(persistence.anchor(for: "hsin.first") == replacementID)
        persistence.queueCleanup(hsinFirst, pending: true)
        persistence.queueCleanup(hsinFirst, pending: true)
        precondition(reopenedPersistence.pendingCleanup == [hsinFirst])
        persistence.queueCleanup(hsinFirst, pending: false)
        precondition(persistence.pendingCleanup.isEmpty)
        persistence.remove(replacementID, for: "hsin.first")
        precondition(persistence.anchor(for: "hsin.first") == nil)
        precondition(persistence.anchor(for: "aemeath.first") == aemeath)
        var mutations = SpatialAnchorMutationGate()
        let firstTicket = mutations.begin()!
        precondition(mutations.begin() == nil && mutations.accepts(firstTicket))
        mutations.invalidate()
        let nextTicket = mutations.begin()!
        precondition(!mutations.accepts(firstTicket))
        mutations.finish(firstTicket)
        precondition(mutations.busy && mutations.accepts(nextTicket))
        mutations.finish(nextTicket)
        precondition(!mutations.busy)
        var tracking = SpatialTrackingState()
        tracking.start(simulated: true)
        let generation = tracking.generation
        var firstFloorTransform = matrix_identity_float4x4
        firstFloorTransform.columns.3.z = -4
        var secondFloorTransform = matrix_identity_float4x4
        secondFloorTransform.columns.3.z = -2
        let firstFloor = SpatialSurface(id: UUID(), kind: .floor, transform: firstFloorTransform,
            extent: SIMD2<Float>(6, 4))
        let secondFloor = SpatialSurface(id: UUID(), kind: .floor, transform: secondFloorTransform,
            extent: SIMD2<Float>(6, 4))
        let segmentStart = SIMD3<Float>(0, 0, -4), segmentGoal = SIMD3<Float>(0, 0, -1.5)
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: [firstFloor]))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: [secondFloor]))
        precondition(SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: [firstFloor, secondFloor]))
        precondition(SpatialSurface.supportsSegment(from: segmentGoal, to: segmentStart,
            radius: 0.72, surfaces: [secondFloor, firstFloor]))
        // The raw rectangles overlap, but their full-body support intervals do not.
        let narrowOverlap = SpatialSurface(id: UUID(), kind: .floor, transform: secondFloorTransform,
            extent: SIMD2<Float>(6, 2))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: [firstFloor, narrowOverlap]))
        let differentKind = SpatialSurface(id: UUID(), kind: .table, transform: secondFloorTransform,
            extent: SIMD2<Float>(6, 4))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: [firstFloor, differentKind]))
        var elevatedTransform = secondFloorTransform; elevatedTransform.columns.3.y = 0.75
        let elevatedSupport = SpatialSurface(id: UUID(), kind: .floor, transform: elevatedTransform,
            extent: SIMD2<Float>(6, 4))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: [firstFloor, elevatedSupport]))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: SIMD3<Float>(0, 0.75, -1.5),
            radius: 0.72, surfaces: [firstFloor, elevatedSupport]))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: .nan, surfaces: [firstFloor, secondFloor]))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: SIMD3<Float>(.nan, 0, -1.5),
            radius: 0.72, surfaces: [firstFloor, secondFloor]))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: segmentGoal,
            radius: 0.72, surfaces: []))
        precondition(SpatialSurface.supportsSegment(from: segmentStart, to: segmentStart,
            radius: 0.72, surfaces: [firstFloor]))
        // An actual uncovered strip must not disappear inside a combined bounding box.
        var gapTransform = secondFloorTransform; gapTransform.columns.3.z = 0.5
        let gapFloor = SpatialSurface(id: UUID(), kind: .floor, transform: gapTransform,
            extent: SIMD2<Float>(6, 4))
        precondition(!SpatialSurface.supportsSegment(from: segmentStart, to: SIMD3<Float>(0, 0, 0.5),
            radius: 0.72, surfaces: [firstFloor, gapFloor]))
        let rotation = simd_float4x4(simd_quatf(angle: 0.63, axis: SIMD3<Float>(0, 1, 0)))
        let rotatedFloors = [firstFloor, secondFloor].map {
            SpatialSurface(id: $0.id, kind: $0.kind, transform: rotation * $0.transform, extent: $0.extent)
        }
        let rotatedStart = rotation * SIMD4<Float>(segmentStart, 1)
        let rotatedGoal = rotation * SIMD4<Float>(segmentGoal, 1)
        precondition(SpatialSurface.supportsSegment(
            from: SIMD3<Float>(rotatedStart.x, rotatedStart.y, rotatedStart.z),
            to: SIMD3<Float>(rotatedGoal.x, rotatedGoal.y, rotatedGoal.z),
            radius: 0.72, surfaces: rotatedFloors))
        let recoverySurface = SpatialSurface(id: UUID(), kind: .floor,
            transform: matrix_identity_float4x4, extent: SIMD2<Float>(5, 5))
        tracking.setPhase(.searching)
        tracking.update(recoverySurface)
        tracking.observeOtherHorizontalSurface(UUID())
        precondition(tracking.interrupt(.lost, mutations: &mutations))
        precondition(tracking.surfaces.isEmpty && tracking.otherHorizontalSurfaceIDs.isEmpty)
        tracking.update(recoverySurface)
        tracking.observeOtherHorizontalSurface(UUID())
        precondition(tracking.surfaces.isEmpty && tracking.otherHorizontalSurfaceIDs.isEmpty)
        precondition(tracking.resumeProvider() && tracking.surfaces.isEmpty)
        tracking.update(recoverySurface)
        precondition(tracking.surfaces[recoverySurface.id] != nil)
        let recoveryAnchor = UUID()
        tracking.expectAnchor(recoveryAnchor)
        tracking.updateAnchor(id: recoveryAnchor, transform: matrix_identity_float4x4, tracked: true)
        tracking.updateAnchor(id: recoveryAnchor, transform: matrix_identity_float4x4, tracked: false)
        precondition(tracking.surfaces.isEmpty && tracking.anchorTransform != nil)
        tracking.updateAnchor(id: recoveryAnchor, transform: matrix_identity_float4x4, tracked: true)
        precondition(tracking.phase == .anchored && tracking.surfaces.isEmpty)
        tracking.update(recoverySurface)
        precondition(tracking.surfaces.count == 1)
        for terminalPhase in [SpatialTrackingState.Phase.denied, .failed, .stopped, .unsupported] {
            tracking.setPhase(terminalPhase)
            tracking.update(recoverySurface)
            tracking.observeOtherHorizontalSurface(UUID())
            precondition(tracking.surfaces.isEmpty && tracking.otherHorizontalSurfaceIDs.isEmpty)
        }
        tracking.start(simulated: true)
        precondition(tracking.surfaceSummary.contains("尚未检测到"))
        let otherSurfaceID = UUID()
        tracking.observeOtherHorizontalSurface(otherSurfaceID)
        tracking.observeOtherHorizontalSurface(otherSurfaceID)
        precondition(tracking.otherHorizontalSurfaceIDs.count == 1 && tracking.surfaces.isEmpty)
        precondition(tracking.surfaceSummary.contains("其他或待分类 1"))
        let classifiedSurface = SpatialSurface(id: otherSurfaceID, kind: .floor,
            transform: matrix_identity_float4x4, extent: SIMD2<Float>(3, 3))
        tracking.update(classifiedSurface)
        precondition(tracking.otherHorizontalSurfaceIDs.isEmpty && tracking.surfaces.count == 1)
        precondition(tracking.surfaceSummary.contains("地面 1、桌面 0"))
        tracking.observeOtherHorizontalSurface(otherSurfaceID)
        precondition(tracking.surfaces.isEmpty)
        tracking.removeSurface(otherSurfaceID)
        precondition(tracking.otherHorizontalSurfaceIDs.isEmpty)
        tracking.observeOtherHorizontalSurface(otherSurfaceID)
        tracking.start(simulated: true)
        precondition(tracking.otherHorizontalSurfaceIDs.isEmpty)
        let lowerID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let upperID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let smaller = SpatialSurface(id: lowerID, kind: .floor,
            transform: matrix_identity_float4x4, extent: SIMD2<Float>(0.8, 0.8))
        let larger = SpatialSurface(id: upperID, kind: .floor,
            transform: matrix_identity_float4x4, extent: SIMD2<Float>(4, 4))
        precondition(smaller.precedes(larger) && !larger.precedes(smaller))
        precondition(!smaller.supports(radius: 0.72) && larger.supports(radius: 0.72))
        precondition(smaller.supports(radius: 0.36) && !smaller.supports(radius: 0.4))
        precondition(!larger.supports(radius: .nan))
        var invalidTransform = matrix_identity_float4x4
        invalidTransform.columns.0.x = .nan
        let invalidSurface = SpatialSurface(id: UUID(), kind: .floor, transform: invalidTransform,
            extent: SIMD2<Float>(4, 4))
        precondition(!invalidSurface.supports(radius: 0.72))
        var transform = matrix_identity_float4x4; transform.columns.3 = SIMD4<Float>(0, 0.75, -2.5, 1)
        let table = SpatialSurface(id: UUID(), kind: .table, transform: transform, extent: SIMD2<Float>(1.2, 0.8))
        tracking.update(table)
        let placement = table.placement(near: SIMD3<Float>(10, 0, -2.5), radius: 0.2)!
        precondition(abs(placement.columns.3.y - 0.75) < 1e-5)
        precondition(abs(placement.columns.3.x - 0.4) < 1e-5)
        precondition(table.placement(near: .zero, radius: 1) == nil)
        let anchor = UUID(); tracking.expectAnchor(anchor)
        tracking.updateAnchor(id: UUID(), transform: transform, tracked: true)
        precondition(tracking.phase == .searching && tracking.anchorTransform == nil)
        tracking.updateAnchor(id: anchor, transform: placement, tracked: true)
        precondition(tracking.phase == .anchored)
        tracking.updateAnchor(id: anchor, transform: transform, tracked: false)
        precondition(tracking.phase == .lost && tracking.anchorTransform == placement)
        tracking.updateAnchor(id: anchor, transform: transform, tracked: true)
        precondition(tracking.phase == .anchored && tracking.anchorTransform == transform)
        let replacement = UUID()
        tracking.expectAnchor(replacement, preserveTransform: true)
        precondition(tracking.phase == .searching && tracking.anchorTransform == transform)
        tracking.updateAnchor(id: anchor, transform: placement, tracked: true)
        precondition(tracking.anchorTransform == transform) // Late old-anchor events cannot move the pending replacement.
        tracking.updateAnchor(id: replacement, transform: placement, tracked: true)
        precondition(tracking.anchorTransform == placement)
        let beforeRollback = tracking
        let freshSurface = SpatialSurface(id: UUID(), kind: .floor, transform: matrix_identity_float4x4, extent: SIMD2<Float>(4, 4))
        tracking.update(freshSurface)
        tracking.restoreAnchor(from: beforeRollback)
        precondition(tracking.surfaces[freshSurface.id] != nil)
        tracking.removeSurface(freshSurface.id)
        tracking.removeAnchor(replacement)
        tracking.removeSurface(table.id); precondition(tracking.surfaces.isEmpty)
        tracking.removeAnchor(replacement); precondition(tracking.phase == .searching && tracking.anchorTransform == nil)
        tracking.setPhase(.denied); precondition(tracking.phase == .denied)
        let deniedAnchor = UUID()
        tracking.start(); tracking.expectAnchor(deniedAnchor)
        tracking.updateAnchor(id: deniedAnchor, transform: transform, tracked: true)
        let pendingTicket = mutations.begin()!
        precondition(tracking.interrupt(.denied, mutations: &mutations))
        precondition(!mutations.accepts(pendingTicket) && !tracking.canPlace)
        let retainedDeniedID = tracking.anchorID
        tracking.expectAnchor(UUID())
        precondition(tracking.phase == .denied && tracking.anchorID == retainedDeniedID)
        var oldUsableState = tracking
        oldUsableState.start(); oldUsableState.expectAnchor(deniedAnchor)
        oldUsableState.updateAnchor(id: deniedAnchor, transform: transform, tracked: true)
        tracking.restoreAnchor(from: oldUsableState)
        precondition(tracking.phase == .denied && tracking.anchorTransform == transform)
        precondition(!tracking.interrupt(.failed, mutations: &mutations) && tracking.phase == .denied)
        precondition(!tracking.interrupt(.lost, mutations: &mutations) && tracking.phase == .denied)
        tracking.updateAnchor(id: deniedAnchor, transform: placement, tracked: true)
        precondition(tracking.phase == .denied && tracking.anchorTransform == transform)
        tracking.removeAnchor(deniedAnchor)
        precondition(tracking.phase == .denied && tracking.anchorID == nil)
        tracking.start(); tracking.expectAnchor(deniedAnchor)
        let failedTicket = mutations.begin()!
        precondition(tracking.interrupt(.failed, mutations: &mutations))
        precondition(!mutations.accepts(failedTicket) && !tracking.canPlace)
        precondition(!tracking.interrupt(.lost, mutations: &mutations) && tracking.phase == .failed)
        tracking.updateAnchor(id: deniedAnchor, transform: placement, tracked: true)
        precondition(tracking.phase == .failed && tracking.anchorTransform == nil)
        precondition(tracking.interrupt(.denied, mutations: &mutations) && tracking.phase == .denied)
        tracking.start(); tracking.setPhase(.searching)
        precondition(tracking.canPlace)
        precondition(tracking.interrupt(.lost, mutations: &mutations) && !tracking.canPlace)
        precondition(tracking.resumeProvider() && tracking.canPlace)
        tracking.expectAnchor(deniedAnchor)
        tracking.interrupt(.lost, mutations: &mutations)
        precondition(!tracking.resumeProvider() && tracking.phase == .lost)
        tracking.interrupt(.denied, mutations: &mutations)
        precondition(!tracking.resumeProvider() && tracking.phase == .denied)
        tracking.start(); tracking.setPhase(.searching)
        tracking.expectAnchor(deniedAnchor)
        tracking.updateAnchor(id: deniedAnchor, transform: transform, tracked: false)
        tracking.updateAnchor(id: deniedAnchor, transform: placement, tracked: true)
        precondition(tracking.phase == .anchored && tracking.canPlace)
        tracking.stop()
        precondition(!tracking.interrupt(.failed, mutations: &mutations) && tracking.phase == .stopped)
        var replacementState = SpatialTrackingState(), replacementGate = SpatialAnchorMutationGate()
        replacementState.start(); let originalID = UUID(), pendingID = UUID()
        replacementState.expectAnchor(originalID)
        replacementState.updateAnchor(id: originalID, transform: transform, tracked: true)
        let originalState = replacementState, replacementGeneration = replacementState.generation
        _ = replacementGate.begin()
        replacementState.expectAnchor(pendingID, preserveTransform: true)
        replacementState.update(freshSurface)
        replacementState.interrupt(.denied, mutations: &replacementGate)
        precondition(replacementState.restoreAbandonedReplacement(from: originalState, pendingID: pendingID,
            expectedGeneration: replacementGeneration, mutations: replacementGate))
        precondition(replacementState.anchorID == originalID && replacementState.anchorTransform == transform && replacementState.phase == .denied)
        precondition(replacementState.surfaces.isEmpty) // Rollback cannot revive invalidated support.
        // An old failure cannot overwrite a newer operation, removal, or scene.
        replacementState.start(); replacementState.expectAnchor(pendingID)
        let newGeneration = replacementState.generation
        _ = replacementGate.begin()
        precondition(!replacementState.restoreAbandonedReplacement(from: originalState, pendingID: pendingID,
            expectedGeneration: newGeneration, mutations: replacementGate))
        replacementGate.invalidate(); replacementState.removeAnchor(pendingID)
        precondition(!replacementState.restoreAbandonedReplacement(from: originalState, pendingID: pendingID,
            expectedGeneration: newGeneration, mutations: replacementGate))
        replacementState.expectAnchor(UUID())
        precondition(!replacementState.restoreAbandonedReplacement(from: originalState, pendingID: pendingID,
            expectedGeneration: newGeneration, mutations: replacementGate))
        precondition(!replacementState.restoreAbandonedReplacement(from: originalState, pendingID: replacementState.anchorID!,
            expectedGeneration: replacementGeneration, mutations: replacementGate))
        tracking.setPhase(.unsupported); precondition(tracking.phase == .unsupported)
        tracking.observeOtherHorizontalSurface(UUID())
        tracking.stop(); precondition(tracking.otherHorizontalSurfaceIDs.isEmpty)
        precondition(tracking.generation > generation && tracking.phase == .stopped)
        precondition(!tracking.simulated && tracking.surfaces.isEmpty)
        print("PASS: overlapping coplanar support, reversal/rotation, gap/narrow-overlap/kind/height refusal; interruption clears support, late updates refused, provider/anchor resume requires fresh planes, rollback cannot revive support; scan classification counts/dedup/reclassification/removal/reset, stable surface ordering, scaled footprint eligibility/invalid geometry; stale failed add restores owner and interruption, new-operation/removal/scene guards; revocation/error priority, interrupted ticket cancellation, late-anchor refusal, release retains denied, retry/recovery; table support height, extent margin, undersized surface, anchor identity, tracking loss/freeze/recovery, plane removal, denied/unsupported, persistence/profile isolation, stale mutation tickets, cleanup retry and lifecycle reset")
    }
}
