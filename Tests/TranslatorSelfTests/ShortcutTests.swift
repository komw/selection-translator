import Foundation
import TranslatorCore
import TranslatorMac

@MainActor private final class FakeHotKeyBackend: HotKeyRegistrationBackend {
    var action: ((UInt32) -> Void)?
    var registered: [UInt32: KeyboardShortcut] = [:]
    var attempts: [KeyboardShortcut] = []
    var failNextRegistration = false, failStart = false
    var starts = 0, stops = 0
    func start(action: @escaping (UInt32) -> Void) throws {
        starts += 1
        if failStart { throw TestFailure("Handler installation failed") }
        self.action = action
    }
    func register(_ shortcut: KeyboardShortcut, identifier: UInt32) throws {
        attempts.append(shortcut)
        if failNextRegistration { failNextRegistration = false; throw TestFailure("Shortcut already registered") }
        registered[identifier] = shortcut
    }
    func unregister(identifier: UInt32) { registered[identifier] = nil }
    func stop() { stops += 1; registered.removeAll(); action = nil }
    func emit(_ id: UInt32) { action?(id) }
}

@MainActor func runShortcutTests(_ suite: TestSuite) {
    let original = KeyboardShortcut.default
    let replacement = KeyboardShortcut(keyCode: 17, modifiers: [.control, .shift], keyLabel: "T")
    suite.test("default shortcut is Command-backslash") {
        try expect(original.keyCode == 42 && original.modifiers == .command && original.displayName == "⌘\\")
        try original.validate()
    }
    suite.test("shortcut symbols and Codable roundtrip") {
        let value = KeyboardShortcut(keyCode: 17, modifiers: [.control, .option, .shift, .command], keyLabel: "T")
        try expect(value.displayName == "⌃⌥⇧⌘T")
        try expect(JSONDecoder().decode(KeyboardShortcut.self, from: JSONEncoder().encode(value)) == value)
        try value.validate()
    }
    suite.test("shortcut matching ignores layout label but not physical combination") {
        var label = replacement; label.keyLabel = "Other label"
        try expect(replacement.matches(label))
        label.keyCode = 18
        try expect(!replacement.matches(label))
        label = replacement; label.modifiers = .option
        try expect(!replacement.matches(label))
    }
    suite.test("unmodified, shift-only, modifier-key and unknown-bit shortcuts rejected") {
        for value in [KeyboardShortcut(keyCode: 17, modifiers: [], keyLabel: "T"),
                      .init(keyCode: 17, modifiers: .shift, keyLabel: "T"),
                      .init(keyCode: 55, modifiers: .option, keyLabel: "⌘"),
                      .init(keyCode: 250, modifiers: .option, keyLabel: "Bad"),
                      .init(keyCode: 17, modifiers: [.option, .init(rawValue: 64)], keyLabel: "T"),
                      .init(keyCode: 17, modifiers: .option, keyLabel: "\n"),
                      .init(keyCode: 17, modifiers: .option, keyLabel: "")] {
            try expectError { try value.validate() }
        }
    }
    suite.test("critical macOS editing shortcuts rejected, additional modifiers accepted") {
        for code in [UInt32(8), 9, 12, 13, 47] {
            try expectError { try KeyboardShortcut(keyCode: code, modifiers: .command, keyLabel: "Key").validate() }
            try KeyboardShortcut(keyCode: code, modifiers: [.command, .shift], keyLabel: "Key").validate()
        }
    }
    suite.test("legacy settings migrate without losing custom prompts, API or language") {
        var old = TranslatorConfiguration()
        old.endpoint = "https://api.example.test/v1/chat/completions"; old.model = "custom"
        old.targetLanguage = "German"; old.plainPrompt = "My plain prompt"; old.formattedPrompt = "My rich prompt"
        old.debugInput = true; old.translateCodeText = false
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        object["shortcut"] = nil
        let migrated = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
        try expect(migrated == old && migrated.shortcut == original)
    }
    suite.test("custom shortcut survives settings persistence without rewriting Keychain") {
        let name = "SelectionTranslator.Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let credentials = MemoryCredential()
        let settings = SettingsStore(defaults: defaults, credentials: credentials)
        var config = settings.configuration; config.shortcut = replacement
        try settings.save(config, apiKey: settings.apiKey)
        let loaded = SettingsStore(defaults: defaults, credentials: credentials)
        try expect(loaded.configuration.shortcut == replacement && credentials.writes == 0)
    }
    suite.test("hotkey initial registration and callback") {
        let backend = FakeHotKeyBackend(); var calls = 0
        let hotkey = GlobalHotKey(backend: backend) { calls += 1 }
        try hotkey.register(original)
        try expect(backend.registered.count == 1 && hotkey.currentShortcut == original)
        backend.emit(backend.registered.keys.first!)
        try expect(calls == 1)
        hotkey.unregister()
        try expect(backend.registered.isEmpty && backend.stops == 1)
    }
    suite.test("replacement reserves candidate before commit and ignores stale/pending events") {
        let backend = FakeHotKeyBackend(); var calls = 0, committed = false
        let hotkey = GlobalHotKey(backend: backend) { calls += 1 }
        try hotkey.register(original)
        let oldID = backend.registered.keys.first!
        var candidate: UInt32 = 0
        try hotkey.change(to: replacement) {
            committed = true
            try expect(backend.registered.count == 2 && hotkey.currentShortcut == original)
            candidate = backend.registered.first { $0.value == replacement }!.key
            backend.emit(candidate)
            try expect(calls == 0)
        }
        try expect(committed && hotkey.currentShortcut == replacement && backend.registered.count == 1)
        backend.emit(oldID); try expect(calls == 0)
        backend.emit(candidate); try expect(calls == 1)
    }
    suite.test("registration conflict keeps old key and does not persist settings") {
        let backend = FakeHotKeyBackend(); var committed = false
        let hotkey = GlobalHotKey(backend: backend) {}
        try hotkey.register(original)
        let saved = backend.registered
        backend.failNextRegistration = true
        try expectError { try hotkey.change(to: replacement) { committed = true } }
        try expect(!committed && hotkey.currentShortcut == original && backend.registered == saved)
    }
    suite.test("credential failure rolls back candidate while old registration stays alive") {
        let backend = FakeHotKeyBackend(), credentials = MemoryCredential()
        let name = "SelectionTranslator.Test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = SettingsStore(defaults: defaults, credentials: credentials)
        let hotkey = GlobalHotKey(backend: backend) {}
        try hotkey.register(original)
        let saved = backend.registered
        credentials.fail = true
        var config = settings.configuration; config.shortcut = replacement; config.model = "new-model"
        try expectError {
            try hotkey.change(to: replacement) {
                try expect(backend.registered.count == 2)
                try settings.save(config, apiKey: "different-key")
            }
        }
        try expect(backend.registered == saved && hotkey.currentShortcut == original)
        try expect(settings.configuration.shortcut == original && settings.configuration.model == "small")
    }
    suite.test("same physical shortcut does not conflict with itself when label changes") {
        let backend = FakeHotKeyBackend(); var committed = false
        let hotkey = GlobalHotKey(backend: backend) {}
        try hotkey.register(original)
        var renamed = original; renamed.keyLabel = "Other label"
        try hotkey.change(to: renamed) { committed = true }
        try expect(committed && backend.attempts.count == 1 && hotkey.currentShortcut == renamed)
    }
    suite.test("same-key commit failure retains old shortcut metadata") {
        let backend = FakeHotKeyBackend()
        let observed = GlobalHotKey(backend: backend) {}
        try observed.register(original)
        var renamed = original; renamed.keyLabel = "Other label"
        try expectError { try observed.change(to: renamed) { throw TestFailure("Save failed") } }
        try expect(observed.currentShortcut == original && backend.attempts.count == 1)
        observed.unregister()
    }
    suite.test("recording never unregisters a working shortcut and cancellation needs no re-registration") {
        let backend = FakeHotKeyBackend(); var calls = 0
        let hotkey = GlobalHotKey(backend: backend) { calls += 1 }
        try hotkey.register(original)
        let oldID = backend.registered.keys.first!
        hotkey.suspend(); hotkey.suspend()
        try expect(hotkey.isSuspended && hotkey.isRegistered && backend.registered.count == 1 && hotkey.currentShortcut == original)
        backend.emit(oldID); try expect(calls == 0)
        try hotkey.resume(); try hotkey.resume()
        try expect(!hotkey.isSuspended && backend.attempts.count == 1 && backend.registered.keys.first == oldID)
        backend.emit(oldID); try expect(calls == 1)
    }
    suite.test("recording mode cannot accidentally commit an unregistered candidate") {
        let backend = FakeHotKeyBackend(); var committed = false
        let hotkey = GlobalHotKey(backend: backend) {}
        try hotkey.register(original); hotkey.suspend()
        try expectError { try hotkey.change(to: replacement) { committed = true } }
        try expect(!committed && hotkey.currentShortcut == original && backend.registered.count == 1)
        try hotkey.resume()
    }
    suite.test("ending recording cannot lose the old key even if future registrations would fail") {
        let backend = FakeHotKeyBackend()
        let observed = GlobalHotKey(backend: backend) {}
        try observed.register(original); observed.suspend(); backend.failNextRegistration = true
        try observed.resume()
        try expect(!observed.isSuspended && observed.isRegistered && backend.attempts.count == 1)
        try expectError { try observed.register(replacement) }
        try expect(observed.currentShortcut == original && backend.registered.count == 1)
        observed.unregister()
    }
    suite.test("the reserved shortcut can be captured without translating or releasing its reservation") {
        let backend = FakeHotKeyBackend(); var calls = 0
        var captured: KeyboardShortcut?
        let hotkey = GlobalHotKey(backend: backend) { calls += 1 }
        hotkey.onShortcutWhileRecording = { captured = $0 }
        try hotkey.register(original); hotkey.suspend()
        backend.emit(backend.registered.keys.first!)
        try expect(captured == original && calls == 0 && backend.registered.count == 1)
        try hotkey.resume()
        backend.emit(backend.registered.keys.first!)
        try expect(calls == 1)
    }
    suite.test("a missed close/focus notification can recover from the next registered key event") {
        let backend = FakeHotKeyBackend(); var calls = 0
        let hotkey = GlobalHotKey(backend: backend) { calls += 1 }
        hotkey.onShortcutWhileRecording = { _ in
            try? hotkey.resume()
            calls += 1 // App's recovery path performs the originally requested action.
        }
        try hotkey.register(original); hotkey.suspend()
        let id = backend.registered.keys.first!
        backend.emit(id)
        try expect(!hotkey.isSuspended && calls == 1 && hotkey.isRegistered)
        backend.emit(id)
        try expect(calls == 2 && backend.attempts.count == 1)
    }
    suite.test("backend startup failure is retryable") {
        let backend = FakeHotKeyBackend()
        let observed = GlobalHotKey(backend: backend) {}
        backend.failStart = true
        try expectError { try observed.register(original) }
        try expect(observed.currentShortcut == nil && backend.registered.isEmpty)
        backend.failStart = false
        try observed.register(original)
        try expect(backend.starts == 2 && backend.registered.count == 1)
        observed.unregister()
    }
    suite.test("invalid shortcut cannot replace a working shortcut") {
        let backend = FakeHotKeyBackend(); var committed = false
        let hotkey = GlobalHotKey(backend: backend) {}
        try hotkey.register(original)
        try expectError { try hotkey.change(to: .init(keyCode: 8, modifiers: .command, keyLabel: "C")) { committed = true } }
        try expect(!committed && backend.attempts.count == 1 && hotkey.currentShortcut == original)
    }
    suite.test("secondary registration failure rolls back both shortcut candidates") {
        let first = FakeHotKeyBackend(), second = FakeHotKeyBackend()
        let primary = GlobalHotKey(backend: first) {}, reading = GlobalHotKey(backend: second) {}
        try primary.register(.default); try reading.register(.readingDefault)
        let savedFirst = first.registered, savedSecond = second.registered
        second.failNextRegistration = true
        var persisted = false
        try expectError {
            try primary.change(to: .init(keyCode: 17, modifiers: [.control, .shift], keyLabel: "T")) {
                try reading.change(to: .init(keyCode: 15, modifiers: [.control, .shift], keyLabel: "R")) { persisted = true }
            }
        }
        try expect(!persisted && first.registered == savedFirst && second.registered == savedSecond)
        try expect(primary.currentShortcut == .default && reading.currentShortcut == .readingDefault)
    }
    suite.test("persistence failure after reserving both shortcuts preserves both old bindings") {
        let first = FakeHotKeyBackend(), second = FakeHotKeyBackend()
        let primary = GlobalHotKey(backend: first) {}, reading = GlobalHotKey(backend: second) {}
        try primary.register(.default); try reading.register(.readingDefault)
        let savedFirst = first.registered, savedSecond = second.registered
        try expectError {
            try primary.change(to: .init(keyCode: 17, modifiers: [.control, .shift], keyLabel: "T")) {
                try reading.change(to: .init(keyCode: 15, modifiers: [.control, .shift], keyLabel: "R")) { throw TestFailure("Save failed") }
            }
        }
        try expect(first.registered == savedFirst && second.registered == savedSecond)
    }
}
