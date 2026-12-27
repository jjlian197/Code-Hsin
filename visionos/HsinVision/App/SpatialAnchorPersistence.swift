import Foundation

/// Persist only IDs owned by this app. ARKit owns the actual world-space anchor data.
struct SpatialAnchorPersistence {
    let defaults: UserDefaults
    private func key(_ profile: String) -> String { "spatial.worldAnchor." + profile }
    func anchor(for profile: String) -> UUID? {
        defaults.string(forKey: key(profile)).flatMap(UUID.init(uuidString:))
    }
    func save(_ id: UUID, for profile: String) {
        defaults.set(id.uuidString, forKey: key(profile))
    }
    func remove(_ id: UUID, for profile: String) {
        // A delayed removal must not erase a newer saved anchor.
        if anchor(for: profile) == id { defaults.removeObject(forKey: key(profile)) }
    }
    var pendingCleanup: Set<UUID> {
        Set((defaults.stringArray(forKey: "spatial.pendingAnchorCleanup") ?? []).compactMap(UUID.init(uuidString:)))
    }
    func queueCleanup(_ id: UUID, pending: Bool) {
        var identifiers = pendingCleanup
        if pending { identifiers.insert(id) } else { identifiers.remove(id) }
        defaults.set(identifiers.map(\.uuidString).sorted(), forKey: "spatial.pendingAnchorCleanup")
    }
}
