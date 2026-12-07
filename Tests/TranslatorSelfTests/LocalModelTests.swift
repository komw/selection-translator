import CryptoKit
import Foundation
import TranslatorCore
import TranslatorMac

private struct UnreadableAPIKey: CredentialStorage {
    func read() throws -> String { throw TestFailure("Unavailable Keychain") }
    func write(_ key: String) throws { throw TestFailure("Local save must not touch the API key") }
}

@MainActor func runLocalModelTests(_ suite: TestSuite) async {
    suite.test("legacy settings stay on API and local settings do not validate the dormant API fields") {
        var config = try JSONDecoder().decode(TranslatorConfiguration.self, from: Data(#"{"model":"previous","endpoint":"https://example.org"}"#.utf8))
        try expect(config.provider == .api && config.model == "previous")
        config.provider = .localMLX
        config.endpoint = "not a URL"; config.model = ""
        try config.validate()
        let reloaded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
        try expect(reloaded == config)
        config.provider = .api
        try expectError { try config.validate() }
    }
    suite.test("local settings can be saved while an existing API key is unreadable") {
        let suiteName = "SelectionTranslatorLocalFixture-\(UUID())"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(defaults: defaults, credentials: UnreadableAPIKey())
        var config = store.configuration; config.provider = .localMLX
        try store.save(config, apiKey: "")
        try expect(store.configuration.provider == .localMLX)
        config.provider = .api
        try expectError { try store.save(config, apiKey: "") }
    }
    suite.test("model auto-unload setting decodes with a default and clamps out-of-range values") {
        let legacy = try JSONDecoder().decode(TranslatorConfiguration.self, from: Data(#"{"model":"previous"}"#.utf8))
        try expect(legacy.modelAutoUnloadSeconds == 60)
        let absent = try JSONDecoder().decode(TranslatorConfiguration.self, from: Data("{}".utf8))
        try expect(absent.modelAutoUnloadSeconds == 60)
        for (saved, expected) in [("0", 0), ("90", 90), ("-3", 0), ("999999", 3600)] {
            let decoded = try JSONDecoder().decode(TranslatorConfiguration.self, from: Data("{\"modelAutoUnloadSeconds\":\(saved)}".utf8))
            try expect(decoded.modelAutoUnloadSeconds == expected, "saved=\(saved)")
        }
        var config = TranslatorConfiguration(); config.modelAutoUnloadSeconds = 120
        let reloaded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
        try expect(reloaded == config)
    }
    suite.test("catalog recognizes only complete safe revision snapshots offline") {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fs.removeItem(at: root) }
        let repository = try ModelRepository("owner/model")
        let revision = String(repeating: "2", count: 40)
        let key = SHA256.hash(data: Data(repository.id.utf8)).map { String(format: "%02x", $0) }.joined()
        let directory = root.appendingPathComponent(key, isDirectory: true).appendingPathComponent(revision, isDirectory: true)
        let catalog = LocalModelCatalog(root: root)
        try fs.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = ["config.json": #"{"model_type":"gemma4"}"#, "tokenizer.json": "{}",
                     "tokenizer_config.json": "{}", "model.safetensors": "fixture"]
        for (path, text) in files { try Data(text.utf8).write(to: directory.appendingPathComponent(path)) }
        let descriptor = LocalModelDescriptor(repository: repository, revision: revision, architecture: "gemma4", license: "fixture",
                                              files: files.map { .init(path: $0.key, bytes: Int64($0.value.utf8.count)) })
        try expect(catalog.installed().isEmpty)
        try expectError { _ = try catalog.readyDirectory(repository: repository, revision: revision) }
        try JSONEncoder().encode(descriptor).write(to: directory.appendingPathComponent("ready.json"))
        try expect(catalog.readyDirectory(repository: repository, revision: revision).path == directory.path, "Wrong ready directory")
        try expect(catalog.installed().map(\.revision) == [revision], "The ready snapshot should appear in inventory")
        try expectError { _ = try catalog.readyDirectory(repository: repository, revision: "../../outside") }
        let weights = directory.appendingPathComponent("model.safetensors")
        let outside = root.appendingPathComponent("outside")
        try fs.moveItem(at: weights, to: outside)
        try fs.createSymbolicLink(at: weights, withDestinationURL: outside)
        try expectError { _ = try catalog.readyDirectory(repository: repository, revision: revision) }
        try catalog.delete(descriptor)
        try expect(catalog.installed().isEmpty && fs.fileExists(atPath: outside.path))
    }
    await suite.asyncTest("local model error does not fall back to API or log selected text") {
        let rig = Rig()
        var config = rig.configuration; config.provider = .localMLX; config.debugInput = true
        let local = FakeAPI(); local.handler = { throw LocalModelError.engine }
        var keyReads = 0, diagnostics = 0
        let controller = TranslationController(configuration: { config }, apiKey: { keyReads += 1; return "private key" },
            clipboard: rig.clipboard, keyboard: rig.keyboard, api: rig.api, local: local, pause: { _ in },
            diagnostic: { _ in diagnostics += 1 })
        await controller.run()
        try expect(local.calls == 1 && rig.api.calls == 0 && keyReads == 0 && diagnostics == 0)
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
        try expect(controller.failure?.action == .modelSettings && controller.preview == nil)
    }
    await suite.asyncTest("local formatted documents translate as plain text without the segments protocol") {
        let rig = Rig(selection: [ChromiumClipboard.type: try slackData(slackFixture())])
        var config = rig.configuration; config.provider = .localMLX
        let local = FakeAPI()
        let controller = TranslationController(configuration: { config }, apiKey: { "key" },
            clipboard: rig.clipboard, keyboard: rig.keyboard, api: rig.api, local: local, pause: { _ in })
        local.handler = { "Przetlumaczony caly tekst" }
        await controller.run()
        // The local model receives the document's extracted text, not the
        // segments JSON, and the service is told the output is unstructured.
        try expect(local.calls == 1 && rig.api.calls == 0)
        try expect(!local.formatted && !local.input.contains("\"segments\""))
        try expect(local.input.contains("Dobra, a jak damy mentiony") && local.input.contains("@example"))
        // The result is pasted as plain text; no Slack custom data is written.
        guard let item = rig.pasted?.first else { throw TestFailure("Nothing was pasted") }
        guard let raw = item["public.utf8-plain-text"] else { throw TestFailure("No plain text paste") }
        let text = String(data: raw, encoding: .utf8) ?? ""
        try expect(text.contains("Przetlumaczony caly tekst"), "wrong plain paste: \(text)")
        try expect(item[ChromiumClipboard.type] == nil)
    }
    await suite.asyncTest("local watchdog reports a local timeout without pasting") {
        let rig = Rig()
        var config = rig.configuration; config.provider = .localMLX
        let local = FakeAPI(); local.handler = { try await Task.sleep(nanoseconds: 10_000_000_000); return "late" }
        let controller = TranslationController(configuration: { config }, apiKey: { "key" },
            clipboard: rig.clipboard, keyboard: rig.keyboard, api: rig.api, local: local, pause: { _ in },
            requestTimeoutNanoseconds: 30_000_000)
        guard let work = controller.start() else { throw TestFailure("Translation did not start") }
        await work.value
        try expect(controller.failure?.message == LocalModelError.timeout.errorDescription && rig.keyboard.pastes == 0)
    }
    await suite.asyncTest("private helper IPC streams only the current job, cancels, and recovers from a crash") {
        let fs = FileManager.default
        let directory = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fs.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fs.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("fixture")
        try #"""
        #!/bin/sh
        printf '%s\n' '{"id":"startup","type":"ready","code":"protocol-1"}'
        while IFS= read -r message; do
          case "$message" in *should-never-reach-helper*) exit 23 ;; esac
          case "$message" in *'"input":"crash"'*) exit 1 ;; esac
          id=$(printf '%s\n' "$message" | /usr/bin/sed -n 's/.*"id":"\([A-Za-z0-9-]*\)".*/\1/p')
          printf '%s\n' '{"id":"old-id","type":"chunk","text":"stale"}'
          printf '{"id":"%s","type":"chunk","text":"partial"}\n' "$id"
          case "$message" in *'"input":"hang"'*) continue ;; esac
          printf '{"id":"%s","type":"done","text":"complete"}\n' "$id"
        done
        """#.appending("\n").write(to: helper, atomically: true, encoding: .utf8)
        try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        var config = TranslatorConfiguration(); config.provider = .localMLX; config.localModelRevision = String(repeating: "a", count: 40)
        let local = LocalMLXService(helper: helper, availability: { nil }, readyDirectory: { _, _ in directory })
        defer { local.unload() }
        var updates: [String] = []
        let result = try await local.translate(input: "first", formatted: false, configuration: config, apiKey: "should-never-reach-helper") { updates.append($0) }
        try expect(result == "complete" && updates == ["partial"])
        do {
            _ = try await local.translate(input: "crash", formatted: false, configuration: config, apiKey: "")
            throw TestFailure("Expected crash to fail the request")
        } catch LocalModelError.engine {}
        let cancellation = Task { [config] in try await local.translate(input: "hang", formatted: false, configuration: config, apiKey: "") }
        try await Task.sleep(nanoseconds: 150_000_000)
        cancellation.cancel()
        do { _ = try await cancellation.value; throw TestFailure("Expected a cancelled request") }
        catch is CancellationError {}
        config.streamResponses = false; updates.removeAll()
        let recovered = try await local.translate(input: "second", formatted: false, configuration: config, apiKey: "should-never-reach-helper") { updates.append($0) }
        try expect(recovered == "complete" && updates.isEmpty)
    }
}
