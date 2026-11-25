import AppKit
import TranslatorMac
import TranslatorCore

private final class TranslationPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Decorative vector views and manual frames only. No TextKit scrolling,
/// Auto Layout, visual-effect blur, animations or forced synchronous layout.
@MainActor final class TranslationPreviewWindowController: NSWindowController {
    private let surface = PreviewSurfaceView()
    private let sourceCard = PreviewCardView(highlighted: false)
    private let resultCard = PreviewCardView(highlighted: true)
    private let iconBackground = PreviewIconView()
    private let badge = PreviewStatusBadge(frame: .zero)
    private let icon = NSImageView(), sourceGlyph = NSImageView(), resultGlyph = NSImageView()
    private let source = NSTextField(wrappingLabelWithString: "")
    private let result = NSTextField(wrappingLabelWithString: "")
    private let title = NSTextField(labelWithString: "Selection Translator")
    private let subtitle = NSTextField(labelWithString: "Formatting preserved")
    private let sourceTitle = NSTextField(labelWithString: "ORIGINAL")
    private let resultTitle = NSTextField(labelWithString: "TRANSLATION")
    private let footer = NSTextField(labelWithString: "Partial preview  ·  the full result will be pasted automatically")
    private var lastLogTime = -Double.greatestFiniteMagnitude
    private var appliedStyle: PreviewAppearance?
    private var theme = ApplicationTheme.graphite
    private var appearanceObserver: NSObjectProtocol?

    init() {
        RuntimeDiagnostics.record("preview_panel_init_begin")
        let panel = TranslationPreviewPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 500),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true; panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false; panel.isExcludedFromWindowsMenu = true
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.ignoresMouseEvents = true; panel.animationBehavior = .none
        super.init(window: panel)
        RuntimeDiagnostics.record("preview_panel_allocated")
        surface.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        panel.contentView = surface
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = NSColor.white.withAlphaComponent(0.96)
        subtitle.font = .systemFont(ofSize: 11.5, weight: .medium)
        for label in [title, subtitle, footer] { label.maximumNumberOfLines = 1; label.lineBreakMode = .byTruncatingTail }
        for caption in [sourceTitle, resultTitle] { caption.font = .systemFont(ofSize: 10.5, weight: .semibold) }
        for label in [source, result] {
            label.isEditable = false; label.isSelectable = false; label.drawsBackground = false
            label.cell?.wraps = true; label.cell?.truncatesLastVisibleLine = true
            label.lineBreakMode = .byWordWrapping
        }
        source.font = .systemFont(ofSize: 13); source.maximumNumberOfLines = 8
        result.font = .systemFont(ofSize: 14); result.maximumNumberOfLines = 12
        footer.font = .systemFont(ofSize: 10.5, weight: .medium)
        setImage(icon, symbol: "character.bubble.fill", tint: .white)
        setImage(sourceGlyph, symbol: "doc.plaintext", tint: NSColor.white.withAlphaComponent(0.65))
        setImage(resultGlyph, symbol: "sparkles", tint: NSColor(calibratedRed: 0.70, green: 0.76, blue: 1, alpha: 1))
        iconBackground.addSubview(icon)
        for view in [sourceTitle, sourceGlyph, source] as [NSView] { sourceCard.addSubview(view) }
        for view in [resultTitle, resultGlyph, result] as [NSView] { resultCard.addSubview(view) }
        for view in [iconBackground, title, subtitle, badge, sourceCard, resultCard, footer] as [NSView] { surface.addSubview(view) }
        applyAppearance()
        setFrames(size: surface.bounds.size)
        RuntimeDiagnostics.record("preview_panel_ready")
    }
    required init?(coder: NSCoder) { nil }

    func update(_ state: TranslationPreviewState) {
        guard let window = window else { return }
        theme = state.theme
        applyAppearance()
        let now = ProcessInfo.processInfo.systemUptime
        let log = !window.isVisible || now - lastLogTime >= 1
        if log { RuntimeDiagnostics.record("preview_labels_begin", ["source_bytes": "\(state.sourceText.utf8.count)", "result_bytes": "\(state.translatedText.utf8.count)"]) }
        let start = String(state.sourceText.prefix(1500))
        source.stringValue = start + (start.utf8.count < state.sourceText.utf8.count ? "…" : "")
        let end = String(state.translatedText.suffix(2400))
        result.stringValue = state.translatedText.isEmpty ? "Waiting for the first translation fragments…"
            : (end.utf8.count < state.translatedText.utf8.count ? "…\n" : "") + end
        badge.isLive = !state.translatedText.isEmpty
        result.textColor = NSColor(themeHex: state.translatedText.isEmpty && appliedStyle?.increaseContrast != true ? theme.palette.secondary : theme.palette.text)
        if log { RuntimeDiagnostics.record("preview_labels_done"); lastLogTime = now }
        if !window.isVisible {
            applyAppearance()
            observeAppearance()
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let frame = screen?.visibleFrame {
                let size = PreviewLayout.preferredSize(available: frame.size)
                window.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2,
                                       width: size.width, height: size.height), display: false)
                setFrames(size: size)
            }
            RuntimeDiagnostics.record("preview_order_front_begin")
            window.orderFrontRegardless()
            RuntimeDiagnostics.record("preview_order_front_done", ["visible": "\(window.isVisible)"])
        }
    }
    func hide() {
        if window?.isVisible == true { RuntimeDiagnostics.record("preview_hide_begin") }
        window?.orderOut(nil)
        if let observer = appearanceObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        appearanceObserver = nil
        source.stringValue = ""; result.stringValue = ""; badge.isLive = false
        RuntimeDiagnostics.record("preview_hidden")
    }
    private func observeAppearance() {
        guard appearanceObserver == nil else { return }
        appearanceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.applyAppearance() } }
    }
    private func applyAppearance() {
        let workspace = NSWorkspace.shared
        let style = PreviewAppearance(reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
                                      increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast, theme: theme)
        guard style != appliedStyle else { return }
        appliedStyle = style
        surface.style = style; sourceCard.style = style; resultCard.style = style
        let palette = theme.palette
        let secondary = NSColor(themeHex: style.increaseContrast ? palette.text : palette.secondary)
        iconBackground.theme = theme; badge.theme = theme
        title.textColor = NSColor(themeHex: palette.text)
        source.textColor = NSColor(themeHex: palette.text, alpha: style.sourceTextOpacity)
        result.textColor = NSColor(themeHex: style.increaseContrast || badge.isLive ? palette.text : palette.secondary)
        sourceGlyph.contentTintColor = secondary; sourceTitle.textColor = secondary
        subtitle.textColor = secondary; footer.textColor = secondary
        resultTitle.textColor = NSColor(themeHex: style.increaseContrast ? palette.text : palette.accent)
        resultGlyph.contentTintColor = resultTitle.textColor
        RuntimeDiagnostics.record("preview_appearance", ["transparency": "\(style.usesTransparency)", "high_contrast": "\(style.increaseContrast)"])
    }
    private func setImage(_ image: NSImageView, symbol: String, tint: NSColor) {
        image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        image.contentTintColor = tint; image.imageScaling = .scaleProportionallyDown
    }
    private func setFrames(size: NSSize) {
        let layout = PreviewLayout(size: size)
        iconBackground.frame = layout.icon
        icon.frame = NSRect(x: 10, y: 10, width: 20, height: 20)
        title.frame = layout.title; subtitle.frame = layout.subtitle
        badge.frame = layout.badge; badge.setLabelFrame()
        sourceCard.frame = layout.sourceCard; resultCard.frame = layout.resultCard
        sourceTitle.frame = PreviewLayout.caption(in: sourceCard.bounds)
        resultTitle.frame = PreviewLayout.caption(in: resultCard.bounds)
        sourceGlyph.frame = PreviewLayout.glyph(in: sourceCard.bounds)
        resultGlyph.frame = PreviewLayout.glyph(in: resultCard.bounds)
        source.frame = PreviewLayout.text(in: sourceCard.bounds)
        result.frame = PreviewLayout.text(in: resultCard.bounds)
        footer.frame = layout.footer
    }
}
