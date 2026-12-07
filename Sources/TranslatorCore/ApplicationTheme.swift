import Foundation

public enum ApplicationTheme: String, Codable, CaseIterable {
    case graphite, midnight, forest, plum
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        self = ApplicationTheme(rawValue: (try? value.decode(String.self)) ?? "graphite") ?? .graphite
    }
    public var title: String {
        switch self { case .graphite: return "Graphite"; case .midnight: return "Midnight blue"; case .forest: return "Forest green"; case .plum: return "Plum" }
    }
    public var palette: ThemePalette {
        switch self {
        case .graphite:
            // Graphite is achromatic, including its accent and selection.
            return .init(background: "#1c1c1c", surface: "#282828", raised: "#333333",
                         text: "#f2f2f2", secondary: "#bdbdbd", accent: "#d0d0d0",
                         border: "#585858", selection: "#535353")
        case .midnight:
            return .init(background: "#111b29", surface: "#182638", raised: "#20344d",
                         text: "#eef5ff", secondary: "#b5c9df", accent: "#9acbff",
                         border: "#46627f", selection: "#31557a")
        case .forest:
            return .init(background: "#121e17", surface: "#1c2a21", raised: "#263b2d",
                         text: "#edf6ef", secondary: "#b8cfbe", accent: "#9dd6ac",
                         border: "#485e4e", selection: "#395a43")
        case .plum:
            return .init(background: "#211824", surface: "#2e2133", raised: "#3f2c45",
                         text: "#f8eff9", secondary: "#d5bfd9", accent: "#e8baf2",
                         border: "#654e6c", selection: "#5e3c68")
        }
    }
}
public struct ThemePalette: Equatable {
    public let background: String, surface: String, raised: String
    public let text: String, secondary: String, accent: String
    public let border: String, selection: String
    /// Dark glyph on a solid accent background. Uses the existing palette pair.
    public var onAccent: String { background }
    public var webValues: [String: String] {
        ["background": background, "surface": surface, "raised": raised, "text": text,
         "secondary": secondary, "accent": accent, "border": border, "selection": selection]
    }
    public var colors: [String] { Array(webValues.values) }
}

/// Stable navigation IDs avoid breaking error-dialog links when tabs move.
public enum SettingsSection: String, CaseIterable {
    case replaceSelection, readingWindow, api, appearance, general
    public var title: String {
        switch self {
        case .replaceSelection: return "Translate & paste"
        case .readingWindow: return "Translate to window"
        case .api: return "API"
        case .appearance: return "Appearance"
        case .general: return "General"
        }
    }
}
