import Foundation

/// Always-on lifecycle metadata; never pass selected text, prompts, credentials,
/// headers, response bodies or URL queries to this logger. I/O stays off the UI.
public enum RuntimeDiagnostics {
    private static let queue = DispatchQueue(label: "local.selectiontranslator.runtime-log", qos: .utility)
    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SelectionTranslator/runtime.log")
    }
    public static func record(_ event: String, _ fields: [String: String] = [:]) {
        var entry = fields
        entry["event"] = event
        entry["time"] = ISO8601DateFormatter().string(from: Date())
        let snapshot = entry
        queue.async {
            do {
                let fm = FileManager.default, file = url
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                       attributes: [.posixPermissions: 0o700])
                if let size = try? fm.attributesOfItem(atPath: file.path)[.size] as? NSNumber, size.intValue > 512 * 1024 {
                    let old = file.appendingPathExtension("previous")
                    if fm.fileExists(atPath: old.path) { try fm.removeItem(at: old) }
                    try fm.moveItem(at: file, to: old)
                }
                var data = try JSONSerialization.data(withJSONObject: snapshot, options: [.sortedKeys])
                data.append(10)
                if !fm.fileExists(atPath: file.path) {
                    guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return }
                }
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.seekToEnd(); try handle.write(contentsOf: data)
            } catch { NSLog("Selection Translator: cannot write runtime log.") }
        }
    }
}
