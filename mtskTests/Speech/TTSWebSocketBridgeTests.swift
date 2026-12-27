import Foundation
import Testing
@testable import mtsk

@Suite("TTS WebSocket bridge")
struct TTSWebSocketBridgeTests {

    @Test func rejectsNonWebSocketURL() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: #"{"url":"https://example.com/ws"}"#,
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
        #expect(result.contains("ws://"))
    }

    @Test func rejectsMalformedRequestJSON() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: "not-json",
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
        #expect(result.contains("\"status\":0"))
    }

    @Test func rejectsInvalidBinaryFrameBase64() {
        let result = TTSWebSocketBridge.performSync(
            requestJSON: #"{"url":"wss://example.com/ws","send":[{"type":"binary","data":"%%%"}]}"#,
            urlSession: .shared
        )
        #expect(result.contains("\"ok\":false"))
    }
}
