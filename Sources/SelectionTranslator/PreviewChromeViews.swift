import AppKit
import TranslatorMac
import TranslatorCore

/// Shared by the live panel and the Appearance sample. Opaque fills keep each
/// palette color independent of the window beneath it.
@MainActor enum PreviewChrome {
    static func drawSurface(in rect: NSRect, style: PreviewAppearance) {
        drawShape(in: rect, radius: style.cornerRadius, fill: style.palette.background, style: style)
    }

    static func drawCard(in rect: NSRect, highlighted: Bool, style: PreviewAppearance) {
        drawShape(in: rect, radius: 15, fill: style.cardFill(highlighted: highlighted), style: style)
        if highlighted, rect.height > 36 {
            let bar = NSRect(x: rect.minX + 1, y: rect.minY + 18, width: 2.5, height: rect.height - 36)
            let accent = NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25)
            NSColor(themeHex: style.palette.accent).setFill()
            accent.fill()
        }
    }

    static func drawShape(in rect: NSRect, radius: CGFloat, fill: String, style: PreviewAppearance) {
        let inset = style.outlineWidth / 2
        let shape = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
        NSColor(themeHex: fill).setFill(); shape.fill()
        NSColor(themeHex: style.outline).setStroke(); shape.lineWidth = style.outlineWidth; shape.stroke()
    }
}

/// Lightweight vector decoration only: no visual-effect/blur views, layout
/// constraints, timers or animations.
@MainActor final class PreviewSurfaceView: NSView {
    var style = PreviewAppearance(increaseContrast: false) { didSet { needsDisplay = true } }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        PreviewChrome.drawSurface(in: bounds, style: style)
    }
}

@MainActor final class PreviewCardView: NSView {
    let highlighted: Bool
    var style = PreviewAppearance(increaseContrast: false) { didSet { needsDisplay = true } }
    init(highlighted: Bool) { self.highlighted = highlighted; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        PreviewChrome.drawCard(in: bounds, highlighted: highlighted, style: style)
    }
}

@MainActor final class PreviewIconView: NSView {
    var style = PreviewAppearance(increaseContrast: false) { didSet { needsDisplay = true } }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        PreviewChrome.drawShape(in: bounds, radius: 12, fill: style.palette.accent, style: style)
    }
}

@MainActor final class PreviewStatusBadge: NSView {
    private let label = NSTextField(labelWithString: "GENERATING")
    var style = PreviewAppearance(increaseContrast: false) {
        didSet { label.textColor = NSColor(themeHex: style.palette.text); needsDisplay = true }
    }
    var isLive = false {
        didSet {
            guard isLive != oldValue else { return }
            label.stringValue = isLive ? "LIVE" : "GENERATING"
            needsDisplay = true
        }
    }
    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .monospacedSystemFont(ofSize: 10, weight: .semibold)
        label.textColor = NSColor(themeHex: style.palette.text)
        label.isSelectable = false
        addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
    func setLabelFrame() { label.frame = NSRect(x: 27, y: (bounds.height - 14) / 2, width: max(30, bounds.width - 34), height: 14) }
    override func draw(_ dirtyRect: NSRect) {
        PreviewChrome.drawShape(in: bounds, radius: bounds.height / 2, fill: style.palette.surface, style: style)
        NSColor(themeHex: isLive ? style.palette.accent : style.secondaryText).setFill()
        NSBezierPath(ovalIn: NSRect(x: 12, y: (bounds.height - 6) / 2, width: 6, height: 6)).fill()
    }
}
