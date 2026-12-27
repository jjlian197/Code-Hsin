import Foundation

struct SpatialIntent: Codable {
    enum Action: String, Codable, CaseIterable { case stop, follow, patrol; case moveTo = "move_to", keepDistance = "keep_distance" }
    let version: Int
    let commandID: String
    let controlSession: String
    let controlEpoch: Int
    let characterID: String
    let formID: String
    let turnID: String
    let issuedAt: Double
    let expiresAt: Double
    let action: Action
    var targetID: String? = nil
    var distance: Double? = nil
    enum CodingKeys: String, CodingKey, CaseIterable {
        case version, commandID = "command_id", controlSession = "control_session", controlEpoch = "control_epoch"
        case characterID = "character_id", formID = "form_id", turnID = "turn_id", issuedAt = "issued_at", expiresAt = "expires_at"
        case action, targetID = "target_id", distance
    }
    static func identifier(_ value: String) -> Bool {
        value.count == 32 && value.unicodeScalars.allSatisfy { "0123456789abcdef".unicodeScalars.contains($0) }
    }
    static func target(_ value: String) -> Bool {
        value.hasPrefix("patrol_stop_") && value.count == 13 && (1...6).contains(Int(value.suffix(1)) ?? 0)
    }
}

extension SpatialIntent {
    private struct Field: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        let known = Set(CodingKeys.allCases.map(\.rawValue))
        guard fields.allKeys.allSatisfy({ known.contains($0.stringValue) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unsupported spatial fields"))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        commandID = try container.decode(String.self, forKey: .commandID)
        controlSession = try container.decode(String.self, forKey: .controlSession)
        controlEpoch = try container.decode(Int.self, forKey: .controlEpoch)
        characterID = try container.decode(String.self, forKey: .characterID)
        formID = try container.decode(String.self, forKey: .formID)
        turnID = try container.decode(String.self, forKey: .turnID)
        issuedAt = try container.decode(Double.self, forKey: .issuedAt)
        expiresAt = try container.decode(Double.self, forKey: .expiresAt)
        action = try container.decode(Action.self, forKey: .action)
        for key in [CodingKeys.targetID, .distance] where container.contains(key) {
            if try container.decodeNil(forKey: key) {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Null spatial parameter"))
            }
        }
        targetID = try container.decodeIfPresent(String.self, forKey: .targetID)
        distance = try container.decodeIfPresent(Double.self, forKey: .distance)
    }
}

/// A malformed optional intent must not terminate otherwise valid dialogue/audio.
struct OptionalSpatialIntent: Decodable {
    let value: SpatialIntent?
    init(from decoder: Decoder) throws { value = try? SpatialIntent(from: decoder) }
}

struct SpatialControlContext: Encodable {
    let protocolVersion = 1
    let sessionID: String
    let epoch: Int
    let characterID: String
    let formID: String
    let targets: [String]
    let actions: [SpatialIntent.Action]
    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol", sessionID = "session_id", epoch, characterID = "character_id", formID = "form_id", targets, actions
    }
}

struct SpatialIntentResult: Codable {
    enum Status: String, Codable { case accepted, rejected, executing, completed, cancelled, failed }
    let commandID: String
    let controlSession: String
    let controlEpoch: Int
    let characterID: String
    let formID: String
    let turnID: String
    let status: Status
    let reason: String
    let phase: String
    let sequence: Int
    let at: Double
    enum CodingKeys: String, CodingKey {
        case commandID = "command_id", controlSession = "control_session", controlEpoch = "control_epoch"
        case characterID = "character_id", formID = "form_id", turnID = "turn_id", status, reason, phase, sequence, at
    }
}

/// Pure admission/lifecycle gate. Acceptance does not prove that a route exists or
/// that the rendered model has arrived; execution must report those facts later.
struct SpatialIntentGate {
    struct Admission { let accepted: Bool; let reason: String; let events: [SpatialIntentResult] }
    private(set) var enabled = false
    private(set) var sessionID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private(set) var epoch = 0
    private var characterID = ""
    private var formID = ""
    private var seen: [String: Double] = [:]
    private var sequences: [String: Int] = [:]
    private(set) var active: SpatialIntent?

    mutating func configure(enabled: Bool, character: String, form: String, now: Double) -> [SpatialIntentResult] {
        let events = revoke(reason: "空间控制设置已变化", phase: "stopped", now: now)
        self.enabled = enabled && ["hsin", "aemeath"].contains(character) && ["first", "second"].contains(form)
        characterID = character; formID = form
        sessionID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(); epoch = 0
        seen = [:]; sequences = [:]
        return events
    }
    func context(targets: Set<String>, actions: Set<SpatialIntent.Action>) -> SpatialControlContext? {
        guard enabled else { return nil }
        return SpatialControlContext(sessionID: sessionID, epoch: epoch, characterID: characterID, formID: formID,
            targets: targets.filter(SpatialIntent.target).sorted(), actions: actions.sorted { $0.rawValue < $1.rawValue })
    }
    mutating func revoke(reason: String, phase: String, now: Double) -> [SpatialIntentResult] {
        let events = active.map { [event($0, status: .cancelled, reason: reason, phase: phase, now: now)] } ?? []
        active = nil; epoch += 1
        return events
    }
    private mutating func event(_ intent: SpatialIntent, status: SpatialIntentResult.Status,
                                reason: String, phase: String, now: Double) -> SpatialIntentResult {
        let sequence = (sequences[intent.commandID] ?? 0) + 1
        sequences[intent.commandID] = sequence
        return SpatialIntentResult(commandID: intent.commandID, controlSession: intent.controlSession,
            controlEpoch: intent.controlEpoch, characterID: intent.characterID, formID: intent.formID, turnID: intent.turnID,
            status: status, reason: String(reason.prefix(160)), phase: String(phase.prefix(40)), sequence: sequence, at: now.isFinite ? now : 0)
    }
    mutating func report(commandID: String, status: SpatialIntentResult.Status, reason: String,
                         phase: String, now: Double) -> [SpatialIntentResult] {
        guard let active, active.commandID == commandID, [.executing, .completed, .cancelled, .failed].contains(status) else { return [] }
        let receipt = event(active, status: status, reason: reason, phase: phase, now: now)
        if status != .executing { self.active = nil }
        return [receipt]
    }
    mutating func admit(_ intent: SpatialIntent, turnID: String, actions: Set<SpatialIntent.Action>,
                        targets: Set<String>, now: Double) -> Admission {
        seen = seen.filter { $0.value >= now || $0.key == active?.commandID }
        sequences = sequences.filter { seen[$0.key] != nil }
        func rejection() -> String? {
            guard enabled else { return "AI 空间控制尚未开启" }
            guard intent.version == 1, SpatialIntent.identifier(intent.commandID), SpatialIntent.identifier(intent.controlSession),
                  SpatialIntent.identifier(intent.turnID) else { return "空间控制协议或编号无效" }
            guard intent.controlSession == sessionID, intent.controlEpoch == epoch, intent.turnID == turnID,
                  intent.characterID == characterID, intent.formID == formID else { return "空间指令已失效或不属于当前角色" }
            guard now.isFinite, intent.issuedAt.isFinite, intent.expiresAt.isFinite, intent.issuedAt >= 0,
                  intent.issuedAt <= now + 5, intent.expiresAt > now, intent.expiresAt > intent.issuedAt,
                  intent.expiresAt - intent.issuedAt <= 30 else { return "空间指令已过期或时间无效" }
            guard seen[intent.commandID] == nil else { return "重复空间指令已忽略" }
            guard seen.count < 128 else { return "空间指令容量已满" }
            guard actions.contains(intent.action) else { return "当前角色或空间不支持此动作" }
            switch intent.action {
            case .moveTo:
                guard let target = intent.targetID, SpatialIntent.target(target), targets.contains(target), intent.distance == nil else { return "空间目标无效" }
            case .keepDistance:
                guard let distance = intent.distance, distance.isFinite, (1...3).contains(distance), intent.targetID == nil else { return "距离参数无效" }
            default:
                guard intent.targetID == nil, intent.distance == nil else { return "空间动作含不支持的参数" }
            }
            return nil
        }
        if let reason = rejection() {
            // A replay must not change an already accepted command's lifecycle.
            let events = seen[intent.commandID] == nil ? [event(intent, status: .rejected, reason: reason, phase: "rejected", now: now)] : []
            return Admission(accepted: false, reason: reason, events: events)
        }
        var events: [SpatialIntentResult] = []
        if let active { events.append(event(active, status: .cancelled, reason: "被新的空间指令取代", phase: "stopped", now: now)) }
        active = intent; seen[intent.commandID] = intent.expiresAt
        events.append(event(intent, status: .accepted, reason: "已接收，等待本地执行检查", phase: "accepted", now: now))
        return Admission(accepted: true, reason: "已接收", events: events)
    }
}
