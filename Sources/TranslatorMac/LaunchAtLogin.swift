import Foundation
import ServiceManagement
import TranslatorCore

/// Effective system state of the app's macOS login item.
public enum LoginItemState: Equatable {
    case enabled, disabled
}

/// Registers or unregisters the app as a macOS login item. Isolated behind a
/// protocol so tests can substitute a fake without touching Launch Services.
@MainActor public protocol LoginItemBackend: AnyObject {
    var state: LoginItemState { get }
    func setEnabled(_ enabled: Bool) throws
}

/// Production backend backed by SMAppService (macOS 13+). The login item is
/// bound to the app bundle's code signature: after replacing an ad-hoc-signed
/// .app file the item may stop launching the app and needs re-enabling.
@MainActor public final class AppLoginItemBackend: LoginItemBackend {
    public init() {}
    private var service: SMAppService? { SMAppService.mainApp }
    public var state: LoginItemState {
        guard let service else { return .disabled }
        return service.status == .enabled ? .enabled : .disabled
    }
    public func setEnabled(_ enabled: Bool) throws {
        guard let service else {
            throw TranslatorError.message("This app build is not a complete macOS bundle, so it cannot register a login item.")
        }
        switch (enabled, state) {
        case (true, .disabled): try service.register()
        case (false, .enabled): try service.unregister()
        default: return
        }
    }
}
