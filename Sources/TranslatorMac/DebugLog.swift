import Foundation

@MainActor public enum DebugLog {
    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SelectionTranslator/debug.log")
    }
    /// Called only when the user explicitly enables input diagnostics.
    /// Payloads must never contain configuration, HTTP headers or API credentials.
    public static func write(_ input: [String: Any]) {
        do {
            let fm = FileManager.default, file = url
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            if let size = try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber,
               size.intValue > 512 * 1024 {
                let previous = file.appendingPathExtension("previous")
                if fm.fileExists(atPath: previous.path) { try fm.removeItem(at: previous) }
                try fm.moveItem(at: file, to: previous)
            }
            var entry = input; entry["timestamp"] = ISO8601DateFormatter().string(from: Date())
            var data = try JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys])
            data.append(contentsOf: "\n\n".utf8)
            if !fm.fileExists(atPath: file.path) {
                guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: data)
        } catch { NSLog("Selection Translator: cannot write diagnostic log.") }
    }
}
