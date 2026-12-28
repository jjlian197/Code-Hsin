import Foundation
import CryptoKit
#if canImport(Security)
import Security
#endif
#if canImport(CoreImage)
import CoreImage
#endif

/// Wire models and pure helpers for the unified Pinned-HTTPS `mac-gateway` (`/api/v1/*`).
/// Kept independent of `CompanionStore` so the 3D companion engine can later move into
/// `aemeath-ios-remote` without rewriting networking or pairing logic.
public struct UnifiedGatewayPairing: Codable, Equatable, Sendable {
    public let host: String
    public let port: Int
    public let certSHA256: String
    public let deviceId: String
    public let deviceName: String

    public init(host: String, port: Int, certSHA256: String, deviceId: String, deviceName: String) {
        self.host = host
        self.port = port
        self.certSHA256 = certSHA256.lowercased()
        self.deviceId = deviceId
        self.deviceName = deviceName
    }

    public var baseURL: URL? {
        guard port >= 1 && port <= 65535, !host.trimmingCharacters(in: .whitespaces).isEmpty else {
            return nil
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host.trimmingCharacters(in: .whitespaces)
        components.port = port
        return components.url
    }

    public static func isValidFingerprint(_ fingerprint: String) -> Bool {
        let normalized = fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalized.count == 64 else { return false }
        return normalized.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }
}

/// Parsed representation of `aemeath://pair?host=...&port=8765&pin=...&code=...`
/// matching `aemeath-ios-remote/scripts/pair-qr.swift` for zero-typing pairing on AVP.
public struct UnifiedGatewayPairingURI: Equatable, Sendable {
    public let host: String
    public let port: Int
    public let certSHA256: String
    public let code: String

    public static func parse(_ raw: String) -> UnifiedGatewayPairingURI? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "aemeath",
              components.host?.lowercased() == "pair",
              let items = components.queryItems else {
            return nil
        }
        var map: [String: String] = [:]
        for item in items {
            if let value = item.value {
                map[item.name.lowercased()] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard let host = map["host"], !host.isEmpty,
              let portStr = map["port"], let port = Int(portStr), (1...65535).contains(port),
              let pin = map["pin"], UnifiedGatewayPairing.isValidFingerprint(pin),
              let code = map["code"]?.uppercased(), code.count >= 6, code.count <= 16,
              code.unicodeScalars.allSatisfy({
                  (65...90).contains($0.value) || (48...57).contains($0.value)
              }) else {
            return nil
        }
        return UnifiedGatewayPairingURI(
            host: host,
            port: port,
            certSHA256: pin.lowercased(),
            code: code
        )
    }
}

#if canImport(CoreImage)
/// Offline QR code decoder for photos picked via `PhotosPicker` (no raw camera permission needed).
public enum UnifiedGatewayQRCodeDecoder {
    public static func decode(from imageData: Data) -> String? {
        guard let ciImage = CIImage(data: imageData) else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: context,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ) else {
            return nil
        }
        let features = detector.features(in: ciImage)
        for feature in features {
            if let qr = feature as? CIQRCodeFeature,
               let message = qr.messageString?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                return message
            }
        }
        return nil
    }
}
#endif

public enum UnifiedGatewaySSEEvent: Equatable, Sendable {
    case delta(turnId: String, characterId: String, text: String)
    case segment(turnId: String?, index: Int, text: String, audioBase64: String?, durationMs: Int?, audioError: String?)
    case spatialIntent(turnId: String, rawJSON: String)
    case spatialIntentError(turnId: String, error: String)
    case done(turnId: String?, characterId: String?, sessionId: String, reply: String)
    case error(turnId: String?, code: String, message: String)
}

/// Incremental parser for `text/event-stream` frames emitted by `/api/v1/chat/stream`.
public struct UnifiedGatewaySSEParser: Sendable {
    private var buffer = ""

    public init() {}

    public mutating func feed(_ chunk: String) -> [UnifiedGatewaySSEEvent] {
        buffer.append(chunk)
        var events: [UnifiedGatewaySSEEvent] = []
        while let range = buffer.range(of: "\n\n") {
            let block = String(buffer[..<range.lowerBound])
            buffer.removeSubrange(..<range.upperBound)
            if let event = Self.parseBlock(block) {
                events.append(event)
            }
        }
        return events
    }

    public static func parseBlock(_ block: String) -> UnifiedGatewaySSEEvent? {
        var eventName = ""
        var dataLines: [String] = []
        for rawLine in block.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : String(rawLine)
            if line.hasPrefix("event:") {
                eventName = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("data:") {
                dataLines.append(line.dropFirst(5).trimmingCharacters(in: .whitespaces))
            }
        }
        guard !eventName.isEmpty, !dataLines.isEmpty else { return nil }
        let rawData = dataLines.joined(separator: "\n")
        guard let data = rawData.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        switch eventName {
        case "delta":
            guard let text = json["text"] as? String else { return nil }
            let turnId = (json["turn_id"] as? String) ?? ""
            let characterId = (json["character_id"] as? String) ?? "aemeath"
            return .delta(turnId: turnId, characterId: characterId, text: text)

        case "segment":
            guard let index = json["index"] as? Int,
                  let text = json["text"] as? String else { return nil }
            return .segment(
                turnId: json["turn_id"] as? String,
                index: index,
                text: text,
                audioBase64: json["audio_b64"] as? String,
                durationMs: json["duration_ms"] as? Int,
                audioError: json["audio_error"] as? String
            )

        case "spatial_intent":
            guard let turnId = json["turn_id"] as? String,
                  let intentObj = json["intent"],
                  let intentData = try? JSONSerialization.data(withJSONObject: intentObj, options: [.sortedKeys]),
                  let intentJSON = String(data: intentData, encoding: .utf8) else {
                return nil
            }
            return .spatialIntent(turnId: turnId, rawJSON: intentJSON)

        case "spatial_intent_error":
            let turnId = (json["turn_id"] as? String) ?? ""
            let message = (json["error"] as? String) ?? "空间指令无效"
            return .spatialIntentError(turnId: turnId, error: message)

        case "done":
            guard let sessionId = json["session_id"] as? String,
                  let reply = json["reply"] as? String else { return nil }
            return .done(
                turnId: json["turn_id"] as? String,
                characterId: json["character_id"] as? String,
                sessionId: sessionId,
                reply: reply
            )

        case "error":
            let code = (json["code"] as? String) ?? "gateway_error"
            let message = (json["message"] as? String) ?? "网关请求失败"
            return .error(turnId: json["turn_id"] as? String, code: code, message: message)

        default:
            return nil
        }
    }
}

public enum UnifiedGatewayError: Error, LocalizedError, Sendable {
    case invalidEndpoint
    case invalidFingerprint
    case unauthorized(String)
    case httpStatus(Int, String, String)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "网关地址或端口无效。"
        case .invalidFingerprint: return "证书 SHA-256 指纹格式无效。"
        case .unauthorized(let msg): return msg
        case .httpStatus(_, _, let msg): return msg
        case .invalidResponse: return "网关响应格式无效。"
        }
    }
}

#if canImport(Security)
/// `URLSessionDelegate` enforcing SHA-256 certificate pinning matching `mac-gateway`.
public final class GatewayPinningDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let expectedSHA256: String

    public init(expectedSHA256: String) {
        self.expectedSHA256 = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
        if digest == expectedSHA256 {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
#endif

/// Request builder for all `/api/v1/*` routes used by the visionOS companion client.
public struct UnifiedGatewayRequestBuilder: Sendable {
    public let baseURL: URL
    public let bearerToken: String?

    public init(baseURL: URL, bearerToken: String? = nil) {
        self.baseURL = baseURL
        self.bearerToken = bearerToken
    }

    private func authorized(_ path: String, method: String, queryItems: [URLQueryItem] = []) -> URLRequest? {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        guard let url = components?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let token = bearerToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    public func capabilitiesRequest() -> URLRequest? {
        authorized("api/v1/chat/capabilities", method: "GET")
    }

    public func pairRequest(code: String, deviceName: String) -> URLRequest? {
        guard var req = authorized("api/v1/pair", method: "POST") else { return nil }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "code": code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
            "device_name": deviceName,
        ])
        return req
    }

    public func chatStreamRequest(
        text: String,
        characterId: String,
        language: String,
        turnId: String,
        sessionId: String? = nil,
        wantAudio: Bool = true,
        spatialControl: [String: Any]? = nil
    ) -> URLRequest? {
        guard var req = authorized("api/v1/chat/stream", method: "POST") else { return nil }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        var body: [String: Any] = [
            "text": text,
            "character_id": characterId,
            "language": language,
            "turn_id": turnId,
            "want_audio": wantAudio,
        ]
        if let sessionId, !sessionId.isEmpty {
            body["session_id"] = sessionId
        }
        if let spatialControl {
            body["spatial_control"] = spatialControl
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    public func cancelRequest(turnId: String? = nil, characterId: String? = nil) -> URLRequest? {
        guard var req = authorized("api/v1/chat/cancel", method: "POST") else { return nil }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [:]
        if let turnId { body["turn_id"] = turnId }
        if let characterId { body["character_id"] = characterId }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    public func ttsRequest(text: String, characterId: String, language: String, purpose: String = "touch") -> URLRequest? {
        guard var req = authorized("api/v1/chat/tts", method: "POST") else { return nil }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "text": text,
            "character_id": characterId,
            "language": language,
            "purpose": purpose,
        ])
        return req
    }

    public func transcribeRequest(wavData: Data, provider: String, language: String, characterId: String) -> URLRequest? {
        let items = [
            URLQueryItem(name: "provider", value: provider),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "character_id", value: characterId),
        ]
        guard var req = authorized("api/v1/chat/transcribe", method: "POST", queryItems: items) else { return nil }
        req.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        req.httpBody = wavData
        return req
    }

    public func spatialReceiptRequest(_ receipt: [String: Any]) -> URLRequest? {
        guard var req = authorized("api/v1/spatial/receipt", method: "POST") else { return nil }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: receipt)
        return req
    }
}
