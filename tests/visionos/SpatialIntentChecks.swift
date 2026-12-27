import Foundation

@main
struct SpatialIntentChecks {
    static let actions = Set(SpatialIntent.Action.allCases)
    static let targets: Set<String> = ["patrol_stop_1"]
    static func command(_ gate: SpatialIntentGate, id: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
                        action: SpatialIntent.Action = .follow, issued: Double = 100, expires: Double = 120,
                        target: String? = nil, distance: Double? = nil, character: String = "hsin", form: String = "first") -> SpatialIntent {
        SpatialIntent(version: 1, commandID: id, controlSession: gate.sessionID, controlEpoch: gate.epoch,
            characterID: character, formID: form, turnID: String(repeating: "b", count: 32), issuedAt: issued,
            expiresAt: expires, action: action, targetID: target, distance: distance)
    }
    static func admit(_ intent: SpatialIntent, to gate: inout SpatialIntentGate) -> SpatialIntentGate.Admission {
        gate.admit(intent, turnID: String(repeating: "b", count: 32), actions: actions, targets: targets, now: 100)
    }
    static func main() throws {
        var gate = SpatialIntentGate()
        precondition(!admit(command(gate), to: &gate).accepted)
        _ = gate.configure(enabled: true, character: "hsin", form: "first", now: 100)
        let intent = command(gate)
        let admission = admit(intent, to: &gate)
        precondition(admission.accepted && admission.events.map(\.status) == [.accepted] && gate.active?.commandID == intent.commandID)
        let duplicate = admit(intent, to: &gate)
        precondition(!duplicate.accepted && duplicate.events.isEmpty && gate.active?.commandID == intent.commandID)
        let executing = gate.report(commandID: intent.commandID, status: .executing, reason: "实际开始", phase: "moving", now: 101)
        precondition(executing.first?.sequence == 2)
        let cancellation = gate.revoke(reason: "用户停止", phase: "stopped", now: 102)
        precondition(cancellation.first?.sequence == 3 && cancellation.first?.status == .cancelled && gate.active == nil)
        precondition(!admit(intent, to: &gate).accepted)
        precondition(gate.report(commandID: intent.commandID, status: .completed, reason: "迟到", phase: "completed", now: 103).isEmpty)
        for invalid in [command(gate, issued: 200, expires: 220), command(gate, expires: 99),
                        command(gate, expires: 131), command(gate, expires: .nan),
                        command(gate, character: "aemeath"), command(gate, form: "second"),
                        command(gate, action: .moveTo, target: "unknown"), command(gate, action: .keepDistance, distance: 4),
                        command(gate, action: .follow, target: "patrol_stop_1")] {
            precondition(!admit(invalid, to: &gate).accepted)
        }
        let movement = command(gate, action: .moveTo, target: "patrol_stop_1")
        precondition(admit(movement, to: &gate).accepted)
        let finished = gate.report(commandID: movement.commandID, status: .completed, reason: "实际到达", phase: "completed", now: 104)
        precondition(finished.first?.status == .completed && gate.active == nil)
        let encodedResult = try JSONEncoder().encode(finished[0])
        let receipt = try JSONSerialization.jsonObject(with: encodedResult) as! [String: Any]
        precondition(Set(receipt.keys) == ["command_id", "control_session", "control_epoch", "character_id", "form_id", "turn_id", "status", "reason", "phase", "sequence", "at"])
        var encodedIntent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(intent)) as! [String: Any]
        encodedIntent["x"] = 10
        let malformed = try JSONSerialization.data(withJSONObject: encodedIntent)
        precondition((try? JSONDecoder().decode(SpatialIntent.self, from: malformed)) == nil)
        let optionalIntent = try JSONDecoder().decode(OptionalSpatialIntent.self, from: malformed)
        precondition(optionalIntent.value == nil)
        encodedIntent.removeValue(forKey: "x")
        encodedIntent["distance"] = NSNull()
        let nullParameter = try JSONSerialization.data(withJSONObject: encodedIntent)
        precondition((try? JSONDecoder().decode(SpatialIntent.self, from: nullParameter)) == nil)
        _ = gate.configure(enabled: true, character: "aemeath", form: "first", now: 105)
        precondition(!admit(intent, to: &gate).accepted)
        let unsupported = command(gate, character: "aemeath")
        precondition(!gate.admit(unsupported, turnID: unsupported.turnID, actions: [.stop], targets: [], now: 100).accepted)
        _ = gate.configure(enabled: true, character: "hsin", form: "first", now: 100)
        for index in 0..<128 {
            let candidate = command(gate, id: String(format: "%032x", index))
            precondition(admit(candidate, to: &gate).accepted)
        }
        precondition(!admit(command(gate, id: String(repeating: "c", count: 32)), to: &gate).accepted)
        let fresh = command(gate, id: String(repeating: "c", count: 32), issued: 121, expires: 141)
        precondition(gate.admit(fresh, turnID: fresh.turnID, actions: actions, targets: targets, now: 121).accepted)
        print("PASS: opt-in gate, role/form/turn/epoch binding, TTL, strict parameters/JSON, replay/capacity, cancellation precedence and lifecycle wire schema")
    }
}
