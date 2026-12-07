import Foundation
import Combine
import Security
import TranslatorCore

public protocol CredentialStorage {
    func read() throws -> String
    func write(_ key: String) throws
}

public struct KeychainStore: CredentialStorage {
    private let service = "local.selectiontranslator.api"
    public init() {}
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "api-key", kSecAttrSynchronizable as String: false]
    }
    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess {
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            throw TranslatorError.message("Keychain: \(reason)")
        }
    }
    public func read() throws -> String {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        try check(status)
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw TranslatorError.message("Unable to read the API key from Keychain.")
        }
        return value
    }
    public func write(_ key: String) throws {
        if key.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
            return
        }
        let changes = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            var entry = query
            entry[kSecValueData as String] = Data(key.utf8)
            entry[kSecAttrLabel as String] = "Selection Translator — API key"
            try check(SecItemAdd(entry as CFDictionary, nil))
        } else { try check(status) }
    }
}

@MainActor public final class SettingsStore: ObservableObject {
    @Published public private(set) var configuration: TranslatorConfiguration
    @Published public private(set) var startupWarning: String?
    public private(set) var apiKey: String = ""
    private let defaults: UserDefaults
    private let credentials: CredentialStorage
    private var keyReadFailed = false
    public static let configurationKey = "configuration.v1"

    public init(defaults: UserDefaults = .standard, credentials: CredentialStorage = KeychainStore()) {
        self.defaults = defaults; self.credentials = credentials
        if let data = defaults.data(forKey: Self.configurationKey) {
            if let decoded = try? JSONDecoder().decode(TranslatorConfiguration.self, from: data) { configuration = decoded }
            else {
                configuration = .init()
                startupWarning = "Unable to read settings. Defaults have been loaded; please review and save your settings again."
            }
        } else { configuration = .init() }
        do { apiKey = try credentials.read() }
        catch { keyReadFailed = true; startupWarning = error.localizedDescription }
    }

    public func save(_ configuration: TranslatorConfiguration, apiKey: String) throws {
        try configuration.validate()
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.rangeOfCharacter(from: .newlines) == nil else { throw TranslatorError.message("The API key must not contain a newline.") }
        let keepUnreadKey = configuration.provider == .localMLX && keyReadFailed && key.isEmpty
        guard !keyReadFailed || keepUnreadKey || !key.isEmpty else {
            throw TranslatorError.message("Keychain could not be read. Enter the key again to avoid accidentally deleting it.")
        }
        let data = try JSONEncoder().encode(configuration)
        // Local mode may be saved without access to the API credential. Do not overwrite an unread key.
        if !keepUnreadKey && (key != self.apiKey || keyReadFailed) { try credentials.write(key) }
        defaults.set(data, forKey: Self.configurationKey)
        self.configuration = configuration; self.apiKey = key
        if !keepUnreadKey { keyReadFailed = false; startupWarning = nil }
    }

    /// Updates the saved start-at-login preference to the system's actual
    /// state without touching the API key or any other setting.
    public func syncStartAtLogin(_ enabled: Bool) {
        guard configuration.startAtLogin != enabled else { return }
        var updated = configuration
        updated.startAtLogin = enabled
        if let data = try? JSONEncoder().encode(updated) {
            defaults.set(data, forKey: Self.configurationKey)
        }
        configuration = updated
    }
}
