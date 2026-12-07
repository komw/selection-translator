import Foundation

public enum TranslationProvider: String, Codable, CaseIterable { case api, localMLX }

public struct ModelRepository: Codable, Hashable {
    public let id: String
    public init(_ id: String) throws {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard id.count <= 200, parts.count == 2, parts.allSatisfy({ part in
            !part.isEmpty && !part.contains("..") && !part.contains("--")
                && part.range(of: #"\A[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?\z"#, options: .regularExpression) != nil
        }) else { throw LocalModelError.invalidRepository }
        self.id = id
    }
    public static let recommended = "mlx-community/gemma-4-e2b-it-4bit"
    public static func validRevision(_ value: String) -> Bool { isHex(value, length: 40) }
    fileprivate static func isHex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public static func safeFile(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && path.utf8.count < 500 && !path.contains("\\")
            && path.rangeOfCharacter(from: .controlCharacters) == nil
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }
    }
    public static func neededFile(_ path: String) -> Bool {
        guard safeFile(path) else { return false }
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".safetensors") || name.hasSuffix(".safetensors.index.json")
            || ["config.json", "tokenizer.json", "tokenizer_config.json", "special_tokens_map.json",
                "added_tokens.json", "generation_config.json", "chat_template.jinja", "tokenizer.model",
                "sentencepiece.bpe.model", "vocab.json", "merges.txt"].contains(name)
    }
}

public struct LocalModelFile: Codable, Equatable {
    public let path: String
    public let bytes: Int64
    public let sha256: String?
    public let gitBlobID: String?
    public init(path: String, bytes: Int64, sha256: String? = nil, gitBlobID: String? = nil) {
        self.path = path; self.bytes = bytes; self.sha256 = sha256; self.gitBlobID = gitBlobID
    }
}
public struct LocalModelDescriptor: Codable, Equatable {
    public let repository: ModelRepository
    public let revision: String
    public let architecture: String
    public let license: String
    public let files: [LocalModelFile]
    public let created: Date
    public init(repository: ModelRepository, revision: String, architecture: String, license: String,
                files: [LocalModelFile], created: Date = Date()) {
        self.repository = repository; self.revision = revision; self.architecture = architecture
        self.license = license; self.files = files; self.created = created
    }
    public var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }
    public func validate() throws {
        _ = try ModelRepository(repository.id)
        guard ModelRepository.validRevision(revision), !files.isEmpty, files.count <= 256,
              Set(files.map { $0.path.lowercased() }).count == files.count,
              Set(["config.json", "tokenizer.json", "tokenizer_config.json"]).isSubset(of: Set(files.map(\.path))),
              files.contains(where: { $0.path.hasSuffix(".safetensors") }),
              files.allSatisfy({ file in
                  !file.path.contains("/") && ModelRepository.neededFile(file.path) && file.bytes > 0
                      && file.bytes < 64 * 1024 * 1024 * 1024
                      && (file.sha256.map { ModelRepository.isHex($0, length: 64) } ?? true)
                      && (file.gitBlobID.map(ModelRepository.validRevision) ?? true)
              }) else {
            throw LocalModelError.invalidManifest
        }
        guard LocalModelSupport.architectures.contains(architecture) else { throw LocalModelError.unsupportedArchitecture }
    }
}
public enum LocalModelSupport {
    public static let architectures: Set<String> = ["gemma4", "gemma4_text", "gemma3", "gemma3_text", "gemma2", "gemma", "llama", "mistral", "qwen2", "qwen3", "phi3"]
}
public enum LocalModelError: Error, LocalizedError, Equatable {
    case invalidRepository, invalidManifest, unsupportedArchitecture, notDownloaded, unavailableHardware, missingEngine
    case download(Int), connection(Int), integrity, noSpace, engine, contextTooLong, outputLimit, invalidOutput, timeout
    public var errorDescription: String? {
        switch self {
        case .invalidRepository: return "Enter a Hugging Face ID in owner/repository format, without a URL or local paths."
        case .invalidManifest: return "The repository does not contain a complete, safe MLX model (config, tokenizer, and safetensors)."
        case .unsupportedArchitecture: return "This model architecture is not supported by the bundled MLX text engine."
        case .notDownloaded: return "Download and select a model in the Local models tab. Entering a name alone is not enough."
        case .unavailableHardware: return "Local MLX requires the native Apple Silicon build and macOS 14 or later. Use the API in this build or on Intel."
        case .missingEngine: return "This copy of the app is missing a properly built MLX engine. Install the full version with the helper."
        case .download(let status): return "Hugging Face returned HTTP \(status). Check the repository and its terms. This version supports only public, ungated models."
        case .connection(let code): return "Could not download data from Hugging Face (code \(code)). Check your network and try resuming the download."
        case .integrity: return "The model files are incomplete or have an invalid checksum. Download them again."
        case .noSpace: return "There is not enough space for the model and temporary files. Free up space and try again."
        case .engine: return "The local MLX engine stopped or returned an invalid response. The model may have exceeded the available memory."
        case .contextTooLong: return "The selection and prompt exceed the local model's safe context limit. Select a shorter passage."
        case .outputLimit: return "The local model reached the response limit. The partial result was not pasted; select a shorter text."
        case .invalidOutput: return "The local model did not return a valid translation. Try a shorter selection or a different model."
        case .timeout: return "The local model took too long to load or translate. Try a shorter selection or close other memory-intensive apps."
        }
    }
    public var presentation: TranslationFailure {
        .init(title: "Local model problem", message: errorDescription ?? "Could not start the model.", code: "local_model", action: .modelSettings)
    }
}

// The block below is copied verbatim by build-helper.sh into
// ModelHelper/Sources/MLXEngine/EngineProtocol.swift (the helper package is
// self-contained: xcodebuild cannot materialize a ".." path dependency). The
// JSON wire types must stay field-compatible on both sides of the pipe;
// edit them HERE, never in the generated helper copy.
// ====HELPER-MIRROR-BEGIN====
public enum LocalEngineLimits {
    public static let protocolVersion = "protocol-1"
    public static let inputBytes = 512 * 1024
    public static let requestBytes = 1024 * 1024
    public static let outputBytes = 1024 * 1024
    public static let eventBytes = 6 * outputBytes + 1024 // Worst-case JSON escaping plus metadata.
    public static let contextTokens = 8192
    public static let maxOutputTokens = 2048
}

public struct LocalEngineRequest: Codable {
    public let id: String
    public let modelPath: String
    public let prompt: String
    public let input: String
    public let maxTokens: Int
    public init(id: String, modelPath: String, prompt: String, input: String, maxTokens: Int = LocalEngineLimits.maxOutputTokens) {
        self.id = id; self.modelPath = modelPath; self.prompt = prompt; self.input = input; self.maxTokens = maxTokens
    }
}
public struct LocalEngineEvent: Codable {
    public let id: String
    public let type: String
    public let text: String?
    public let code: String?
    public init(id: String, type: String, text: String? = nil, code: String? = nil) {
        self.id = id; self.type = type; self.text = text; self.code = code
    }
}
// ====HELPER-MIRROR-END====
