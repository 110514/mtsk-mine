import Foundation
import Testing
@testable import mtsk

@Suite("OpenAI-compatible TTS", .serialized)
struct OpenAICompatibleTTSProviderTests {
    @Test(arguments: ["demo", ""])
    func connectionTestUsesCustomVoiceInsteadOfAlloy(configuredVoice: String) async throws {
        let recorder = DemoOnlyTTSRecorder()
        DemoOnlyTTSURLProtocol.handler = { request in
            try recorder.handle(request)
        }
        defer { DemoOnlyTTSURLProtocol.handler = nil }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoOnlyTTSURLProtocol.self]
        let provider = OpenAICompatibleTTSProvider(
            baseURL: "https://tts.example/v1",
            configuredVoice: configuredVoice,
            apiKeyProvider: { "fixture" },
            urlSession: URLSession(configuration: configuration)
        )

        try await provider.testConnection()

        #expect(recorder.requestedVoices == ["demo"])
    }
}

private final class DemoOnlyTTSRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var voices: [String] = []

    var requestedVoices: [String] {
        lock.lock()
        defer { lock.unlock() }
        return voices
    }

    func handle(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        let url = try #require(request.url)
        switch url.path {
        case "/v1/audio/voices":
            let data = Data(#"{"data":[{"id":"demo","name":"Demo"}]}"#.utf8)
            return (response(url: url, statusCode: 200), data)
        case "/v1/audio/speech":
            let payload = try #require(
                JSONSerialization.jsonObject(with: bodyData(from: request)) as? [String: Any]
            )
            let voice = try #require(payload["voice"] as? String)
            lock.lock()
            voices.append(voice)
            lock.unlock()
            guard voice == "demo" else {
                return (
                    response(url: url, statusCode: 400),
                    Data(#"{"error":"voice_not_found"}"#.utf8)
                )
            }
            return (response(url: url, statusCode: 200), Data([0x49, 0x44, 0x33, 0x00]))
        default:
            return (response(url: url, statusCode: 404), Data())
        }
    }

    private func bodyData(from request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    private func response(url: URL, statusCode: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
    }
}

private final class DemoOnlyTTSURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "tts.example"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
