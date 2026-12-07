import Foundation
import TranslatorCore
import TranslatorMac

@MainActor func runReadingTests(_ suite: TestSuite) async {
    func migrateLegacyReading(_ config: TranslatorConfiguration) throws -> TranslatorConfiguration {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
        var reading = json["reading"] as! [String: Any]
        reading["shortcutDefaultVersion"] = nil; json["reading"] = reading
        return try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
    }
    suite.test("reading default is Command-apostrophe without changing replacement default") {
        let key = KeyboardShortcut.readingDefault
        try expect(key.keyCode == 39 && key.modifiers == .command && key.keyLabel == "'" && key.displayName == "⌘'")
        try key.validate()
        try expect(KeyboardShortcut.default.keyCode == 42 && KeyboardShortcut.default.displayName == "⌘\\")
    }
    suite.test("old reading factory shortcut migrates while language and custom prompts remain unchanged") {
        var config = TranslatorConfiguration(); config.reading.shortcut = .readingLegacyDefault
        config.reading.targetLanguage = "German"; config.reading.plainPrompt = "My plain"; config.reading.formattedPrompt = "My formatted"
        let loaded = try migrateLegacyReading(config)
        try expect(loaded.reading.shortcut == .readingDefault && loaded.shortcut == config.shortcut)
        try expect(loaded.reading.targetLanguage == "German" && loaded.reading.plainPrompt == "My plain" && loaded.reading.formattedPrompt == "My formatted")
    }
    suite.test("reading migration preserves custom bindings, explicit legacy choice and primary collision safety") {
        var config = TranslatorConfiguration()
        config.reading.shortcut = .init(keyCode: 17, modifiers: [.control, .shift], keyLabel: "T")
        try expect(migrateLegacyReading(config).reading.shortcut == config.reading.shortcut)
        config.reading.shortcut = .readingLegacyDefault
        let explicit = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
        try expect(explicit.reading.shortcut == .readingLegacyDefault)
        config.shortcut = .readingDefault
        let collision = try migrateLegacyReading(config)
        try expect(collision.shortcut == .readingDefault && collision.reading.shortcut == .readingLegacyDefault)
        try collision.validate()
    }
    suite.test("reading profile has independent language/prompts/shortcut and old configuration migrates") {
        let config = TranslatorConfiguration()
        try expect(config.targetLanguage == "English" && config.reading.targetLanguage == "Polish")
        try expect(!config.shortcut.matches(config.reading.shortcut) && config.reading.enabled)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
        json["reading"] = nil
        let loaded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        try expect(loaded == config)
    }
    suite.test("reading prompts remain separate from replacement prompts after save and derivation") {
        var config = TranslatorConfiguration()
        config.plainPrompt = "Replace {target_language}"; config.formattedPrompt = "Replace rich {target_language}"
        config.reading.targetLanguage = "German"; config.reading.plainPrompt = "Read {target_language}"
        config.reading.formattedPrompt = "Read rich {target_language}"
        let read = try config.forAction(.readingWindow)
        try expect(read.prompt(formatted: false) == "Read German" && read.prompt(formatted: true) == "Read rich German")
        try expect(config.prompt(formatted: false) == "Replace English")
        let loaded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
        try expect(loaded == config)
    }
    suite.test("duplicate primary and reading shortcuts rejected only when secondary action enabled") {
        var config = TranslatorConfiguration(); config.reading.shortcut = config.shortcut
        try expectError { try config.validate() }
        config.reading.enabled = false
        try config.validate()
        try expectError { _ = try config.forAction(.readingWindow) }
    }
    await suite.asyncTest("read-only restores clipboard before API, never pastes, and keeps result after completion") {
        let rig = Rig()
        rig.configuration.showTranslationPreview = false
        rig.configuration.reading.targetLanguage = "Polish"
        rig.configuration.reading.plainPrompt = "Read into {target_language}"
        rig.api.handler = {
            try expect(rig.clipboard.items == rig.original && rig.keyboard.pastes == 0)
            try expect(rig.controller.readingResult != nil && rig.controller.preview == nil)
            try expect(rig.api.observedConfiguration?.targetLanguage == "Polish")
            try expect(rig.api.observedConfiguration?.prompt(formatted: false) == "Read into Polish")
            // Taking focus in our own result window must not reject a read-only result.
            rig.keyboard.frontmost = nil; rig.keyboard.validSelection = false
            return "Cześć"
        }
        await rig.controller.run(action: .readingWindow)
        try expect(!rig.controller.isBusy && !rig.controller.hasError && rig.keyboard.pastes == 0)
        try expect(rig.controller.readingResult?.translatedText == "Cześć" && rig.controller.readingResult?.isComplete == true)
        try expect(rig.clipboard.items == rig.original)
        try expect(!rig.events.contains { $0.0 == "clipboard_output_published" || $0.0 == "paste_sent" })
    }
    await suite.asyncTest("replacement still uses primary language and pastes while reading uses independent prompts") {
        let rig = Rig(); rig.configuration.reading.targetLanguage = "German"
        await rig.controller.run()
        try expect(rig.api.observedConfiguration?.targetLanguage == "English" && rig.keyboard.pastes == 1)
        try expect(rig.controller.readingResult == nil)
    }
    await suite.asyncTest("read-only HTML result keeps bold/list/link/code structure without touching selection") {
        let html = "<p><b>Hello</b></p><ul><li><a href='https://example.test/'>world</a></li></ul><code>some prose</code>"
        let rig = Rig(selection: ["public.html": Data(html.utf8)])
        rig.configuration.reading.formattedPrompt = "Read formatted into {target_language}"
        rig.api.handler = {
            try expect(rig.api.formatted && rig.api.observedConfiguration?.formattedPrompt == "Read formatted into {target_language}")
            return String(decoding: try JSONEncoder().encode(reply("Cześć", "świecie", "jakiś tekst")), as: UTF8.self)
        }
        await rig.controller.run(action: .readingWindow)
        let result = rig.controller.readingResult
        try expect(result?.isComplete == true)
        try expect(result?.html == "<p><b>Cześć</b></p><ul><li><a href='https://example.test/'>świecie</a></li></ul><code>jakiś tekst</code>")
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("read-only Slack preserves formatted result and protected mention in display HTML") {
        let rig = Rig(selection: [ChromiumClipboard.type: try slackData(slackFixture())])
        rig.api.handler = {
            let input = try JSONDecoder().decode(TranslationReply.self, from: Data(rig.api.input.utf8))
            return String(decoding: try JSONEncoder().encode(TranslationReply(segments: input.segments.map { .init(id: $0.id, text: "Translated \($0.id)") })), as: UTF8.self)
        }
        await rig.controller.run(action: .readingWindow)
        try expect(rig.controller.readingResult?.html?.contains("<code>Translated 3</code>") == true)
        try expect(rig.controller.readingResult?.translatedText.contains("@example") == true)
        try expect(rig.controller.readingResult?.html?.contains("<pre><code>Translated 5\nTranslated 6</code></pre>") == true)
        try expect(rig.keyboard.pastes == 0)
    }
    await suite.asyncTest("reading progress is human-readable and closing by focus loss cancels immediately") {
        let rig = Rig(); rig.api.updates = ["Cze", "Cześć"]
        rig.api.handler = {
            let state = rig.controller.readingResult!
            try expect(state.translatedText == "Cześć" && !state.isComplete)
            rig.controller.dismissReadingResult(id: state.id)
            try expect(!rig.controller.isBusy && rig.controller.readingResult == nil)
            return "Late result"
        }
        let work = rig.controller.start(action: .readingWindow); await work?.value
        try expect(rig.controller.readingResult == nil && rig.keyboard.pastes == 0 && !rig.controller.hasError)
        try expect(rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("a completed reading result closes on dismissal without starting another request") {
        let rig = Rig(); await rig.controller.run(action: .readingWindow)
        let id = rig.controller.readingResult!.id
        rig.controller.dismissReadingResult(id: id)
        try expect(rig.controller.readingResult == nil && rig.api.calls == 1 && rig.keyboard.pastes == 0)
    }
    await suite.asyncTest("stale focus-loss notification cannot close a newer reading result") {
        let rig = Rig(); await rig.controller.run(action: .readingWindow)
        let old = rig.controller.readingResult!.id
        rig.controller.dismissReadingResult(id: old)
        await rig.controller.run(action: .readingWindow)
        let new = rig.controller.readingResult!.id
        rig.controller.dismissReadingResult(id: old)
        try expect(new != old && rig.controller.readingResult?.id == new)
    }
    await suite.asyncTest("copying another value while reading never gets overwritten at completion") {
        let rig = Rig()
        let userCopy = [["public.utf8-plain-text": Data("User copy".utf8)]]
        rig.api.handler = { rig.clipboard.set(userCopy); return "Result" }
        await rig.controller.run(action: .readingWindow)
        try expect(rig.clipboard.items == userCopy && rig.keyboard.pastes == 0 && rig.controller.readingResult?.isComplete == true)
    }
    await suite.asyncTest("read-only API error closes reading state and publishes an error without pasting") {
        let rig = Rig(); rig.api.handler = { throw TranslationAPIError.unavailable(-1004) }
        await rig.controller.run(action: .readingWindow)
        try expect(rig.controller.readingResult == nil && rig.controller.failure?.code == "url_-1004")
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("invalid reading JSON reports a reading-specific settings error without pasting") {
        let rig = Rig(selection: ["public.html": Data("<b>Hello</b>".utf8)])
        rig.api.handler = { "{\"segments\":[]}" }
        await rig.controller.run(action: .readingWindow)
        try expect(rig.controller.readingResult == nil && rig.keyboard.pastes == 0)
        try expect(rig.controller.failure?.action == .readingSettings && rig.controller.failure?.code == "reading_failed")
        try expect(rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("disabled reading profile cannot copy or contact API") {
        let rig = Rig(); rig.configuration.reading.enabled = false
        await rig.controller.run(action: .readingWindow)
        try expect(rig.keyboard.copies == 0 && rig.api.calls == 0 && rig.controller.readingResult == nil)
    }
    suite.test("reading delivery coalesces updates and programmatic close wins over stale chunks") {
        var queued: [PreviewDelivery.UIAction] = [], rendered: [ReadingTranslationState?] = []
        let delivery = ReadingResultDelivery(schedule: { queued.append($0) }, render: { rendered.append($0) })
        delivery.submit(.init(id: "one", sourceText: "Source", targetLanguage: "Polish"))
        delivery.submit(.init(id: "one", sourceText: "Source", translatedText: "Partial", targetLanguage: "Polish"))
        delivery.submit(nil)
        try expect(queued.count == 1 && rendered.isEmpty)
        queued.removeFirst()()
        try expect(rendered.count == 1 && rendered[0] == nil)
    }
    suite.test("reading HTML shell prevents page scripts, network resources, forms and object embeds") {
        let shell = ReadingViewHTML.shell
        for policy in ["default-src 'none'", "script-src 'none'", "connect-src 'none'", "frame-src 'none'", "object-src 'none'", "base-uri 'none'", "form-action 'none'", "img-src data:"] {
            try expect(shell.contains(policy))
        }
        try expect(!shell.contains("https://") && !shell.contains("http://"))
        try expect(shell.contains("color-scheme: only dark"))
        try expect(shell.contains("--reading-background: \(ApplicationTheme.graphite.palette.background);"))
        try expect(shell.contains("0.8125rem/1.6") && !shell.contains("color-scheme: light"))
    }
}
