import AppKit
import TranslatorCore
import TranslatorMac

/// Records only during an explicit session in this app's active settings window.
/// A local monitor runs before menu shortcuts; it never watches other apps and
/// requires no Input Monitoring permission.
@MainActor final class ShortcutRecorderControl: NSButton {
    private(set) var shortcut: KeyboardShortcut
    private(set) var isRecording = false
    private var eventMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    var onRecordingChanged: ((Bool) -> Void)?
    var onChange: (() -> Void)?
    var onError: ((String) -> Void)?

    init(shortcut: KeyboardShortcut) {
        self.shortcut = shortcut
        super.init(frame: .zero)
        bezelStyle = .rounded
        font = .monospacedSystemFont(ofSize: 14, weight: .medium)
        target = self; action = #selector(toggleRecording)
        setAccessibilityLabel("Translation shortcut. Click and press your preferred key combination.")
        toolTip = "Click, then press a combination with Control, Option or Command. Escape cancels recording."
        refreshTitle()
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    func setShortcut(_ shortcut: KeyboardShortcut) {
        stopRecording()
        self.shortcut = shortcut; refreshTitle(); onChange?()
    }
    @objc private func toggleRecording() {
        if isRecording { stopRecording(); return }
        guard let window = window, window.isKeyWindow, NSApp.isActive else { return }
        // NSButton tracking/menu key equivalents may move first responder again
        // after this action returns. Recording must not depend on that responder.
        window.makeFirstResponder(self)
        isRecording = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.consumeMonitoredEvent(event) ?? false }
            return consumed ? nil : event
        }
        guard eventMonitor != nil else {
            isRecording = false
            onError?("Unable to start local shortcut recording.")
            return
        }
        observe(NSWindow.didResignKeyNotification, object: window)
        observe(NSWindow.willCloseNotification, object: window)
        observe(NSApplication.didResignActiveNotification, object: NSApp)
        ShortcutDiagnostics.record("recording_started")
        onRecordingChanged?(true); refreshTitle()
    }
    func stopRecording() {
        if let monitor = eventMonitor { NSEvent.removeMonitor(monitor) }
        eventMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        guard isRecording else { return }
        isRecording = false; refreshTitle()
        ShortcutDiagnostics.record("recording_stopped")
        onRecordingChanged?(false)
    }
    /// The currently registered combination is delivered by Carbon, not keyDown.
    /// Forwarding it here lets us record it without releasing its OS reservation.
    func captureRegisteredShortcut(_ value: KeyboardShortcut) -> Bool {
        guard isRecording, window?.isKeyWindow == true, NSApp.isActive else {
            stopRecording(); return false
        }
        do {
            try value.validate()
            shortcut = value; stopRecording(); onChange?()
        } catch { onError?(error.localizedDescription) }
        return true
    }
    private func observe(_ name: Notification.Name, object: Any?) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording() }
        })
    }
    private func consumeMonitoredEvent(_ event: NSEvent) -> Bool {
        guard isRecording else { return false }
        guard let window = window, window.isKeyWindow, NSApp.isActive else { stopRecording(); return false }
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            if event.window !== window || !bounds.contains(convert(event.locationInWindow, from: nil)) { stopRecording() }
            return false
        }
        if let eventWindow = event.window, eventWindow !== window { return false }
        if event.type == .flagsChanged {
            title = modifiers(event.modifierFlags).symbols + "…  (Esc — cancel)"
            return true
        }
        if event.type == .keyDown { capture(event); return true }
        return false
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRecording, window?.isKeyWindow == true { capture(event); return true }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        if isRecording { capture(event) } else { super.keyDown(with: event) }
    }
    override func flagsChanged(with event: NSEvent) {
        if isRecording { title = modifiers(event.modifierFlags).symbols + "…  (Esc — cancel)" }
        else { super.flagsChanged(with: event) }
    }
    private func capture(_ event: NSEvent) {
        guard event.type == .keyDown, !event.isARepeat else { return }
        let flags = modifiers(event.modifierFlags)
        if event.keyCode == 53, flags.isEmpty { stopRecording(); return }
        if event.keyCode == 48, flags.intersection([.command, .option, .control]).isEmpty {
            stopRecording()
            if flags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        }
        do {
            if event.modifierFlags.contains(.function), Self.specialLabels[event.keyCode] == nil {
                throw TranslatorError.message("The Fn modifier is not supported. Use Control, Option or Command.")
            }
            let name = Self.specialLabels[event.keyCode]
                ?? event.characters(byApplyingModifiers: [])?.uppercased()
                ?? "Key \(event.keyCode)"
            let candidate = KeyboardShortcut(keyCode: UInt32(event.keyCode), modifiers: flags, keyLabel: name)
            try candidate.validate()
            ShortcutDiagnostics.record("combination_recorded", fields: ["key_code": candidate.keyCode, "modifiers": candidate.modifiers.rawValue])
            shortcut = candidate; stopRecording(); onChange?()
        } catch { onError?(error.localizedDescription); NSSound.beep() }
    }
    private func modifiers(_ flags: NSEvent.ModifierFlags) -> ShortcutModifiers {
        var result: ShortcutModifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        return result
    }
    private func refreshTitle() {
        title = isRecording ? "Press a shortcut…  (Esc — cancel)" : shortcut.displayName + " — change…"
        setAccessibilityValue(isRecording ? "Recording shortcut" : shortcut.displayName)
    }
    private static let specialLabels: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc", 71: "⌧", 76: "⌤",
        114: "Help", 115: "↖", 116: "⇞", 117: "⌦", 119: "↘", 121: "⇟",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19", 90: "F20",
    ]
}
