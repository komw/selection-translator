import AppKit
import TranslatorCore
import TranslatorMac

/// Small static vector sample; changing a draft never rebuilds the settings form.
@MainActor final class ThemePreviewView: NSView {
    var theme = ApplicationTheme.graphite {
        didSet { needsDisplay = true; setAccessibilityLabel("Theme preview: \(theme.title)") }
    }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true); setAccessibilityRole(.image)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { nil }
    @objc private nonisolated func displayOptionsChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let style = PreviewAppearance(increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast, theme: theme)
        PreviewChrome.drawSurface(in: bounds, style: style)
        drawText(theme.title, in: NSRect(x: 18, y: bounds.height - 36, width: bounds.width - 36, height: 22), size: 15, color: style.palette.text, bold: true)
        let width = (bounds.width - 48) / 2
        for (index, caption, sample) in [(0, "ORIGINAL", "Dzień dobry.\nProszę sprawdzić tę notatkę."),
                                          (1, "TRANSLATION", "Good morning.\nPlease review this note.")] {
            let card = NSRect(x: 18 + CGFloat(index) * (width + 12), y: 18, width: width, height: bounds.height - 70)
            let highlighted = index == 1
            PreviewChrome.drawCard(in: card, highlighted: highlighted, style: style)
            drawText(caption, in: NSRect(x: card.minX + 14, y: card.maxY - 30, width: card.width - 28, height: 16), size: 10, color: style.cardCaption(highlighted: highlighted), bold: true)
            drawText(sample, in: NSRect(x: card.minX + 14, y: card.minY + 14, width: card.width - 28, height: card.height - 52), size: 13, color: style.palette.text)
        }
    }
    private func drawText(_ text: String, in rect: NSRect, size: CGFloat, color: String, bold: Bool = false) {
        (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: NSColor(themeHex: color)])
    }
}
