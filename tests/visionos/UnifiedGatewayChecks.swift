import Foundation
#if canImport(CoreImage)
import CoreImage
#endif

@main
struct UnifiedGatewayChecks {
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        // 1. Fingerprint validation
        let goodPin = String(repeating: "a1", count: 32)
        expect(UnifiedGatewayPairing.isValidFingerprint(goodPin), "valid 64-hex pin rejected")
        expect(!UnifiedGatewayPairing.isValidFingerprint("short"), "short pin accepted")
        expect(!UnifiedGatewayPairing.isValidFingerprint(String(repeating: "zz", count: 32)), "non-hex pin accepted")

        let pairing = UnifiedGatewayPairing(
            host: "192.168.1.10",
            port: 8765,
            certSHA256: goodPin.uppercased(),
            deviceId: "dev_1",
            deviceName: "AVP"
        )
        expect(pairing.baseURL?.absoluteString == "https://192.168.1.10:8765", "unexpected baseURL")
        expect(pairing.certSHA256 == goodPin, "pin should normalize lowercase")

        // 2. Request builder routing & auth
        let builder = UnifiedGatewayRequestBuilder(baseURL: pairing.baseURL!, bearerToken: "tok_test")
        let streamReq = builder.chatStreamRequest(
            text: "跟我来",
            characterId: "hsin",
            language: "ja",
            turnId: String(repeating: "0", count: 32),
            wantAudio: true
        )
        expect(streamReq?.httpMethod == "POST", "stream must be POST")
        expect(streamReq?.url?.path == "/api/v1/chat/stream", "unexpected stream path")
        expect(streamReq?.value(forHTTPHeaderField: "Authorization") == "Bearer tok_test", "missing bearer auth")

        let sttReq = builder.transcribeRequest(wavData: Data([1, 2, 3]), provider: "pc_bridge", language: "ja", characterId: "hsin")
        expect(sttReq?.url?.path == "/api/v1/chat/transcribe", "unexpected stt path")
        expect(sttReq?.url?.query?.contains("provider=pc_bridge") == true, "missing provider query")

        let cancelReq = builder.cancelRequest(turnId: "abc", characterId: "hsin")
        expect(cancelReq?.url?.path == "/api/v1/chat/cancel", "unexpected cancel path")

        let receiptReq = builder.spatialReceiptRequest(["command_id": "abc", "sequence": 1])
        expect(receiptReq?.url?.path == "/api/v1/spatial/receipt", "unexpected receipt path")

        // 3. Incremental SSE parser across split chunk boundaries
        var parser = UnifiedGatewaySSEParser()
        let raw =
            "event: delta\ndata: {\"turn_id\":\"t1\",\"character_id\":\"hsin\",\"text\":\"好的\"}\n\n" +
            "event: spatial_intent\ndata: {\"turn_id\":\"t1\",\"intent\":{\"action\":\"follow\"}}\n\n" +
            "event: segment\ndata: {\"turn_id\":\"t1\",\"index\":0,\"text\":\"好的。\",\"audio_b64\":\"AAAA\",\"duration_ms\":300}\n\n" +
            "event: done\ndata: {\"turn_id\":\"t1\",\"character_id\":\"hsin\",\"session_id\":\"s1\",\"reply\":\"好的。\"}\n\n"

        var collected: [UnifiedGatewaySSEEvent] = []
        let splitIdx = raw.index(raw.startIndex, offsetBy: 23)
        collected.append(contentsOf: parser.feed(String(raw[..<splitIdx])))
        collected.append(contentsOf: parser.feed(String(raw[splitIdx...])))
        expect(collected.count == 4, "expected 4 parsed SSE events, got \(collected.count)")
        expect(collected[0] == .delta(turnId: "t1", characterId: "hsin", text: "好的"), "delta mismatch")
        if case .spatialIntent(let tid, let json) = collected[1] {
            expect(tid == "t1" && json.contains("\"follow\""), "spatial intent mismatch")
        } else {
            expect(false, "expected spatialIntent")
        }
        expect(collected[2] == .segment(turnId: "t1", index: 0, text: "好的。", audioBase64: "AAAA", durationMs: 300, audioError: nil), "segment mismatch")
        expect(collected[3] == .done(turnId: "t1", characterId: "hsin", sessionId: "s1", reply: "好的。"), "done mismatch")

        // 4. One-tap `aemeath://pair` URI parser
        let uriString = "aemeath://pair?host=192.168.50.189&port=8765&pin=\(goodPin.uppercased())&code=abcd2345"
        let parsedURI = UnifiedGatewayPairingURI.parse(uriString)
        expect(parsedURI?.host == "192.168.50.189", "uri host mismatch")
        expect(parsedURI?.port == 8765, "uri port mismatch")
        expect(parsedURI?.certSHA256 == goodPin, "uri pin should normalize lowercase")
        expect(parsedURI?.code == "ABCD2345", "uri code should normalize uppercase")
        expect(UnifiedGatewayPairingURI.parse("https://pair?host=1.2.3.4&port=8765&pin=\(goodPin)&code=ABCD2345") == nil, "wrong scheme accepted")
        expect(UnifiedGatewayPairingURI.parse("aemeath://pair?host=1.2.3.4&port=99999&pin=\(goodPin)&code=ABCD2345") == nil, "invalid port accepted")
        expect(UnifiedGatewayPairingURI.parse("aemeath://pair?host=1.2.3.4&port=8765&pin=bad&code=ABCD2345") == nil, "invalid pin accepted")

        // 5. Offline QR code decode round-trip via CoreImage
        #if canImport(CoreImage)
        if let filter = CIFilter(name: "CIQRCodeGenerator") {
            filter.setValue(uriString.data(using: .utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            if let qrImage = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) {
                let ctx = CIContext()
                if let png = ctx.pngRepresentation(of: qrImage, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB()) {
                    let decoded = UnifiedGatewayQRCodeDecoder.decode(from: png)
                    expect(decoded == uriString, "QR decode mismatch: \(decoded ?? "nil")")
                }
            }
        }
        #endif

        print("PASS: unified gateway pairing, URI parser, QR decoder, request builders, and chunk-split SSE parser")
    }
}
