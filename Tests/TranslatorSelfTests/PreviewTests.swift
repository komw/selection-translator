import Foundation
import TranslatorCore
import TranslatorMac

@MainActor func runPreviewTests(_ suite: TestSuite) async {
    await suite.asyncTest("preview shows copied source and streaming text but never pastes partial output") {
        let rig = Rig()
        rig.api.updates = ["Hel", "Hello"]
        rig.api.handler = {
            try expect(rig.controller.preview?.sourceText == "Hej")
            try expect(rig.controller.preview?.translatedText == "Hello")
            try expect(rig.keyboard.pastes == 0 && rig.clipboard.items.first?["public.utf8-plain-text"] == Data("Hej".utf8))
            return "Hello"
        }
        rig.keyboard.onPaste = {
            try expect(rig.controller.preview == nil)
            rig.pasted = rig.clipboard.items
        }
        await rig.controller.run()
        try expect(!rig.controller.hasError && rig.controller.preview == nil)
        try expect(rig.keyboard.pastes == 1 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("rich preview reconstructs human-readable partial translation and mentions") {
        let rig = Rig(selection: [ChromiumClipboard.type: try slackData(slackFixture())])
        rig.api.updates = [#"{"segments":[{"id":1,"text":"Ok"#]
        rig.api.handler = {
            let preview = rig.controller.preview!
            try expect(preview.sourceText.contains("takie inny"))
            try expect(preview.translatedText.contains("Ok @example"))
            try expect(!preview.translatedText.contains("\"segments\"") && !preview.translatedText.contains("takie inny"))
            let input = try JSONDecoder().decode(TranslationReply.self, from: Data(rig.api.input.utf8))
            let output = TranslationReply(segments: input.segments.map { .init(id: $0.id, text: "Final \($0.id)") })
            return String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
        }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 1 && !rig.controller.hasError && rig.controller.preview == nil)
    }
    await suite.asyncTest("disabled preview never exposes copied text in preview state") {
        let rig = Rig(); rig.configuration.showTranslationPreview = false
        rig.api.updates = ["Hel", "Hello"]
        rig.api.handler = { try expect(rig.controller.preview == nil); return "Hello" }
        await rig.controller.run()
        try expect(rig.controller.preview == nil && rig.keyboard.pastes == 1)
    }
    await suite.asyncTest("non-streaming mode shows source while waiting for complete result") {
        let rig = Rig(); rig.configuration.streamResponses = false
        rig.api.updates = ["Should not be emitted"]
        rig.api.handler = {
            try expect(rig.controller.preview?.sourceText == "Hej" && rig.controller.preview?.translatedText == "")
            return "Hello"
        }
        await rig.controller.run()
        try expect(rig.controller.preview == nil && rig.keyboard.pastes == 1)
    }
    await suite.asyncTest("API error always clears partial preview and restores clipboard") {
        let rig = Rig(); rig.api.updates = ["Partial"]
        rig.api.handler = {
            try expect(rig.controller.preview?.translatedText == "Partial")
            throw TestFailure("Synthetic stream failure")
        }
        await rig.controller.run()
        try expect(rig.controller.hasError && rig.controller.preview == nil)
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("invalid final JSON closes preview without pasting provisional text") {
        let rig = Rig(selection: [ChromiumClipboard.type: try slackData(slackFixture())])
        rig.api.updates = [#"{"segments":[{"id":1,"text":"Partial"#]
        rig.api.handler = { "not-json" }
        await rig.controller.run()
        try expect(rig.controller.hasError && rig.controller.preview == nil)
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("cancellation removes preview and never pastes partial output") {
        let rig = Rig(); rig.api.updates = ["Partial"]
        rig.api.handler = {
            try expect(rig.controller.preview != nil)
            rig.controller.cancel(); try Task.checkCancellation(); return "Hello"
        }
        rig.controller.start(); await rig.controller.waitForCompletion()
        try expect(!rig.controller.hasError && rig.controller.preview == nil)
        try expect(rig.keyboard.pastes == 0 && rig.clipboard.items == rig.original)
    }
    await suite.asyncTest("failed copy does not display stale clipboard as preview") {
        let rig = Rig(); rig.keyboard.onCopy = {}
        await rig.controller.run()
        try expect(rig.controller.preview == nil && rig.api.calls == 0)
    }
}
