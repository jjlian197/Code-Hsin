import Foundation

@main
struct SpatialModelCapabilityChecks {
    static func main() throws {
        let hash = String(repeating: "a", count: 64)
        let valid = SpatialModelCapability(version: 1, characterID: "hsin", formID: "first",
            sourceSHA256: hash, modelHeight: 1.65, bodyRadius: 0.32, clearanceHeight: 2.3,
            supportFloor: -0.0002, clipNames: SpatialModelCapability.requiredClips)
        let encoded = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(SpatialModelCapability.self, from: encoded)
        precondition(decoded.matches(character: "hsin", form: "first", hash: hash, floor: -0.0002))
        precondition(!decoded.matches(character: "hsin", form: "second", hash: hash, floor: -0.0002))
        precondition(!decoded.matches(character: "aemeath", form: "first", hash: hash, floor: -0.0002))
        precondition(!decoded.matches(character: "hsin", form: "first", hash: String(repeating: "b", count: 64), floor: -0.0002))
        precondition(!decoded.matches(character: "hsin", form: "first", hash: hash, floor: 0.1))
        precondition(!decoded.matches(character: "hsin", form: "first", hash: hash, floor: .nan))
        var changed = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        changed["clipNames"] = Array(repeating: "locomotion_walk", count: 5)
        let incomplete = try JSONDecoder().decode(SpatialModelCapability.self, from: JSONSerialization.data(withJSONObject: changed))
        precondition(!incomplete.matches(character: "hsin", form: "first", hash: hash, floor: -0.0002))
        changed["clipNames"] = SpatialModelCapability.requiredClips
        changed["clearanceHeight"] = 0.5
        let unsafe = try JSONDecoder().decode(SpatialModelCapability.self, from: JSONSerialization.data(withJSONObject: changed))
        precondition(!unsafe.matches(character: "hsin", form: "first", hash: hash, floor: -0.0002))
        print("PASS: role/form/hash/floor isolation, complete gait set and safe envelope")
    }
}
