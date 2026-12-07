import Foundation

/// Private stand-in for `TranslatorCore.LocalModelError`. The helper package
/// is self-contained (it must not depend on the app package), so it only
/// declares the cases it can produce. The wire contract is the `code` string
/// on `LocalEngineEvent`, which the app maps back to its own richer enum.
enum LocalModelError: Error, CustomStringConvertible {
    case contextTooLong, outputLimit, notDownloaded, engine
    var description: String {
        switch self {
        case .contextTooLong: return "The selection and prompt exceed the safe context limit."
        case .outputLimit: return "The model reached the output limit."
        case .notDownloaded: return "The model snapshot is missing or incomplete."
        case .engine: return "The local engine failed."
        }
    }
}
