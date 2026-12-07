import AppKit
import Combine
import TranslatorCore
import TranslatorMac

@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = SettingsStore()
    private let localEngine = LocalMLXService()
    private lazy var launchAtLogin = AppLoginItemBackend()
    private var item: NSStatusItem!
    private var settingsWindow: SettingsWindowController?
    private var previewWindow: TranslationPreviewWindowController?
    private var readingWindow: ReadingResultWindowController?
    private lazy var readingDelivery = ReadingResultDelivery { [weak self] state in self?.renderReadingResult(state) }
    private lazy var previewDelivery = PreviewDelivery { [weak self] state in self?.renderPreview(state) }
    private var shortcut: GlobalHotKey?
    private var shortcutError: String?
    private var readingShortcut: GlobalHotKey?
    private var readingShortcutError: String?
    private var subscriptions = Set<AnyCancellable>()
    private var presentingFailure = false
    private var lastPresentedFailure: UUID?
    private lazy var translator = TranslationController(
        configuration: { [unowned self] in self.settings.configuration },
        apiKey: { [unowned self] in self.settings.apiKey },
        clipboard: SystemClipboard(), keyboard: SystemSelectionKeyboard(),
        api: TranslationAPI(log: RuntimeDiagnostics.record), local: localEngine, diagnostic: DebugLog.write,
        lifecycle: RuntimeDiagnostics.record)

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApplication.shared.terminate(nil); return
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; item.menu = menu
        installEditingMenu()
        item.button?.image = icon("character.bubble")
        item.button?.setAccessibilityLabel("Selection Translator — translate selected text")
        shortcut = GlobalHotKey { [weak self] in self?.handleShortcut() }
        readingShortcut = GlobalHotKey { [weak self] in self?.handleShortcut(action: .readingWindow) }
        for (key, action) in [(shortcut, TranslationAction.replaceSelection), (readingShortcut, .readingWindow)] {
            key?.onShortcutWhileRecording = { [weak self] value in
                guard let self = self else { return }
                if self.settingsWindow?.captureRegisteredShortcut(value) == true { return }
                try? self.shortcut?.resume(); try? self.readingShortcut?.resume()
                ShortcutDiagnostics.record("stale_recording_recovered")
                self.handleShortcut(action: action)
            }
        }
        ShortcutDiagnostics.record("app_started", fields: [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "path": Bundle.main.bundleURL.path, "pid": ProcessInfo.processInfo.processIdentifier,
            "accessibility": SystemSelectionKeyboard().hasAccessibility,
        ])
        RuntimeDiagnostics.record("app_started", [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            "preview_enabled": "\(settings.configuration.showTranslationPreview)",
            "stream_enabled": "\(settings.configuration.streamResponses)",
        ])
        registerShortcut()
        // The stored preference is the user's intent; the system state is the
        // truth. Re-sync after a replaced .app can invalidate the login item.
        settings.syncStartAtLogin(launchAtLogin.state == .enabled)
        translator.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateIcon() }
        }.store(in: &subscriptions)
        translator.$preview.sink { [weak self] state in
            self?.previewDelivery.submit(state)
        }.store(in: &subscriptions)
        translator.$readingResult.sink { [weak self] state in self?.readingDelivery.submit(state) }.store(in: &subscriptions)
        translator.$failure.sink { [weak self] failure in
            guard let failure = failure else { return }
            // Finish clipboard cleanup / @Published.willSet before constructing UI.
            DispatchQueue.main.async { [weak self] in self?.presentFailure(failure) }
        }.store(in: &subscriptions)
        updateIcon()
        if !UserDefaults.standard.bool(forKey: "didOpenSettings") { openSettings(); settingsWindow?.selectAPITab() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        localEngine.unload()
        previewWindow?.hide(); readingWindow?.hide(); shortcut?.unregister(); readingShortcut?.unregister()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if translator.isBusy {
            NSSound.beep()
            return .terminateCancel
        }
        return .terminateNow
    }
    private func renderPreview(_ state: TranslationPreviewState?) {
        guard let state = state else { previewWindow?.hide(); return }
        if previewWindow == nil {
            RuntimeDiagnostics.record("preview_create_begin")
            previewWindow = TranslationPreviewWindowController()
            RuntimeDiagnostics.record("preview_create_done")
        }
        previewWindow?.update(state)
    }
    private func renderReadingResult(_ state: ReadingTranslationState?) {
        guard let state = state else { readingWindow?.hide(); return }
        previewWindow?.hide()
        if readingWindow == nil {
            RuntimeDiagnostics.record("reading_window_create_begin")
            readingWindow = ReadingResultWindowController { [weak self] id in self?.translator.dismissReadingResult(id: id) }
            RuntimeDiagnostics.record("reading_window_create_done")
        }
        readingWindow?.update(state)
    }
    private func presentFailure(_ failure: TranslationFailure) {
        guard translator.failure?.id == failure.id, !translator.isBusy,
              !presentingFailure, lastPresentedFailure != failure.id else { return }
        presentingFailure = true; lastPresentedFailure = failure.id
        defer { presentingFailure = false }
        previewWindow?.hide()
        let eventPrefix = failure.action.diagnosticPrefix
        RuntimeDiagnostics.record(eventPrefix + "_presented", ["error_id": failure.code])
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = failure.title
        alert.informativeText = failure.message + "\n\nThe selection was not replaced with a translation. Technical details are available in the activity log."
        alert.addButton(withTitle: "Close")
        let settingsTitle: String
        switch failure.action {
        case .accessibilitySettings: settingsTitle = "Grant Accessibility Access…"
        case .readingSettings: settingsTitle = "Reading Settings…"
        case .apiSettings: settingsTitle = "API Settings…"
        case .modelSettings: settingsTitle = "Local Models…"
        }
        alert.addButton(withTitle: settingsTitle)
        alert.addButton(withTitle: "Open Log")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        RuntimeDiagnostics.record(eventPrefix + "_dismissed", ["error_id": failure.code])
        if response == .alertSecondButtonReturn {
            if failure.action == .accessibilitySettings { accessibility() }
            else {
                openSettings()
                if failure.action == .readingSettings { settingsWindow?.selectReadingTab() }
                else if failure.action == .modelSettings { settingsWindow?.selectLocalModelsTab() }
                else { settingsWindow?.selectAPITab() }
            }
        }
        else if response == .alertThirdButtonReturn { openLog() }
    }
    private func icon(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Selection Translator")
        image?.isTemplate = true
        return image
    }
    private func updateIcon() {
        item?.button?.image = icon(translator.isBusy ? "arrow.triangle.2.circlepath" : (translator.hasError || shortcutError != nil || readingShortcutError != nil ? "exclamationmark.bubble" : "character.bubble"))
        item?.button?.toolTip = shortcutError ?? readingShortcutError ?? "\(translator.status) • \(settings.configuration.shortcut.displayName)"
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: String((shortcutError ?? translator.status).prefix(140)), action: nil, keyEquivalent: "")
        status.isEnabled = false; menu.addItem(status)
        let keyState = shortcut?.isRegistered == true ? (shortcut?.isSuspended == true ? "recording" : "active") : "not registered"
        let registration = NSMenuItem(title: "Shortcut \(settings.configuration.shortcut.displayName): \(keyState)", action: nil, keyEquivalent: "")
        registration.isEnabled = false; menu.addItem(registration)
        let permission = NSMenuItem(title: "Accessibility: \(SystemSelectionKeyboard().hasAccessibility ? "granted" : "NOT GRANTED")", action: nil, keyEquivalent: "")
        permission.isEnabled = false; menu.addItem(permission)
        menu.addItem(.separator())
        add("\(SettingsSection.replaceSelection.title) → \(settings.configuration.targetLanguage) — \(settings.configuration.shortcut.displayName)", #selector(translate), to: menu, enabled: !translator.isBusy)
        if settings.configuration.reading.enabled {
            add("\(SettingsSection.readingWindow.title) → \(settings.configuration.reading.targetLanguage) — \(settings.configuration.reading.shortcut.displayName)", #selector(readSelection), to: menu, enabled: !translator.isBusy)
            if let error = readingShortcutError {
                let row = NSMenuItem(title: String(error.prefix(140)), action: nil, keyEquivalent: ""); row.isEnabled = false; menu.addItem(row)
            }
        }
        if translator.canCancel { add("Cancel Translation", #selector(cancel), to: menu) }
        add("Settings…", #selector(openSettings), to: menu, key: ",", enabled: !translator.isBusy)
        if !SystemSelectionKeyboard().hasAccessibility { add("Grant Accessibility Access…", #selector(accessibility), to: menu) }
        add("Re-register Shortcuts", #selector(reconnectShortcut), to: menu, enabled: !translator.isBusy)
        add("Shortcut Diagnostics…", #selector(showShortcutDiagnostics), to: menu, enabled: !translator.isBusy)
        add("Open Activity Log", #selector(openLog), to: menu)
        add("Open Translation Content Log", #selector(openInputLog), to: menu)
        add("Start at login: \(launchAtLogin.state == .enabled ? "on" : "off")", #selector(toggleStartAtLogin), to: menu, enabled: !translator.isBusy)
        menu.addItem(.separator())
        add("Quit Selection Translator", #selector(quit), to: menu, key: "q", enabled: !translator.isBusy)
    }
    private func add(_ title: String, _ action: Selector, to menu: NSMenu, key: String = "", enabled: Bool = true) {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self; entry.isEnabled = enabled; menu.addItem(entry)
    }
    @objc private func translate() {
        // Allow the status menu to close before simulating Cmd+C in the editor.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.handleShortcut() }
    }
    @objc private func readSelection() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.handleShortcut(action: .readingWindow) }
    }
    private func handleShortcut(action: TranslationAction = .replaceSelection) {
        if NSApp.isActive && readingWindow?.window?.isKeyWindow == true {
            // Do not treat a held shortcut's auto-repeat as dismissal or copy
            // our own result back into a new translation request.
            return
        }
        if NSApp.isActive && settingsWindow?.window?.isKeyWindow == true {
            ShortcutDiagnostics.record("key_ignored_in_settings")
            return
        }
        let key = action == .readingWindow ? readingShortcut : shortcut
        ShortcutDiagnostics.record("translation_shortcut", fields: [
            "action": action.rawValue,
            "accessibility": SystemSelectionKeyboard().hasAccessibility, "busy": translator.isBusy,
            "registered": key?.isRegistered == true, "recording": key?.isSuspended == true,
        ])
        translator.start(action: action)
    }
    @objc private func cancel() { translator.cancel() }
    @objc private func reconnectShortcut() {
        settingsWindow?.stopShortcutRecording()
        shortcut?.unregister(); readingShortcut?.unregister()
        registerShortcut()
    }
    @objc private func showShortcutDiagnostics() {
        ShortcutDiagnostics.record("diagnostics_opened", fields: [
            "registered": shortcut?.isRegistered == true, "recording": shortcut?.isSuspended == true,
            "accessibility": SystemSelectionKeyboard().hasAccessibility,
        ])
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let alert = NSAlert()
        alert.messageText = "Shortcut Diagnostics — Version \(version)"
        alert.informativeText = "Application: \(Bundle.main.bundleURL.path)\n\nShortcut: \(settings.configuration.shortcut.displayName)\nSystem registration: \(shortcut?.isRegistered == true ? "yes" : "NO")\nRecording: \(shortcut?.isSuspended == true ? "yes" : "no")\nAccessibility (this process): \(SystemSelectionKeyboard().hasAccessibility ? "granted" : "NOT GRANTED")\n\n\(shortcutError ?? "No registration errors.")\n\nAfter replacing an ad-hoc signed app, remove the old entry from Accessibility permissions and add the current version if access is shown as NOT GRANTED.\n\nTechnical log (no selected text or API keys):\n\(ShortcutDiagnostics.url.path)"
        alert.informativeText += "\n\nTranslate to window: \(settings.configuration.reading.enabled ? settings.configuration.reading.shortcut.displayName : "disabled")\nReading shortcut registration: \(readingShortcut?.isRegistered == true ? "yes" : "no")\n\(readingShortcutError ?? "No reading shortcut registration errors.")"
        alert.addButton(withTitle: "Close"); alert.addButton(withTitle: "Open Log")
        alert.addButton(withTitle: "Copy Diagnostics")
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertSecondButtonReturn { NSWorkspace.shared.open(ShortcutDiagnostics.url) }
        else if response == .alertThirdButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(alert.messageText + "\n" + alert.informativeText, forType: .string)
        }
    }
    @objc private func registerShortcut() {
        do { try shortcut?.register(settings.configuration.shortcut); shortcutError = nil }
        catch { shortcutError = error.localizedDescription }
        if settings.configuration.reading.enabled {
            do { try readingShortcut?.register(settings.configuration.reading.shortcut); readingShortcutError = nil }
            catch { readingShortcutError = error.localizedDescription }
        } else { readingShortcut?.unregister(); readingShortcutError = nil }
        updateIcon()
    }
    @objc private func accessibility() {
        SystemSelectionKeyboard.requestAccessibility()
        SystemSelectionKeyboard.openAccessibilitySettings()
    }
    @objc private func toggleStartAtLogin() {
        let target = launchAtLogin.state != .enabled
        do {
            try launchAtLogin.setEnabled(target)
            settings.syncStartAtLogin(target)
            RuntimeDiagnostics.record(target ? "login_item_enabled" : "login_item_disabled")
        } catch {
            let alert = NSAlert(); alert.alertStyle = .warning
            alert.messageText = "Start at Login"
            alert.informativeText = "The login item could not be updated: \(error.localizedDescription)\n\nYou can also enable or disable the app in System Settings → Login Items. Keeping the app in a stable location such as /Applications makes the login item most reliable."
            alert.addButton(withTitle: "Open Login Items Settings")
            alert.addButton(withTitle: "Close")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn, let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                NSWorkspace.shared.open(url)
            }
        }
    }
    @objc private func openLog() {
        let url = RuntimeDiagnostics.url
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
        else {
            let alert = NSAlert(); alert.messageText = "No Activity Log Yet"
            alert.informativeText = "Technical logging is always enabled and excludes selected text and API keys. Path: \(url.path)"
            alert.runModal()
        }
    }
    @objc private func openInputLog() {
        let url = DebugLog.url
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
        else {
            let alert = NSAlert(); alert.messageText = "No Diagnostic Log"
            alert.informativeText = "Enable content logging in Settings and translate some text. This log includes selected text and is disabled by default."
            alert.runModal()
        }
    }
    @objc private func openSettings() {
        if let window = settingsWindow?.window, window.isVisible {
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); return
        }
        settingsWindow = SettingsWindowController(store: settings, save: { [weak self] configuration, key in
            guard let self = self, let shortcut = self.shortcut else {
                throw TranslatorError.message("Unable to change the shortcut. Restart the app.")
            }
            guard !self.translator.isBusy else { throw TranslatorError.message("Wait for the translation to finish before changing settings.") }
            try configuration.validate()
            if configuration.provider == .localMLX {
                if let error = LocalMLXService.availabilityError { throw error }
                _ = try LocalModelCatalog.shared.readyDirectory(repository: ModelRepository(configuration.localModelID),
                                                               revision: configuration.localModelRevision)
            }
            let previous = self.settings.configuration
            try shortcut.change(to: configuration.shortcut) {
                if configuration.reading.enabled, let reading = self.readingShortcut {
                    try reading.change(to: configuration.reading.shortcut) { try self.settings.save(configuration, apiKey: key) }
                } else { try self.settings.save(configuration, apiKey: key) }
            }
            if !configuration.reading.enabled { self.readingShortcut?.unregister() }
            if configuration.provider != previous.provider || configuration.localModelID != previous.localModelID
                || configuration.localModelRevision != previous.localModelRevision { self.localEngine.unload() }
            self.localEngine.idleDelaySeconds = configuration.modelAutoUnloadSeconds
            self.shortcutError = nil; self.readingShortcutError = nil
            self.updateIcon()
            do { try self.launchAtLogin.setEnabled(configuration.startAtLogin) }
            catch {
                throw TranslatorError.message("The settings were saved, but the start-at-login preference could not be applied. You can change it in the menu-bar menu or in System Settings → Login Items.")
            }
        }, unloadLocalModel: { [weak self] in self?.localEngine.unload() }, recordingChanged: { [weak self] recording in
            guard let self = self, let shortcut = self.shortcut else { return }
            if recording { shortcut.suspend(); self.readingShortcut?.suspend() }
            else {
                do {
                    try shortcut.resume(); try self.readingShortcut?.resume()
                    if shortcut.isRegistered { self.shortcutError = nil }
                    if self.readingShortcut?.isRegistered == true { self.readingShortcutError = nil }
                } catch { self.shortcutError = error.localizedDescription }
            }
            self.updateIcon()
        })
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
        UserDefaults.standard.set(true, forKey: "didOpenSettings")
    }
    private func installEditingMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu(); appItem.submenu = appMenu
        let quit = NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q")
        quit.target = self; appMenu.addItem(quit)
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        for (title, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"),
                                       ("Copy", "copy:", "c"), ("Paste", "paste:", "v"),
                                       ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        NSApp.mainMenu = main
    }
    @objc private func quit() { NSApp.terminate(nil) }
}
