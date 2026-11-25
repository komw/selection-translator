import Foundation
import TranslatorCore
import TranslatorMac

@MainActor final class FakeClipboard: ClipboardAccess {
    var generation = 1
    var items: [[String: Data]] = [["public.utf8-plain-text": Data("Original".utf8), "custom.original": Data([0,1,2])], ["public.utf8-plain-text": Data("Second item".utf8)]]
    var failNextWrite = false
    func snapshot() throws -> ClipboardSnapshot { .init(generation: generation, items: items) }
    func replace(with items: [[String: Data]]) -> ClipboardWriteResult {
        generation += 1
        if failNextWrite { failNextWrite = false; self.items = []; return .init(generation: generation, success: false) }
        self.items = items; return .init(generation: generation, success: true)
    }
    func set(_ items: [[String: Data]]) { generation += 1; self.items = items }
}
@MainActor final class FakeKeyboard: SelectionKeyboard {
    var hasAccessibility = true
    var frontmost: ApplicationTarget? = .init(pid: 12345, name: "Fake Slack")
    var validSelection = true
    var copies = 0, pastes = 0
    var onCopy: () throws -> Void = {}
    var onPaste: () throws -> Void = {}
    func copy(to target: ApplicationTarget) throws { copies += 1; try onCopy() }
    func paste(to target: ApplicationTarget) throws { pastes += 1; try onPaste() }
    func selectionCheck(for target: ApplicationTarget) -> () -> Bool { { self.validSelection } }
}
@MainActor final class FakeAPI: TranslationServing {
    var calls = 0
    var input = "", formatted = false
    var updates: [String] = []
    var observedConfiguration: TranslatorConfiguration?
    var handler: () async throws -> String = { "Hello" }
    func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration, apiKey: String) async throws -> String {
        calls += 1; self.input = input; self.formatted = formatted; observedConfiguration = configuration
        return try await handler()
    }
    func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration, apiKey: String,
                   onUpdate: @escaping @MainActor (String) -> Void) async throws -> String {
        calls += 1; self.input = input; self.formatted = formatted; observedConfiguration = configuration
        if configuration.streamResponses { for text in updates { onUpdate(text) } }
        let result = try await handler()
        onUpdate(result)
        return result
    }
}
final class MemoryCredential: CredentialStorage {
    var key = "test-key", fail = false, writes = 0
    func read() throws -> String { key }
    func write(_ value: String) throws {
        if fail { throw TestFailure("Credential storage failed") }
        writes += 1; key = value
    }
}
@MainActor final class Rig {
    let clipboard = FakeClipboard(), keyboard = FakeKeyboard(), api = FakeAPI()
    let original: [[String: Data]]
    var pasted: [[String: Data]]?
    var configuration = TranslatorConfiguration()
    var timeout: UInt64 = 90_000_000_000
    var events: [(String, [String: String])] = []
    var onEvent: ((String) -> Void)?
    lazy var controller = TranslationController(configuration: { self.configuration }, apiKey: { "fake-key" },
        clipboard: clipboard, keyboard: keyboard, api: api, pause: { _ in },
        lifecycle: { [weak self] event, fields in self?.events.append((event, fields)); self?.onEvent?(event) },
        requestTimeoutNanoseconds: timeout)
    init(selection: [String: Data] = ["public.utf8-plain-text": Data("Hej".utf8)]) {
        original = clipboard.items
        keyboard.onCopy = { self.clipboard.set([selection]) }
        keyboard.onPaste = { self.pasted = self.clipboard.items }
    }
}

@MainActor func runMacTests(_ suite: TestSuite) async {
    await suite.asyncTest("coordinator plain translation restores all items and binary types") {
        let rig = Rig(); await rig.controller.run()
        try expect(rig.api.input == "Hej" && !rig.api.formatted)
        try expect(rig.keyboard.pastes == 1)
        try expect(rig.pasted?.first?["public.utf8-plain-text"] == Data("Hello".utf8))
        try expect(rig.clipboard.items == rig.original)
        try expect(!rig.controller.isBusy && !rig.controller.hasError)
    }
    await suite.asyncTest("coordinator translates all six Slack prose segments without touching mention attributes") {
        let rig = Rig(selection: [ChromiumClipboard.type: try slackData(slackFixture())])
        rig.api.handler = {
            let input = try JSONDecoder().decode(TranslationReply.self, from: Data(rig.api.input.utf8))
            try expect(input.segments.count == 6)
            let response = TranslationReply(segments: input.segments.map { .init(id: $0.id, text: "Translated \($0.id)") })
            return String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
        }
        await rig.controller.run()
        let source = rig.pasted!.first![ChromiumClipboard.type]!
        let delta = try decodeSlack(source), ops = delta["ops"] as! [[String: Any]]
        try expect(ops[1]["insert"] as? String == "@example")
        try expect(ops[3]["insert"] as? String == "Translated 3")
        try expect((ops[3]["attributes"] as! [String: Any])["code"] as? Bool == true)
        try expect(rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("changed clipboard during API is never overwritten") {
        let rig = Rig()
        let new = [["public.utf8-plain-text": Data("New copy".utf8)]]
        rig.api.handler = { rig.clipboard.set(new); return "Hello" }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == new && rig.controller.hasError)
    }
    await suite.asyncTest("changed clipboard after paste is never restored over") {
        let rig = Rig()
        let new = [["public.utf8-plain-text": Data("New copy".utf8)]]
        rig.keyboard.onPaste = { rig.clipboard.set(new) }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 1 && rig.clipboard.items == new)
    }
    await suite.asyncTest("focus changed during API cancels paste and restores own clipboard") {
        let rig = Rig()
        rig.api.handler = { rig.keyboard.frontmost = .init(pid: 999, name: "Other"); return "Hello" }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original && rig.controller.hasError)
    }
    await suite.asyncTest("changed selection in same app cancels paste") {
        let rig = Rig(); rig.api.handler = { rig.keyboard.validSelection = false; return "Hello" }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original && rig.controller.hasError)
    }
    await suite.asyncTest("API failure restores clipboard") {
        let rig = Rig(); rig.api.handler = { throw TestFailure("Synthetic API failure") }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original && rig.controller.hasError)
    }
    await suite.asyncTest("invalid rich reply does not paste or destroy formatting") {
        let rig = Rig(selection: [ChromiumClipboard.type: try slackData(slackFixture())])
        rig.api.handler = { "{\"segments\":[]}" }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original && rig.controller.hasError)
    }
    await suite.asyncTest("failed clipboard publication restores owned clipboard") {
        let rig = Rig(); rig.api.handler = { rig.clipboard.failNextWrite = true; return "Hello" }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original && rig.controller.hasError)
    }
    await suite.asyncTest("no copy never translates stale clipboard") {
        let rig = Rig(); rig.keyboard.onCopy = {}
        await rig.controller.run()
        try expect(rig.api.calls == 0 && rig.clipboard.items == rig.original && rig.controller.hasError)
    }
    await suite.asyncTest("selection changed during copy is not sent to API") {
        let rig = Rig()
        rig.keyboard.onCopy = {
            rig.clipboard.set([["public.utf8-plain-text": Data("Hej".utf8)]])
            rig.keyboard.validSelection = false
        }
        await rig.controller.run()
        try expect(rig.api.calls == 0 && rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("URLSession cancellation is not reported as API failure") {
        let rig = Rig(); rig.api.handler = { throw URLError(.cancelled) }
        await rig.controller.run()
        try expect(!rig.controller.hasError && rig.controller.status == "Translation cancelled.")
        try expect(rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("accessibility failure never copies or sends anything") {
        let rig = Rig(); rig.keyboard.hasAccessibility = false
        await rig.controller.run()
        try expect(rig.api.calls == 0 && rig.keyboard.copies == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("busy guard blocks overlapping translation") {
        let rig = Rig()
        rig.api.handler = { await rig.controller.run(); return "Hello" }
        await rig.controller.run()
        try expect(rig.api.calls == 1 && rig.keyboard.copies == 1)
    }
    await suite.asyncTest("cancelling API request restores clipboard") {
        let rig = Rig()
        rig.api.handler = { rig.controller.cancel(); try Task.checkCancellation(); return "Hello" }
        rig.controller.start()
        await rig.controller.waitForCompletion()
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
        try expect(!rig.controller.isBusy && !rig.controller.hasError)
    }
    suite.test("settings save both prompts but never store API key in defaults") {
        let name = "SelectionTranslator.Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let credentials = MemoryCredential()
        let settings = SettingsStore(defaults: defaults, credentials: credentials)
        var config = settings.configuration
        config.model = "custom-model"; config.plainPrompt = "My plain prompt"; config.formattedPrompt = "My rich prompt"
        try settings.save(config, apiKey: "new-secret")
        let loaded = SettingsStore(defaults: defaults, credentials: credentials)
        try expect(loaded.configuration == config && loaded.apiKey == "new-secret")
        let data = defaults.data(forKey: SettingsStore.configurationKey)!
        try expect(!String(decoding: data, as: UTF8.self).contains("new-secret"))
    }
    suite.test("credential failure does not persist partial settings") {
        let name = "SelectionTranslator.Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let credentials = MemoryCredential(); credentials.fail = true
        let settings = SettingsStore(defaults: defaults, credentials: credentials)
        var config = settings.configuration; config.model = "unsaved"
        try expectError { try settings.save(config, apiKey: "new-secret") }
        try expect(settings.configuration.model == "small")
        try expect(defaults.data(forKey: SettingsStore.configurationKey) == nil)
    }
}
