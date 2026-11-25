import Foundation

@MainActor public final class ReadingResultDelivery {
    private var latest: ReadingTranslationState?
    private var scheduled = false
    private let schedule: (@escaping @MainActor () -> Void) -> Void
    private let render: (ReadingTranslationState?) -> Void
    public init(schedule: @escaping (@escaping @MainActor () -> Void) -> Void = { action in DispatchQueue.main.async { action() } },
                render: @escaping (ReadingTranslationState?) -> Void) {
        self.schedule = schedule; self.render = render
    }
    public func submit(_ state: ReadingTranslationState?) {
        latest = state
        guard !scheduled else { return }
        scheduled = true
        schedule { [weak self] in
            guard let self = self else { return }
            self.scheduled = false; self.render(self.latest)
        }
    }
}
