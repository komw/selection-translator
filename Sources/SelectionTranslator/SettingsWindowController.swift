import AppKit
import TranslatorCore
import TranslatorMac

@MainActor final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let store: SettingsStore
    private let saveSettings: (TranslatorConfiguration, String) throws -> Void
    private let recordingChanged: (Bool) -> Void
    private let localAvailabilityError: LocalModelError?
    private let unloadLocalModel: () -> Void
    private let localModels: LocalModelSettingsView
    private var draftProvider: TranslationProvider
    private let apiProvider = NSButton(radioButtonWithTitle: "OpenAI-compatible API", target: nil, action: nil)
    private let localProvider = NSButton(radioButtonWithTitle: "Local MLX model", target: nil, action: nil)
    private let engineSelection = NSTextField(wrappingLabelWithString: "")
    private let idleField = NSTextField()
    private var shortcutRecorder: ShortcutRecorderControl!
    private var readingRecorder: ShortcutRecorderControl!
    private let readingEnabled = NSButton(checkboxWithTitle: "Enable Translate to window (without replacing text)", target: nil, action: nil)
    private let readingLanguage = NSTextField()
    private let readingPlain = NSTextView(), readingFormatted = NSTextView()
    private let endpoint = NSTextField(), model = NSTextField(), language = NSTextField()
    private let key = NSSecureTextField()
    private let plain = NSTextView(), formatted = NSTextView()
    private let code = NSButton(checkboxWithTitle: "Translate sentences inside code formatting too", target: nil, action: nil)
    private let logging = NSButton(checkboxWithTitle: "Log input and model responses", target: nil, action: nil)
    private let preview = NSButton(checkboxWithTitle: "Show a translation preview in the center of the screen", target: nil, action: nil)
    private let streaming = NSButton(checkboxWithTitle: "Stream translations", target: nil, action: nil)
    private let startAtLogin = NSButton(checkboxWithTitle: "Start automatically when you log in", target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let tabs = NSTabView()
    private let themePicker = NSPopUpButton()
    private let themePreview = ThemePreviewView()
    private var draftTheme = ApplicationTheme.graphite
    private var primaryLabels: [NSTextField] = [], secondaryLabels: [NSTextField] = []

    init(store: SettingsStore, save: @escaping (TranslatorConfiguration, String) throws -> Void,
         localAvailabilityError: LocalModelError? = LocalMLXService.availabilityError,
         unloadLocalModel: @escaping () -> Void = {},
         recordingChanged: @escaping (Bool) -> Void) {
        self.store = store; self.saveSettings = save; self.recordingChanged = recordingChanged
        self.localAvailabilityError = localAvailabilityError; self.unloadLocalModel = unloadLocalModel
        self.draftProvider = store.configuration.provider
        self.idleField.stringValue = String(store.configuration.modelAutoUnloadSeconds)
        self.localModels = LocalModelSettingsView(availabilityError: localAvailabilityError, savedConfiguration: { store.configuration })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Selection Translator — Settings"
        window.minSize = NSSize(width: 860, height: 660)
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildUI()
        window.center()
    }
    required init?(coder: NSCoder) { nil }

    private func label(_ text: String, secondary: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.font = .systemFont(ofSize: secondary ? 12 : 13)
        field.isSelectable = true
        if secondary { secondaryLabels.append(field) } else { primaryLabels.append(field) }
        return field
    }
    private func button(_ title: String, _ action: Selector) -> NSButton { NSButton(title: title, target: self, action: action) }
    private func vertical(_ views: [NSView], spacing: CGFloat = 12) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }
    private func tab(_ name: String, identifier: String? = nil, content: NSView, in tabs: NSTabView) {
        let item = NSTabViewItem(identifier: identifier ?? name); item.label = name
        let container = NSView(); item.view = container
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            content.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -18),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -18),
        ])
        tabs.addTabViewItem(item)
    }
    private func buildUI() {
        guard let content = window?.contentView else { return }
        let config = store.configuration
        draftTheme = config.theme
        endpoint.stringValue = config.endpoint; model.stringValue = config.model
        language.stringValue = config.targetLanguage; key.stringValue = store.apiKey
        code.state = config.translateCodeText ? .on : .off
        logging.state = config.debugInput ? .on : .off
        preview.state = config.showTranslationPreview ? .on : .off
        streaming.state = config.streamResponses ? .on : .off
        startAtLogin.state = config.startAtLogin ? .on : .off
        let title = label("Selection Translator")
        title.font = .boldSystemFont(ofSize: 23)
        let subtitle = label("Two independent actions • shared translation engine and appearance", secondary: true)
        shortcutRecorder = ShortcutRecorderControl(shortcut: config.shortcut)
        readingRecorder = ShortcutRecorderControl(shortcut: config.reading.shortcut)
        configureRecorder(shortcutRecorder); configureRecorder(readingRecorder)
        readingEnabled.state = config.reading.enabled ? .on : .off
        readingLanguage.stringValue = config.reading.targetLanguage
        tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        // The tab view auto-sizes to the selected tab item; keep a floor so a
        // narrow tab can never squeeze the shared container (and the window).
        tabs.widthAnchor.constraint(greaterThanOrEqualToConstant: 700).isActive = true
        localModels.onSelectionChange = { [weak self] in self?.updateEngineSelection() }
        localModels.onOpenEngine = { [weak self] in self?.selectEngineTab() }
        for section in SettingsSection.allCases {
            if section == .api { tab("Engine", identifier: "engine", content: engineOptions(), in: tabs) }
            let view: NSView
            switch section {
            case .replaceSelection: view = replacementOptions(config)
            case .readingWindow: view = readingOptions(config.reading)
            case .api: view = connection()
            case .appearance: view = appearanceOptions()
            case .general: view = behavior()
            }
            tab(section.title, identifier: section.rawValue, content: view, in: tabs)
            if section == .api { tab("Local models", identifier: "localModels", content: localModels, in: tabs) }
        }
        errorLabel.textColor = .systemRed; errorLabel.font = .systemFont(ofSize: 12)
        errorLabel.stringValue = store.startupWarning ?? ""
        errorLabel.isHidden = errorLabel.stringValue.isEmpty
        let cancel = button("Cancel", #selector(cancel)); cancel.keyEquivalent = "\u{1b}"
        let save = button("Save", #selector(save)); save.keyEquivalent = "\r"
        let footnote = label("The API key is stored only in Keychain.", secondary: true)
        let footer = NSStackView(views: [footnote, NSView(), cancel, save]); footer.spacing = 10
        let root = vertical([title, subtitle, tabs, errorLabel, footer], spacing: 10)
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        ])
        applyDraftTheme()
    }
    private func configureRecorder(_ recorder: ShortcutRecorderControl) {
        recorder.onRecordingChanged = { [weak self, weak recorder] recording in
            guard let self = self else { return }
            if recording {
                if recorder !== self.shortcutRecorder { self.shortcutRecorder?.stopRecording() }
                if recorder !== self.readingRecorder { self.readingRecorder?.stopRecording() }
            }
            self.recordingChanged(recording)
        }
        recorder.onError = { [weak self] message in self?.errorLabel.stringValue = message; self?.errorLabel.isHidden = false }
        recorder.onChange = { [weak self] in
            guard let self = self else { return }
            self.errorLabel.stringValue = self.store.startupWarning ?? ""
            self.errorLabel.isHidden = self.errorLabel.stringValue.isEmpty
        }
    }
    private func readingOptions(_ profile: ReadingTranslationConfiguration) -> NSView {
        let inner = NSTabView()
        let grid = actionFields(language: readingLanguage, recorder: readingRecorder, accessibility: "Target language — Translate to window")
        let options = vertical([
            readingEnabled, grid, button("Restore default shortcut for Translate to window", #selector(resetReadingShortcut)),
            label("Choose the target language; the source language is detected automatically. Default: Polish. The language and both prompts are independent of the Translate & paste action.", secondary: true),
            label("The translation stays in a separate window, preserving formatting and allowing you to select and copy text. Nothing is pasted automatically. Clicking outside the window dismisses it and also cancels the request if generation is still in progress.", secondary: true),
            label("Click the shortcut field and press a key combination with Command, Option, or Control; Escape cancels recording. The two actions must use different shortcuts. Default: ⌘'. Changes take effect when you click Save.", secondary: true), NSView(),
        ], spacing: 12)
        tab("Language and shortcut", content: options, in: inner)
        tab("Text prompt", content: prompt(readingPlain, value: profile.plainPrompt, reset: #selector(resetReadingPlain), rich: false, minimumHeight: 170), in: inner)
        tab("Formatting prompt", content: prompt(readingFormatted, value: profile.formattedPrompt, reset: #selector(resetReadingFormatted), rich: true, minimumHeight: 170), in: inner)
        return inner
    }
    private func engineOptions() -> NSView {
        apiProvider.target = self; apiProvider.action = #selector(providerChanged(_:))
        localProvider.target = self; localProvider.action = #selector(providerChanged(_:))
        localProvider.isEnabled = localAvailabilityError == nil
        engineSelection.font = .systemFont(ofSize: 12)
        engineSelection.isSelectable = true
        secondaryLabels.append(engineSelection)
        updateEngineSelection()
        let modes: [NSView] = [
            label("Choose one translation engine for both actions."), apiProvider,
            label("Sends selected text to the server configured in the API tab.", secondary: true),
            localProvider,
            label("Translates on this Mac without sending selected text to the API or Hugging Face. Local MLX never falls back to the API.", secondary: true),
            engineSelection,
        ]
        var views = modes + [button("Manage Local Models…", #selector(openLocalModels))]
        if let error = localAvailabilityError {
            views.append(label(error.localizedDescription + " The API remains available, and the Local models tab can still check and download models.", secondary: true))
        } else {
            views += [button("Unload Local Model from Memory", #selector(unloadModel)),
                      label("Unloading frees the local engine's memory without deleting files. It loads again when needed.", secondary: true)]
        }
        idleField.placeholderString = "60"
        idleField.alignment = .right
        idleField.widthAnchor.constraint(equalToConstant: 90).isActive = true
        idleField.setContentHuggingPriority(.required, for: .horizontal)
        // The field lives in its own horizontal row: the vertical stack pins
        // arranged views to its full width, so a fixed-width field added
        // directly would force the whole tab (and with it every other tab)
        // to the field's width. A row can stretch; the field inside it cannot.
        let idleRow = NSStackView(views: [
            label("Release the local model from memory after:"),
            idleField,
            label("seconds"),
        ])
        idleRow.orientation = .horizontal
        idleRow.alignment = .firstBaseline
        idleRow.distribution = .fill
        idleRow.spacing = 8
        views += [idleRow,
                  label("Seconds of inactivity before the local model's memory is released (0 = keep it loaded). The next translation reloads it from disk.", secondary: true)]
        views += [label("Click Save to apply your engine and model selection. Your API settings are kept when you switch engines.", secondary: true), NSView()]
        return vertical(views)
    }
    private func updateEngineSelection() {
        apiProvider.state = draftProvider == .api ? .on : .off
        localProvider.state = draftProvider == .localMLX ? .on : .off
        engineSelection.stringValue = localModels.selectionSummary
    }
    @objc private func providerChanged(_ sender: NSButton) {
        if sender === apiProvider { draftProvider = .api }
        else if localAvailabilityError == nil { draftProvider = .localMLX }
        updateEngineSelection()
    }
    @objc private func openLocalModels() { selectLocalModelsTab() }
    @objc private func unloadModel() { unloadLocalModel() }
    private func connection() -> NSView {
        endpoint.placeholderString = "https://host/v1/chat/completions"
        model.placeholderString = "e.g. gpt-5-mini"
        key.placeholderString = "Optional; leave empty if the server does not require a key"
        let fields: [(String, NSTextField)] = [("API URL", endpoint), ("API model name", model), ("API key", key)]
        let rows = fields.map { name, field -> [NSView] in
            field.setAccessibilityLabel(name)
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 400).isActive = true
            let title = label(name); title.widthAnchor.constraint(equalToConstant: 120).isActive = true
            return [title, field]
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 14; grid.columnSpacing = 14
        grid.column(at: 1).xPlacement = .fill
        let spacer = NSView()
        return vertical([
            label("OpenAI Chat Completions-compatible connection — used only when the API engine is selected"), grid,
            label("Enter the full endpoint URL, e.g. http://127.0.0.1:12382/v1/chat/completions — not just the domain.", secondary: true),
            label("Selected text is sent to the specified API. Remote servers require HTTPS; HTTP is allowed only for localhost / loopback. Redirects are blocked.", secondary: true),
            spacer,
        ], spacing: 16)
    }
    private func prompt(_ editor: NSTextView, value: String, reset: Selector, rich: Bool, minimumHeight: CGFloat = 220) -> NSView {
        editor.string = value; editor.isRichText = false
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.textColor = .textColor; editor.backgroundColor = .textBackgroundColor
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.frame = NSRect(x: 0, y: 0, width: 640, height: 280)
        editor.textContainer?.containerSize = NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true; editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityLabel(rich ? "Formatting prompt" : "Text prompt")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder; scroll.documentView = editor
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: minimumHeight).isActive = true
        let help = label("The {target_language} variable is replaced with the selected language. You are editing the entire system prompt; changes are saved only when you click Save.", secondary: true)
        var views: [NSView] = [help]
        if rich {
            views.append(label("Required output: JSON {\"segments\":[{\"id\":1,\"text\":\"…\"}]}. Keep the segment IDs and segment count unchanged; the app handles formatting.", secondary: true))
        }
        views += [scroll, button("Restore default prompt", reset)]
        return vertical(views, spacing: 10)
    }
    private func actionFields(language: NSTextField, recorder: ShortcutRecorderControl, accessibility: String) -> NSGridView {
        let name = label("Target language"); name.widthAnchor.constraint(equalToConstant: 130).isActive = true
        language.setAccessibilityLabel(accessibility)
        let grid = NSGridView(views: [[name, language], [label("Keyboard shortcut"), recorder]])
        grid.rowSpacing = 14; grid.columnSpacing = 14; grid.column(at: 1).xPlacement = .fill
        return grid
    }
    private func replacementOptions(_ config: TranslatorConfiguration) -> NSView {
        let inner = NSTabView()
        language.placeholderString = "e.g. English"
        let options = vertical([
            actionFields(language: language, recorder: shortcutRecorder, accessibility: "Target language — Translate & paste"),
            button("Restore default shortcut \(KeyboardShortcut.default.displayName)", #selector(resetShortcut)),
            label("Choose the target language; the source language is detected automatically. Default: English. The completed translation replaces the selection in the editor, preserving formatting.", secondary: true),
            label("Click the shortcut field and press a key combination with Command, Option, or Control; Escape cancels recording. The two actions must use different shortcuts. Changes take effect when you click Save, without restarting the app.", secondary: true),
            preview,
            label("The preview appears in the center of the screen without taking focus and disappears when finished. Only the complete, validated translation is inserted into the editor. Turn off the preview when working with sensitive content or sharing your screen.", secondary: true), NSView(),
        ], spacing: 12)
        tab("Language and shortcut", content: options, in: inner)
        tab("Text prompt", content: prompt(plain, value: config.plainPrompt, reset: #selector(resetPlain), rich: false, minimumHeight: 170), in: inner)
        tab("Formatting prompt", content: prompt(formatted, value: config.formattedPrompt, reset: #selector(resetFormatted), rich: true, minimumHeight: 170), in: inner)
        return inner
    }
    private func appearanceOptions() -> NSView {
        themePicker.addItems(withTitles: ApplicationTheme.allCases.map(\.title))
        themePicker.selectItem(at: ApplicationTheme.allCases.firstIndex(of: draftTheme) ?? 0)
        themePicker.target = self; themePicker.action = #selector(themeChanged)
        themePicker.setAccessibilityLabel("Color theme")
        themePreview.heightAnchor.constraint(equalToConstant: 190).isActive = true
        return vertical([
            label("Color theme"), themePicker, themePreview,
            label("The same theme applies to the Translate & paste preview, the Translate to window action, and Settings. Text size and formatting remain unchanged.", secondary: true),
            label("This is a preview. The theme takes effect when you click Save; Cancel leaves your saved selection unchanged. The translation preview respects the system Reduce Transparency and Increase Contrast settings.", secondary: true), NSView(),
        ], spacing: 14)
    }
    @objc private func themeChanged() {
        let index = themePicker.indexOfSelectedItem
        guard ApplicationTheme.allCases.indices.contains(index) else { return }
        draftTheme = ApplicationTheme.allCases[index]
        applyDraftTheme()
    }
    private func applyDraftTheme() {
        let palette = draftTheme.palette
        window?.backgroundColor = NSColor(themeHex: palette.background)
        for label in primaryLabels { label.textColor = NSColor(themeHex: palette.text) }
        for label in secondaryLabels { label.textColor = NSColor(themeHex: palette.secondary) }
        for editor in [plain, formatted, readingPlain, readingFormatted] {
            editor.textColor = NSColor(themeHex: palette.text)
            editor.insertionPointColor = NSColor(themeHex: palette.accent)
            editor.selectedTextAttributes = [.backgroundColor: NSColor(themeHex: palette.selection),
                                             .foregroundColor: NSColor(themeHex: palette.text)]
            editor.backgroundColor = NSColor(themeHex: palette.surface)
            editor.enclosingScrollView?.backgroundColor = editor.backgroundColor
        }
        for field in [endpoint, model, language, readingLanguage, key] {
            field.textColor = NSColor(themeHex: palette.text)
            field.backgroundColor = NSColor(themeHex: palette.surface)
        }
        themePreview.theme = draftTheme
        localModels.applyTheme(draftTheme)
    }
    private func behavior() -> NSView {
        let access = NSStackView(views: [button("Grant Accessibility Access…", #selector(requestAccess)), button("System Settings…", #selector(openPrivacy))])
        access.spacing = 12
        return vertical([
            label("Shared options for both actions"), streaming,
            label("Streaming shows the translation as it is generated. For the API engine this uses SSE (stream=true); turn it off if your server does not support SSE.", secondary: true),
            code,
            label("When enabled, the model also translates natural-language sentences in code/code-block content, while preserving actual code as instructed by the prompt. When disabled, all code regions are skipped.", secondary: true),
            label("The app requires Accessibility access to copy and paste. After replacing an ad-hoc-signed build, you may need to remove the old app entry from Accessibility settings and add it again. The current permission status is shown in the menu.", secondary: true),
            access, startAtLogin,
            label("Starts the app automatically when you log in (macOS Login Item). Applied when you click Save. You can also toggle it from the menu-bar menu or manage it in System Settings → Login Items.", secondary: true),
            logging,
            label("Warning: the log contains selected text, mentions, and model responses. Logging is off by default; enable it only for troubleshooting.", secondary: true),
            label(DebugLog.url.path, secondary: true), NSView(),
        ], spacing: 10)
    }
    func selectAPITab() { stopShortcutRecording(); tabs.selectTabViewItem(withIdentifier: SettingsSection.api.rawValue) }
    func selectEngineTab() { stopShortcutRecording(); tabs.selectTabViewItem(withIdentifier: "engine") }
    func selectLocalModelsTab() { stopShortcutRecording(); tabs.selectTabViewItem(withIdentifier: "localModels") }
    func selectReadingTab() { stopShortcutRecording(); tabs.selectTabViewItem(withIdentifier: SettingsSection.readingWindow.rawValue) }
    func stopShortcutRecording() { shortcutRecorder?.stopRecording(); readingRecorder?.stopRecording() }
    func captureRegisteredShortcut(_ shortcut: KeyboardShortcut) -> Bool {
        if shortcutRecorder?.isRecording == true { return shortcutRecorder.captureRegisteredShortcut(shortcut) }
        if readingRecorder?.isRecording == true { return readingRecorder.captureRegisteredShortcut(shortcut) }
        return false
    }
    func windowWillClose(_ notification: Notification) { stopShortcutRecording(); localModels.windowWillClose() }
    func windowDidResignKey(_ notification: Notification) { stopShortcutRecording() }
    @objc private func resetReadingShortcut() { readingRecorder.setShortcut(.readingDefault) }
    @objc private func resetReadingPlain() { readingPlain.string = PromptDefaults.readingPlain }
    @objc private func resetReadingFormatted() { readingFormatted.string = PromptDefaults.readingFormatted }
    @objc private func resetShortcut() { shortcutRecorder.setShortcut(.default) }
    @objc private func resetPlain() { plain.string = PromptDefaults.plain }
    @objc private func resetFormatted() { formatted.string = PromptDefaults.formatted }
    @objc private func requestAccess() { SystemSelectionKeyboard.requestAccessibility() }
    @objc private func openPrivacy() { SystemSelectionKeyboard.openAccessibilitySettings() }
    @objc private func cancel() { close() }
    @objc private func save() {
        stopShortcutRecording()
        window?.makeFirstResponder(nil)
        var config = store.configuration
        config.provider = draftProvider
        config.localModelID = localModels.modelID; config.localModelRevision = localModels.revision
        config.endpoint = endpoint.stringValue; config.model = model.stringValue
        config.targetLanguage = language.stringValue; config.theme = draftTheme
        config.plainPrompt = plain.string; config.formattedPrompt = formatted.string
        config.translateCodeText = code.state == .on; config.debugInput = logging.state == .on
        config.showTranslationPreview = preview.state == .on; config.streamResponses = streaming.state == .on
        config.startAtLogin = startAtLogin.state == .on
        config.modelAutoUnloadSeconds = min(3600, max(0, Int(idleField.stringValue.trimmingCharacters(in: .whitespaces)) ?? 60))
        config.shortcut = shortcutRecorder.shortcut
        config.reading.enabled = readingEnabled.state == .on
        config.reading.targetLanguage = readingLanguage.stringValue
        config.reading.shortcut = readingRecorder.shortcut
        config.reading.plainPrompt = readingPlain.string; config.reading.formattedPrompt = readingFormatted.string
        do {
            if draftProvider == .localMLX {
                if let error = localAvailabilityError { throw error }
                guard ModelRepository.validRevision(config.localModelRevision) else { throw LocalModelError.notDownloaded }
            }
            try saveSettings(config, key.stringValue)
            close()
        } catch {
            errorLabel.stringValue = error.localizedDescription; errorLabel.isHidden = false
        }
    }
}

@MainActor private final class LocalModelSettingsView: NSView, NSTextFieldDelegate {
    private enum Activity: Equatable { case checking, downloading, cancelling }

    private let availabilityError: LocalModelError?
    private let savedConfiguration: () -> TranslatorConfiguration
    private var inspected: LocalModelDescriptor?
    private var inventory: [LocalModelDescriptor] = []
    private var work: Task<Void, Never>?
    private var operationID: UUID?
    private var activity: Activity?
    private var deletionID: UUID?
    private var lastProgress: (bytes: Int64, time: TimeInterval)?
    private var statusIsError = false
    private var draftTheme = ApplicationTheme.graphite

    private(set) var modelID: String
    private(set) var revision: String
    var onSelectionChange: (() -> Void)?
    var onOpenEngine: (() -> Void)?

    private let repositoryField = NSTextField()
    private let check = NSButton()
    private let summary = NSTextField(wrappingLabelWithString: "")
    private let card = NSButton()
    private let files = NSButton()
    private let upstreamCard = NSButton()
    private let download = NSButton()
    private let cancel = NSButton()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let installedModels = NSPopUpButton()
    private let useModel = NSButton()
    private let delete = NSButton()
    private let selection = NSTextField(wrappingLabelWithString: "")
    private var metadataActions: NSStackView!
    private var progressRow: NSStackView!
    private var primaryLabels: [NSTextField] = []
    private var secondaryLabels: [NSTextField] = []

    init(availabilityError: LocalModelError?, savedConfiguration: @escaping () -> TranslatorConfiguration) {
        self.availabilityError = availabilityError
        self.savedConfiguration = savedConfiguration
        let configuration = savedConfiguration()
        modelID = configuration.localModelID
        revision = configuration.localModelRevision
        super.init(frame: .zero)
        repositoryField.stringValue = configuration.localModelID
        buildUI()
        refreshInventory()
        if let error = availabilityError {
            setStatus(error.localizedDescription + " You can still check and download models here; the downloaded cache is shared with the full build.", isError: true)
        } else {
            setStatus("Checking a repository retrieves metadata only. Weights are never downloaded automatically.")
        }
        updateControls()
    }
    required init?(coder: NSCoder) { nil }

    var selectionSummary: String {
        if revision.isEmpty { return "No installed local model selected." }
        let description = "\(modelID) @ \(revision.prefix(10))"
        guard inventory.contains(where: isDraftModel) else { return "Local model not installed: \(description)." }
        let saved = savedConfiguration()
        let pending = modelID != saved.localModelID || revision != saved.localModelRevision
        return "Local model: \(description)\(pending ? " (not saved)" : "")."
    }

    func applyTheme(_ theme: ApplicationTheme) {
        draftTheme = theme
        for field in primaryLabels { field.textColor = NSColor(themeHex: theme.palette.text) }
        for field in secondaryLabels { field.textColor = NSColor(themeHex: theme.palette.secondary) }
        repositoryField.textColor = NSColor(themeHex: theme.palette.text)
        repositoryField.backgroundColor = NSColor(themeHex: theme.palette.surface)
        applyStatusColor()
    }

    func windowWillClose() {
        operationID = nil
        deletionID = nil
        work?.cancel()
        work = nil
    }

    private func buildUI() {
        repositoryField.placeholderString = ModelRepository.recommended
        repositoryField.setAccessibilityLabel("Public Hugging Face repository")
        repositoryField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        repositoryField.delegate = self
        installedModels.setAccessibilityLabel("Installed local model snapshots")
        installedModels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        installedModels.target = self; installedModels.action = #selector(inventoryChanged)
        configure(check, "Check Repository", #selector(checkRepository))
        configure(card, "Model Card / License…", #selector(openModelCard))
        configure(files, "Files on Hugging Face…", #selector(openRepositoryFiles))
        configure(upstreamCard, "Upstream Model Card…", #selector(openUpstreamCard))
        configure(download, "Download Model", #selector(downloadModel))
        configure(cancel, "Cancel Download", #selector(cancelDownload))
        configure(useModel, "Use Selected Model", #selector(selectInstalledModel))
        configure(delete, "Delete…", #selector(confirmDelete))
        let engine = NSButton(title: "Engine Settings…", target: self, action: #selector(openEngine))
        let separator = NSBox(); separator.boxType = .separator
        for field in [summary, status, selection] { field.font = .systemFont(ofSize: 12); field.isSelectable = true }
        secondaryLabels += [summary, selection]
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0; progress.maxValue = 1
        progress.setAccessibilityLabel("Local model download progress")
        metadataActions = row([card, files, upstreamCard, download, NSView()])
        progressRow = row([progress, cancel])
        let stack = NSStackView(views: [
            label("Find a public, ungated model on Hugging Face (owner/repository)."),
            row([repositoryField, check]), summary, metadataActions, progressRow, status,
            separator, label("Installed model snapshots"),
            row([installedModels, useModel, delete]), selection, row([engine, NSView()]),
            label("Use Selected Model changes your settings draft. Choose Local MLX in Engine and click Save to start using it. Downloads and deletions change disk storage immediately; closing Settings cancels unfinished work.", secondary: true),
            NSView(),
        ])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        for view in stack.arrangedSubviews { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    }

    private func row(_ views: [NSView]) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.spacing = 8; stack.alignment = .centerY
        return stack
    }
    private func label(_ text: String, secondary: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: secondary ? 12 : 13)
        if secondary { secondaryLabels.append(label) } else { primaryLabels.append(label) }
        return label
    }
    private func configure(_ button: NSButton, _ title: String, _ action: Selector) {
        button.title = title; button.target = self; button.action = action; button.bezelStyle = .rounded
    }

    private var repositoryInput: String { repositoryField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isIdle: Bool { activity == nil && deletionID == nil }
    // The catalog is useful even in a build without the MLX helper (the model
    // cache is shared), so browsing/downloading is never gated on the engine.
    private var canManage: Bool { isIdle }
    private var engineAvailable: Bool { availabilityError == nil }
    private var listedModel: LocalModelDescriptor? {
        let index = installedModels.indexOfSelectedItem
        return inventory.indices.contains(index) ? inventory[index] : nil
    }

    private func isDraftModel(_ model: LocalModelDescriptor) -> Bool {
        model.repository.id == modelID && model.revision == revision
    }
    private func isSavedLocalModel(_ model: LocalModelDescriptor) -> Bool {
        let saved = savedConfiguration()
        return saved.provider == .localMLX && model.repository.id == saved.localModelID && model.revision == saved.localModelRevision
    }
    private func isInstalled(_ model: LocalModelDescriptor) -> Bool {
        inventory.contains { $0.repository == model.repository && $0.revision == model.revision }
    }

    private func refreshInventory(prefer preferred: LocalModelDescriptor? = nil) {
        let previous = preferred ?? listedModel
        inventory = LocalModelCatalog.shared.installed().sorted {
            $0.repository == $1.repository ? $0.revision < $1.revision : $0.repository.id < $1.repository.id
        }
        installedModels.removeAllItems()
        if inventory.isEmpty {
            installedModels.addItem(withTitle: "No models installed")
        } else {
            installedModels.addItems(withTitles: inventory.map {
                "\($0.repository.id) @ \($0.revision.prefix(10)) — \(size($0.bytes))"
            })
            let preferredIndex = previous.flatMap { model in
                inventory.firstIndex { $0.repository == model.repository && $0.revision == model.revision }
            }
            installedModels.selectItem(at: preferredIndex ?? inventory.firstIndex(where: isDraftModel) ?? 0)
        }
        onSelectionChange?()
    }

    private func updateControls() {
        let transferring = activity == .downloading || activity == .cancelling
        repositoryField.isEnabled = canManage
        check.isEnabled = canManage && !repositoryInput.isEmpty
        let showMetadata = inspected != nil
        summary.isHidden = !showMetadata
        metadataActions.isHidden = !showMetadata
        upstreamCard.isHidden = inspected?.repository.id != ModelRepository.recommended
        if let inspected {
            let installed = isInstalled(inspected)
            download.title = installed ? "Already Installed" : "Download Model"
            download.isEnabled = canManage && !installed
        } else { download.isEnabled = false }
        progressRow.isHidden = !transferring
        cancel.isEnabled = activity == .downloading
        installedModels.isEnabled = canManage && !inventory.isEmpty
        useModel.isEnabled = canManage && engineAvailable && listedModel.map { !isDraftModel($0) } == true
        let isProtected = listedModel.map(isSavedLocalModel) ?? false
        delete.isEnabled = canManage && listedModel != nil && !isProtected
        selection.stringValue = selectionSummary + (isProtected
            ? " To delete the saved local model, first save a different model or switch to the API engine."
            : "")
    }

    func controlTextDidChange(_ obj: Notification) {
        guard isIdle else { return }
        if inspected != nil {
            inspected = nil
            setStatus("Check the new repository before downloading.")
        }
        updateControls()
    }
    @objc private func inventoryChanged() { updateControls() }
    @objc private func openEngine() { onOpenEngine?() }

    @objc private func checkRepository() {
        guard canManage else { return }
        let repository: ModelRepository
        do { repository = try ModelRepository(repositoryInput) }
        catch { setStatus(message(for: error), isError: true); return }
        inspected = nil
        let id = begin(.checking, status: "Checking repository metadata…")
        work = Task { [weak self] in
            do {
                let model = try await LocalModelCatalog.shared.inspect(repository)
                try Task.checkCancellation()
                guard let self, self.operationID == id else { return }
                self.inspected = model
                self.repositoryField.stringValue = model.repository.id
                let license = model.license.isEmpty ? "Not declared" : String(model.license.prefix(120))
                let weights = model.files.lazy.filter { $0.path.hasSuffix(".safetensors") }.count
                let weightLabel = weights == 1 ? "weight file" : "weight files"
                self.summary.stringValue = "Architecture: \(model.architecture) · \(weights) safetensors \(weightLabel) + tokenizer\nRevision: \(model.revision)\nDownload: \(self.size(model.bytes)) · Declared license: \(license)"
                let terms = model.repository.id == ModelRepository.recommended
                    ? "The conversion and upstream model cards may list different terms. Review both before downloading."
                    : "Review the model card and terms before downloading."
                self.finish(id, status: terms + " Download size is not RAM usage.")
            } catch { self?.finish(id, error: error) }
        }
    }

    @objc private func openModelCard() { openHuggingFacePage(path: "blob", suffix: "/README.md") }
    @objc private func openRepositoryFiles() { openHuggingFacePage(path: "tree") }
    @objc private func openUpstreamCard() {
        guard inspected?.repository.id == ModelRepository.recommended,
              let url = URL(string: "https://huggingface.co/google/gemma-4-E2B-it") else { return }
        NSWorkspace.shared.open(url)
    }
    private func openHuggingFacePage(path: String, suffix: String = "") {
        guard let inspected,
              let repository = try? ModelRepository(inspected.repository.id), ModelRepository.validRevision(inspected.revision),
              let url = URL(string: "https://huggingface.co/\(repository.id)/\(path)/\(inspected.revision)\(suffix)") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func downloadModel() {
        guard canManage, let model = inspected, model.repository.id == repositoryInput, !isInstalled(model) else { return }
        progress.doubleValue = 0
        lastProgress = nil
        let id = begin(.downloading, status: "Starting download of \(size(model.bytes))…")
        let throttle = ProgressThrottle()
        work = Task { [weak self] in
            do {
                try await LocalModelCatalog.shared.download(model) { [weak self] received, total in
                    guard throttle.shouldReport(received: received, total: total) else { return }
                    Task { @MainActor [weak self] in self?.showProgress(id, received: received, total: total) }
                }
                guard let self, self.operationID == id else { return }
                self.refreshInventory(prefer: model)
                let text = self.isDraftModel(model)
                    ? "Download verified. Your selected local model is installed."
                    : "Download verified. Click Use Selected Model, then Save to keep this model choice."
                self.finish(id, status: text)
            } catch {
                guard let self, self.operationID == id else { return }
                let wasCancelling = self.activity == .cancelling
                self.refreshInventory(prefer: wasCancelling ? model : nil)
                if wasCancelling && self.isInstalled(model) {
                    self.finish(id, status: "The model finished downloading before cancellation and is installed.")
                } else { self.finish(id, error: error) }
            }
        }
    }

    @objc private func cancelDownload() {
        guard activity == .downloading else { return }
        activity = .cancelling
        setStatus("Cancelling download…")
        work?.cancel()
        updateControls()
    }
    private func showProgress(_ id: UUID, received: Int64, total: Int64) {
        guard operationID == id, activity == .downloading, total > 0, received >= 0,
              received >= (lastProgress?.bytes ?? 0) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        progress.doubleValue = min(1, Double(received) / Double(total))
        if received >= total {
            setStatus("\(size(total)) downloaded. Checking model files…")
        } else {
            var detail = "Downloading \(size(received)) of \(size(total))"
            if let lastProgress, now - lastProgress.time >= 0.1, received > lastProgress.bytes {
                let bytesPerSecond = Double(received - lastProgress.bytes) / (now - lastProgress.time)
                if let speed = Int64(exactly: bytesPerSecond.rounded(.down)) { detail += " · \(size(speed))/s" }
            }
            setStatus(detail)
        }
        lastProgress = (received, now)
    }

    private func begin(_ activity: Activity, status: String) -> UUID {
        let id = UUID()
        operationID = id; self.activity = activity
        setStatus(status); updateControls()
        return id
    }
    private func finish(_ id: UUID, status value: String, isError: Bool = false) {
        guard operationID == id else { return }
        operationID = nil; activity = nil; work = nil
        setStatus(value, isError: isError); updateControls()
    }
    private func finish(_ id: UUID, error: Error) {
        if error is CancellationError || (error as? URLError)?.code == .cancelled || activity == .cancelling {
            let message = activity == .checking ? "Repository check cancelled." : "Download cancelled. You can try again with Download Model."
            finish(id, status: message)
        } else { finish(id, status: message(for: error), isError: true) }
    }

    @objc private func selectInstalledModel() {
        guard canManage, engineAvailable, let model = listedModel else { return }
        modelID = model.repository.id; revision = model.revision
        setStatus("Model selected in your draft. Click Save to keep it; choose Local MLX in Engine to use it.")
        updateControls(); onSelectionChange?()
    }

    @objc private func confirmDelete() {
        guard canManage, let model = listedModel, !isSavedLocalModel(model), let window else { return }
        let id = UUID()
        deletionID = id
        updateControls()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete this local model snapshot?"
        alert.informativeText = "\(model.repository.id) @ \(model.revision.prefix(10)) (\(size(model.bytes))) will be removed from this Mac immediately. You can download it again from Hugging Face."
        let cancelButton = alert.addButton(withTitle: "Cancel"); cancelButton.keyEquivalent = "\u{1b}"
        let deleteButton = alert.addButton(withTitle: "Delete Model"); deleteButton.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.deletionID == id else { return }
            self.deletionID = nil
            defer { self.updateControls() }
            guard response == .alertSecondButtonReturn, !self.isSavedLocalModel(model) else { return }
            do {
                try LocalModelCatalog.shared.delete(model)
                if self.isDraftModel(model) { self.revision = "" }
                self.refreshInventory()
                self.setStatus("Local model snapshot deleted.")
            } catch { self.setStatus(self.message(for: error), isError: true) }
        }
    }

    private func applyStatusColor() {
        status.textColor = statusIsError ? .systemRed : NSColor(themeHex: draftTheme.palette.secondary)
    }
    private func setStatus(_ value: String, isError: Bool = false) {
        status.stringValue = value
        statusIsError = isError
        applyStatusColor()
    }
    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    private func message(for error: Error) -> String {
        switch error as? LocalModelError {
        case .download(401), .download(403):
            return "This app can only access public, ungated Hugging Face repositories. Choose a different model."
        case .download(404): return "The public Hugging Face repository or a required model file could not be found."
        default: return error.localizedDescription
        }
    }
}

// Limit main-actor hops when the catalog reports bytes more often than the UI needs.
private final class ProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTime: TimeInterval = -.infinity
    private var reportedEnd = false

    func shouldReport(received: Int64, total: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !reportedEnd else { return false }
        let complete = total > 0 && received >= total
        let now = ProcessInfo.processInfo.systemUptime
        guard complete || now - lastTime >= 0.2 else { return false }
        lastTime = now; reportedEnd = complete
        return true
    }
}
