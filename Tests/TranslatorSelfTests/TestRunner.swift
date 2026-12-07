import Foundation
import TranslatorCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
func expect(_ condition: @autoclosure () throws -> Bool, _ message: String = "Assertion failed") throws {
    if try !condition() { throw TestFailure(message) }
}
func expectError(_ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw TestFailure("Expected an error")
}
@MainActor final class TestSuite {
    var passed = 0, failed = 0
    func test(_ name: String, _ body: () throws -> Void) {
        do { try body(); passed += 1 }
        catch { failed += 1; print("FAIL \(name): \(error)") }
    }
    func asyncTest(_ name: String, _ body: () async throws -> Void) async {
        do { try await body(); passed += 1 }
        catch { failed += 1; print("FAIL \(name): \(error)") }
    }
}
func reply(_ values: String...) -> TranslationReply {
    .init(segments: values.enumerated().map { .init(id: $0.offset + 1, text: $0.element) })
}
func slackFixture() -> [String: Any] {
    ["version": 7, "ops": [
        ["insert": "Dobra, a jak damy mentiony "],
        ["insert": "@example", "attributes": ["slackmention": ["id": "U_TEST", "label": "@example", "mention": true, "unverified": false]]],
        ["insert": " i teskt "], ["insert": "takie inny", "attributes": ["code": true]],
        ["insert": " i moze wielolinijowy! \nTutaj kod do tlumaaczenia!!"],
        ["insert": "\n", "attributes": ["code-block": true]],
        ["insert": "i cosssssss jeszcze :)"], ["insert": "\n", "attributes": ["code-block": true]],
    ] as [[String: Any]]]
}
func slackData(_ document: [String: Any], plain: String? = nil) throws -> Data {
    let json = try JSONSerialization.data(withJSONObject: document)
    var entries = ["slack/texty": String(decoding: json, as: UTF8.self)]
    entries["public.utf8-plain-text"] = plain
    return try ChromiumClipboard.encode(entries)
}
func decodeSlack(_ data: Data) throws -> [String: Any] {
    let entries = try ChromiumClipboard.decode(data)
    return try JSONSerialization.jsonObject(with: Data(entries["slack/texty"]!.utf8)) as! [String: Any]
}

@main struct SelfTests {
    @MainActor static func main() async {
        let suite = TestSuite()
        runCoreTests(suite)
        runShortcutTests(suite)
        runStreamingTests(suite)
        runPreviewAppearanceTests(suite)
        await runMacTests(suite)
        await runPlainTextTests(suite)
        await runPreviewTests(suite)
        await runReadingTests(suite)
        await runThemeTests(suite)
        runLoginItemTests(suite)
        await runRuntimeTests(suite)
        await runFailureTests(suite)
        await runAPITests(suite)
        await runLocalModelTests(suite)
        print("\(suite.passed) passed, \(suite.failed) failed")
        exit(suite.failed == 0 ? 0 : 1)
    }
}
