import AppKit
import TranslatorCore
import TranslatorMac

@MainActor final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let store: SettingsStore
    private let saveSettings: (TranslatorConfiguration, String) throws -> Void
    private let recordingChanged: (Bool) -> Void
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
    private let streaming = NSButton(checkboxWithTitle: "Stream translations (SSE)", target: nil, action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let tabs = NSTabView()
    private let themePicker = NSPopUpButton()
    private let themePreview = ThemePreviewView()
    private var draftTheme = ApplicationTheme.graphite
    private var primaryLabels: [NSTextField] = [], secondaryLabels: [NSTextField] = []

    init(store: SettingsStore, save: @escaping (TranslatorConfiguration, String) throws -> Void,
         recordingChanged: @escaping (Bool) -> Void) {
        self.store = store; self.saveSettings = save; self.recordingChanged = recordingChanged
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
        let title = label("Selection Translator")
        title.font = .boldSystemFont(ofSize: 23)
        let subtitle = label("Two independent actions • shared API connection and appearance", secondary: true)
        shortcutRecorder = ShortcutRecorderControl(shortcut: config.shortcut)
        readingRecorder = ShortcutRecorderControl(shortcut: config.reading.shortcut)
        configureRecorder(shortcutRecorder); configureRecorder(readingRecorder)
        readingEnabled.state = config.reading.enabled ? .on : .off
        readingLanguage.stringValue = config.reading.targetLanguage
        tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 380).isActive = true
        for section in SettingsSection.allCases {
            let view: NSView
            switch section {
            case .replaceSelection: view = replacementOptions(config)
            case .readingWindow: view = readingOptions(config.reading)
            case .api: view = connection()
            case .appearance: view = appearanceOptions()
            case .general: view = behavior()
            }
            tab(section.title, identifier: section.rawValue, content: view, in: tabs)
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
    private func connection() -> NSView {
        endpoint.placeholderString = "https://host/v1/chat/completions"
        model.placeholderString = "e.g. gpt-5-mini"
        key.placeholderString = "Optional; leave empty if the server does not require a key"
        let fields: [(String, NSTextField)] = [("API URL", endpoint), ("Model name", model), ("API key", key)]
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
            label("Shared connection for both actions — OpenAI Chat Completions-compatible API"), grid,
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
            editor.backgroundColor = NSColor(themeHex: palette.surface)
            editor.enclosingScrollView?.backgroundColor = editor.backgroundColor
        }
        for field in [endpoint, model, language, readingLanguage, key] {
            field.textColor = NSColor(themeHex: palette.text)
            field.backgroundColor = NSColor(themeHex: palette.surface)
        }
        themePreview.theme = draftTheme
    }
    private func behavior() -> NSView {
        let access = NSStackView(views: [button("Grant Accessibility Access…", #selector(requestAccess)), button("System Settings…", #selector(openPrivacy))])
        access.spacing = 12
        return vertical([
            label("Shared options for both actions"), streaming,
            label("Streaming (stream=true / SSE) shows the translation as it is generated. If your API does not support streaming, turn this option off — the app will wait for the full response.", secondary: true),
            code,
            label("When enabled, the model also translates natural-language sentences in code/code-block content, while preserving actual code as instructed by the prompt. When disabled, all code regions are skipped.", secondary: true),
            label("The app requires Accessibility access to copy and paste. After replacing an ad-hoc-signed build, you may need to remove the old app entry from Accessibility settings and add it again. The current permission status is shown in the menu.", secondary: true),
            access, logging,
            label("Warning: the log contains selected text, mentions, and model responses. Logging is off by default; enable it only for troubleshooting.", secondary: true),
            label(DebugLog.url.path, secondary: true), NSView(),
        ], spacing: 10)
    }
    func selectAPITab() { stopShortcutRecording(); tabs.selectTabViewItem(withIdentifier: SettingsSection.api.rawValue) }
    func selectReadingTab() { stopShortcutRecording(); tabs.selectTabViewItem(withIdentifier: SettingsSection.readingWindow.rawValue) }
    func stopShortcutRecording() { shortcutRecorder?.stopRecording(); readingRecorder?.stopRecording() }
    func captureRegisteredShortcut(_ shortcut: KeyboardShortcut) -> Bool {
        if shortcutRecorder?.isRecording == true { return shortcutRecorder.captureRegisteredShortcut(shortcut) }
        if readingRecorder?.isRecording == true { return readingRecorder.captureRegisteredShortcut(shortcut) }
        return false
    }
    func windowWillClose(_ notification: Notification) { stopShortcutRecording() }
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
        config.endpoint = endpoint.stringValue; config.model = model.stringValue
        config.targetLanguage = language.stringValue; config.theme = draftTheme
        config.plainPrompt = plain.string; config.formattedPrompt = formatted.string
        config.translateCodeText = code.state == .on; config.debugInput = logging.state == .on
        config.showTranslationPreview = preview.state == .on; config.streamResponses = streaming.state == .on
        config.shortcut = shortcutRecorder.shortcut
        config.reading.enabled = readingEnabled.state == .on
        config.reading.targetLanguage = readingLanguage.stringValue
        config.reading.shortcut = readingRecorder.shortcut
        config.reading.plainPrompt = readingPlain.string; config.reading.formattedPrompt = readingFormatted.string
        do { try saveSettings(config, key.stringValue); close() }
        catch { errorLabel.stringValue = error.localizedDescription; errorLabel.isHidden = false }
    }
}
