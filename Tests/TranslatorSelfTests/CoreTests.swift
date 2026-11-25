import Foundation
import TranslatorCore

@MainActor func runCoreTests(_ suite: TestSuite) {
    suite.test("known Chromium fixture") {
        let bytes = Data([20,0,0,0,1,0,0,0,1,0,0,0,97,0,0,0,1,0,0,0,66,0,0,0])
        let output = try ChromiumClipboard.encode(["a": "B"])
        try expect(output == bytes)
        try expect(ChromiumClipboard.decode(bytes) == ["a": "B"])
    }
    suite.test("UTF16 surrogate fixture") {
        let bytes = Data([20,0,0,0,1,0,0,0,1,0,0,0,97,0,0,0,2,0,0,0,61,216,0,222])
        try expect(ChromiumClipboard.encode(["a": "😀"]) == bytes)
        try expect(ChromiumClipboard.decode(bytes)["a"] == "😀")
    }
    suite.test("Unicode, nulls, empty strings and padding") {
        let values = ["": "", "slack/texty": "Zażółć 🧑‍💻 😀\0", "a": "abc"]
        let output = try ChromiumClipboard.decode(ChromiumClipboard.encode(values))
        try expect(output == values)
    }
    suite.test("corrupt Chromium lengths") {
        for data in [Data(), Data([0,0,0]), Data(repeating: 255, count: 12), Data([4,0,0,0,9,0,0,0])] {
            try expectError { _ = try ChromiumClipboard.decode(data) }
        }
        let valid = try ChromiumClipboard.encode(["a": "B"])
        try expectError { _ = try ChromiumClipboard.decode(valid.dropLast()) }
        try expectError { _ = try ChromiumClipboard.decode(valid + Data([0,0,0,0])) }
    }
    suite.test("invalid UTF16 surrogate rejected") {
        let bytes = Data([20,0,0,0,1,0,0,0,1,0,0,0,97,0,0,0,1,0,0,0,0,216,0,0])
        try expectError { _ = try ChromiumClipboard.decode(bytes) }
    }
    suite.test("duplicate custom clipboard keys rejected") {
        let one = try ChromiumClipboard.encode(["a": "B"])
        let pair = one.dropFirst(8)
        let duplicate = Data([36,0,0,0,2,0,0,0]) + pair + pair
        try expectError { _ = try ChromiumClipboard.decode(duplicate) }
    }
    suite.test("HTML preserves exact tags, attrs, lists and comments") {
        let html = "<!--StartFragment--><p title='a > b'> Hej <strong>świecie</strong></p><ul><li>jeden</li></ul><!--EndFragment-->"
        let doc = try HTMLDocument(html: html)
        try expect(doc.segments.count == 3)
        let output = try doc.render(reply("Hello", "world", "one"))
        try expect(output == html.replacingOccurrences(of: "Hej", with: "Hello").replacingOccurrences(of: "świecie", with: "world").replacingOccurrences(of: "jeden", with: "one"))
    }
    suite.test("HTML raw styles and scripts excluded") {
        let doc = try HTMLDocument(html: "<head><style>x { content: '< >' }</style><script>if (a < b) x=1;</script></head><p>Hej</p>")
        try expect(doc.segments.map(\.text) == ["Hej"])
    }
    suite.test("HTML mentions protected but code prose enabled") {
        let doc = try HTMLDocument(html: "<p>Hej <code>inny tekst</code></p><pre>jeszcze</pre><span data-stringify-type='mention'>@example</span>")
        try expect(doc.segments.map(\.text) == ["Hej", "inny tekst", "jeszcze"])
        let output = try doc.render(reply("Hello", "other text", "more"))
        try expect(output.contains("<pre>more</pre>"))
        try expect(output.contains("@example"))
    }
    suite.test("strict HTML code protection") {
        let doc = try HTMLDocument(html: "<code>kod</code><pre>tekst</pre><p>Hej</p>", translateCodeText: false)
        try expect(doc.segments.map(\.text) == ["Hej"])
    }
    suite.test("HTML entities, emoji, NBSP-only nodes and injection escaping") {
        let doc = try HTMLDocument(html: "<p>A &amp; B &#x1F600; &#243;</p><p>&nbsp;</p>")
        try expect(doc.segments[0].text == "A & B 😀 ó")
        try expect(doc.segments.count == 1)
        try expect(doc.render(reply("<b>X</b> & Y")) == "<p>&lt;b&gt;X&lt;/b&gt; &amp; Y</p><p>&nbsp;</p>")
    }
    suite.test("unrecognized HTML entity survives roundtrip") {
        let doc = try HTMLDocument(html: "<p>A &CounterClockwiseContourIntegral; B</p>")
        let identity = TranslationReply(segments: doc.segments)
        try expect(doc.render(identity) == "<p>A &CounterClockwiseContourIntegral; B</p>")
        try expect(doc.render(reply("X &CounterClockwiseContourIntegral; Y")) == "<p>X &CounterClockwiseContourIntegral; Y</p>")
    }
    suite.test("CF_HTML byte offsets stripped") {
        let doc = try HTMLDocument(html: "Version:1.0\r\nStartHTML:000123\r\n<p>Hej</p>")
        try expect(doc.render(reply("Hello")) == "<p>Hello</p>")
    }
    suite.test("plain HTML fallback includes protected text but not scripts") {
        let doc = try HTMLDocument(html: "<p>Hej <span translate='no'>@example</span></p><pre>kod</pre><script>secret()</script>", translateCodeText: false)
        try expect(doc.renderPlainText(reply("Hello")) == "Hello @example\nkod\n")
    }
    suite.test("malformed HTML fails safely") {
        for html in ["<p title='bad>text", "<!-- unclosed", "<script>if (a < b)", "<script>", "<style>"] {
            try expectError { _ = try HTMLDocument(html: html) }
        }
    }
    suite.test("reported Slack capture yields all six prose fragments") {
        let doc = try SlackDocument(customData: slackData(slackFixture()))!
        try expect(doc.segments.map(\.text) == ["Dobra, a jak damy mentiony", "i teskt", "takie inny", "i moze wielolinijowy!", "Tutaj kod do tlumaaczenia!!", "i cosssssss jeszcze :)"])
        let output = try doc.render(reply("Okay, what about mentions", "and text", "something else", "and multiple lines!", "Text to translate!!", "and more :)"))
        let delta = try decodeSlack(output.customData)
        let ops = delta["ops"] as! [[String: Any]]
        try expect(ops[1]["insert"] as? String == "@example")
        let mention = (ops[1]["attributes"] as! [String: Any])["slackmention"] as! [String: Any]
        try expect(mention["id"] as? String == "U_TEST")
        try expect(mention["label"] as? String == "@example")
        try expect((ops[3]["attributes"] as! [String: Any])["code"] as? Bool == true)
        try expect(ops[3]["insert"] as? String == "something else")
        try expect(ops[4]["insert"] as? String == " and multiple lines! \nText to translate!!")
        try expect((ops[7]["attributes"] as! [String: Any])["code-block"] as? Bool == true)
        try expect(delta["version"] as? Int == 7)
        try expect(output.html.contains("<code>something else</code>"))
    }
    suite.test("strict Slack code mode retains protected code") {
        let doc = try SlackDocument(customData: slackData(slackFixture()), translateCodeText: false)!
        try expect(doc.segments.map(\.text) == ["Dobra, a jak damy mentiony", "i teskt"])
    }
    suite.test("Slack never lets model change line structure") {
        let doc = try SlackDocument(customData: slackData(["ops": [["insert": "Raz\nDwa\n"]]]))!
        try expectError { _ = try doc.render(reply("One\nTwo", "Two")) }
    }
    suite.test("Slack final plain-text newline convention retained") {
        let doc = try SlackDocument(customData: slackData(["ops": [["insert": "Hej\n"]]], plain: "Hej"))!
        let output = try doc.render(reply("Hello"))
        try expect(output.plainText == "Hello")
        try expect(ChromiumClipboard.decode(output.customData)["public.utf8-plain-text"] == "Hello")
    }
    suite.test("unrelated custom payload is not Slack") {
        try expect(SlackDocument(customData: ChromiumClipboard.encode(["other": "data"])) == nil)
    }
    suite.test("invalid Slack operations rejected") {
        try expectError { _ = try SlackDocument(customData: slackData(["ops": [["insert": 42]]])) }
    }
    suite.test("translation reply fenced JSON") {
        let parsed = try TranslationReply.parse("```json\n{\"segments\":[{\"id\":1,\"text\":\"Hello\"}]}\n```")
        try expect(parsed.segments == [.init(id: 1, text: "Hello")])
        let crlf = try TranslationReply.parse("```json\r\n{\"segments\":[{\"id\":1,\"text\":\"Hello\"}]}\r\n```")
        try expect(crlf.segments == parsed.segments)
    }
    suite.test("duplicate, missing, unknown and empty reply segments rejected") {
        let input = [TranslationSegment(id: 1, text: "Hej"), .init(id: 2, text: "świat")]
        for output in [reply("Hello"), reply("Hello", " "), TranslationReply(segments: [.init(id: 1, text: "Hello"), .init(id: 1, text: "Again")]), TranslationReply(segments: [.init(id: 1, text: "Hello"), .init(id: 3, text: "World")])] {
            try expectError { _ = try TranslationValidation.map(segments: input, reply: output) }
        }
    }
    suite.test("prompt language replacement and both editable prompts") {
        var config = TranslatorConfiguration(); config.targetLanguage = "Polish"
        try expect(config.prompt(formatted: false).contains("into Polish"))
        config.plainPrompt = "Plain {target_language}"; config.formattedPrompt = "Rich {target_language}"
        try expect(config.prompt(formatted: false) == "Plain Polish")
        try expect(config.prompt(formatted: true) == "Rich Polish")
        try expect(JSONDecoder().decode(TranslatorConfiguration.self, from: JSONEncoder().encode(config)) == config)
    }
    suite.test("endpoint validation blocks credential leaks and insecure remote HTTP") {
        var config = TranslatorConfiguration()
        for url in ["http://api.example.test/chat", "file:///tmp/key", "https://user:secret@example.test/chat", "http://127.0.0.1.evil.test/chat", "https://api.example.test/chat#fragment"] {
            config.endpoint = url
            try expectError { _ = try config.validatedURL() }
        }
        for url in ["http://127.0.0.1:12382/v1/chat/completions", "http://localhost:1234/chat", "http://[::1]:1234/chat", "https://api.example.test/v1/chat/completions"] {
            config.endpoint = url; _ = try config.validatedURL()
        }
    }
}
