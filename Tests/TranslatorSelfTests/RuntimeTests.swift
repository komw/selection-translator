import Foundation
import TranslatorCore
import TranslatorMac

@MainActor private final class Signal {
    private var sent = false
    private var waiter: CheckedContinuation<Void, Never>?
    func send() { sent = true; waiter?.resume(); waiter = nil }
    func wait() async {
        if sent { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
@MainActor private final class PendingReply {
    let began = Signal()
    private var waiter: CheckedContinuation<String, Never>?
    func value() async -> String {
        began.send()
        // Deliberately ignores Task cancellation: test immediate UI reset and
        // late-response protection against an uncooperative transport.
        return await withCheckedContinuation { waiter = $0 }
    }
    func finish(_ text: String) { waiter?.resume(returning: text); waiter = nil }
}

@MainActor func runRuntimeTests(_ suite: TestSuite) async {
    suite.test("preview delivery never renders AppKit inline from a model publication") {
        var queued: [PreviewDelivery.UIAction] = [], rendered: [TranslationPreviewState?] = []
        let delivery = PreviewDelivery(schedule: { queued.append($0) }, render: { rendered.append($0) })
        delivery.submit(.init(sourceText: "Source"))
        try expect(rendered.isEmpty && queued.count == 1)
        queued.removeFirst()()
        try expect(rendered.count == 1 && rendered[0]?.sourceText == "Source")
    }
    suite.test("preview delivery coalesces chunks and hides instead of showing a stale completed job") {
        var queued: [PreviewDelivery.UIAction] = [], creations = 0, hides = 0
        let delivery = PreviewDelivery(schedule: { queued.append($0) }) { state in
            if state != nil { creations += 1 } else { hides += 1 }
        }
        delivery.submit(.init(sourceText: "Source", translatedText: "Par"))
        delivery.submit(.init(sourceText: "Source", translatedText: "Partial"))
        delivery.submit(nil)
        try expect(queued.count == 1)
        queued.removeFirst()()
        try expect(creations == 0 && hides == 1)
    }
    suite.test("preview delivery renders only latest live chunk and schedules subsequent updates") {
        var queued: [PreviewDelivery.UIAction] = [], rendered: [TranslationPreviewState?] = []
        let delivery = PreviewDelivery(schedule: { queued.append($0) }, render: { rendered.append($0) })
        delivery.submit(.init(sourceText: "Source", translatedText: "A"))
        delivery.submit(.init(sourceText: "Source", translatedText: "AB"))
        queued.removeFirst()()
        try expect(rendered.count == 1 && rendered[0]?.translatedText == "AB")
        delivery.submit(nil); queued.removeFirst()()
        try expect(rendered.count == 2 && rendered[1] == nil)
    }
    await suite.asyncTest("cancel resets busy/preview/clipboard before an uncooperative API returns") {
        let rig = Rig(), pending = PendingReply()
        rig.api.handler = { await pending.value() }
        let work = rig.controller.start()
        await pending.began.wait()
        try expect(rig.controller.isBusy && rig.controller.preview != nil)
        rig.controller.cancel()
        try expect(!rig.controller.isBusy && !rig.controller.canCancel && rig.controller.preview == nil)
        try expect(rig.clipboard.items == rig.original && rig.keyboard.pastes == 0)
        pending.finish("Late result")
        await work?.value
        try expect(rig.keyboard.pastes == 0 && !rig.controller.hasError)
    }
    await suite.asyncTest("cancelled job's late callback cannot hide/reset/paste into a newer job") {
        let rig = Rig(), first = PendingReply(), second = PendingReply()
        rig.api.handler = { rig.api.calls == 1 ? await first.value() : await second.value() }
        let oldWork = rig.controller.start()
        await first.began.wait(); rig.controller.cancel()
        rig.keyboard.onCopy = { rig.clipboard.set([["public.utf8-plain-text": Data("New source".utf8)]]) }
        let newWork = rig.controller.start()
        await second.began.wait()
        first.finish("Old result"); await oldWork?.value
        try expect(rig.controller.isBusy && rig.controller.preview?.sourceText == "New source")
        try expect(rig.controller.preview?.translatedText == "" && rig.keyboard.pastes == 0)
        second.finish("New result"); await newWork?.value
        try expect(!rig.controller.isBusy && rig.keyboard.pastes == 1)
        try expect(rig.pasted?.first?["public.utf8-plain-text"] == Data("New result".utf8))
    }
    await suite.asyncTest("watchdog resets UI and restores clipboard even if API ignores timeout cancellation") {
        let rig = Rig(), pending = PendingReply(), timedOut = Signal()
        rig.timeout = 5_000_000
        rig.onEvent = { if $0 == "translation_timeout" { timedOut.send() } }
        rig.api.handler = { await pending.value() }
        let work = rig.controller.start()
        await pending.began.wait(); await timedOut.wait()
        try expect(!rig.controller.isBusy && rig.controller.preview == nil && rig.controller.hasError)
        try expect(rig.clipboard.items == rig.original)
        pending.finish("Too late"); await work?.value
        try expect(rig.keyboard.pastes == 0 && rig.controller.status == "Translation timed out. Please try again.")
        try expect(rig.controller.failure?.code == "url_-1001")
    }
    await suite.asyncTest("lifecycle diagnostics include capture, preview, API, paste and cleanup without content or key") {
        let rig = Rig(); await rig.controller.run()
        let names = Set(rig.events.map { $0.0 })
        for expected in ["translation_begin", "clipboard_snapshot_begin", "copy_sent", "selection_received",
                         "document_prepared", "preview_source_begin", "preview_published", "api_begin", "api_done",
                         "result_validated", "paste_sent", "clipboard_restore_done", "translation_worker_finished"] {
            try expect(names.contains(expected), "Missing lifecycle stage: \(expected)")
        }
        let metadata = rig.events.flatMap { $0.1.values }.joined(separator: " ")
        try expect(!metadata.contains("Hej") && !metadata.contains("Hello") && !metadata.contains("fake-key"))
    }
}
