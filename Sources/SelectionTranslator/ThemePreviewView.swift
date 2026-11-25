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
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirtyRect: NSRect) {
        let palette = theme.palette
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 20, yRadius: 20)
        NSColor(themeHex: palette.background).setFill(); outline.fill()
        NSColor(themeHex: palette.border).setStroke(); outline.lineWidth = 1; outline.stroke()
        drawText(theme.title, in: NSRect(x: 18, y: bounds.height - 36, width: bounds.width - 36, height: 22), size: 15, color: palette.text, bold: true)
        let width = (bounds.width - 48) / 2
        for (index, caption, sample) in [(0, "ORIGINAL", "Dzień dobry.\nProszę sprawdzić tę notatkę."),
                                          (1, "TRANSLATION", "Good morning.\nPlease review this note.")] {
            let card = NSRect(x: 18 + CGFloat(index) * (width + 12), y: 18, width: width, height: bounds.height - 70)
            NSColor(themeHex: index == 0 ? palette.surface : palette.raised).setFill()
            NSBezierPath(roundedRect: card, xRadius: 13, yRadius: 13).fill()
            drawText(caption, in: NSRect(x: card.minX + 14, y: card.maxY - 30, width: card.width - 28, height: 16), size: 10, color: index == 0 ? palette.secondary : palette.accent, bold: true)
            drawText(sample, in: NSRect(x: card.minX + 14, y: card.minY + 14, width: card.width - 28, height: card.height - 52), size: 13, color: palette.text)
        }
    }
    private func drawText(_ text: String, in rect: NSRect, size: CGFloat, color: String, bold: Bool = false) {
        (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular), .foregroundColor: NSColor(themeHex: color)])
    }
}
