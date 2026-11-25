import Foundation
import Combine
import TranslatorCore
import TranslatorMac

@MainActor func runFailureTests(_ suite: TestSuite) async {
    suite.test("unreachable API has a clear unavailable title and actionable safe message") {
        let error = TranslationAPIError.unavailable(URLError.cannotConnectToHost.rawValue)
        try expect(error.presentation.title == "OpenAI API is unavailable")
        try expect(error.presentation.message.contains("server") && error.presentation.message.contains("-1004"))
        try expect(error.logFields["category"] == "api_unavailable" && error.logFields["code"] == "-1004")
    }
    suite.test("API timeout, network loss and TLS failures have distinct explanations") {
        try expect(TranslationAPIError.unavailable(URLError.timedOut.rawValue).presentation.message.contains("in time"))
        try expect(TranslationAPIError.unavailable(URLError.networkConnectionLost.rawValue).presentation.message.contains("interrupted"))
        try expect(TranslationAPIError.unavailable(URLError.serverCertificateUntrusted.rawValue).presentation.message.contains("certificate"))
    }
    suite.test("HTTP authentication and limits are not mislabeled as API connectivity failure") {
        for status in [401, 403] {
            try expect(TranslationAPIError.http(status: status, streaming: false).presentation.title == "API access denied")
        }
        try expect(TranslationAPIError.http(status: 429, streaming: false).presentation.title.contains("limit"))
        try expect(TranslationAPIError.http(status: 503, streaming: false).presentation.title == "OpenAI API is unavailable")
        try expect(TranslationAPIError.http(status: 400, streaming: true).presentation.message.contains("SSE"))
    }
    await suite.asyncTest("API failure notification is published after preview closes, busy clears and clipboard restores") {
        let rig = Rig()
        var publishedSafely = false
        let observation = rig.controller.$failure.sink { failure in
            if failure != nil {
                publishedSafely = !rig.controller.isBusy && rig.controller.preview == nil && rig.clipboard.items == rig.original
            }
        }
        rig.api.handler = { throw TranslationAPIError.unavailable(-1004) }
        await rig.controller.run()
        try expect(publishedSafely && rig.controller.failure?.code == "url_-1004")
        try expect(rig.keyboard.pastes == 0 && rig.controller.hasError)
        observation.cancel()
    }
    await suite.asyncTest("API failure is visible in state even when the optional preview is disabled") {
        let rig = Rig(); rig.configuration.showTranslationPreview = false
        rig.api.handler = { throw TranslationAPIError.http(status: 503, streaming: true) }
        await rig.controller.run()
        try expect(rig.controller.failure?.code == "http_503" && rig.controller.preview == nil)
    }
    await suite.asyncTest("API error log identifies unavailability without selected text or credentials") {
        let rig = Rig(); rig.api.handler = { throw TranslationAPIError.unavailable(-1004) }
        await rig.controller.run()
        let error = rig.events.first { $0.0 == "api_error" }
        try expect(error?.1["category"] == "api_unavailable" && error?.1["code"] == "-1004")
        let values = rig.events.flatMap { $0.1.values }.joined(separator: " ")
        try expect(!values.contains("Hej") && !values.contains("fake-key"))
    }
    await suite.asyncTest("lack of Accessibility is logged separately and never presented as unavailable API") {
        let rig = Rig(); rig.keyboard.hasAccessibility = false
        await rig.controller.run()
        try expect(rig.api.calls == 0 && rig.controller.failure?.code == "accessibility_denied")
        try expect(rig.controller.failure?.action == .accessibilitySettings)
        try expect(rig.controller.failure?.title == "Accessibility Permission Required")
        try expect(rig.events.contains { $0.0 == "accessibility_denied" })
        try expect(!rig.events.contains { $0.0 == "api_error_ready" })
    }
    await suite.asyncTest("user cancellation does not show an unavailable-API popup") {
        let rig = Rig(); rig.api.handler = { throw URLError(.cancelled) }
        await rig.controller.run()
        try expect(rig.controller.failure == nil && !rig.controller.hasError)
    }
    await suite.asyncTest("a new attempt clears obsolete failure before contacting API again") {
        let rig = Rig(); rig.api.handler = { throw TranslationAPIError.unavailable(-1004) }
        await rig.controller.run()
        try expect(rig.controller.failure != nil)
        rig.api.handler = {
            try expect(rig.controller.failure == nil)
            return "Hello"
        }
        await rig.controller.run()
        try expect(rig.controller.failure == nil && rig.keyboard.pastes == 1 && !rig.controller.hasError)
    }
}
