import Foundation

public enum HTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "ndash": "–", "mdash": "—",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "bull": "•", "middot": "·",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "laquo": "«", "raquo": "»",
        "times": "×", "divide": "÷", "plusmn": "±", "deg": "°", "micro": "µ", "sect": "§",
        "para": "¶", "dagger": "†", "Dagger": "‡", "ensp": "\u{2002}", "emsp": "\u{2003}",
        "thinsp": "\u{2009}", "zwnj": "\u{200C}", "zwj": "\u{200D}", "lrm": "\u{200E}", "rlm": "\u{200F}",
        "aacute": "á", "Aacute": "Á", "eacute": "é", "Eacute": "É", "ouml": "ö", "uuml": "ü", "szlig": "ß",
    ]
    private static let pattern = try! NSRegularExpression(pattern: "&(#(?:[xX][0-9a-fA-F]+|[0-9]+)|[a-zA-Z][a-zA-Z0-9]+);")
    public static func decode(_ text: String) -> String {
        var result = text
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let nameRange = Range(match.range(at: 1), in: text), let range = Range(match.range, in: result) else { continue }
            let name = String(text[nameRange])
            let replacement: String?
            if name.hasPrefix("#") {
                let hex = name.lowercased().hasPrefix("#x")
                let digits = String(name.dropFirst(hex ? 2 : 1))
                replacement = UInt32(digits, radix: hex ? 16 : 10).flatMap(UnicodeScalar.init).map(String.init)
            } else { replacement = named[name] }
            if let replacement = replacement { result.replaceSubrange(range, with: replacement) }
        }
        return result
    }
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
    static func escape(_ text: String, preservingUnknownFrom source: String) -> String {
        let unknown = Set(pattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { match -> String? in
            guard let range = Range(match.range, in: source) else { return nil }
            let token = String(source[range])
            return decode(token) == token ? token : nil
        })
        var escaped = escape(text)
        for token in unknown { escaped = escaped.replacingOccurrences(of: escape(token), with: token) }
        return escaped
    }
}

public struct HTMLDocument {
    public let segments: [TranslationSegment]
    private let parts: [Part]
    private enum Part { case raw(String), text(Int, String, String, String, String) }
    private struct Token {
        let raw: String
        let name: String?
        let closing: Bool
        let selfClosing: Bool
        let isMarkup: Bool
    }
    private static let hidden: Set<String> = ["head", "script", "style", "title", "svg"]
    private static let void: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
    private static let blocks: Set<String> = ["p", "div", "li", "pre", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "section", "article"]

    public init(html source: String, translateCodeText: Bool = true) throws {
        var html = source
        if html.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Version:") {
            guard let start = html.firstIndex(of: "<") else { throw TranslatorError.message("Invalid CF_HTML header.") }
            html = String(html[start...])
        }
        let tokens = try Self.tokenize(html)
        var stack: [(String, Bool)] = [], parts: [Part] = [], segments: [TranslationSegment] = []
        for token in tokens {
            if token.isMarkup {
                parts.append(.raw(token.raw))
                if let name = token.name {
                    if token.closing {
                        if let index = stack.lastIndex(where: { $0.0 == name }) { stack.removeSubrange(index...) }
                    } else if !token.selfClosing && !Self.void.contains(name) {
                        let lowered = token.raw.lowercased()
                        let protected = (stack.last?.1 ?? false) || Self.hidden.contains(name)
                            || (!translateCodeText && ["pre", "code"].contains(name))
                            || Self.attribute("translate", matches: "no", in: lowered)
                            || Self.attribute("data-stringify-type", matches: "mention|channel", in: lowered)
                        stack.append((name, protected))
                    }
                }
            } else if stack.last?.1 == true {
                parts.append(.raw(token.raw))
            } else {
                let raw = token.raw
                let core = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = HTMLEntities.decode(core)
                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.raw(raw)); continue }
                let range = raw.range(of: core)!
                let id = segments.count + 1
                segments.append(.init(id: id, text: text))
                parts.append(.text(id, String(raw[..<range.lowerBound]), String(raw[range.upperBound...]), core, text))
            }
        }
        self.parts = parts; self.segments = segments
    }

    public func render(_ reply: TranslationReply) throws -> String {
        renderHTML(try TranslationValidation.map(segments: segments, reply: reply))
    }
    public func sourceText() throws -> String {
        try renderPlainText(.init(segments: segments))
    }
    public func preview(_ translated: [Int: String]) throws -> String {
        guard !translated.isEmpty else { return "" }
        return try Self.plainText(in: renderHTML(translated))
    }
    private func renderHTML(_ translated: [Int: String]) -> String {
        parts.map { part in
            switch part {
            case .raw(let text): return text
            case .text(let id, let prefix, let suffix, let original, let decoded):
                let value = translated[id] ?? ""
                return prefix + (value == decoded ? original : HTMLEntities.escape(value, preservingUnknownFrom: original)) + suffix
            }
        }.joined()
    }

    /// Plain fallback is extracted locally; no HTML importer or external resources.
    public func renderPlainText(_ reply: TranslationReply) throws -> String {
        try Self.plainText(in: render(reply))
    }
    private static func plainText(in html: String) throws -> String {
        let tokens = try tokenize(html)
        var hidden: [String] = [], output = ""
        for token in tokens {
            if token.isMarkup, let name = token.name {
                if token.closing {
                    if let i = hidden.lastIndex(of: name) { hidden.removeSubrange(i...) }
                    if hidden.isEmpty && Self.blocks.contains(name) && !output.hasSuffix("\n") { output += "\n" }
                } else if Self.hidden.contains(name) && !token.selfClosing { hidden.append(name) }
                else if hidden.isEmpty && (name == "br" || name == "hr") { output += "\n" }
            } else if !token.isMarkup && hidden.isEmpty { output += HTMLEntities.decode(token.raw) }
        }
        return output
    }

    private static func attribute(_ name: String, matches value: String, in tag: String) -> Bool {
        tag.range(of: "\\s" + name + "\\s*=\\s*(?:[\"'](?:" + value + ")[\"']|(?:" + value + ")(?=\\s|/?>))", options: .regularExpression) != nil
    }

    private static func tokenize(_ html: String) throws -> [Token] {
        let bytes = Array(html.utf8), lower = bytes.map { (65...90).contains($0) ? $0 + 32 : $0 }
        var pos = 0, tokens: [Token] = [], rawName: String?
        func text(_ start: Int, _ end: Int) -> String { String(decoding: bytes[start..<end], as: UTF8.self) }
        func failure() -> TranslatorError { .message("Cannot safely read HTML from the clipboard: unclosed tag or comment.") }
        func find(_ needle: [UInt8], from: Int) -> Int? {
            guard from <= bytes.count, needle.count <= bytes.count - from else { return nil }
            return (from...(bytes.count - needle.count)).first { Array(lower[$0..<($0 + needle.count)]) == needle }
        }
        while pos < bytes.count {
            if let name = rawName {
                var candidate = find(Array(("</" + name).utf8), from: pos)
                while let index = candidate {
                    let next = index + name.utf8.count + 2
                    if next < bytes.count && ([9, 10, 12, 13, 32, 62] as [UInt8]).contains(bytes[next]) { break }
                    candidate = find(Array(("</" + name).utf8), from: next)
                }
                guard let end = candidate else { throw failure() }
                if end > pos { tokens.append(.init(raw: text(pos, end), name: nil, closing: false, selfClosing: false, isMarkup: false)); pos = end }
                rawName = nil
            }
            if bytes[pos] != 60 {
                let start = pos
                while pos < bytes.count && bytes[pos] != 60 { pos += 1 }
                tokens.append(.init(raw: text(start, pos), name: nil, closing: false, selfClosing: false, isMarkup: false))
                continue
            }
            let start = pos
            if pos + 3 < bytes.count && Array(bytes[pos..<(pos + 4)]) == Array("<!--".utf8) {
                guard let end = find(Array("-->".utf8), from: pos + 4) else { throw failure() }
                pos = end + 3
                tokens.append(.init(raw: text(start, pos), name: nil, closing: false, selfClosing: false, isMarkup: true))
                continue
            }
            var quote: UInt8?, end: Int?
            pos += 1
            while pos < bytes.count {
                let byte = bytes[pos]
                if let current = quote { if byte == current { quote = nil } }
                else if byte == 34 || byte == 39 { quote = byte }
                else if byte == 62 { end = pos; break }
                pos += 1
            }
            guard let end = end else { throw failure() }
            pos = end + 1
            let raw = text(start, pos)
            let pattern = try NSRegularExpression(pattern: "^<\\s*(/?)\\s*([A-Za-z][A-Za-z0-9:_-]*)")
            var name: String?, closing = false
            if let match = pattern.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let nr = Range(match.range(at: 2), in: raw), let cr = Range(match.range(at: 1), in: raw) {
                name = raw[nr].lowercased(); closing = !raw[cr].isEmpty
            }
            let selfClosing = raw.range(of: "/\\s*>$", options: .regularExpression) != nil
            tokens.append(.init(raw: raw, name: name, closing: closing, selfClosing: selfClosing, isMarkup: true))
            if let name = name, !closing, !selfClosing, ["script", "style"].contains(name) { rawName = name }
        }
        guard rawName == nil else { throw failure() }
        return tokens
    }
}
