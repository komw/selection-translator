import AppKit
import ApplicationServices
import Carbon
import TranslatorCore

public struct ClipboardSnapshot {
    public let generation: Int
    public let items: [[String: Data]]
    public init(generation: Int, items: [[String: Data]]) { self.generation = generation; self.items = items }
}
public struct ClipboardWriteResult {
    public let generation: Int
    public let success: Bool
    public init(generation: Int, success: Bool) { self.generation = generation; self.success = success }
}
@MainActor public protocol ClipboardAccess: AnyObject {
    var generation: Int { get }
    func snapshot() throws -> ClipboardSnapshot
    func replace(with items: [[String: Data]]) -> ClipboardWriteResult
}
@MainActor public final class SystemClipboard: ClipboardAccess {
    private let pasteboard: NSPasteboard
    public init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }
    public var generation: Int { pasteboard.changeCount }
    public func snapshot() throws -> ClipboardSnapshot {
        let before = generation
        let items = try (pasteboard.pasteboardItems ?? []).map { item -> [String: Data] in
            var result: [String: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else {
                    throw TranslatorError.message("Unable to preserve all formats in the current clipboard. Copy plain text and try again.")
                }
                result[type.rawValue] = data
            }
            return result
        }
        guard generation == before else { throw TranslatorError.message("The clipboard changed while being read.") }
        return ClipboardSnapshot(generation: before, items: items)
    }
    public func replace(with items: [[String: Data]]) -> ClipboardWriteResult {
        let clearCount = pasteboard.clearContents()
        if items.isEmpty { return .init(generation: clearCount, success: true) }
        let objects = items.map { data -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, value) in data { item.setData(value, forType: .init(type)) }
            return item
        }
        let success = pasteboard.writeObjects(objects)
        return .init(generation: success ? generation : clearCount, success: success)
    }
}

public struct ApplicationTarget: Equatable {
    public let pid: Int32
    public let name: String
    public init(pid: Int32, name: String) { self.pid = pid; self.name = name }
}
@MainActor public protocol SelectionKeyboard: AnyObject {
    var hasAccessibility: Bool { get }
    var frontmost: ApplicationTarget? { get }
    func copy(to target: ApplicationTarget) throws
    func paste(to target: ApplicationTarget) throws
    func selectionCheck(for target: ApplicationTarget) -> () -> Bool
}
@MainActor public final class SystemSelectionKeyboard: SelectionKeyboard {
    public init() {}
    public var hasAccessibility: Bool { AXIsProcessTrusted() }
    public var frontmost: ApplicationTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return .init(pid: app.processIdentifier, name: app.localizedName ?? "Application")
    }
    public func copy(to target: ApplicationTarget) throws { try key(CGKeyCode(kVK_ANSI_C), target: target) }
    public func paste(to target: ApplicationTarget) throws { try key(CGKeyCode(kVK_ANSI_V), target: target) }
    private func key(_ code: CGKeyCode, target: ApplicationTarget) throws {
        guard let source = CGEventSource(stateID: .combinedSessionState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else {
            throw TranslatorError.message("Unable to create a keyboard event.")
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        down.postToPid(target.pid); up.postToPid(target.pid)
    }
    public func selectionCheck(for target: ApplicationTarget) -> () -> Bool {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        func attribute(_ element: AXUIElement, _ name: CFString) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name, &value) == .success ? value : nil
        }
        guard let focused = attribute(app, kAXFocusedUIElementAttribute as CFString),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return { true } }
        let element = unsafeBitCast(focused, to: AXUIElement.self)
        let selected = attribute(element, kAXSelectedTextAttribute as CFString)
        let range = attribute(element, kAXSelectedTextRangeAttribute as CFString)
        return {
            guard let current = attribute(app, kAXFocusedUIElementAttribute as CFString), CFEqual(current, focused) else { return false }
            if let selected = selected {
                guard let now = attribute(element, kAXSelectedTextAttribute as CFString), CFEqual(selected, now) else { return false }
            }
            if let range = range {
                guard let now = attribute(element, kAXSelectedTextRangeAttribute as CFString), CFEqual(range, now) else { return false }
            }
            return true
        }
    }
    public static func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
    }
}
