import Foundation

/// OpenAI-compatible SSE decoder. Preview content is provisional; callers must
/// still validate the complete response before changing the clipboard.
public struct ChatCompletionStream {
    public private(set) var content = ""
    public private(set) var isFinished = false
    private var lines: [String] = []
    private var eventBytes = 0
    private var contentBytes = 0
    private var firstLine = true
    public init() {}

    @discardableResult public mutating func consume(line raw: String) throws -> Bool {
        guard !isFinished else { return false }
        var line = raw
        if firstLine {
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
            firstLine = false
        }
        if line.hasSuffix("\r") { line.removeLast() }
        if line.isEmpty { return try flush() }
        guard line.hasPrefix("data:") else { return false } // comments, event/id/retry fields
        var data = String(line.dropFirst(5))
        if data.hasPrefix(" ") { data.removeFirst() }
        eventBytes += data.utf8.count
        guard eventBytes <= 1024 * 1024 else { throw invalid("The SSE event is too large.") }
        lines.append(data)
        let combined = lines.joined(separator: "\n")
        // Chat Completions normally sends one complete JSON object per data line.
        // Eagerly dispatch it, also supporting clients that omit empty SSE lines.
        if combined == "[DONE]" || (try? JSONSerialization.jsonObject(with: Data(combined.utf8))) != nil {
            return try flush()
        }
        return false
    }
    public mutating func finish() throws -> String {
        _ = try flush()
        guard isFinished, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("The stream is empty or ended before the translation was complete.")
        }
        return content
    }
    private func invalid(_ detail: String) -> TranslatorError {
        .message("API streaming error. \(detail) You can turn off streaming in settings.")
    }
    private mutating func flush() throws -> Bool {
        guard !lines.isEmpty else { return false }
        let data = lines.joined(separator: "\n")
        lines.removeAll(keepingCapacity: true); eventBytes = 0
        if data == "[DONE]" { isFinished = true; return false }
        if data.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        guard let root = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any],
              root["error"] == nil, let choices = root["choices"] as? [[String: Any]] else {
            throw invalid("Invalid SSE response.")
        }
        guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return false } // usage-only event
        if let reason = choice["finish_reason"] as? String {
            guard reason == "stop" else { throw invalid("The model stopped responding (\(reason == "length" ? "length limit" : "incomplete text")).") }
            isFinished = true
        }
        var changed = false
        if let delta = choice["delta"] as? [String: Any], let value = delta["content"], !(value is NSNull) {
            guard let text = value as? String else { throw invalid("Invalid text fragment.") }
            contentBytes += text.utf8.count
            guard contentBytes <= 4 * 1024 * 1024 else { throw invalid("The response is too large.") }
            content += text; changed = !text.isEmpty
        } else if let message = choice["message"] as? [String: Any], let text = message["content"] as? String {
            guard text.utf8.count <= 4 * 1024 * 1024 else { throw invalid("The response is too large.") }
            content = text; contentBytes = text.utf8.count; changed = true
        }
        return changed
    }
}
