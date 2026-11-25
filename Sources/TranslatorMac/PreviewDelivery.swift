import Foundation

/// @Published emits from willSet. Never build/layout AppKit views inside that
/// synchronous emission. Coalesce updates onto a later UI turn; a queued hide
/// supersedes stale source/chunk updates and cannot resurrect a finished HUD.
@MainActor public final class PreviewDelivery {
    public typealias UIAction = @MainActor () -> Void
    private let schedule: (@escaping UIAction) -> Void
    private let render: (TranslationPreviewState?) -> Void
    private var latest: TranslationPreviewState?
    private var scheduled = false

    public init(schedule: @escaping (@escaping UIAction) -> Void = { action in DispatchQueue.main.async { action() } },
                render: @escaping (TranslationPreviewState?) -> Void) {
        self.schedule = schedule; self.render = render
    }
    public func submit(_ state: TranslationPreviewState?) {
        latest = state
        guard !scheduled else { return }
        scheduled = true
        schedule { [weak self] in
            guard let self = self else { return }
            self.scheduled = false
            self.render(self.latest)
        }
    }
}
