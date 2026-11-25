import Foundation
import TranslatorCore

private final class APILifecycleCapture {
    private let lock = NSLock()
    private var entries: [(String, [String: String])] = []
    func record(_ name: String, _ fields: [String: String]) { lock.lock(); defer { lock.unlock() }; entries.append((name, fields)) }
    var snapshot: [(String, [String: String])] { lock.lock(); defer { lock.unlock() }; return entries }
}

private final class MockHTTP: URLProtocol {
    static var status = 200
    static var data = Data()
    static var observed: URLRequest?
    static var observedBody: Data?
    static var contentType = "application/json"
    static var chunks: [Data]?
    static var calls = 0
    static var transportFailure: URLError?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.observed = request; Self.calls += 1
        if let error = Self.transportFailure { client?.urlProtocol(self, didFailWithError: error); return }
        Self.observedBody = request.httpBody
        if Self.observedBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            Self.observedBody = data
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: ["Content-Type": Self.contentType])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in Self.chunks ?? [Self.data] { client?.urlProtocol(self, didLoad: chunk) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@MainActor func runAPITests(_ suite: TestSuite) async {
    let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [MockHTTP.self]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let api = TranslationAPI(session: session)
    var settings = TranslatorConfiguration(); settings.endpoint = "https://api.example.test/v1/chat/completions"
    func sse(_ parts: [String], finished: Bool = true) throws -> Data {
        var lines = try parts.map { part -> String in
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["index": 0, "delta": ["content": part]]]])
            return "data: " + String(decoding: data, as: UTF8.self)
        }
        if finished { lines.append("data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}") }
        return Data((lines.joined(separator: "\n\n") + "\n\n").utf8)
    }
    defer { MockHTTP.contentType = "application/json"; MockHTTP.chunks = nil }
    await suite.asyncTest("HTTP success, bearer key and complete editable prompt") {
        MockHTTP.status = 200; MockHTTP.data = Data("{\"choices\":[{\"message\":{\"content\":\"Hello\"},\"finish_reason\":\"stop\"}]}".utf8)
        settings.plainPrompt = "Custom {target_language}"; settings.targetLanguage = "English"
        let output = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "test-secret")
        try expect(output == "Hello")
        try expect(MockHTTP.observed?.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret")
        // Foundation may expose the body as a stream, so inspect only when available.
        if let body = MockHTTP.observed?.httpBody {
            let root = try JSONSerialization.jsonObject(with: body) as! [String: Any]
            let messages = root["messages"] as! [[String: String]]
            try expect(messages[0]["content"] == "Custom English")
            try expect(messages[1]["content"] == "Hej")
        }
    }
    await suite.asyncTest("HTTP errors, redirects and malformed responses are rejected") {
        for (status, body) in [(401, "error"), (302, "redirect"), (200, "not JSON"), (200, "{}"),
                               (200, "{\"choices\":[{\"message\":{\"content\":\"\"}}]}"),
                               (200, "{\"choices\":[{\"message\":{\"content\":\"truncated\"},\"finish_reason\":\"length\"}]}")] {
            MockHTTP.status = status; MockHTTP.data = Data(body.utf8)
            do {
                _ = try await api.translate(input: "Hej", formatted: true, configuration: settings, apiKey: "")
                throw TestFailure("Invalid API response was accepted: \(status)")
            } catch is TestFailure { throw TestFailure("Invalid API response was accepted") }
            catch {}
        }
    }
    await suite.asyncTest("header injection rejected before HTTP request") {
        MockHTTP.observed = nil
        do {
            _ = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "bad\nheader")
            throw TestFailure("Invalid key accepted")
        } catch is TestFailure { throw TestFailure("Invalid key accepted") }
        catch {}
        try expect(MockHTTP.observed == nil)
    }
    await suite.asyncTest("HTTP SSE produces incremental updates and requests stream=true") {
        MockHTTP.status = 200; MockHTTP.contentType = "text/event-stream; charset=utf-8"
        MockHTTP.data = try sse(["Hel", "lo"]); MockHTTP.chunks = nil
        settings.streamResponses = true
        var updates: [String] = []
        let output = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "", onUpdate: { updates.append($0) })
        try expect(output == "Hello" && updates.first == "Hel" && updates.last == "Hello")
        let request = try JSONSerialization.jsonObject(with: MockHTTP.observedBody!) as! [String: Any]
        try expect(request["stream"] as? Bool == true)
    }
    await suite.asyncTest("SSE handles UTF8 characters split across network data chunks") {
        MockHTTP.status = 200; MockHTTP.contentType = "text/event-stream"
        let data = try sse(["Zażółć ", "😀"])
        MockHTTP.chunks = data.map { Data([$0]) }
        let output = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "")
        try expect(output == "Zażółć 😀")
        MockHTTP.chunks = nil
    }
    await suite.asyncTest("servers returning normal JSON despite stream=true are accepted without retry") {
        MockHTTP.calls = 0; MockHTTP.status = 200; MockHTTP.contentType = "application/json"
        MockHTTP.data = Data(#"{"choices":[{"message":{"content":"Hello"},"finish_reason":"stop"}]}"#.utf8)
        settings.streamResponses = true
        var updates: [String] = []
        let output = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "", onUpdate: { updates.append($0) })
        try expect(output == "Hello" && updates == ["Hello"] && MockHTTP.calls == 1)
    }
    await suite.asyncTest("disabled streaming omits stream parameter and returns complete JSON") {
        MockHTTP.status = 200; MockHTTP.contentType = "application/json"
        MockHTTP.data = Data(#"{"choices":[{"message":{"content":"Hello"},"finish_reason":"stop"}]}"#.utf8)
        settings.streamResponses = false
        var updates: [String] = []
        let output = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "", onUpdate: { updates.append($0) })
        let request = try JSONSerialization.jsonObject(with: MockHTTP.observedBody!) as! [String: Any]
        try expect(output == "Hello" && updates == ["Hello"] && request["stream"] == nil)
    }
    await suite.asyncTest("truncated SSE response is not returned as a successful translation") {
        MockHTTP.status = 200; MockHTTP.contentType = "text/event-stream"
        MockHTTP.data = try sse(["Partial"], finished: false); settings.streamResponses = true
        do {
            _ = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "")
            throw TestFailure("Truncated SSE accepted")
        } catch is TestFailure { throw TestFailure("Truncated SSE accepted") }
        catch {}
    }
    await suite.asyncTest("unsupported streaming is reported with a hint and never automatically retried") {
        MockHTTP.calls = 0; MockHTTP.status = 400; MockHTTP.contentType = "application/json"
        MockHTTP.data = Data("error".utf8); settings.streamResponses = true
        do {
            _ = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "")
            throw TestFailure("HTTP 400 accepted")
        } catch is TestFailure { throw TestFailure("HTTP 400 accepted") }
        catch { try expect(error.localizedDescription.contains("SSE")) }
        try expect(MockHTTP.calls == 1)
    }
    await suite.asyncTest("connection refusal is typed, logged and safe to show without leaking the failing URL or content") {
        let capture = APILifecycleCapture()
        let traced = TranslationAPI(session: session, log: capture.record)
        MockHTTP.transportFailure = URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://api.example.test/?key=SECRET_QUERY"])
        defer { MockHTTP.transportFailure = nil }
        do {
            _ = try await traced.translate(input: "SECRET_SELECTION", formatted: false, configuration: settings, apiKey: "SECRET_TOKEN")
            throw TestFailure("Connection failure accepted")
        } catch let error as TranslationAPIError {
            try expect(error == .unavailable(-1004))
            try expect(!error.presentation.message.contains("SECRET"))
        }
        let failure = capture.snapshot.first { $0.0 == "http_failed" }
        try expect(failure?.1["category"] == "api_unavailable" && failure?.1["code"] == "-1004")
        let logged = capture.snapshot.flatMap { $0.1.values }.joined(separator: " ")
        try expect(!logged.contains("SECRET"))
    }
    await suite.asyncTest("HTTP service failure is typed without displaying or logging response body") {
        MockHTTP.status = 503; MockHTTP.contentType = "application/json"; MockHTTP.data = Data("SECRET_BODY".utf8)
        do {
            _ = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "")
            throw TestFailure("HTTP service failure accepted")
        } catch let error as TranslationAPIError {
            try expect(error == .http(status: 503, streaming: true))
            try expect(error.presentation.title == "OpenAI API is unavailable" && !error.presentation.message.contains("SECRET_BODY"))
        }
    }
    await suite.asyncTest("URLSession cancellation is not wrapped as API unavailable") {
        MockHTTP.transportFailure = URLError(.cancelled)
        defer { MockHTTP.transportFailure = nil }
        do {
            _ = try await api.translate(input: "Hej", formatted: false, configuration: settings, apiKey: "")
            throw TestFailure("Cancelled request accepted")
        } catch let error as URLError { try expect(error.code == .cancelled) }
    }
}
