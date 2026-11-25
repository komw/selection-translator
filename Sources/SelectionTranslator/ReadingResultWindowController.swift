import AppKit
import WebKit
import TranslatorCore
import TranslatorMac

/// Interactive, persistent reading window. Web content runs in WebKit's process;
/// only bundled sanitizer/render code executes in an isolated native-client world.
@MainActor final class ReadingResultWindowController: NSWindowController, NSWindowDelegate, WKNavigationDelegate {
    private let header = NSTextField(labelWithString: "Translation for Reading")
    private let status = NSTextField(labelWithString: "Translating…")
    private let source = NSTextField(wrappingLabelWithString: "")
    private let footer = NSTextField(labelWithString: "Click outside to close • the result is not pasted into the editor")
    private let web: WKWebView
    private let fallback = NSTextField(wrappingLabelWithString: "")
    private let copyButton = NSButton(title: "Copy Text", target: nil, action: nil)
    private var expectedNavigation: WKNavigation?
    private var renderVersion = 0, renderedVersion = -1, pageGeneration = 0
    private var renderInFlight = false, renderingUnavailable = false
    private var pageTimeout: Task<Void, Never>?
    private var latest: ReadingTranslationState?
    private var ready = false
    private var currentID: String?
    private var appliedTheme: ApplicationTheme?
    private var inactiveObserver: NSObjectProtocol?
    private var hiding = false
    private let onDismiss: (String) -> Void

    init(onDismiss: @escaping (String) -> Void) {
        self.onDismiss = onDismiss
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let resources = Bundle.main.resourceURL?.appendingPathComponent("ReadingView", isDirectory: true)
        if let resources = resources,
           let purifier = try? String(contentsOf: resources.appendingPathComponent("purify.min.js"), encoding: .utf8),
           let reader = try? String(contentsOf: resources.appendingPathComponent("reader.js"), encoding: .utf8) {
            // Safari lacks setHTML today. Only initialize the vendored fallback
            // when missing; all clipboard HTML still passes through a sanitizer.
            let trusted = "if (!(\"setHTML\" in Element.prototype)) {\n" + purifier + "\n}\n" + reader
            config.userContentController.addUserScript(WKUserScript(source: trusted, injectionTime: .atDocumentEnd,
                forMainFrameOnly: true, in: .defaultClient))
        } else { RuntimeDiagnostics.record("reading_assets_missing") }
        RuntimeDiagnostics.record("reading_webview_create_begin")
        web = WKWebView(frame: .zero, configuration: config)
        web.underPageBackgroundColor = NSColor(themeHex: ApplicationTheme.graphite.palette.background)
        RuntimeDiagnostics.record("reading_webview_create_done")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 740, height: 620),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Translation for Reading"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(themeHex: ApplicationTheme.graphite.palette.background)
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 460, height: 380)
        window.isReleasedWhenClosed = false
        window.delegate = self
        header.font = .systemFont(ofSize: 18, weight: .semibold); header.textColor = .white
        status.font = .systemFont(ofSize: 12, weight: .medium); status.textColor = NSColor.white.withAlphaComponent(0.72)
        source.font = .systemFont(ofSize: 11); source.textColor = NSColor.white.withAlphaComponent(0.62)
        source.isSelectable = false; source.maximumNumberOfLines = 2; source.cell?.truncatesLastVisibleLine = true
        footer.font = .systemFont(ofSize: 10.5); footer.textColor = NSColor.white.withAlphaComponent(0.62)
        for field in [header, status, footer] { field.lineBreakMode = .byTruncatingTail }
        web.navigationDelegate = self
        fallback.font = .systemFont(ofSize: 13); fallback.textColor = .white
        fallback.isEditable = false; fallback.isSelectable = true; fallback.isHidden = true
        fallback.cell?.truncatesLastVisibleLine = true
        copyButton.target = self; copyButton.action = #selector(copyResult)
        for view in [header, status, source, web, fallback, footer, copyButton] as [NSView] { window.contentView?.addSubview(view) }
        applyTheme(.graphite)
        setFrames()
    }
    required init?(coder: NSCoder) { nil }

    func update(_ state: ReadingTranslationState) {
        guard let window = window else { return }
        let changed = currentID != state.id
        currentID = state.id; latest = state; renderVersion += 1
        applyTheme(state.theme)
        copyButton.isEnabled = state.isComplete
        header.stringValue = "For reading • \(state.targetLanguage)"
        status.stringValue = state.isComplete ? "Done — select text in the result to copy it" : "Translating… close this window to cancel"
        let excerpt = String(state.sourceText.prefix(250))
        source.stringValue = "Source: " + excerpt + (state.sourceText.utf8.count > excerpt.utf8.count ? "…" : "")
        if changed { reloadDocument() }
        if !window.isVisible {
            let frame = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
            if let frame = frame {
                let size = NSSize(width: min(740, max(460, frame.width - 80)), height: min(620, max(380, frame.height - 80)))
                window.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                       width: size.width, height: size.height), display: false)
            }
            setFrames()
            inactiveObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                object: NSApp, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.dismissFromFocusLoss() } }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            RuntimeDiagnostics.record("reading_window_shown", ["complete": "\(state.isComplete)"])
        }
        renderLatest()
    }
    func hide() {
        hiding = true; currentID = nil; latest = nil
        window?.orderOut(nil)
        if let observer = inactiveObserver { NotificationCenter.default.removeObserver(observer) }
        inactiveObserver = nil
        source.stringValue = ""; web.stopLoading(); pageTimeout?.cancel(); pageTimeout = nil
        web.evaluateJavaScript("document.body.replaceChildren()", in: nil, in: .defaultClient, completionHandler: nil)
        ready = false; hiding = false; pageGeneration += 1; renderInFlight = false; expectedNavigation = nil
        fallback.stringValue = ""; copyButton.isEnabled = false
        RuntimeDiagnostics.record("reading_window_hidden")
    }
    private func applyTheme(_ theme: ApplicationTheme) {
        guard theme != appliedTheme else { return }
        appliedTheme = theme
        let palette = theme.palette
        window?.backgroundColor = NSColor(themeHex: palette.background)
        web.underPageBackgroundColor = NSColor(themeHex: palette.background)
        header.textColor = NSColor(themeHex: palette.text)
        fallback.textColor = NSColor(themeHex: palette.text)
        for label in [status, source, footer] { label.textColor = NSColor(themeHex: palette.secondary) }
    }
    private func reloadDocument() {
        pageGeneration += 1; renderInFlight = false; renderedVersion = -1; renderingUnavailable = false
        fallback.isHidden = true; web.isHidden = false
        ready = false; web.stopLoading()
        expectedNavigation = web.loadHTMLString(ReadingViewHTML.document(theme: latest?.theme ?? .graphite), baseURL: nil)
        pageTimeout?.cancel()
        let generation = pageGeneration
        pageTimeout = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
            guard let self = self, self.pageGeneration == generation, !self.ready else { return }
            self.renderingFailed()
        }
    }
    private func renderLatest() {
        guard ready, let state = latest, state.id == currentID, window?.isVisible == true else { return }
        if renderingUnavailable {
            status.stringValue = "Formatting unavailable — text preview; Copy Text copies the full result"
            fallback.stringValue = String(state.translatedText.prefix(4000))
            return
        }
        guard !renderInFlight, renderedVersion != renderVersion else { return }
        renderInFlight = true
        let version = renderVersion, generation = pageGeneration
        let payload: [String: Any] = ["text": state.translatedText, "html": state.html as Any? ?? NSNull(),
                                      "themeID": state.theme.rawValue, "theme": state.theme.palette.webValues]
        web.callAsyncJavaScript("return globalThis.selectionTranslatorRender(payload)", arguments: ["payload": payload],
            in: nil, in: .defaultClient) { [weak self] result in
                guard let self = self, self.pageGeneration == generation, self.currentID == state.id else { return }
                self.renderInFlight = false; self.renderedVersion = version
                switch result {
                case .failure: self.renderingFailed(); return
                case .success(let value):
                    if (value as? Bool) != true { self.renderingFailed(); return }
                }
                self.renderLatest()
            }
    }
    @objc private func copyResult() {
        guard let state = latest, state.isComplete else { return }
        let item = NSPasteboardItem()
        item.setString(state.translatedText, forType: .string)
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([item])
    }
    private func dismissFromFocusLoss() {
        guard !hiding, let id = currentID else { return }
        currentID = nil
        onDismiss(id)
    }
    func windowDidResignKey(_ notification: Notification) { dismissFromFocusLoss() }
    func windowWillClose(_ notification: Notification) { dismissFromFocusLoss() }
    func windowDidResize(_ notification: Notification) { setFrames() }
    private func setFrames() {
        guard let size = window?.contentView?.bounds.size else { return }
        let width = max(100, size.width - 48)
        header.frame = NSRect(x: 24, y: size.height - 49, width: width, height: 25)
        status.frame = NSRect(x: 24, y: size.height - 73, width: width, height: 18)
        source.frame = NSRect(x: 24, y: size.height - 113, width: width, height: 32)
        web.frame = NSRect(x: 20, y: 43, width: max(100, size.width - 40), height: max(100, size.height - 170))
        fallback.frame = web.frame.insetBy(dx: 16, dy: 16)
        copyButton.frame = NSRect(x: size.width - 145, y: 10, width: 125, height: 28)
        footer.frame = NSRect(x: 24, y: 15, width: max(100, width - 135), height: 16)
        footer.lineBreakMode = .byTruncatingTail
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let expected = expectedNavigation, navigation === expected else { return }
        pageTimeout?.cancel(); ready = true; renderingUnavailable = false
        fallback.isHidden = true; web.isHidden = false; renderedVersion = -1
        status.stringValue = latest?.isComplete == true ? "Done — select text in the result to copy it" : "Translating… close this window to cancel"
        RuntimeDiagnostics.record("reading_page_ready")
        renderLatest()
    }
    private func renderingFailed() {
        guard latest != nil else { return }
        RuntimeDiagnostics.record("reading_webview_unavailable")
        ready = true; renderingUnavailable = true; web.isHidden = true; fallback.isHidden = false
        status.stringValue = "Formatted view unavailable — text preview; Copy Text copies the full result"
        renderLatest()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let expected = expectedNavigation, navigation === expected else { return }
        renderingFailed()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let expected = expectedNavigation, navigation === expected else { return }
        if (error as? URLError)?.code != .cancelled { renderingFailed() }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { renderingFailed() }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // No remote navigation, file access, custom schemes or popup flow.
        let url = navigationAction.request.url
        decisionHandler(url?.absoluteString == "about:blank" && navigationAction.navigationType == .other && navigationAction.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }
}
