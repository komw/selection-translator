import AppKit
import Combine
import TranslatorCore

public struct TranslationPreviewState: Equatable {
    public let sourceText: String
    public let translatedText: String
    public let theme: ApplicationTheme
    public init(sourceText: String, translatedText: String = "", theme: ApplicationTheme = .graphite) {
        self.sourceText = sourceText; self.translatedText = translatedText; self.theme = theme
    }
}

public struct ReadingTranslationState: Equatable, Identifiable {
    public let id: String
    public let sourceText: String
    public let translatedText: String
    public let html: String?
    public let targetLanguage: String
    public let isComplete: Bool
    public let theme: ApplicationTheme
    public init(id: String, sourceText: String, translatedText: String = "", html: String? = nil,
                targetLanguage: String, isComplete: Bool = false, theme: ApplicationTheme = .graphite) {
        self.id = id; self.sourceText = sourceText; self.translatedText = translatedText
        self.html = html; self.targetLanguage = targetLanguage; self.isComplete = isComplete; self.theme = theme
    }
}

@MainActor public final class TranslationController: ObservableObject {
    @Published public private(set) var isBusy = false
    @Published public private(set) var canCancel = false
    @Published public private(set) var status = "Ready — select text and use a shortcut"
    @Published public private(set) var hasError = false
    @Published public private(set) var preview: TranslationPreviewState?
    @Published public private(set) var failure: TranslationFailure?
    @Published public private(set) var readingResult: ReadingTranslationState?
    private let configuration: () -> TranslatorConfiguration
    private let apiKey: () -> String
    private let clipboard: ClipboardAccess
    private let keyboard: SelectionKeyboard
    private let api: TranslationServing
    private let local: TranslationServing
    private let pause: (UInt64) async throws -> Void
    private let diagnostic: ([String: Any]) -> Void
    private let lifecycle: (String, [String: String]) -> Void
    private let requestTimeoutNanoseconds: UInt64
    private var task: Task<Void, Never>?
    private var active: Run?

    private final class Run {
        let id = UUID().uuidString
        let action: TranslationAction
        var provider = TranslationProvider.api
        init(action: TranslationAction) { self.action = action }
        let started = ProcessInfo.processInfo.systemUptime
        var original: ClipboardSnapshot?
        var owned: Int?
        var work: Task<Void, Never>?
        var watchdog: Task<Void, Never>?
        var lastProgress = -Double.greatestFiniteMagnitude
    }
    public init(configuration: @escaping () -> TranslatorConfiguration, apiKey: @escaping () -> String,
                clipboard: ClipboardAccess, keyboard: SelectionKeyboard, api: TranslationServing = TranslationAPI(),
                local: TranslationServing = LocalMLXService(),
                pause: @escaping (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
                diagnostic: @escaping ([String: Any]) -> Void = { _ in },
                lifecycle: @escaping (String, [String: String]) -> Void = { _, _ in },
                requestTimeoutNanoseconds: UInt64 = 90_000_000_000) {
        self.configuration = configuration; self.apiKey = apiKey; self.clipboard = clipboard
        self.keyboard = keyboard; self.api = api; self.local = local; self.pause = pause; self.diagnostic = diagnostic
        self.lifecycle = lifecycle; self.requestTimeoutNanoseconds = requestTimeoutNanoseconds
    }
    private func begin(_ action: TranslationAction) -> Run? {
        guard !isBusy else { return nil }
        let run = Run(action: action); active = run
        isBusy = true; hasError = false; canCancel = false; preview = nil; failure = nil; readingResult = nil
        report(run, "translation_begin", ["action": action.rawValue])
        return run
    }
    @discardableResult public func start(action: TranslationAction = .replaceSelection) -> Task<Void, Never>? {
        guard let run = begin(action) else { return nil }
        let work = Task { await perform(run) }
        run.work = work; task = work
        return work
    }
    public func run(action: TranslationAction = .replaceSelection) async {
        guard let run = begin(action) else { return }
        await perform(run)
    }
    public func cancel() {
        guard canCancel, let run = active else { return }
        abort(run, message: "Translation cancelled.", error: false, event: "translation_cancelled")
    }
    public func waitForCompletion() async { await task?.value }
    public func dismissReadingResult(id: String? = nil) {
        guard let result = readingResult, id == nil || result.id == id else { return }
        if let run = active, run.action == .readingWindow, run.id == result.id {
            abort(run, message: "Reading translation closed.", error: false, event: "reading_dismissed")
        } else { readingResult = nil }
    }

    private func report(_ run: Run, _ event: String, _ fields: [String: String] = [:]) {
        var fields = fields
        fields["job"] = run.id
        fields["elapsed_ms"] = "\(Int((ProcessInfo.processInfo.systemUptime - run.started) * 1000))"
        lifecycle(event, fields)
    }
    private func check(_ run: Run) throws {
        guard active === run else { throw CancellationError() }
        try Task.checkCancellation()
    }
    @discardableResult private func restore(_ run: Run) -> Bool {
        guard let original = run.original, let owned = run.owned else { return true }
        run.owned = nil; run.original = nil
        guard clipboard.generation == owned else {
            report(run, "clipboard_restore_skipped", ["reason": "new_owner"]); return true
        }
        report(run, "clipboard_restore_begin")
        let restored = clipboard.replace(with: original.items)
        report(run, "clipboard_restore_done", ["success": "\(restored.success)"])
        return restored.success
    }
    private func abort(_ run: Run, message: String, error: Bool, event: String) {
        guard active === run else { return }
        report(run, event)
        run.work?.cancel(); run.watchdog?.cancel()
        preview = nil
        if readingResult?.id == run.id { readingResult = nil }
        let restored = restore(run)
        // UI cancellation is immediate, even if a transport ignores Task.cancel.
        // All later callbacks/results are gated by this generation identity.
        active = nil; task = nil; isBusy = false; canCancel = false
        hasError = error || !restored
        status = restored ? message : message + " Unable to restore the clipboard."
        if error {
            let timeout = run.provider == .localMLX ? LocalModelError.timeout.presentation
                : TranslationAPIError.unavailable(URLError.timedOut.rawValue).presentation
            failure = timeout
            report(run, timeout.action.diagnosticPrefix + "_ready", ["error_id": timeout.code])
        }
    }
    private func perform(_ run: Run) async {
        var pendingFailure: TranslationFailure?
        defer {
            run.watchdog?.cancel()
            if active === run {
                preview = nil
                if readingResult?.id == run.id && readingResult?.isComplete != true { readingResult = nil }
                if !restore(run) { status = "Unable to restore the clipboard."; hasError = true }
                active = nil; isBusy = false; canCancel = false; task = nil
                if let pendingFailure = pendingFailure {
                    failure = pendingFailure
                    report(run, pendingFailure.action.diagnosticPrefix + "_ready", ["error_id": pendingFailure.code])
                }
            }
            report(run, "translation_worker_finished")
        }
        do {
            let config = try configuration().forAction(run.action)
            run.provider = config.provider
            let usesAPI = config.provider == .api
            let transport = usesAPI ? api : local
            let secret = usesAPI ? apiKey() : ""
            let transportEvent = usesAPI ? "api" : "local"
            try config.validate()
            report(run, "configuration_valid", ["preview": "\(config.showTranslationPreview)", "stream": "\(config.streamResponses)"])
            guard keyboard.hasAccessibility else {
                report(run, "accessibility_denied")
                pendingFailure = .init(title: "Accessibility Permission Required",
                    message: "The shortcut reached the app, but macOS does not allow it to copy the selection and paste the result. Grant Accessibility access to the current app file. After replacing an ad-hoc signed version, you may need to remove the old permission entry and add the app again.",
                    code: "accessibility_denied", action: .accessibilitySettings)
                throw TranslatorError.message("Grant the app Accessibility access in System Settings.")
            }
            let activeShortcut = run.action == .readingWindow ? config.reading.shortcut : config.shortcut
            guard let target = keyboard.frontmost else { throw TranslatorError.message("Return to the app with the selected text, then press \(activeShortcut.displayName).") }
            status = "Reading selection…"
            report(run, "clipboard_snapshot_begin")
            let saved = try clipboard.snapshot(); run.original = saved
            report(run, "clipboard_snapshot_done", ["items": "\(saved.items.count)"])
            report(run, "selection_guard_begin")
            let selectionStillValid = keyboard.selectionCheck(for: target)
            report(run, "selection_guard_done")
            try keyboard.copy(to: target)
            report(run, "copy_sent")
            for _ in 0..<20 {
                if clipboard.generation != saved.generation { break }
                try await pause(50_000_000)
                try check(run)
            }
            guard clipboard.generation != saved.generation else {
                throw TranslatorError.message("The selection could not be copied. Select text in your editor and try again.")
            }
            run.owned = clipboard.generation
            let selection = try clipboard.snapshot()
            report(run, "selection_received", ["formats": (selection.items.first ?? [:]).keys.sorted().joined(separator: ",")])
            var document = try Document(selection: selection, translateCodeText: config.translateCodeText)
            // Small local models cannot reliably produce the structured
            // "segments" protocol, so formatted documents are translated as
            // plain text in local mode (structure-preserving paste stays with
            // the API engine). The API path keeps the JSON segments flow.
            if !usesAPI, document.formatted { document = .plain(try document.sourceText()) }
            report(run, "document_prepared", ["formatted": "\(document.formatted)", "segments": "\(document.segments.count)", "provider": usesAPI ? "api" : "local"])
            if usesAPI && config.debugInput { diagnostic(document.diagnostics(selection: selection, app: target.name)) }
            let input = try document.input()
            guard !input.isEmpty else { throw TranslatorError.message("The selection contains no text to translate.") }
            try check(run)
            guard keyboard.frontmost?.pid == target.pid, selectionStillValid(), clipboard.generation == run.owned else {
                throw TranslatorError.message("The selection or clipboard changed while copying. The request was not sent.")
            }
            canCancel = true
            status = usesAPI ? "Translating with \(config.model)…" : "Translating locally with \(config.localModelID)…"
            if run.action == .readingWindow {
                // Read-only action never needs a translated clipboard. Restore it
                // before the result window takes focus and allow normal copying.
                guard restore(run) else { throw TranslatorError.message("Unable to restore the clipboard before displaying the reading window.") }
                readingResult = .init(id: run.id, sourceText: try document.sourceText(), targetLanguage: config.targetLanguage, theme: config.theme)
                report(run, "reading_window_published")
            } else if config.showTranslationPreview {
                report(run, "preview_source_begin")
                preview = .init(sourceText: try document.sourceText(), theme: config.theme)
                report(run, "preview_published")
            }
            run.watchdog = Task { [weak self, weak run] in
                guard let self = self, let run = run else { return }
                do { try await Task.sleep(nanoseconds: self.requestTimeoutNanoseconds) } catch { return }
                guard !Task.isCancelled else { return }
                self.abort(run, message: "Translation timed out. Please try again.", error: true, event: "translation_timeout")
            }
            report(run, transportEvent + "_begin", ["input_bytes": "\(input.utf8.count)"])
            let response = try await transport.translate(input: input, formatted: document.formatted, configuration: config, apiKey: secret,
                onUpdate: { [weak self, weak run] content in
                    guard let self = self, let run = run, self.active === run else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - run.lastProgress >= 1 {
                        self.report(run, transportEvent + "_progress", ["result_bytes": "\(content.utf8.count)"])
                        run.lastProgress = now
                    }
                    let text = (try? document.preview(content)) ?? ""
                    if run.action == .readingWindow, let current = self.readingResult, current.id == run.id {
                        self.readingResult = .init(id: run.id, sourceText: current.sourceText, translatedText: text, targetLanguage: config.targetLanguage, theme: current.theme)
                    } else if let current = self.preview, text != current.translatedText {
                        self.preview = .init(sourceText: current.sourceText, translatedText: text, theme: current.theme)
                    }
                })
            try check(run)
            run.watchdog?.cancel()
            report(run, transportEvent + "_done", ["result_bytes": "\(response.utf8.count)"])
            if usesAPI && config.debugInput { diagnostic(["model_response": response]) }
            let output: [String: Data]
            do { output = try document.render(response) }
            catch where !usesAPI { throw LocalModelError.invalidOutput }
            if !document.formatted, output["public.utf8-plain-text"] != Data(response.utf8) {
                report(run, "plain_prefix_normalized")
            }
            preview = nil
            report(run, "result_validated")
            if run.action == .readingWindow {
                guard let current = readingResult, current.id == run.id else { throw CancellationError() }
                readingResult = .init(id: run.id, sourceText: current.sourceText,
                    translatedText: output["public.utf8-plain-text"].flatMap { String(data: $0, encoding: .utf8) } ?? "",
                    html: output["public.html"].flatMap { String(data: $0, encoding: .utf8) },
                    targetLanguage: config.targetLanguage, isComplete: true, theme: config.theme)
                status = "Done — translation available in the reading window"
                report(run, "reading_completed")
                return
            }
            guard keyboard.frontmost?.pid == target.pid, selectionStillValid() else {
                throw TranslatorError.message("The active app or selection changed. The translation was not pasted.")
            }
            guard clipboard.generation == run.owned else { throw TranslatorError.message("The clipboard changed during translation. Its new contents were not overwritten.") }
            try check(run)
            canCancel = false
            let published = clipboard.replace(with: [output]); run.owned = published.generation
            guard published.success else { throw TranslatorError.message("Unable to write the translation to the clipboard.") }
            report(run, "clipboard_output_published")
            try keyboard.paste(to: target)
            report(run, "paste_sent")
            status = "Pasting translation…"
            try await pause(800_000_000)
            try check(run)
            status = "Translated"
            report(run, "translation_succeeded")
        } catch {
            guard active === run else { report(run, "late_result_ignored"); return }
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                status = "Translation cancelled."
                report(run, "translation_cancelled")
            } else {
                status = error.localizedDescription; hasError = true
                if let apiError = error as? TranslationAPIError {
                    pendingFailure = apiError.presentation
                    report(run, "api_error", apiError.logFields)
                } else if let localError = error as? LocalModelError {
                    pendingFailure = localError.presentation
                } else if pendingFailure == nil, run.action == .readingWindow, let error = error as? TranslatorError {
                    pendingFailure = .init(title: "Unable to Prepare Reading Translation", message: error.localizedDescription,
                        code: "reading_failed", action: .readingSettings)
                }
                let failure = error as NSError
                report(run, "translation_failed", ["domain": failure.domain, "code": "\(failure.code)"])
            }
        }
    }
}

private enum Document {
    case plain(String), slack(SlackDocument), html(HTMLDocument)
    init(selection: ClipboardSnapshot, translateCodeText: Bool) throws {
        let data = selection.items.first ?? [:]
        if let custom = data[ChromiumClipboard.type], let slack = try SlackDocument(customData: custom, translateCodeText: translateCodeText) {
            self = .slack(slack); return
        }
        if let raw = data[NSPasteboard.PasteboardType.html.rawValue],
           let html = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .utf16) {
            self = .html(try HTMLDocument(html: html, translateCodeText: translateCodeText)); return
        }
        if let rtf = data[NSPasteboard.PasteboardType.rtf.rawValue] {
            let styled = try NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
            let raw = try styled.data(from: NSRange(location: 0, length: styled.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.html])
            guard let html = String(data: raw, encoding: .utf8) else { throw TranslatorError.message("Unable to read RTF text.") }
            self = .html(try HTMLDocument(html: html, translateCodeText: translateCodeText)); return
        }
        guard let raw = data[NSPasteboard.PasteboardType.string.rawValue], let text = String(data: raw, encoding: .utf8),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TranslatorError.message("No text selected.") }
        self = .plain(text)
    }
    var formatted: Bool { if case .plain = self { return false }; return true }
    var segments: [TranslationSegment] {
        switch self { case .plain: return []; case .slack(let doc): return doc.segments; case .html(let doc): return doc.segments }
    }
    func input() throws -> String {
        if case .plain(let text) = self { return text }
        guard !segments.isEmpty else { return "" }
        return String(decoding: try JSONEncoder().encode(TranslationReply(segments: segments)), as: UTF8.self)
    }
    func sourceText() throws -> String {
        switch self {
        case .plain(let text): return text
        case .slack(let document): return document.plainText
        case .html(let document): return try document.sourceText()
        }
    }
    func preview(_ content: String) throws -> String {
        switch self {
        case .plain(let source): return PlainTextTranslation.normalized(content, source: source)
        case .slack(let document): return document.preview(PartialTranslationReply.segments(in: content))
        case .html(let document): return try document.preview(PartialTranslationReply.segments(in: content))
        }
    }
    func render(_ content: String) throws -> [String: Data] {
        switch self {
        case .plain(let source):
            let translated = PlainTextTranslation.normalized(content, source: source)
            guard !translated.isEmpty else { throw TranslatorError.message("The model returned an empty translation.") }
            return [NSPasteboard.PasteboardType.string.rawValue: Data(translated.utf8)]
        case .slack(let document):
            let output = try document.render(TranslationReply.parse(content))
            return [ChromiumClipboard.type: output.customData, "public.html": Data(output.html.utf8), "public.utf8-plain-text": Data(output.plainText.utf8)]
        case .html(let document):
            let reply = try TranslationReply.parse(content)
            return ["public.html": Data(try document.render(reply).utf8), "public.utf8-plain-text": Data(try document.renderPlainText(reply).utf8)]
        }
    }
    func diagnostics(selection: ClipboardSnapshot, app: String) -> [String: Any] {
        let first = selection.items.first ?? [:]
        var input: [String: Any] = ["app": app, "formatted": formatted,
            "clipboard_formats": first.keys.sorted().map { ["uti": $0, "bytes": first[$0]!.count] as [String: Any] },
            "segments": segments.map { ["id": $0.id, "text": $0.text] as [String: Any] }]
        if let plain = first["public.utf8-plain-text"] { input["plain_text"] = String(data: plain, encoding: .utf8) }
        if let custom = first[ChromiumClipboard.type], let entries = try? ChromiumClipboard.decode(custom),
           let raw = entries["slack/texty"]?.data(using: .utf8) { input["slack_texty"] = try? JSONSerialization.jsonObject(with: raw) }
        return input
    }
}
