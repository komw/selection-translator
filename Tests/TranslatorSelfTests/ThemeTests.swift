import AppKit
import Foundation
import TranslatorCore
import TranslatorMac

@MainActor func runThemeTests(_ suite: TestSuite) async {
    func customized() -> TranslatorConfiguration {
        var config = TranslatorConfiguration()
        config.targetLanguage = "French"; config.plainPrompt = "Write custom"; config.formattedPrompt = "Write rich"
        config.reading.targetLanguage = "German"; config.reading.plainPrompt = "Read custom"; config.reading.formattedPrompt = "Read rich"
        config.shortcut = .init(keyCode: 17, modifiers: [.control, .shift], keyLabel: "T")
        config.localModelID = "keep-unexposed-model"; config.localModelRevision = "keep-revision"
        config.showTranslationPreview = false; config.streamResponses = false
        return config
    }
    func luminance(_ hex: String) -> Double {
        let rgb = UInt32(hex.dropFirst(), radix: 16)!
        let components = [16, 8, 0].map { shift -> Double in
            let value = Double((rgb >> shift) & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722
    }
    func contrast(_ a: String, _ b: String) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    suite.test("four themes have unique stable IDs, titles, backgrounds and safe six-digit colors") {
        let themes = ApplicationTheme.allCases
        try expect(themes.count == 4 && Set(themes.map(\.rawValue)).count == 4)
        try expect(Set(themes.map(\.title)).count == 4 && Set(themes.map { $0.palette.background }).count == 4)
        for theme in themes {
            for color in theme.palette.colors { try expect(color.range(of: "^#[0-9a-f]{6}$", options: .regularExpression) != nil) }
        }
    }
    suite.test("theme and settings titles are English without changing persisted IDs or target languages") {
        try expect(ApplicationTheme.allCases.map(\.title) == ["Graphite", "Midnight blue", "Forest green", "Plum"])
        try expect(ApplicationTheme.allCases.map(\.rawValue) == ["graphite", "midnight", "forest", "plum"])
        try expect(SettingsSection.allCases.map(\.title) == ["Translate & paste", "Translate to window", "API", "Appearance", "General"])
        let config = TranslatorConfiguration()
        try expect(config.targetLanguage == "English" && config.reading.targetLanguage == "Polish")
    }
    suite.test("theme roundtrip retains both profiles, custom prompts, shortcuts and unexposed model settings") {
        for theme in ApplicationTheme.allCases {
            var config = customized(); config.theme = theme
            let loaded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
            try expect(loaded == config)
        }
    }
    suite.test("missing, null, future or malformed theme never resets existing configuration") {
        let original = customized()
        let variants: [Any?] = [nil, NSNull(), "future-theme", 42, ["not": "a-theme"]]
        for variant in variants {
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as! [String: Any]
            json["theme"] = variant
            let loaded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
            try expect(loaded == original && loaded.theme == .graphite)
        }
    }
    suite.test("theme selection stays shared when deriving either independent action profile") {
        for theme in ApplicationTheme.allCases {
            var config = TranslatorConfiguration(); config.theme = theme
            let writing = try config.forAction(.replaceSelection), reading = try config.forAction(.readingWindow)
            try expect(writing.theme == theme && reading.theme == theme)
            try expect(writing.targetLanguage == "English" && reading.targetLanguage == "Polish")
        }
    }
    suite.test("all palettes maintain readable text, secondary labels, links and selection contrast") {
        for theme in ApplicationTheme.allCases {
            let p = theme.palette
            for background in [p.background, p.surface, p.raised] {
                try expect(contrast(p.text, background) >= 7, "Low text contrast in \(theme)")
                try expect(contrast(p.accent, background) >= 4.5, "Low link contrast in \(theme)")
                try expect(contrast(p.secondary, background) >= 4.5, "Low secondary contrast in \(theme)")
            }
            try expect(contrast(p.text, p.selection) >= 4.5)
        }
    }
    suite.test("native colors match web sRGB tokens exactly") {
        for theme in ApplicationTheme.allCases {
            for hex in theme.palette.colors {
                let value = UInt32(hex.dropFirst(), radix: 16)!
                let native = NSColor(themeHex: hex).usingColorSpace(.sRGB)!
                try expect(abs(native.redComponent - CGFloat((value >> 16) & 255) / 255) < 0.0001)
                try expect(abs(native.greenComponent - CGFloat((value >> 8) & 255) / 255) < 0.0001)
                try expect(abs(native.blueComponent - CGFloat(value & 255) / 255) < 0.0001 && native.alphaComponent == 1)
            }
        }
    }
    suite.test("all themed HTML shells start dark, compact, network-free and script-free") {
        for theme in ApplicationTheme.allCases {
            let shell = ReadingViewHTML.document(theme: theme)
            try expect(shell.contains("data-theme=\"\(theme.rawValue)\""))
            for key in ["background", "surface", "text", "accent", "border", "selection"] {
                try expect(shell.contains("--reading-\(key): \(theme.palette.webValues[key]!)"))
            }
            try expect(shell.contains("color-scheme: only dark") && shell.contains("0.8125rem/1.6"))
            try expect(shell.contains("script-src 'none'") && shell.contains("connect-src 'none'") && !shell.contains("<script"))
        }
    }
    suite.test("theme invalidates HUD cache without weakening accessibility display options") {
        for theme in ApplicationTheme.allCases {
            for reduced in [false, true] {
                for contrast in [false, true] {
                    let style = PreviewAppearance(reduceTransparency: reduced, increaseContrast: contrast, theme: theme)
                    try expect(style.theme == theme && style.backgroundOpacity == (reduced || contrast ? 1 : 0.94))
                    try expect(style.usesTransparency == (!reduced && !contrast))
                }
            }
        }
        try expect(PreviewAppearance(reduceTransparency: false, increaseContrast: false, theme: .forest) != PreviewAppearance(reduceTransparency: false, increaseContrast: false, theme: .plum))
    }
    suite.test("settings navigation uses stable IDs with symmetric action sections before API") {
        try expect(SettingsSection.allCases == [.replaceSelection, .readingWindow, .api, .appearance, .general])
        try expect(SettingsSection.api.rawValue == "api" && SettingsSection.readingWindow.rawValue == "readingWindow")
        try expect(Set(SettingsSection.allCases.map(\.title)).count == 5)
    }
    await suite.asyncTest("replacement preview retains the selected theme throughout streamed updates") {
        let rig = Rig(); rig.configuration.theme = .forest; rig.api.updates = ["Par", "Partial"]
        rig.api.handler = {
            try expect(rig.controller.preview?.theme == .forest && rig.controller.preview?.translatedText == "Partial")
            try expect(rig.api.observedConfiguration?.theme == .forest)
            return "Result"
        }
        await rig.controller.run()
        try expect(!rig.controller.hasError && rig.keyboard.pastes == 1)
    }
    await suite.asyncTest("reading theme is a run snapshot, including streaming and the final formatted result") {
        let rig = Rig(); rig.configuration.theme = .midnight; rig.api.updates = ["Par", "Partial"]
        rig.api.handler = {
            try expect(rig.controller.readingResult?.theme == .midnight && rig.controller.readingResult?.translatedText == "Partial")
            rig.configuration.theme = .plum
            return "Result"
        }
        await rig.controller.run(action: .readingWindow)
        try expect(!rig.controller.hasError && rig.keyboard.pastes == 0)
        try expect(rig.controller.readingResult?.isComplete == true && rig.controller.readingResult?.theme == .midnight)
        try expect(rig.clipboard.items == rig.original)
    }
}
