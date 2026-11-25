import Foundation
import TranslatorCore
import TranslatorMac

@MainActor func runPlainTextTests(_ suite: TestSuite) async {
    suite.test("plain translation removes model-added leading LF, CRLF and blank indentation") {
        for output in ["\nHello", "\r\nHello", "\n\nHello", " \t\r\n \nHello", "\tHello"] {
            try expect(PlainTextTranslation.normalized(output, source: "Hej") == "Hello")
        }
    }
    suite.test("plain translation restores exactly original leading empty lines and indentation") {
        for prefix in ["\n", "\n\n", "\r\n", "\r\n\t  ", "  ", "\t", "\u{00A0}"] {
            try expect(PlainTextTranslation.normalized("\n \tHello", source: prefix + "Hej") == prefix + "Hello")
            try expect(PlainTextTranslation.normalized("Hello", source: prefix + "Hej") == prefix + "Hello")
        }
    }
    suite.test("plain normalization leaves trailing whitespace, internal paragraphs and line indentation unchanged") {
        let output = "\nFirst\n\n\tSecond\r\n  Third\n\n "
        try expect(PlainTextTranslation.normalized(output, source: "Pierwszy") == "First\n\n\tSecond\r\n  Third\n\n ")
    }
    suite.test("whitespace-only partial chunks remain invisible instead of showing a blank first line") {
        for output in ["", "\n", "\r\n\t ", "\u{00A0}"] {
            try expect(PlainTextTranslation.normalized(output, source: "\n  Hej") == "")
        }
    }
    await suite.asyncTest("unknown plain-text app pastes no extra leading blank line and preview agrees") {
        let rig = Rig()
        rig.keyboard.frontmost = .init(pid: 54321, name: "Unknown plain-text editor")
        rig.api.updates = ["\n", "\nHel", "\nHello"]
        rig.api.handler = {
            try expect(rig.controller.preview?.translatedText == "Hello")
            return "\nHello"
        }
        await rig.controller.run()
        try expect(!rig.api.formatted && rig.api.input == "Hej")
        try expect(rig.pasted?.first?["public.utf8-plain-text"] == Data("Hello".utf8))
        try expect(rig.clipboard.items == rig.original && !rig.controller.hasError)
    }
    await suite.asyncTest("plain paste preserves intentionally selected initial blank line and tab indentation") {
        let source = "\r\n\t  Hej"
        let rig = Rig(selection: ["public.utf8-plain-text": Data(source.utf8)])
        rig.api.handler = { "\n\nHello\n" }
        await rig.controller.run()
        try expect(rig.api.input == source)
        try expect(rig.pasted?.first?["public.utf8-plain-text"] == Data("\r\n\t  Hello\n".utf8))
    }
    await suite.asyncTest("rich-text segments are not passed through plain-text whitespace normalization") {
        let rig = Rig(selection: ["public.html": Data("<b>Hej</b>".utf8)])
        rig.api.handler = { String(decoding: try JSONEncoder().encode(reply("\nHello")), as: UTF8.self) }
        await rig.controller.run()
        try expect(rig.api.formatted)
        try expect(rig.pasted?.first?["public.html"] == Data("<b>\nHello</b>".utf8))
    }
    await suite.asyncTest("plain whitespace-only final response never replaces selection with an empty result") {
        let rig = Rig(); rig.api.handler = { "\n \t" }
        await rig.controller.run()
        try expect(rig.keyboard.pastes == 0 && rig.controller.hasError && rig.clipboard.items == rig.original)
    }
}
