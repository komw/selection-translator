import Foundation

public struct SlackOutput {
    public let plainText: String
    public let html: String
    public let customData: Data
}

public struct SlackDocument {
    public let segments: [TranslationSegment]
    private let document: [String: Any]
    private let operations: [[String: Any]]
    private let parts: [Int: [Part]]
    private let sourcePlain: String?
    private enum Part { case raw(String), text(Int, String, String) }

    public init?(customData: Data, translateCodeText: Bool = true) throws {
        let entries = try ChromiumClipboard.decode(customData)
        guard let source = entries["slack/texty"] else { return nil }
        guard let data = source.data(using: .utf8),
              let delta = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ops = delta["ops"] as? [[String: Any]], !ops.isEmpty else {
            throw TranslatorError.message("Invalid slack/texty document in the clipboard.")
        }
        var protected = Set<Int>(), lineOps: [Int] = []
        for (i, op) in ops.enumerated() {
            guard op["insert"] is String || op["insert"] is [String: Any],
                  op["attributes"] == nil || op["attributes"] is [String: Any] else {
                throw TranslatorError.message("Invalid operation in the Slack document.")
            }
            let attrs = op["attributes"] as? [String: Any] ?? [:]
            if Self.enabled(attrs["slackmention"]) { protected.insert(i) }
            if !translateCodeText {
                if Self.enabled(attrs["code"]) || Self.enabled(attrs["code-block"]) { protected.insert(i) }
                lineOps.append(i)
                if let text = op["insert"] as? String, text.contains("\n") {
                    if Self.enabled(attrs["code-block"]) { protected.formUnion(lineOps) }
                    lineOps = text.hasSuffix("\n") ? [] : [i]
                }
            }
        }
        var segments: [TranslationSegment] = [], parts: [Int: [Part]] = [:]
        let pattern = try NSRegularExpression(pattern: "[^\\r\\n]+|[\\r\\n]")
        for (i, op) in ops.enumerated() {
            guard let text = op["insert"] as? String, !protected.contains(i) else { continue }
            var pieces: [Part] = []
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                let raw = String(text[range])
                let core = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if core.isEmpty { pieces.append(.raw(raw)); continue }
                let span = raw.range(of: core)!
                let id = segments.count + 1
                segments.append(.init(id: id, text: core))
                pieces.append(.text(id, String(raw[..<span.lowerBound]), String(raw[span.upperBound...])))
            }
            parts[i] = pieces
        }
        self.segments = segments; self.parts = parts
        document = delta; operations = ops; sourcePlain = entries["public.utf8-plain-text"]
    }

    public func render(_ reply: TranslationReply) throws -> SlackOutput {
        let translated = try TranslationValidation.map(segments: segments, reply: reply, preserveLineBoundaries: true)
        let ops = translatedOperations(translated)
        var delta = document; delta["ops"] = ops
        let json = try JSONSerialization.data(withJSONObject: delta, options: [.sortedKeys])
        let plain = plainRepresentation(ops)
        let custom = try ChromiumClipboard.encode([
            "slack/texty": String(decoding: json, as: UTF8.self), "public.utf8-plain-text": plain,
        ])
        return SlackOutput(plainText: plain, html: Self.html(ops), customData: custom)
    }

    public var plainText: String {
        if let sourcePlain = sourcePlain, !sourcePlain.isEmpty { return sourcePlain }
        return Self.plain(operations)
    }
    public func preview(_ translated: [Int: String]) -> String {
        guard !translated.isEmpty else { return "" }
        return plainRepresentation(translatedOperations(translated))
    }
    private func translatedOperations(_ translated: [Int: String]) -> [[String: Any]] {
        var ops = operations
        for (index, pieces) in parts {
            ops[index]["insert"] = pieces.map { part in
                switch part {
                case .raw(let text): return text
                case .text(let id, let prefix, let suffix): return prefix + (translated[id] ?? "") + suffix
                }
            }.joined()
        }
        return ops
    }
    private func plainRepresentation(_ ops: [[String: Any]]) -> String {
        var plain = Self.plain(ops)
        let original = Self.plain(operations)
        if original.hasSuffix("\n"), sourcePlain == String(original.dropLast()), plain.hasSuffix("\n") { plain.removeLast() }
        return plain
    }

    private static func enabled(_ value: Any?) -> Bool {
        guard let value = value, !(value is NSNull) else { return false }
        if let boolean = value as? Bool { return boolean }
        return true
    }
    private static func embed(_ value: Any?) -> String {
        guard let dict = value as? [String: Any] else { return "" }
        let content = dict["mention"] ?? dict["emoji"] ?? dict
        if let text = content as? String { return text }
        guard let content = content as? [String: Any] else { return "" }
        return ["text", "label", "name", "value"].compactMap { content[$0] as? String }.first ?? ""
    }
    private static func plain(_ ops: [[String: Any]]) -> String {
        ops.map { ($0["insert"] as? String) ?? embed($0["insert"]) }.joined()
    }
    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
    private static func inline(_ text: String, _ attrs: [String: Any]) -> String {
        var output = escape(text)
        for (name, tag) in [("bold", "strong"), ("italic", "em"), ("underline", "u"), ("strike", "s"), ("code", "code")] {
            if enabled(attrs[name]) { output = "<\(tag)>\(output)</\(tag)>" }
        }
        if let link = attrs["link"] as? String, let scheme = URL(string: link)?.scheme?.lowercased(),
           ["http", "https", "mailto"].contains(scheme) {
            output = "<a href=\"\(escape(link))\">\(output)</a>"
        }
        return output
    }
    private static func html(_ ops: [[String: Any]]) -> String {
        var output = "<html><body>", line = "", list: String?
        var codeOpen = false
        func flush(_ attrs: [String: Any]) {
            let wanted: String? = attrs["list"] == nil ? nil : ((attrs["list"] as? String) == "ordered" ? "ol" : "ul")
            if wanted == nil && enabled(attrs["code-block"]) {
                if let list = list { output += "</\(list)>" }
                list = nil
                if codeOpen { output += "\n" } else { output += "<pre><code>"; codeOpen = true }
                output += line; line = ""
                return
            }
            if codeOpen { output += "</code></pre>"; codeOpen = false }
            if wanted != list {
                if let list = list { output += "</\(list)>" }
                if let wanted = wanted { output += "<\(wanted)>" }
                list = wanted
            }
            var tag = wanted != nil ? "li" : (enabled(attrs["code-block"]) ? "pre" : (enabled(attrs["blockquote"]) ? "blockquote" : "p"))
            if wanted == nil, let header = attrs["header"] as? Int, (1...6).contains(header) { tag = "h\(header)" }
            var declarations: [String] = []
            if let indent = attrs["indent"] as? Int, (1...8).contains(indent) { declarations.append("margin-left:\(indent * 20)px") }
            if let align = attrs["align"] as? String, ["center", "right", "justify"].contains(align) { declarations.append("text-align:\(align)") }
            let style = declarations.isEmpty ? "" : " style=\"\(declarations.joined(separator: ";"))\""
            output += "<\(tag)\(style)>\(line.isEmpty ? "<br>" : line)</\(tag)>"; line = ""
        }
        for op in ops {
            let attrs = op["attributes"] as? [String: Any] ?? [:]
            if let text = op["insert"] as? String {
                let chunks = text.components(separatedBy: "\n")
                for (i, chunk) in chunks.enumerated() {
                    if !chunk.isEmpty { line += inline(chunk, attrs) }
                    if i < chunks.count - 1 { flush(attrs) }
                }
            } else { line += inline(embed(op["insert"]), attrs) }
        }
        if !line.isEmpty { flush([:]) }
        if let list = list { output += "</\(list)>" }
        if codeOpen { output += "</code></pre>" }
        return output + "</body></html>"
    }
}
