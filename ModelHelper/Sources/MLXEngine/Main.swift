import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers
import Hub

// Explicit protocol bridge, avoiding compiler-macro/runtime dependencies in our
// helper. API contracts follow the pinned MLX/Transformers tokenizer protocols.
private struct LocalTokenizerLoader: TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory, hubApi: HubApi(cache: nil, hfToken: "", useOfflineMode: true))
        return LocalTokenizer(upstream: tokenizer)
    }
}
private struct LocalTokenizer: MLXLMCommon.Tokenizer {
    let upstream: any Tokenizers.Tokenizer
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { upstream.encode(text: text, addSpecialTokens: addSpecialTokens) }
    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String { upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens) }
    func convertTokenToId(_ token: String) -> Int? { upstream.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { upstream.convertIdToToken(id) }
    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }
    func applyChatTemplate(messages: [[String: any Sendable]], tools: [[String: any Sendable]]?,
                           additionalContext: [String: any Sendable]?) throws -> [Int] {
        do { return try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext) }
        catch Tokenizers.TokenizerError.missingChatTemplate { throw MLXLMCommon.TokenizerError.missingChatTemplate }
    }
}
private enum Output {
    static let lock = NSLock()
    static func send(_ event: LocalEngineEvent) {
        lock.lock(); defer { lock.unlock() }
        guard var data = try? JSONEncoder().encode(event) else { return }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }
}
private actor Engine {
    private var container: ModelContainer?
    private var loadedPath: String?
    private var busy = false
    func generate(_ request: LocalEngineRequest) async {
        guard !busy else { Output.send(.init(id: request.id, type: "error", code: "busy")); return }
        busy = true; defer { busy = false }
        do {
            guard request.input.utf8.count + request.prompt.utf8.count <= LocalEngineLimits.inputBytes,
                  (1...LocalEngineLimits.maxOutputTokens).contains(request.maxTokens) else { throw LocalModelError.contextTooLong }
            let directory = URL(fileURLWithPath: request.modelPath, isDirectory: true).resolvingSymlinksInPath()
            guard directory.isFileURL, FileManager.default.fileExists(atPath: directory.appendingPathComponent("ready.json").path) else {
                throw LocalModelError.notDownloaded
            }
            if loadedPath != directory.path || container == nil {
                Output.send(.init(id: request.id, type: "loading"))
                container = nil; loadedPath = nil
                let model = try await LLMModelFactory.shared.loadContainer(from: directory, using: LocalTokenizerLoader())
                container = model; loadedPath = directory.path
            }
            guard let model = container else { throw LocalModelError.engine }
            let input = try await model.prepare(input: UserInput(chat: [.system(request.prompt), .user(request.input)],
                                                                 additionalContext: ["enable_thinking": false]))
            guard input.text.tokens.size + request.maxTokens <= LocalEngineLimits.contextTokens else { throw LocalModelError.contextTooLong }
            Output.send(.init(id: request.id, type: "generating"))
            let stream = try await model.generate(input: input, parameters: GenerateParameters(maxTokens: request.maxTokens, temperature: 0))
            var text = "", complete = false, last = ProcessInfo.processInfo.systemUptime
            for await event in stream {
                if let chunk = event.chunk {
                    text += chunk
                    guard text.utf8.count <= LocalEngineLimits.outputBytes else { throw LocalModelError.outputLimit }
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - last >= 0.04 { Output.send(.init(id: request.id, type: "chunk", text: text)); last = now }
                }
                if case .info(let info) = event {
                    switch info.stopReason {
                    case .stop: complete = true
                    default: complete = false
                    }
                }
            }
            guard complete else { throw LocalModelError.outputLimit }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LocalModelError.engine }
            Output.send(.init(id: request.id, type: "done", text: text))
        } catch let error as LocalModelError {
            let code: String
            switch error { case .contextTooLong: code = "context"; case .outputLimit: code = "length"; case .notDownloaded: code = "missing"; default: code = "engine" }
            Output.send(.init(id: request.id, type: "error", code: code))
        } catch { Output.send(.init(id: request.id, type: "error", code: "engine")) }
    }
}
@main struct Main {
    static func main() {
        if CommandLine.arguments.contains("--self-check") {
            let value = MLXArray([Int32(1), 2, 3]).sum(stream: .gpu).item(Int32.self)
            Output.send(.init(id: "self-check", type: value == 6 ? "ready" : "error", code: value == 6 ? "metal-ok" : "metal"))
            return
        }
        let engine = Engine()
        Output.send(.init(id: "startup", type: "ready", code: LocalEngineLimits.protocolVersion))
        while let line = readLine() {
            guard line.utf8.count <= LocalEngineLimits.requestBytes, let data = line.data(using: .utf8),
                  let request = try? JSONDecoder().decode(LocalEngineRequest.self, from: data) else { continue }
            Task.detached { await engine.generate(request) }
        }
    }
}
