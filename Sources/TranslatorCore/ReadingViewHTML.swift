import Foundation

public enum ReadingViewHTML {
    /// The document never contains selected text. Native code supplies content
    /// as structured arguments to a trusted script in WKContentWorld.defaultClient.
    public static var shell: String { document(theme: .graphite) }
    public static func document(theme: ApplicationTheme) -> String {
        let palette = theme.palette
        return """
    <!doctype html><html lang="pl" data-theme="\(theme.rawValue)"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="referrer" content="no-referrer">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src 'none'; connect-src 'none'; object-src 'none'; frame-src 'none'; base-uri 'none'; form-action 'none'">
    <style>
    :root { --reading-background: \(palette.background); --reading-text: \(palette.text); --reading-accent: \(palette.accent); --reading-surface: \(palette.surface); --reading-border: \(palette.border); --reading-selection: \(palette.selection); color-scheme: only dark; font-size: 100%; background: var(--reading-background); color: var(--reading-text); }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 20px; background: var(--reading-background); color: var(--reading-text); font: 0.8125rem/1.6 -apple-system, BlinkMacSystemFont, sans-serif; overflow-wrap: anywhere; }
    #translation { min-height: 80px; }
    .plain-result { margin: 0; white-space: pre-wrap; font: inherit; }
    a { color: var(--reading-accent); }
    code, pre:not(.plain-result) { background: var(--reading-surface); color: var(--reading-text); }
    pre:not(.plain-result) { padding: 12px; border: 1px solid var(--reading-border); border-radius: 8px; }
    blockquote { padding-left: 12px; border-left: 2px solid var(--reading-border); }
    img { max-width: 100%; height: auto; }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; }
    table { max-width: 100%; border-collapse: collapse; }
    td, th { padding: 4px 8px; }
    ::selection { background: var(--reading-selection); color: var(--reading-text); }
    </style></head><body><article id="translation" aria-live="polite"></article></body></html>
    """
    }
}
