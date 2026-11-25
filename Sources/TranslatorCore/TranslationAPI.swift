import Foundation

public protocol TranslationServing {
    func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                   apiKey: String) async throws -> String
    func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                   apiKey: String, onUpdate: @escaping @MainActor (String) -> Void) async throws -> String
}

public extension TranslationServing {
    func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                   apiKey: String, onUpdate: @escaping @MainActor (String) -> Void) async throws -> String {
        let result = try await translate(input: input, formatted: formatted, configuration: configuration, apiKey: apiKey)
        await onUpdate(result)
        return result
    }
}

public final class TranslationAPI: TranslationServing {
    private let session: URLSession
    private let log: (String, [String: String]) -> Void
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil) // Never forward credentials or selected text to a redirect.
        }
    }
    public init(session: URLSession? = nil, log: @escaping (String, [String: String]) -> Void = { _, _ in }) {
        self.log = log
        if let session = session { self.session = session }
        else {
            let config = URLSessionConfiguration.ephemeral
            config.urlCache = nil; config.timeoutIntervalForRequest = 60; config.timeoutIntervalForResource = 90
            self.session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        }
    }

    public func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                          apiKey: String) async throws -> String {
        try await translate(input: input, formatted: formatted, configuration: configuration, apiKey: apiKey, onUpdate: { _ in })
    }
    public func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                          apiKey: String, onUpdate: @escaping @MainActor (String) -> Void) async throws -> String {
        // Never use the network as an implicit fallback for unfinished local MLX.
        guard configuration.provider == .api else { throw LocalModelError.missingEngine }
        try configuration.validate()
        guard apiKey.rangeOfCharacter(from: .newlines) == nil else {
            throw TranslatorError.message("The API key cannot contain newline characters.")
        }
        var request = URLRequest(url: try configuration.validatedURL())
        request.httpMethod = "POST"; request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.streamResponses ? "text/event-stream, application/json" : "application/json", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        var payload: [String: Any] = [
            "model": configuration.model,
            "messages": [["role": "system", "content": configuration.prompt(formatted: formatted)],
                         ["role": "user", "content": input]],
            "temperature": 0.2,
        ]
        if configuration.streamResponses { payload["stream"] = true }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let requestID = UUID().uuidString
        let started = ProcessInfo.processInfo.systemUptime
        func trace(_ event: String, _ fields: [String: String] = [:]) {
            var fields = fields
            fields["request"] = requestID
            fields["elapsed_ms"] = "\(Int((ProcessInfo.processInfo.systemUptime - started) * 1000))"
            log(event, fields)
        }
        trace("http_request_begin", ["stream": "\(configuration.streamResponses)", "body_bytes": "\(request.httpBody?.count ?? 0)"])
        defer { trace("http_request_finished") }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            let http = response as? HTTPURLResponse
            let mime = http?.value(forHTTPHeaderField: "Content-Type")?.lowercased().components(separatedBy: ";").first ?? "missing"
            trace("http_headers", ["status": "\(http?.statusCode ?? 0)", "content_type": ["application/json", "text/event-stream", "missing"].contains(mime) ? mime : "other"])
            defer { bytes.task.cancel() }
            try Self.validateHTTP(response, streaming: configuration.streamResponses)
            return try await withTaskCancellationHandler {
                let eventStream = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true
                if configuration.streamResponses && eventStream {
                    var decoder = ChatCompletionStream()
                    var lastUpdate = -Double.greatestFiniteMagnitude
                    var lines = 0
                    trace("http_sse_begin")
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        lines += 1
                        if lines == 1 { trace("http_sse_first_line") }
                        let changed = try decoder.consume(line: line)
                        let now = ProcessInfo.processInfo.systemUptime
                        if changed && now - lastUpdate >= 0.05 {
                            lastUpdate = now
                            await onUpdate(decoder.content)
                        }
                        if decoder.isFinished { break }
                    }
                    let text = try decoder.finish()
                    trace("http_sse_done", ["lines": "\(lines)", "result_bytes": "\(text.utf8.count)"])
                    await onUpdate(text)
                    return text
                }
                // Some compatible servers ignore stream=true and return normal JSON.
                // Accept that response without silently issuing a second request.
                trace("http_json_begin")
                var data = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard data.count < 4 * 1024 * 1024 else { throw TranslatorError.message("The API response is too large.") }
                    data.append(byte)
                }
                trace("http_json_received", ["bytes": "\(data.count)"])
                let text = try Self.decodeResponse(data)
                trace("http_json_done", ["result_bytes": "\(text.utf8.count)"])
                await onUpdate(text)
                return text
            } onCancel: { bytes.task.cancel() }
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                trace("http_cancelled")
                throw error
            }
            if let failure = error as? TranslationAPIError {
                trace("http_failed", failure.logFields)
                throw failure
            }
            let original = error as NSError
            if original.domain == NSURLErrorDomain {
                let failure = TranslationAPIError.unavailable(original.code)
                trace("http_failed", failure.logFields)
                throw failure
            }
            trace("http_failed", ["category": "response_or_protocol", "domain": original.domain, "code": "\(original.code)"])
            throw error
        }
    }

    private static func validateHTTP(_ response: URLResponse, streaming: Bool) throws {
        guard let http = response as? HTTPURLResponse else { throw TranslatorError.message("Invalid HTTP response.") }
        guard (200...299).contains(http.statusCode) else {
            throw TranslationAPIError.http(status: http.statusCode, streaming: streaming)
        }
    }
    private static func decodeResponse(_ data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]], let first = choices.first,
              (first["finish_reason"] as? String) != "length",
              let message = first["message"] as? [String: Any], let text = message["content"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranslatorError.message("The API returned an empty, truncated, or invalid response.")
        }
        return text
    }
}
