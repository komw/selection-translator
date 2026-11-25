import Carbon
import Foundation
import TranslatorCore

@MainActor public protocol HotKeyRegistrationBackend: AnyObject {
    func start(action: @escaping (UInt32) -> Void) throws
    func register(_ shortcut: KeyboardShortcut, identifier: UInt32) throws
    func unregister(identifier: UInt32)
    func stop()
}

@MainActor private var nextTranslatorHotKeySignature: OSType = 0x5354726E
private final class CarbonHandlerContext {
    let signature: OSType
    weak var backend: CarbonHotKeyBackend?
    init(signature: OSType, backend: CarbonHotKeyBackend) { self.signature = signature; self.backend = backend }
}

@MainActor final class CarbonHotKeyBackend: HotKeyRegistrationBackend {
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var action: ((UInt32) -> Void)?
    private let signature: OSType
    private var context: CarbonHandlerContext?
    init() {
        signature = nextTranslatorHotKeySignature
        nextTranslatorHotKeySignature &+= 1
    }

    func start(action: @escaping (UInt32) -> Void) throws {
        self.action = action
        guard handler == nil else { return }
        guard let dispatcher = GetEventDispatcherTarget() else {
            throw TranslatorError.message("Unable to access the system keyboard event dispatcher.")
        }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let routing = CarbonHandlerContext(signature: signature, backend: self)
        context = routing
        let context = Unmanaged.passUnretained(routing).toOpaque()
        let status = InstallEventHandler(dispatcher, { _, event, userData in
            guard let event = event, let userData = userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let context = Unmanaged<CarbonHandlerContext>.fromOpaque(userData).takeUnretainedValue()
            guard result == noErr, id.signature == context.signature, let backend = context.backend else {
                return OSStatus(eventNotHandledErr)
            }
            let identifier = id.id
            if Thread.isMainThread {
                MainActor.assumeIsolated { backend.deliver(identifier) }
            } else {
                Task { @MainActor in backend.deliver(identifier) }
            }
            return noErr
        }, 1, &event, context, &handler)
        ShortcutDiagnostics.record("handler_installed", fields: ["status": status, "target": "dispatcher", "signature": signature])
        guard status == noErr, handler != nil else { throw TranslatorError.message("Unable to register the keyboard shortcut handler (OSStatus \(status)).") }
    }
    func register(_ shortcut: KeyboardShortcut, identifier: UInt32) throws {
        var modifiers: UInt32 = 0
        if shortcut.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
        if shortcut.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
        if shortcut.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if shortcut.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: identifier)
        let status = RegisterEventHotKey(shortcut.keyCode, modifiers, id, GetEventDispatcherTarget(), 0, &reference)
        ShortcutDiagnostics.record("key_registered", fields: ["signature": signature, "id": identifier, "key_code": shortcut.keyCode,
            "modifiers": modifiers, "status": status])
        guard status == noErr, let reference = reference else {
            throw TranslatorError.message("Shortcut \(shortcut.displayName) is in use or reserved by macOS (OSStatus \(status)). Choose another combination or disable the conflicting shortcut in the other app.")
        }
        references[identifier] = reference
    }
    private func deliver(_ identifier: UInt32) {
        ShortcutDiagnostics.record("key_received", fields: ["signature": signature, "id": identifier])
        action?(identifier)
    }
    func unregister(identifier: UInt32) {
        if let reference = references.removeValue(forKey: identifier) {
            let status = UnregisterEventHotKey(reference)
            ShortcutDiagnostics.record("key_unregistered", fields: ["id": identifier, "status": status])
        }
    }
    func stop() {
        for reference in references.values { UnregisterEventHotKey(reference) }
        references.removeAll()
        if let handler = handler { RemoveEventHandler(handler) }
        handler = nil; action = nil; context = nil
    }
}
