import Foundation
import TranslatorCore

private func event(_ text: String, finish: String? = nil, index: Int = 0) throws -> String {
    var choice: [String: Any] = ["index": index, "delta": ["content": text]]
    if let finish = finish { choice["finish_reason"] = finish }
    let data = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
    return "data: " + String(decoding: data, as: UTF8.self)
}

@MainActor func runStreamingTests(_ suite: TestSuite) {
    suite.test("SSE accumulates deltas and completes at stop") {
        var decoder = ChatCompletionStream()
        try expect(decoder.consume(line: event("Hel")))
        try expect(decoder.content == "Hel")
        _ = try decoder.consume(line: event("lo", finish: "stop"))
        try expect(decoder.isFinished && decoder.finish() == "Hello")
    }
    suite.test("SSE strips only the transport BOM, preserving BOM inside translated content") {
        var decoder = ChatCompletionStream()
        _ = try decoder.consume(line: "\u{FEFF}" + event("A\u{FEFF}B", finish: "stop"))
        try expect(decoder.finish() == "A\u{FEFF}B")
    }
    suite.test("SSE DONE marker completes providers without finish_reason") {
        var decoder = ChatCompletionStream()
        _ = try decoder.consume(line: event("Hello"))
        _ = try decoder.consume(line: "data: [DONE]")
        try expect(decoder.finish() == "Hello")
    }
    suite.test("SSE role, usage, keepalives, BOM and CRLF handled") {
        var decoder = ChatCompletionStream()
        for line in ["\u{FEFF}: keepalive\r", "event: message", "id: 1", "data: ", "", ":ping",
                     #"data: {"choices":[{"delta":{"role":"assistant","content":null}}]}"#,
                     #"data: {"choices":[],"usage":{"total_tokens":2}}"#] { _ = try decoder.consume(line: line) }
        _ = try decoder.consume(line: event("Cześć 😀\nworld", finish: "stop") + "\r")
        try expect(decoder.finish() == "Cześć 😀\nworld")
    }
    suite.test("SSE multiline data event") {
        var decoder = ChatCompletionStream()
        _ = try decoder.consume(line: #"data: {"choices":["#)
        _ = try decoder.consume(line: #"data: {"delta":{"content":"Hello"},"finish_reason":"stop"}]}"#)
        try expect(decoder.finish() == "Hello")
    }
    suite.test("SSE truncation cannot be mistaken for a complete translation") {
        var decoder = ChatCompletionStream()
        _ = try decoder.consume(line: event("Partial"))
        try expectError { _ = try decoder.finish() }
    }
    suite.test("SSE model length/tool/filter failures rejected") {
        for reason in ["length", "tool_calls", "content_filter"] {
            var decoder = ChatCompletionStream()
            _ = try decoder.consume(line: event("Partial"))
            try expectError { _ = try decoder.consume(line: event("", finish: reason)) }
        }
    }
    suite.test("SSE malformed events and error objects rejected") {
        var malformed = ChatCompletionStream()
        _ = try malformed.consume(line: "data: not-json")
        try expectError { _ = try malformed.consume(line: "") }
        var failed = ChatCompletionStream()
        try expectError { _ = try failed.consume(line: #"data: {"error":{"message":"Synthetic failure"}}"#) }
    }
    suite.test("SSE empty stream is not a successful result") {
        var decoder = ChatCompletionStream()
        _ = try decoder.consume(line: "data: [DONE]")
        try expectError { _ = try decoder.finish() }
    }
    suite.test("SSE only completion index zero is used") {
        var decoder = ChatCompletionStream()
        _ = try decoder.consume(line: event("Wrong", finish: "stop", index: 1))
        try expect(!decoder.isFinished && decoder.content.isEmpty)
        _ = try decoder.consume(line: event("Correct", finish: "stop"))
        try expect(decoder.finish() == "Correct")
    }
    suite.test("SSE oversized event rejected") {
        var decoder = ChatCompletionStream()
        try expectError { _ = try decoder.consume(line: "data: " + String(repeating: "x", count: 1024 * 1024 + 1)) }
    }
    suite.test("prefix JSON extracts unfinished translation strings, not markup") {
        let text = #"{"segments":[{"id":1,"text":"Hell"#
        try expect(PartialTranslationReply.segments(in: text) == [1: "Hell"])
        try expect(PartialTranslationReply.segments(in: #"{"segments":[{"id":1,"text":"Hello"},{"id":2,"text":"Wor"#) == [1: "Hello", 2: "Wor"])
    }
    suite.test("prefix JSON supports fences and text-before-id order") {
        let text = "```json\n" + #"{"segments":[{"text":"Hello","id":2}]}"#
        try expect(PartialTranslationReply.segments(in: text) == [2: "Hello"])
    }
    suite.test("prefix JSON decodes escapes without splitting emoji surrogate pairs") {
        let partial = #"{"segments":[{"id":1,"text":"Hi \uD83D\uDE"#
        try expect(PartialTranslationReply.segments(in: partial) == [1: "Hi "])
        let full = #"{"segments":[{"id":1,"text":"Hi \uD83D\uDE00\n\"quoted\" \\ \u0142"#
        try expect(PartialTranslationReply.segments(in: full) == [1: "Hi 😀\n\"quoted\" \\ ł"])
    }
    suite.test("unfinished numeric ID never targets the wrong segment") {
        try expect(PartialTranslationReply.segments(in: #"{"segments":[{"text":"Hello","id":1"#).isEmpty)
        try expect(PartialTranslationReply.segments(in: #"{"segments":[{"text":"Hello","id":12}]}"#) == [12: "Hello"])
    }
    suite.test("partial JSON remains display-only and tolerates invalid prefixes safely") {
        for prefix in ["", "not-json", "{", #"{"segments":[]}"#, #"{"unrelated":[{"id":1,"text":"Wrong"}]}"#] {
            try expect(PartialTranslationReply.segments(in: prefix).isEmpty)
        }
        let incomplete = #"{"segments":[{"id":1,"text":"Hello"#
        try expectError { _ = try TranslationReply.parse(incomplete) }
    }
    suite.test("Slack preview reconstructs mentions/newlines without exposing JSON syntax") {
        let doc = try SlackDocument(customData: slackData(slackFixture()))!
        let partial = doc.preview([1: "Okay", 3: "other text"])
        try expect(partial.contains("Okay @example") && partial.contains("other text"))
        try expect(!partial.contains("takie inny") && !partial.contains("\"segments\""))
        let full = TranslationReply(segments: doc.segments.map { .init(id: $0.id, text: "Translated \($0.id)") })
        let map = Dictionary(uniqueKeysWithValues: full.segments.map { ($0.id, $0.text) })
        try expect(doc.preview(map) == doc.render(full).plainText)
        try expect(doc.plainText.contains("takie inny"))
    }
    suite.test("HTML preview is plain text with protected labels and escaped replacements") {
        let doc = try HTMLDocument(html: "<p>Hej <span translate='no'>@example</span></p><code>tekst</code>")
        try expect(doc.sourceText().contains("Hej @example"))
        let partial = try doc.preview([1: "<b>Hello</b>"])
        try expect(partial.contains("<b>Hello</b> @example") && !partial.contains("<span"))
    }
    suite.test("old factory shortcut migrates to Command-backslash without losing other settings") {
        var old = TranslatorConfiguration(); old.shortcut = .legacyDefault
        old.model = "kept-model"; old.plainPrompt = "kept plain"; old.formattedPrompt = "kept rich"
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        json["shortcutDefaultsVersion"] = nil; json["showTranslationPreview"] = nil; json["streamResponses"] = nil
        let migrated = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        try expect(migrated.shortcut == .default && migrated.model == "kept-model")
        try expect(migrated.plainPrompt == "kept plain" && migrated.formattedPrompt == "kept rich")
        try expect(migrated.showTranslationPreview && migrated.streamResponses)
    }
    suite.test("custom shortcuts and newly chosen old shortcut are not overwritten") {
        var custom = TranslatorConfiguration()
        custom.shortcut = .init(keyCode: 17, modifiers: [.control, .shift], keyLabel: "T")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(custom)) as! [String: Any]
        json["shortcutDefaultsVersion"] = nil
        let migrated = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        try expect(migrated.shortcut == custom.shortcut)
        custom.shortcut = .legacyDefault
        let restored = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(custom))
        try expect(restored.shortcut == .legacyDefault)
    }
    suite.test("preview and streaming preferences persist independently") {
        var config = TranslatorConfiguration(); config.showTranslationPreview = false; config.streamResponses = false
        let restored = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
        try expect(!restored.showTranslationPreview && !restored.streamResponses)
    }
}
