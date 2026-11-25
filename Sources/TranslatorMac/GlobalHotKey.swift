import Foundation
import TranslatorCore

@MainActor public final class GlobalHotKey {
    public private(set) var currentShortcut: KeyboardShortcut?
    public private(set) var isSuspended = false
    public var isRegistered: Bool { registrationID != nil }
    public var onShortcutWhileRecording: ((KeyboardShortcut) -> Void)?
    private let backend: HotKeyRegistrationBackend
    private let action: () -> Void
    private var registrationID: UInt32?
    private var nextID: UInt32 = 1
    private var backendStarted = false

    public convenience init(action: @escaping () -> Void) {
        self.init(backend: CarbonHotKeyBackend(), action: action)
    }
    public init(backend: HotKeyRegistrationBackend, action: @escaping () -> Void) {
        self.backend = backend; self.action = action
    }
    public func register(_ shortcut: KeyboardShortcut) throws {
        try change(to: shortcut, commit: {})
    }

    /// Reserve the candidate while keeping the old shortcut alive. Persist settings
    /// before releasing the old registration; any failure leaves the old one intact.
    public func change(to shortcut: KeyboardShortcut, commit: () throws -> Void) throws {
        try shortcut.validate()
        guard !isSuspended else { throw TranslatorError.message("Stop recording the shortcut before saving settings.") }
        if currentShortcut?.matches(shortcut) == true, registrationID != nil {
            try commit(); currentShortcut = shortcut; return
        }
        if !backendStarted {
            try backend.start { [weak self] id in
                guard let self = self, self.registrationID == id else { return }
                if self.isSuspended {
                    if let shortcut = self.currentShortcut { self.onShortcutWhileRecording?(shortcut) }
                } else { self.action() }
            }
            backendStarted = true
        }
        let candidate = nextID
        nextID &+= 1
        if nextID == 0 { nextID = 1 }
        try backend.register(shortcut, identifier: candidate)
        do { try commit() }
        catch { backend.unregister(identifier: candidate); throw error }
        if let old = registrationID { backend.unregister(identifier: old) }
        registrationID = candidate; currentShortcut = shortcut
    }
    public func suspend() {
        // Keep the OS reservation alive. The handler routes this combination to
        // the recorder instead of translating; cancellation cannot lose the key.
        isSuspended = true
    }
    public func resume() throws {
        isSuspended = false
    }
    public func unregister() {
        backend.stop()
        backendStarted = false; registrationID = nil; currentShortcut = nil; isSuspended = false
    }
}
