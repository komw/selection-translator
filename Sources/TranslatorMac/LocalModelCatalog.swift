import CryptoKit
import Foundation
import TranslatorCore

/// An application-owned cache for public Hugging Face safetensors snapshots.
/// Downloaded files are staged at their immutable revision and are not visible
/// to the engine until the complete snapshot has been verified and published.
public final class LocalModelCatalog: @unchecked Sendable {
    public static let shared = LocalModelCatalog()
    private static let hub = URL(string: "https://huggingface.co")!
    private let root: URL
    private let fs = FileManager.default
    private let lock = NSLock()
    private var downloading = Set<URL>()

    private class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil,
                  url.port == nil || url.port == 443, let host = url.host?.lowercased(),
                  host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co") else {
                completionHandler(nil); return
            }
            var request = request
            request.setValue(nil, forHTTPHeaderField: "Authorization")
            request.setValue(nil, forHTTPHeaderField: "Cookie")
            completionHandler(request)
        }
    }

    // Use a delegate-based task, not download(from:delegate:): the async
    // convenience method does not deliver byte progress to the download delegate.
    private final class Download: RedirectPolicy, URLSessionDownloadDelegate, @unchecked Sendable {
        private let destination: URL
        private let limit: Int64
        private let update: @Sendable (Int64) -> Void
        // These fields are confined to URLSession's serial delegate queue.
        private var lastUpdate = -Double.infinity
        private var oversized = false
        private var outcome: Result<Void, Error>?
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var continuation: CheckedContinuation<Void, Error>?
        private var cancelled = false

        init(destination: URL, limit: Int64, update: @escaping @Sendable (Int64) -> Void) {
            self.destination = destination; self.limit = limit; self.update = update
        }

        func fetch(_ url: URL) async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let session = URLSession(configuration: LocalModelCatalog.sessionConfiguration(), delegate: self, delegateQueue: nil)
                    let pending = session.downloadTask(with: url)
                    let start = lock.withLock {
                        guard !cancelled else { return false }
                        self.task = pending; self.continuation = continuation
                        return true
                    }
                    if start { pending.resume() }
                    else { session.invalidateAndCancel(); continuation.resume(throwing: CancellationError()) }
                }
            } onCancel: {
                let pending = self.lock.withLock { self.cancelled = true; return self.task }
                pending?.cancel()
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            outcome = Result {
                _ = try LocalModelCatalog.check(downloadTask.response)
                try FileManager.default.moveItem(at: location, to: destination)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (waiting, wasCancelled) = lock.withLock {
                let waiting = continuation
                continuation = nil; self.task = nil
                return (waiting, cancelled)
            }
            session.finishTasksAndInvalidate()
            if wasCancelled { waiting?.resume(throwing: CancellationError()) }
            else if oversized { waiting?.resume(throwing: LocalModelError.integrity) }
            else if let error { waiting?.resume(throwing: error) }
            else { waiting?.resume(with: outcome ?? .failure(LocalModelError.integrity)) }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
            guard totalBytesWritten <= limit else { oversized = true; downloadTask.cancel(); return }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastUpdate >= 0.15 { lastUpdate = now; update(totalBytesWritten) }
        }
    }

    private static func sessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpShouldSetCookies = false
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 6 * 60 * 60
        return config
    }

    private let session = URLSession(configuration: sessionConfiguration(), delegate: RedirectPolicy(), delegateQueue: nil)

    public init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SelectionTranslator/Models", isDirectory: true)
    }

    private func hubURL(_ parts: [String]) -> URL {
        parts.reduce(Self.hub) { $0.appendingPathComponent($1) }
    }

    private func repositoryParts(_ repository: ModelRepository) -> [String] {
        repository.id.split(separator: "/").map(String.init)
    }

    public func inspect(_ repository: ModelRepository) async throws -> LocalModelDescriptor {
        _ = try ModelRepository(repository.id)
        let parts = repositoryParts(repository)
        let model = try await metadata(at: hubURL(["api", "models"] + parts))
        guard let object = try JSONSerialization.jsonObject(with: model.data) as? [String: Any],
              let sha = object["sha"] as? String, ModelRepository.validRevision(sha) else { throw LocalModelError.invalidManifest }
        guard object["private"] as? Bool == false, object["gated"] as? Bool == false else { throw LocalModelError.download(403) }
        guard object["library_name"] as? String == "mlx" || (object["tags"] as? [String])?.contains("mlx") == true else {
            throw LocalModelError.invalidManifest
        }
        let canonical = try ModelRepository(object["id"] as? String ?? repository.id)
        guard canonical.id.caseInsensitiveCompare(repository.id) == .orderedSame else { throw LocalModelError.invalidManifest }
        let tree = try await metadata(at: hubURL(["api", "models"] + parts + ["tree", sha]))
        // These models are flat. Refuse a paginated tree rather than marking a
        // possibly incomplete snapshot as ready.
        guard tree.response.value(forHTTPHeaderField: "Link") == nil,
              let entries = try JSONSerialization.jsonObject(with: tree.data) as? [[String: Any]] else { throw LocalModelError.invalidManifest }
        let files = try entries.compactMap { item -> LocalModelFile? in
            guard item["type"] as? String == "file", let path = item["path"] as? String,
                  !path.contains("/"), ModelRepository.neededFile(path) else { return nil }
            guard let size = item["size"] as? Int64 else { throw LocalModelError.invalidManifest }
            let lfs = item["lfs"] as? [String: Any]
            guard lfs == nil || (lfs?["oid"] is String && lfs?["size"] as? Int64 == size) else {
                throw LocalModelError.invalidManifest
            }
            return .init(path: path, bytes: size, sha256: lfs?["oid"] as? String,
                         gitBlobID: lfs == nil ? item["oid"] as? String : nil)
        }
        let config = try await metadata(at: hubURL(parts + ["resolve", sha, "config.json"]))
        let architecture = try modelType(of: config.data)
        let license = (object["cardData"] as? [String: Any])?["license"] as? String ?? "Not declared"
        let descriptor = LocalModelDescriptor(repository: canonical, revision: sha, architecture: architecture,
                                              license: String(license.prefix(120)), files: files)
        try descriptor.validate()
        return descriptor
    }

    private func modelType(of data: Data) throws -> String {
        guard let config = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let architecture = config["model_type"] as? String else { throw LocalModelError.invalidManifest }
        return architecture
    }

    private func metadata(at url: URL) async throws -> (data: Data, response: HTTPURLResponse) {
        try await connection {
            let (bytes, response) = try await session.bytes(from: url)
            let http = try Self.check(response)
            var data = Data()
            for try await byte in bytes {
                guard data.count < 2 * 1024 * 1024 else { throw LocalModelError.invalidManifest }
                data.append(byte)
            }
            return (data, http)
        }
    }

    public func download(_ descriptor: LocalModelDescriptor, progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        try descriptor.validate()
        let directory = try snapshot(repository: descriptor.repository, revision: descriptor.revision)
        try locked {
            guard downloading.insert(directory).inserted else { throw LocalModelError.engine }
        }
        defer { _ = locked { downloading.remove(directory) } }
        if (try? readyDirectory(repository: descriptor.repository, revision: descriptor.revision)) != nil { return }
        do {
            try ensureDirectory(root)
            try ensureDirectory(directory.deletingLastPathComponent())
            try ensureDirectory(directory)
            let manifest = directory.appendingPathComponent("ready.json")
            if (try? fs.attributesOfItem(atPath: manifest.path)) != nil { try fs.removeItem(at: manifest) }
            var received: Int64 = 0, remaining: [LocalModelFile] = []
            for file in descriptor.files {
                try Task.checkCancellation()
                let target = directory.appendingPathComponent(file.path)
                if try verified(file, at: target) { received += file.bytes }
                else { remaining.append(file) }
            }
            let total = descriptor.bytes
            progress(received, total)
            if let capacity = availableBytes(in: directory), capacity < total - received { throw LocalModelError.noSpace }
            for file in remaining {
                try Task.checkCancellation()
                let target = directory.appendingPathComponent(file.path)
                let offset = received
                let temp = fs.temporaryDirectory.appendingPathComponent("SelectionTranslator-\(UUID().uuidString).download")
                defer { try? fs.removeItem(at: temp) }
                let transfer = Download(destination: temp, limit: file.bytes) { bytes in progress(offset + bytes, total) }
                let url = hubURL(repositoryParts(descriptor.repository) + ["resolve", descriptor.revision, file.path])
                try await connection { try await transfer.fetch(url) }
                guard try verified(file, at: temp) else { throw LocalModelError.integrity }
                if (try? fs.attributesOfItem(atPath: target.path)) != nil { try fs.removeItem(at: target) }
                try fs.moveItem(at: temp, to: target)
                received += file.bytes
                progress(received, total)
            }
            try Task.checkCancellation()
            try checkFiles(descriptor, in: directory)
            try checkIndex(descriptor, in: directory)
            try Task.checkCancellation()
            try JSONEncoder().encode(descriptor).write(to: manifest, options: .atomic)
        } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {
            throw LocalModelError.noSpace
        }
    }

    public func readyDirectory(repository: ModelRepository, revision: String) throws -> URL {
        let directory = try snapshot(repository: repository, revision: revision)
        let descriptor = try readManifest(in: directory)
        guard descriptor.repository == repository, descriptor.revision == revision else { throw LocalModelError.integrity }
        return directory
    }

    public func installed() -> [LocalModelDescriptor] {
        guard isDirectory(root) else { return [] }
        return directories(in: root).flatMap { repo in directories(in: repo).compactMap { directory in
            guard let descriptor = try? readManifest(in: directory), descriptor.revision == directory.lastPathComponent,
                  storageKey(for: descriptor.repository) == repo.lastPathComponent else { return nil }
            return descriptor
        } }.sorted { $0.created > $1.created }
    }

    public func delete(_ descriptor: LocalModelDescriptor) throws {
        let directory = try snapshot(repository: descriptor.repository, revision: descriptor.revision)
        try locked {
            guard !downloading.contains(directory) else { throw LocalModelError.engine }
            guard isDirectory(root), isDirectory(directory.deletingLastPathComponent()), isDirectory(directory) else {
                throw LocalModelError.notDownloaded
            }
            try fs.removeItem(at: directory)
        }
    }

    private func snapshot(repository: ModelRepository, revision: String) throws -> URL {
        _ = try ModelRepository(repository.id)
        guard ModelRepository.validRevision(revision) else { throw LocalModelError.invalidManifest }
        return root.appendingPathComponent(storageKey(for: repository), isDirectory: true)
            .appendingPathComponent(revision, isDirectory: true)
    }

    private func storageKey(for repository: ModelRepository) -> String {
        SHA256.hash(data: Data(repository.id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func readManifest(in directory: URL) throws -> LocalModelDescriptor {
        let manifest = directory.appendingPathComponent("ready.json")
        guard isDirectory(root), isDirectory(directory.deletingLastPathComponent()), isDirectory(directory),
              let size = regularSize(manifest), size <= 1024 * 1024 else { throw LocalModelError.notDownloaded }
        guard let descriptor = try? JSONDecoder().decode(LocalModelDescriptor.self, from: Data(contentsOf: manifest)) else {
            throw LocalModelError.integrity
        }
        try descriptor.validate()
        do { try checkFiles(descriptor, in: directory) }
        catch { throw LocalModelError.integrity }
        return descriptor
    }

    private func checkFiles(_ descriptor: LocalModelDescriptor, in directory: URL) throws {
        // The runtime discovers safetensors by directory enumeration; reject
        // unexpected files so it cannot load something outside the manifest.
        let expected = Set(descriptor.files.map(\.path))
        var names = Set(try fs.contentsOfDirectory(atPath: directory.path)).subtracting(["ready.json"])
        if regularSize(directory.appendingPathComponent(".DS_Store")) != nil { names.remove(".DS_Store") }
        guard names == expected,
              descriptor.files.allSatisfy({ regularSize(directory.appendingPathComponent($0.path)) == $0.bytes }),
              let config = descriptor.files.first(where: { $0.path == "config.json" }), config.bytes <= 2 * 1024 * 1024,
              try modelType(of: Data(contentsOf: directory.appendingPathComponent("config.json"))) == descriptor.architecture else {
            throw LocalModelError.integrity
        }
    }

    private func checkIndex(_ descriptor: LocalModelDescriptor, in directory: URL) throws {
        let weights = Set(descriptor.files.filter { $0.path.hasSuffix(".safetensors") }.map(\.path))
        let indices = descriptor.files.filter { $0.path.hasSuffix(".safetensors.index.json") }
        guard let index = indices.first else {
            if weights.count > 1 { throw LocalModelError.invalidManifest }
            return
        }
        guard indices.count == 1, index.bytes <= 16 * 1024 * 1024,
              let object = try JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(index.path))) as? [String: Any],
              let weightsByTensor = object["weight_map"] as? [String: String],
              Set(weightsByTensor.values) == weights else { throw LocalModelError.invalidManifest }
    }

    private func verified(_ file: LocalModelFile, at url: URL) throws -> Bool {
        guard regularSize(url) == file.bytes else { return false }
        guard let checksum = file.sha256 ?? file.gitBlobID else { return true }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256(), git = Insecure.SHA1()
        if file.sha256 == nil { git.update(data: Data("blob \(file.bytes)\u{0}".utf8)) }
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            if file.sha256 != nil { hash.update(data: data) } else { git.update(data: data) }
        }
        let digest = file.sha256 != nil ? Array(hash.finalize()) : Array(git.finalize())
        return digest.map { String(format: "%02x", $0) }.joined() == checksum
    }

    private func availableBytes(in directory: URL) -> Int64? {
        if let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
           capacity > 0 { return capacity }
        // The privileged/purgeable-space estimate can be unavailable or zero
        // even when the filesystem reports several GB of ordinary free space.
        return (try? fs.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber)?.int64Value
    }

    private func regularSize(_ url: URL) -> Int64? {
        guard let attrs = try? fs.attributesOfItem(atPath: url.path), attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (attrs[.size] as? NSNumber)?.int64Value
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? fs.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    private func ensureDirectory(_ url: URL) throws {
        if (try? fs.attributesOfItem(atPath: url.path)) == nil { try fs.createDirectory(at: url, withIntermediateDirectories: true) }
        guard isDirectory(url) else { throw LocalModelError.integrity }
    }

    private func directories(in url: URL) -> [URL] {
        (try? fs.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).filter(isDirectory)) ?? []
    }

    private static func check(_ response: URLResponse?) throws -> HTTPURLResponse {
        guard let response = response as? HTTPURLResponse else { throw LocalModelError.download(0) }
        guard response.statusCode == 200 else { throw LocalModelError.download(response.statusCode) }
        return response
    }

    private func connection<T>(_ operation: () async throws -> T) async throws -> T {
        do { return try await operation() }
        catch let error as URLError {
            if Task.isCancelled || error.code == .cancelled { throw CancellationError() }
            throw LocalModelError.connection(error.code.rawValue)
        }
    }

    private func locked<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try operation()
    }
}
