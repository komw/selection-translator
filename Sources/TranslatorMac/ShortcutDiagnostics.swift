import Foundation

/// Technical hotkey lifecycle only. Never log NSEvent characters, selected text,
/// API configuration, request headers or credentials here.
@MainActor public enum ShortcutDiagnostics {
    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SelectionTranslator/shortcuts.log")
    }
    public static func record(_ event: String, fields: [String: Any] = [:]) {
        do {
            let file = url, fm = FileManager.default
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            if let size = try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber, size.intValue > 256 * 1024 {
                let old = file.appendingPathExtension("previous")
                if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
                try fm.moveItem(at: file, to: old)
            }
            var entry = fields
            entry["event"] = event
            entry["time"] = ISO8601DateFormatter().string(from: Date())
            var data = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys])
            data.append(10)
            if !fm.fileExists(atPath: file.path) {
                guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd(); try handle.write(contentsOf: data)
        } catch { NSLog("Selection Translator: cannot write shortcut diagnostics.") }
    }
}
