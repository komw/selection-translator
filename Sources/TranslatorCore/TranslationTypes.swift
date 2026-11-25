import Foundation

public enum TranslatorError: LocalizedError {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

public struct TranslationSegment: Codable, Equatable {
    public let id: Int
    public let text: String
    public init(id: Int, text: String) { self.id = id; self.text = text }
}

public struct TranslationReply: Codable {
    public let segments: [TranslationSegment]
    public init(segments: [TranslationSegment]) { self.segments = segments }

    public static func parse(_ content: String) throws -> Self {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = text.components(separatedBy: "\n")
        if lines.count >= 3, ["```", "```json"].contains(lines[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
           lines.last?.trimmingCharacters(in: .whitespacesAndNewlines) == "```" {
            text = lines.dropFirst().dropLast().joined(separator: "\n")
        }
        do { return try JSONDecoder().decode(Self.self, from: Data(text.utf8)) }
        catch { throw TranslatorError.message("The model did not return the required JSON with a segments array. Check the formatted-text prompt.") }
    }
}

public enum TranslationValidation {
    public static func map(segments: [TranslationSegment], reply: TranslationReply,
                           preserveLineBoundaries: Bool = false) throws -> [Int: String] {
        let expected = Set(segments.map(\.id))
        var result: [Int: String] = [:]
        for segment in reply.segments {
            guard expected.contains(segment.id), result[segment.id] == nil,
                  !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TranslatorError.message("The response contains an invalid, empty, or duplicate segment.")
            }
            if preserveLineBoundaries && segment.text.rangeOfCharacter(from: .newlines) != nil {
                throw TranslatorError.message("The model changed the line breaks in the Slack text. The selection was not changed.")
            }
            result[segment.id] = segment.text
        }
        guard result.count == expected.count else {
            throw TranslatorError.message("The model omitted some segments. The selection was not changed.")
        }
        return result
    }
}
