import AppKit
import TranslatorMac
import TranslatorCore

/// Lightweight vector decoration only: no visual-effect/blur views, layout
/// constraints, timers or animations. Text stays fully opaque over the tint.
@MainActor final class PreviewSurfaceView: NSView {
    var style = PreviewAppearance(reduceTransparency: false, increaseContrast: false) { didSet { needsDisplay = true } }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(bounds)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: style.cornerRadius, yRadius: style.cornerRadius)
        let palette = style.theme.palette
        NSColor(themeHex: palette.background, alpha: style.backgroundOpacity).setFill()
        shape.fill()
        if !style.increaseContrast {
            NSGradient(starting: NSColor(themeHex: palette.accentStart, alpha: 0.16),
                       ending: .clear)?.draw(in: shape, angle: -65)
        }
        NSColor.white.withAlphaComponent(style.borderOpacity).setStroke()
        shape.lineWidth = 1; shape.stroke()
    }
}

@MainActor final class PreviewCardView: NSView {
    let highlighted: Bool
    var style = PreviewAppearance(reduceTransparency: false, increaseContrast: false) { didSet { needsDisplay = true } }
    init(highlighted: Bool) { self.highlighted = highlighted; super.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 15, yRadius: 15)
        let palette = style.theme.palette
        let fill = highlighted ? palette.raised : palette.surface
        NSColor(themeHex: fill, alpha: style.usesTransparency ? 0.72 : 1).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(style.increaseContrast ? 0.30 : (highlighted ? 0.13 : 0.07)).setStroke()
        shape.lineWidth = 1; shape.stroke()
        if highlighted {
            let accent = NSBezierPath(roundedRect: NSRect(x: 0, y: 18, width: 2.5, height: max(0, bounds.height - 36)), xRadius: 1.25, yRadius: 1.25)
            NSColor(themeHex: palette.accent, alpha: style.increaseContrast ? 1 : 0.75).setFill()
            accent.fill()
        }
    }
}

@MainActor final class PreviewIconView: NSView {
    var theme = ApplicationTheme.graphite { didSet { needsDisplay = true } }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        NSGradient(starting: NSColor(themeHex: theme.palette.accentStart),
                   ending: NSColor(themeHex: theme.palette.accentEnd))?.draw(in: shape, angle: -45)
        NSColor.white.withAlphaComponent(0.19).setStroke()
        shape.lineWidth = 1
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11.5, yRadius: 11.5).stroke()
    }
}

@MainActor final class PreviewStatusBadge: NSView {
    private let label = NSTextField(labelWithString: "GENERATING")
    var theme = ApplicationTheme.graphite { didSet { label.textColor = NSColor(themeHex: theme.palette.text); needsDisplay = true } }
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
        label.textColor = NSColor.white.withAlphaComponent(0.82)
        label.isSelectable = false
        addSubview(label)
    }
    required init?(coder: NSCoder) { nil }
    func setLabelFrame() { label.frame = NSRect(x: 27, y: (bounds.height - 14) / 2, width: max(30, bounds.width - 34), height: 14) }
    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.white.withAlphaComponent(0.055).setFill(); shape.fill()
        NSColor.white.withAlphaComponent(0.10).setStroke(); shape.lineWidth = 1; shape.stroke()
        NSColor(themeHex: isLive ? theme.palette.accent : theme.palette.secondary).setFill()
        NSBezierPath(ovalIn: NSRect(x: 12, y: (bounds.height - 6) / 2, width: 6, height: 6)).fill()
    }
}
