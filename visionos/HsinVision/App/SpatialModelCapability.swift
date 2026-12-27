import Foundation

/// Generated alongside each private model's gait, rather than inferred from its display name.
struct SpatialModelCapability: Codable {
    static let requiredClips = ["locomotion_start", "locomotion_walk", "locomotion_stop",
                                "locomotion_turn_left", "locomotion_turn_right"]
    let version: Int
    let characterID: String
    let formID: String
    let sourceSHA256: String
    let modelHeight: Double
    let bodyRadius: Double
    let clearanceHeight: Double
    let supportFloor: Double
    let clipNames: [String]

    func matches(character: String, form: String, hash: String, floor: Double) -> Bool {
        version == 1 && characterID == character && formID == form && sourceSHA256 == hash &&
        sourceSHA256.count == 64 && sourceSHA256.allSatisfy({ "0123456789abcdef".contains($0) }) &&
        modelHeight.isFinite && (0.3...3).contains(modelHeight) &&
        bodyRadius.isFinite && (0.1...1).contains(bodyRadius) &&
        clearanceHeight.isFinite && (modelHeight...4).contains(clearanceHeight) &&
        supportFloor.isFinite && floor.isFinite && abs(supportFloor - floor) < 0.001 &&
        clipNames.count == Self.requiredClips.count && Set(clipNames) == Set(Self.requiredClips)
    }
}
