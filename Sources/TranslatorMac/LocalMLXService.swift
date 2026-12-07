import Darwin
import Foundation
import TranslatorCore

/// Local inference uses a private pair of pipes. The helper never receives the
/// API key, the parent environment, or a URL to download from.
public final class LocalMLXService: TranslationServing {
    public static var availabilityError: LocalModelError? {
        #if arch(arm64)
        guard #available(macOS 14, *) else { return .unavailableHardware }
        return FileManager.default.isExecutableFile(atPath: bundledHelper.path) ? nil : .missingEngine
        #else
        return .unavailableHardware
        #endif
    }

    private static var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/MLXEngine")
    }

    private let host: LocalEngineHost
    private let readyDirectory: (ModelRepository, String) throws -> URL
    private let availability: () -> LocalModelError?

    public convenience init() {
        self.init(helper: Self.bundledHelper, availability: { Self.availabilityError }, readyDirectory: {
            try LocalModelCatalog.shared.readyDirectory(repository: $0, revision: $1)
        })
    }

    /// The injectable initializer also allows testing the IPC without Metal or model weights.
    public init(helper: URL, availability: @escaping () -> LocalModelError?,
                readyDirectory: @escaping (ModelRepository, String) throws -> URL) {
        self.host = .init(helper: helper)
        self.readyDirectory = readyDirectory
        self.availability = availability
    }

    public func unload() { host.unload() }
    /// Auto-unload delay in seconds; 0 keeps the helper loaded. Set from the
    /// saved configuration (Settings → Engine) — the running helper honors the
    /// new value after its next finished job.
    public var idleDelaySeconds: Int {
        get { host.idleDelaySeconds }
        set { host.idleDelaySeconds = max(0, min(3600, newValue)) }
    }

    public func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                          apiKey: String) async throws -> String {
        try await translate(input: input, formatted: formatted, configuration: configuration, apiKey: "", onUpdate: { _ in })
    }

    public func translate(input: String, formatted: Bool, configuration: TranslatorConfiguration,
                          apiKey: String, onUpdate: @escaping @MainActor (String) -> Void) async throws -> String {
        if let error = availability() { throw error }
        guard !configuration.localModelRevision.isEmpty else { throw LocalModelError.notDownloaded }
        let prompt = configuration.prompt(formatted: formatted)
        guard input.utf8.count + prompt.utf8.count <= LocalEngineLimits.inputBytes else { throw LocalModelError.contextTooLong }
        let directory = try readyDirectory(try ModelRepository(configuration.localModelID), configuration.localModelRevision)
        let request = LocalEngineRequest(id: UUID().uuidString, modelPath: directory.path, prompt: prompt, input: input)
        var data = try JSONEncoder().encode(request)
        guard data.count <= LocalEngineLimits.requestBytes else { throw LocalModelError.contextTooLong }
        data.append(10)
        try Task.checkCancellation()
        // Creating the stream enqueues start before a cancellation can enqueue stop.
        let stream = host.run(id: request.id, data: data)
        return try await withTaskCancellationHandler {
            for try await event in stream {
                try Task.checkCancellation()
                if event.type == "done", let text = event.text { return text }
                if configuration.streamResponses, let text = event.text { await onUpdate(text) }
            }
            try Task.checkCancellation()
            throw LocalModelError.engine
        } onCancel: { [host] in host.cancel(id: request.id) }
    }
}

private final class LocalEngineHost {
    private typealias Stream = AsyncThrowingStream<LocalEngineEvent, Error>
    private struct Job {
        let id: String
        let data: Data
        let continuation: Stream.Continuation
    }
    private final class Child {
        let process = Process()
        let input = Pipe(), output = Pipe()
        var reader: DispatchSourceRead?
        var ready = false
        var buffer = Data()
    }

    private let helper: URL
    private let queue = DispatchQueue(label: "local.selectiontranslator.mlx.ipc")
    private let writer = DispatchQueue(label: "local.selectiontranslator.mlx.writer", attributes: .concurrent)
    private var child: Child?
    private var job: Job?
    private var idle: DispatchWorkItem?
    /// Seconds of inactivity after which the helper process (and with it the
    /// model's RAM) is released. 0 keeps the helper warm forever. Written on
    /// the main thread when settings are saved; read from the IPC queue.
    var idleDelaySeconds = 60

    init(helper: URL) { self.helper = helper }
    deinit { stopChild() }

    func run(id: String, data: Data) -> AsyncThrowingStream<LocalEngineEvent, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(2)) { continuation in
            queue.async { [self] in
                guard job == nil else { continuation.finish(throwing: LocalModelError.engine); return }
                idle?.cancel(); idle = nil
                job = .init(id: id, data: data, continuation: continuation)
                do {
                    if let child, child.process.isRunning {
                        if child.ready { send(to: child) }
                    } else {
                        stopChild()
                        try launch()
                    }
                } catch { fail(LocalModelError.engine) }
            }
        }
    }

    func cancel(id: String) {
        queue.async { [self] in
            guard job?.id == id else { return }
            fail(CancellationError())
        }
    }

    func unload() {
        queue.async { [self] in
            guard job == nil else { return }
            stopChild()
        }
    }

    private func launch() throws {
        let instance = Child()
        let read = instance.output.fileHandleForReading
        let write = instance.input.fileHandleForWriting
        guard fcntl(write.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw LocalModelError.engine }
        instance.process.executableURL = helper
        instance.process.currentDirectoryURL = helper.deletingLastPathComponent()
        instance.process.environment = [:]
        instance.process.standardInput = instance.input
        instance.process.standardOutput = instance.output
        instance.process.standardError = FileHandle.nullDevice
        try instance.process.run()
        child = instance
        let source = DispatchSource.makeReadSource(fileDescriptor: read.fileDescriptor, queue: queue)
        source.setEventHandler { [weak self, weak instance] in
            guard let self, let instance, self.child === instance else { return }
            self.receive(from: instance)
        }
        source.setCancelHandler { try? read.close() }
        instance.reader = source
        source.resume()
    }

    private func send(to instance: Child) {
        guard let job else { return }
        // A blocked/dead pipe must never block lifecycle or cancellation work.
        let handle = instance.input.fileHandleForWriting
        let data = job.data, id = job.id
        writer.async { [weak self, weak instance] in
            do { try handle.write(contentsOf: data) }
            catch {
                guard let self, let instance else { return }
                self.queue.async {
                    guard self.child === instance, self.job?.id == id else { return }
                    self.fail(LocalModelError.engine)
                }
            }
        }
    }

    private func receive(from instance: Child) {
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        let count = bytes.withUnsafeMutableBytes {
            Darwin.read(instance.output.fileHandleForReading.fileDescriptor, $0.baseAddress, $0.count)
        }
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0 else { fail(LocalModelError.engine); return }
        instance.buffer.append(contentsOf: bytes.prefix(count))
        while let newline = instance.buffer.firstIndex(of: 10) {
            guard instance.buffer.distance(from: instance.buffer.startIndex, to: newline) <= LocalEngineLimits.eventBytes,
                  let event = try? JSONDecoder().decode(LocalEngineEvent.self, from: instance.buffer.prefix(upTo: newline)) else {
                fail(LocalModelError.engine); return
            }
            instance.buffer.removeSubrange(...newline)
            handle(event, from: instance)
            guard child === instance else { return }
        }
        if instance.buffer.count > LocalEngineLimits.eventBytes { fail(LocalModelError.engine) }
    }

    private func handle(_ event: LocalEngineEvent, from instance: Child) {
        if !instance.ready {
            guard event.id == "startup", event.type == "ready", event.code == LocalEngineLimits.protocolVersion else {
                fail(LocalModelError.engine); return
            }
            instance.ready = true
            send(to: instance)
            return
        }
        guard let job, event.id == job.id else { return } // Never deliver stale responses.
        switch event.type {
        case "loading", "generating": break
        case "chunk", "done":
            guard let text = event.text, text.utf8.count <= LocalEngineLimits.outputBytes,
                  event.type != "done" || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fail(LocalModelError.engine); return
            }
            job.continuation.yield(event)
            if event.type == "done" { finish() }
        case "error":
            let error: LocalModelError
            switch event.code {
            case "context": error = .contextTooLong
            case "length": error = .outputLimit
            case "missing": error = .notDownloaded
            default: error = .engine
            }
            if error == .engine { fail(error) } else { finish(error) }
        default: fail(LocalModelError.engine)
        }
    }

    private func finish(_ error: Error? = nil) {
        let continuation = job?.continuation
        job = nil
        continuation?.finish(throwing: error)
        if child != nil, idleDelaySeconds > 0 {
            let timer = DispatchWorkItem { [weak self] in self?.stopChild() }
            idle = timer
            queue.asyncAfter(deadline: .now() + Double(idleDelaySeconds), execute: timer)
        }
    }

    private func fail(_ error: Error) {
        stopChild()
        finish(error)
    }

    private func stopChild() {
        idle?.cancel(); idle = nil
        guard let instance = child else { return }
        child = nil
        instance.reader?.cancel(); instance.reader = nil
        // The native helper has no termination handler and no children.
        // Closing its stdout reader also prevents a dying process from hanging on output.
        if instance.process.isRunning { instance.process.terminate() }
    }
}
