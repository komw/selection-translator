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
            return .init(background: "#11131c", surface: "#1a2030", raised: "#25243b", text: "#e7eaf3", secondary: "#b4bdcf", accent: "#adb5ff", accentStart: "#546ef2", accentEnd: "#9059dc", border: "#343c50", selection: "#46527b")
        case .midnight:
            return .init(background: "#0b1628", surface: "#142641", raised: "#1d3557", text: "#e8f1ff", secondary: "#afc2dc", accent: "#8fc7ff", accentStart: "#3275c5", accentEnd: "#526ed3", border: "#324f73", selection: "#315a8b")
        case .forest:
            return .init(background: "#0f1c18", surface: "#192f27", raised: "#244236", text: "#e5f4ec", secondary: "#adc9ba", accent: "#8ee0bb", accentStart: "#287b62", accentEnd: "#379b8f", border: "#345646", selection: "#2c634f")
        case .plum:
            return .init(background: "#201322", surface: "#32203a", raised: "#49304e", text: "#f5e8f7", secondary: "#ccb6d1", accent: "#e3b0f0", accentStart: "#925bbd", accentEnd: "#c568a1", border: "#614369", selection: "#704e7d")
        }
    }
}
public struct ThemePalette: Equatable {
    public let background: String, surface: String, raised: String
    public let text: String, secondary: String, accent: String, accentStart: String, accentEnd: String
    public let border: String, selection: String
    public var webValues: [String: String] {
        ["background": background, "surface": surface, "raised": raised, "text": text,
         "secondary": secondary, "accent": accent, "border": border, "selection": selection]
    }
    public var colors: [String] { Array(webValues.values) + [accentStart, accentEnd] }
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
