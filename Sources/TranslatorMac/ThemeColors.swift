import AppKit
import TranslatorCore

public extension NSColor {
    convenience init(themeHex: String, alpha: CGFloat = 1) {
        let value = UInt32(themeHex.dropFirst(), radix: 16) ?? 0x11131c
        self.init(srgbRed: CGFloat((value >> 16) & 255) / 255,
                  green: CGFloat((value >> 8) & 255) / 255,
                  blue: CGFloat(value & 255) / 255, alpha: alpha)
    }
}
