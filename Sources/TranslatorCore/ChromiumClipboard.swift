import Foundation

/// Chromium Pickle: payload length, entry count, then padded UTF-16LE key/value pairs.
public enum ChromiumClipboard {
    public static let type = "org.chromium.web-custom-data"

    public static func decode(_ data: Data) throws -> [String: String] {
        let bytes = Array(data)
        var offset = 0
        func fail() -> TranslatorError { .message("Corrupted Chromium clipboard data.") }
        func integer() throws -> Int {
            guard bytes.count >= 4, offset <= bytes.count - 4 else { throw fail() }
            let n = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
            offset += 4
            return Int(n)
        }
        let length = try integer()
        guard length == bytes.count - 4 else { throw fail() }
        let count = try integer()
        guard count <= (bytes.count - 8) / 8 else { throw fail() }
        func string() throws -> String {
            let count = try integer()
            guard count <= (bytes.count - offset) / 2 else { throw fail() }
            var units: [UInt16] = []
            units.reserveCapacity(count)
            for _ in 0..<count {
                units.append(UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8)
                offset += 2
            }
            let padding = (4 - count * 2 % 4) % 4
            guard padding <= bytes.count - offset else { throw fail() }
            offset += padding
            var i = 0
            while i < units.count {
                let unit = units[i]
                if (0xD800...0xDBFF).contains(unit) {
                    guard i + 1 < units.count, (0xDC00...0xDFFF).contains(units[i + 1]) else { throw fail() }
                    i += 2
                } else {
                    guard !(0xDC00...0xDFFF).contains(unit) else { throw fail() }
                    i += 1
                }
            }
            return String(decoding: units, as: UTF16.self)
        }
        var entries: [String: String] = [:]
        for _ in 0..<count {
            let key = try string()
            guard entries[key] == nil else { throw fail() }
            entries[key] = try string()
        }
        guard offset == bytes.count else { throw fail() }
        return entries
    }

    public static func encode(_ entries: [String: String]) throws -> Data {
        func integer(_ n: Int) throws -> [UInt8] {
            guard n >= 0, n <= Int(UInt32.max) else {
                throw TranslatorError.message("The clipboard data is too large.")
            }
            return (0..<4).map { UInt8((UInt32(n) >> ($0 * 8)) & 255) }
        }
        func string(_ text: String) throws -> [UInt8] {
            let units = Array(text.utf16)
            var output = try integer(units.count)
            for unit in units { output += [UInt8(unit & 255), UInt8(unit >> 8)] }
            output += Array(repeating: 0, count: (4 - units.count * 2 % 4) % 4)
            return output
        }
        var payload = try integer(entries.count)
        for key in entries.keys.sorted() {
            payload += try string(key)
            payload += try string(entries[key]!)
        }
        return Data(try integer(payload.count) + payload)
    }
}
