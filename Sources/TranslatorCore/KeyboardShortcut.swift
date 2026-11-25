import Foundation

public struct ShortcutModifiers: OptionSet, Codable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let control = Self(rawValue: 1 << 0)
    public static let option = Self(rawValue: 1 << 1)
    public static let shift = Self(rawValue: 1 << 2)
    public static let command = Self(rawValue: 1 << 3)
    public static let supported: Self = [.control, .option, .shift, .command]

    public var symbols: String {
        [(Self.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
            .filter { contains($0.0) }.map { $0.1 }.joined()
    }
}

public struct KeyboardShortcut: Codable, Equatable {
    public var keyCode: UInt32
    public var modifiers: ShortcutModifiers
    public var keyLabel: String
    public init(keyCode: UInt32, modifiers: ShortcutModifiers, keyLabel: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.keyLabel = keyLabel
    }
    public static let `default` = Self(keyCode: 42, modifiers: .command, keyLabel: "\\")
    public static let legacyDefault = Self(keyCode: 41, modifiers: .option, keyLabel: ";")
    public static let readingDefault = Self(keyCode: 39, modifiers: .command, keyLabel: "'")
    public static let readingLegacyDefault = Self(keyCode: 42, modifiers: [.option, .command], keyLabel: "\\")
    public var displayName: String { modifiers.symbols + keyLabel }

    /// The saved label can change with the input layout without changing the
    /// physical key combination, which must not be registered a second time.
    public func matches(_ other: Self) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }

    public func validate() throws {
        let modifierKeys: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
        guard keyCode <= 126, !modifierKeys.contains(keyCode),
              modifiers.subtracting(.supported).isEmpty else {
            throw TranslatorError.message("Invalid keyboard shortcut.")
        }
        guard !modifiers.intersection([.control, .option, .command]).isEmpty else {
            throw TranslatorError.message("The shortcut must include Control, Option, or Command. A key alone or with only Shift is not enough.")
        }
        // These keys are needed by the app itself (especially synthetic Cmd+C/V).
        if modifiers == .command && [UInt32(0), 6, 7, 8, 9, 12, 13, 47, 48, 49].contains(keyCode) {
            throw TranslatorError.message("This combination is needed for standard macOS operations. Add Option, Control, or Shift, or choose a different key.")
        }
        guard !keyLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              keyLabel.count <= 32, keyLabel.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw TranslatorError.message("Invalid shortcut key label.")
        }
    }
}
