import Foundation

public enum PlainTextTranslation {
    /// Restore exactly the selection's leading whitespace instead of keeping
    /// model-added blank lines/spaces. Never trim trailing whitespace, internal
    /// paragraph breaks, indentation after newlines or rich-text segments.
    public static func normalized(_ translated: String, source: String) -> String {
        let whitespace = CharacterSet.whitespacesAndNewlines
        let body = translated.unicodeScalars.drop(while: { whitespace.contains($0) })
        guard !body.isEmpty else { return "" } // Also keeps whitespace-only streaming chunks invisible.
        let prefix = source.unicodeScalars.prefix(while: { whitespace.contains($0) })
        return String(String.UnicodeScalarView(prefix)) + String(String.UnicodeScalarView(body))
    }
}
