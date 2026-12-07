import Foundation
import CoreGraphics
import TranslatorCore

/// Pure presentation policy/geometry, independent of window creation and text
/// layout. Kept testable so styling cannot reintroduce Auto Layout cycles.
public struct PreviewAppearance: Equatable {
    public let increaseContrast: Bool
    public let theme: ApplicationTheme
    public init(increaseContrast: Bool, theme: ApplicationTheme = .graphite) {
        self.increaseContrast = increaseContrast; self.theme = theme
    }
    public var palette: ThemePalette { theme.palette }
    public var outline: String { increaseContrast ? palette.secondary : palette.border }
    public var outlineWidth: CGFloat { increaseContrast ? 2 : 1 }
    public var secondaryText: String { increaseContrast ? palette.text : palette.secondary }
    public func cardFill(highlighted: Bool) -> String { highlighted ? palette.raised : palette.surface }
    public func cardCaption(highlighted: Bool) -> String { highlighted ? palette.accent : secondaryText }
    public var cornerRadius: CGFloat { 24 }
}

public struct PreviewLayout {
    public let icon: CGRect
    public let title: CGRect
    public let subtitle: CGRect
    public let badge: CGRect
    public let sourceCard: CGRect
    public let resultCard: CGRect
    public let footer: CGRect

    public init(size: CGSize) {
        let inset: CGFloat = 24, gap: CGFloat = 14
        let cardWidth = max(100, size.width - 2 * inset)
        icon = CGRect(x: inset, y: size.height - 67, width: 40, height: 40)
        badge = CGRect(x: size.width - inset - 112, y: size.height - 61, width: 112, height: 26)
        let labelWidth = max(40, badge.minX - 12 - 76)
        title = CGRect(x: 76, y: size.height - 49, width: labelWidth, height: 24)
        subtitle = CGRect(x: 76, y: size.height - 69, width: labelWidth, height: 17)
        let cardTop = size.height - 96
        let available = cardTop - 44 - gap
        let sourceHeight = max(82, available * 0.37)
        sourceCard = CGRect(x: inset, y: cardTop - sourceHeight, width: cardWidth, height: sourceHeight)
        resultCard = CGRect(x: inset, y: 44, width: cardWidth, height: sourceCard.minY - gap - 44)
        footer = CGRect(x: inset, y: 15, width: cardWidth, height: 16)
    }
    public static func preferredSize(available: CGSize) -> CGSize {
        CGSize(width: min(700, max(320, available.width - 64)),
               height: min(500, max(340, available.height - 64)))
    }
    public static func caption(in card: CGRect) -> CGRect {
        CGRect(x: 36, y: card.height - 31, width: max(40, card.width - 52), height: 16)
    }
    public static func glyph(in card: CGRect) -> CGRect {
        CGRect(x: 16, y: card.height - 30, width: 13, height: 13)
    }
    public static func text(in card: CGRect) -> CGRect {
        CGRect(x: 16, y: 14, width: max(40, card.width - 32), height: max(24, card.height - 52))
    }
}
