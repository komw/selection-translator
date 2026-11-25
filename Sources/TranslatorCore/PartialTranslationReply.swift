import Foundation

/// Lenient, bounded JSON-prefix reader for DISPLAY ONLY. It exposes completed
/// IDs and partial text strings without displaying JSON syntax in the preview.
/// Full paste validation is still performed by TranslationReply.parse/validate.
public enum PartialTranslationReply {
    public static func segments(in content: String) -> [Int: String] {
        guard let start = content.firstIndex(of: "{") else { return [:] }
        var parser = PrefixParser(String(content[start...]))
        guard case .object(let root)? = parser.value(depth: 0), case .array(let segments)? = root["segments"] else { return [:] }
        var result: [Int: String] = [:]
        for value in segments {
            guard case .object(let item) = value, case .number(let id)? = item["id"], id > 0,
                  case .string(let text)? = item["text"] else { continue }
            result[id] = text
        }
        return result
    }

    private indirect enum Node {
        case object([String: Node]), array([Node]), string(String), number(Int), other
    }
    private struct PrefixParser {
        let characters: [Unicode.Scalar]
        var index = 0
        init(_ text: String) { characters = Array(text.unicodeScalars) }
        mutating func whitespace() {
            while index < characters.count && CharacterSet.whitespacesAndNewlines.contains(characters[index]) { index += 1 }
        }
        mutating func value(depth: Int) -> Node? {
            guard depth < 32 else { return nil }
            whitespace()
            guard index < characters.count else { return nil }
            switch characters[index] {
            case "{":
                index += 1
                var object: [String: Node] = [:]
                while index < characters.count {
                    whitespace()
                    if take("}") { break }
                    guard index < characters.count, characters[index] == "\"" else { break }
                    let (key, complete) = string()
                    guard complete else { break }
                    whitespace()
                    guard take(":"), let item = value(depth: depth + 1) else { break }
                    object[key] = item
                    whitespace()
                    guard take(",") else { _ = take("}"); break }
                }
                return .object(object)
            case "[":
                index += 1
                var array: [Node] = []
                while index < characters.count {
                    whitespace()
                    if take("]") { break }
                    guard let item = value(depth: depth + 1) else { break }
                    array.append(item); whitespace()
                    guard take(",") else { _ = take("]"); break }
                }
                return .array(array)
            case "\"": return .string(string().0)
            case "-", "0"..."9":
                let start = index
                if characters[index] == "-" { index += 1 }
                while index < characters.count && ("0"..."9").contains(characters[index]) { index += 1 }
                // Do not mistake an unfinished id 1 for id 12 on the next chunk.
                guard index < characters.count, let number = Int(String(String.UnicodeScalarView(characters[start..<index]))) else { return nil }
                return .number(number)
            default:
                let start = index
                while index < characters.count && ![",", "}", "]"].contains(characters[index]) { index += 1 }
                return index > start ? .other : nil
            }
        }
        mutating func take(_ char: Unicode.Scalar) -> Bool {
            guard index < characters.count && characters[index] == char else { return false }
            index += 1; return true
        }
        mutating func string() -> (String, Bool) {
            guard take("\"") else { return ("", false) }
            var output = String.UnicodeScalarView()
            while index < characters.count {
                let char = characters[index]; index += 1
                if char == "\"" { return (String(output), true) }
                if char != "\\" { output.append(char); continue }
                guard index < characters.count else { return (String(output), false) }
                let escape = characters[index]; index += 1
                switch escape {
                case "\"", "\\", "/": output.append(escape)
                case "n": output.append("\n")
                case "r": output.append("\r")
                case "t": output.append("\t")
                case "b": output.append("\u{8}")
                case "f": output.append("\u{C}")
                case "u":
                    guard let first = hexUnit() else { return (String(output), false) }
                    var point = first
                    if (0xD800...0xDBFF).contains(first) {
                        guard take("\\"), take("u"), let low = hexUnit(), (0xDC00...0xDFFF).contains(low) else { return (String(output), false) }
                        point = 0x10000 + (first - 0xD800) * 1024 + low - 0xDC00
                    }
                    guard let scalar = UnicodeScalar(point) else { return (String(output), false) }
                    output.append(scalar)
                default: return (String(output), false)
                }
            }
            return (String(output), false)
        }
        mutating func hexUnit() -> UInt32? {
            guard characters.count - index >= 4 else { return nil }
            let text = String(String.UnicodeScalarView(characters[index..<(index + 4)]))
            guard let number = UInt32(text, radix: 16) else { return nil }
            index += 4; return number
        }
    }
}
