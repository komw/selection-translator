import Foundation
import TranslatorCore
import TranslatorMac

@MainActor final class FakeLoginItem: LoginItemBackend {
    var state: LoginItemState = .disabled
    var calls: [Bool] = []
    var failure: Error?
    func setEnabled(_ enabled: Bool) throws {
        calls.append(enabled)
        if let failure { throw failure }
        state = enabled ? .enabled : .disabled
    }
}

@MainActor func runLoginItemTests(_ suite: TestSuite) {
    suite.test("start-at-login preference is persisted through a configuration roundtrip") {
        var config = TranslatorConfiguration()
        try expect(!config.startAtLogin)
        config.startAtLogin = true
        let decoded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config))
        try expect(decoded.startAtLogin)
    }
    suite.test("settings written before this upgrade decode with start-at-login disabled") {
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TranslatorConfiguration())) as! [String: Any]
        json.removeValue(forKey: "startAtLogin")
        let decoded = try JSONDecoder().decode(TranslatorConfiguration.self, from: JSONSerialization.data(withJSONObject: json))
        try expect(!decoded.startAtLogin)
    }
    suite.test("the settings store syncs the saved preference to the actual system state") {
        let suiteName = "login-item-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removeObject(forKey: SettingsStore.configurationKey)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SettingsStore(defaults: defaults, credentials: MemoryCredential())
        try expect(!store.configuration.startAtLogin)
        store.syncStartAtLogin(true)
        try expect(store.configuration.startAtLogin)
        let reloaded = SettingsStore(defaults: defaults, credentials: MemoryCredential())
        try expect(reloaded.configuration.startAtLogin)
        reloaded.syncStartAtLogin(false)
        try expect(!reloaded.configuration.startAtLogin)
    }
    suite.test("the login item backend contract reports and applies the requested state") {
        // AppLoginItemBackend itself cannot run in this non-bundle test
        // executable; the fake exercises the protocol contract it implements.
        let backend = FakeLoginItem()
        try backend.setEnabled(true)
        try expect(backend.state == .enabled && backend.calls == [true])
        try backend.setEnabled(false)
        try expect(backend.state == .disabled && backend.calls == [true, false])
        backend.failure = TestFailure("registration rejected")
        try expectError { try backend.setEnabled(true) }
        try expect(backend.state == .disabled && backend.calls.count == 3)
    }
}
