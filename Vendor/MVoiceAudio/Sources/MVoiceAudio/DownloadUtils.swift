import CoreML
import Foundation
import OSLog

/// HuggingFace model downloader using URLSession
public class DownloadUtils {

    private static let logger = AppLogger(category: "DownloadUtils")

    /// Shared URLSession with registry and proxy configuration
    public static let sharedSession: URLSession = URLSession(
        configuration: ModelRegistry.configuredSession().configuration,
        delegate: HuggingFaceRedirectDelegate(),
        delegateQueue: nil
    )

    /// Get HuggingFace token from environment if available.
    /// Supports multiple env vars for compatibility with different HuggingFace tools:
    /// - HF_TOKEN: Official HuggingFace CLI
    /// - HUGGING_FACE_HUB_TOKEN: Python huggingface_hub library
    /// - HUGGINGFACEHUB_API_TOKEN: LangChain and older integrations
    private static var huggingFaceToken: String? {
        ProcessInfo.processInfo.environment["HF_TOKEN"]
            ?? ProcessInfo.processInfo.environment["HUGGING_FACE_HUB_TOKEN"]
            ?? ProcessInfo.processInfo.environment["HUGGINGFACEHUB_API_TOKEN"]
    }

    /// Create a URLRequest with optional auth header and timeout
    private static func authorizedRequest(
        url: URL, timeout: TimeInterval = DownloadConfig.default.timeout
    ) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if HuggingFaceRedirectDelegate.permitsAuthorization(for: url), let token = huggingFaceToken {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// Fetch data from a URL with HuggingFace authentication if available
    /// Use this for API calls that need auth tokens for private repos or higher rate limits
    public static func fetchWithAuth(from url: URL) async throws -> (Data, URLResponse) {
        let request = authorizedRequest(url: url)
        return try await sharedSession.data(for: request)
    }

    /// Remote API paths must remain relative, with no traversal or empty components.
    private static func validateRemotePath(_ path: String) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !(path as NSString).isAbsolutePath,
            !path.contains("\0"),
            components.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." })
        else {
            throw HuggingFaceDownloadError.invalidRemotePath(path: path)
        }
    }

    /// Check the standardized destination and inspect existing components before filesystem writes.
    private static func validatedDestination(for path: String, in repoPath: URL) throws -> URL {
        try validateRemotePath(path)
        let repoRoot = repoPath.standardizedFileURL
        let destination = repoRoot.appendingPathComponent(path).standardizedFileURL
        let root = repoRoot.pathComponents
        let target = destination.pathComponents
        guard target.count > root.count, target.starts(with: root) else {
            throw HuggingFaceDownloadError.invalidRemotePath(path: path)
        }

        // A missing destination prevents Foundation from resolving symlinks in its parent path.
        var componentURL = repoRoot
        for component in target.dropFirst(root.count) {
            componentURL.appendPathComponent(component)
            let attributes: [FileAttributeKey: Any]
            do {
                attributes = try FileManager.default.attributesOfItem(atPath: componentURL.path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                break
            }
            if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
                throw HuggingFaceDownloadError.invalidRemotePath(path: path)
            }
        }
        return destination
    }

    /// Validate that response data is JSON, not HTML error page
    /// HuggingFace sometimes returns 200 OK with HTML error pages during rate limiting/timeouts
    private static func validateJSONResponse(_ data: Data, path: String) throws {
        // Check if response starts with HTML markers
        if let responseString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if responseString.hasPrefix("<") || responseString.lowercased().contains("<!doctype html") {
                let snippet = String(responseString.prefix(100))
                throw HuggingFaceDownloadError.htmlErrorResponse(path: path, snippet: snippet)
            }
        }
    }

    public enum HuggingFaceDownloadError: LocalizedError {
        case invalidResponse
        case invalidRemotePath(path: String)
        case rateLimited(statusCode: Int, message: String)
        case downloadFailed(path: String, underlying: Error)
        case modelNotFound(path: String)
        case htmlErrorResponse(path: String, snippet: String)

        public var errorDescription: String? {
            switch self {
            case .invalidRemotePath(let path):
                return "Invalid remote model path: \(path)"
            case .invalidResponse:
                return "Received an invalid response from Hugging Face."
            case .rateLimited(_, let message):
                return "Hugging Face rate limit encountered: \(message)"
            case .downloadFailed(let path, let underlying):
                return "Failed to download \(path): \(underlying.localizedDescription)"
            case .htmlErrorResponse(let path, let snippet):
                return "HuggingFace returned HTML instead of JSON for \(path) (rate limit or server issue): \(snippet)"
            case .modelNotFound(let path):
                return "Model file not found: \(path)"
            }
        }
    }

    /// Download configuration

    /// Phase of a model download operation.
    public enum DownloadPhase: Sendable {
        /// Listing files from the remote repository.
        case listing
        /// Downloading model files. `completedFiles` / `totalFiles` track per-file progress.
        case downloading(completedFiles: Int, totalFiles: Int)
        /// Compiling CoreML models after download.
        case compiling(modelName: String)
    }

    /// Progress snapshot passed to ``ProgressHandler`` closures.
    public struct DownloadProgress: Sendable {
        /// Fraction complete in [0, 1].
        public let fractionCompleted: Double
        /// Current phase of the operation.
        public let phase: DownloadPhase

        public init(fractionCompleted: Double, phase: DownloadPhase) {
            self.fractionCompleted = fractionCompleted
            self.phase = phase
        }
    }

    /// Callback type for download progress reporting.
    ///
    /// Called on an unspecified queue. If you need to update UI, dispatch to
    /// the main actor inside your handler.
    public typealias ProgressHandler = @Sendable (DownloadProgress) -> Void

    public struct DownloadConfig: Sendable {
        public let timeout: TimeInterval

        public init(timeout: TimeInterval = 1800) {  // 30 minutes for large models
            self.timeout = timeout
        }

        public static let `default` = DownloadConfig()
    }

    public static func loadModels(
        _ repo: Repo,
        modelNames: [String],
        directory: URL,
        computeUnits: MLComputeUnits = .cpuAndNeuralEngine,
        variant: String? = nil,
        progressHandler: ProgressHandler? = nil
    ) async throws -> [String: MLModel] {
        await SystemInfo.logOnce(using: logger)
        do {
            return try await loadModelsOnce(
                repo, modelNames: modelNames,
                directory: directory, computeUnits: computeUnits, variant: variant,
                progressHandler: progressHandler)
        } catch {
            logger.warning("First load failed: \(error.localizedDescription)")
            logger.info("Deleting cache and re-downloading…")
            let repoPath = directory.appendingPathComponent(repo.folderName)
            try? FileManager.default.removeItem(at: repoPath)

            return try await loadModelsOnce(
                repo, modelNames: modelNames,
                directory: directory, computeUnits: computeUnits, variant: variant,
                progressHandler: progressHandler)
        }
    }

    public static func clearModelCache(forRepo repo: Repo, directory: URL) {
        let repoPath = directory.appendingPathComponent(repo.folderName)
        try? FileManager.default.removeItem(at: repoPath)
    }

    /// Remove all downloaded models and caches.
    ///
    /// Clears both cache locations:
    /// - `~/Library/Application Support/<ModelCacheLocation.modelsRelativePath>/` (ASR, VAD, Diarization)
    /// - `~/.cache/<ModelCacheLocation.ttsCacheFolderName>/Models/` (TTS)
    public static func clearAllModelCaches() {
        let fm = FileManager.default

        // ASR, VAD, Diarization models
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let modelsDir = appSupport.appendingPathComponent(ModelCacheLocation.modelsRelativePath)
            try? fm.removeItem(at: modelsDir)
        }

        // TTS models (Kokoro, PocketTTS)
        #if os(macOS)
        let home = fm.homeDirectoryForCurrentUser
        let ttsCache = home.appendingPathComponent(".cache").appendingPathComponent(ModelCacheLocation.ttsCacheFolderName).appendingPathComponent("Models")
        try? fm.removeItem(at: ttsCache)
        #else
        if let cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let ttsCache = cacheDir.appendingPathComponent(ModelCacheLocation.ttsCacheFolderName).appendingPathComponent("Models")
            try? fm.removeItem(at: ttsCache)
        }
        #endif

        logger.info("All model caches cleared")
    }

    private static func loadModelsOnce(
        _ repo: Repo,
        modelNames: [String],
        directory: URL,
        computeUnits: MLComputeUnits = .cpuAndNeuralEngine,
        variant: String? = nil,
        progressHandler: ProgressHandler? = nil
    ) async throws -> [String: MLModel] {
        await SystemInfo.logOnce(using: logger)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let repoPath = directory.appendingPathComponent(repo.folderName)
        let requiredModels = ModelNames.getRequiredModelNames(for: repo, variant: variant)
        let allModelsExist = requiredModels.allSatisfy { model in
            let modelPath = repoPath.appendingPathComponent(model)
            return FileManager.default.fileExists(atPath: modelPath.path)
        }

        if !allModelsExist {
            logger.info("Models not found in cache at \(repoPath.path)")
            try await downloadRepo(repo, to: directory, variant: variant, progressHandler: progressHandler)
        } else {
            logger.info("Found \(repo.folderName) locally, no download needed")
            progressHandler?(
                DownloadProgress(fractionCompleted: 0.5, phase: .downloading(completedFiles: 0, totalFiles: 0)))
        }

        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        config.allowLowPrecisionAccumulationOnGPU = true

        var models: [String: MLModel] = [:]
        for (index, name) in modelNames.enumerated() {
            let modelPath = repoPath.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: modelPath.path) else {
                throw CocoaError(
                    .fileNoSuchFile,
                    userInfo: [
                        NSFilePathErrorKey: modelPath.path,
                        NSLocalizedDescriptionKey: "Model file not found: \(name)",
                    ])
            }

            var isDirectory: ObjCBool = false
            guard
                FileManager.default.fileExists(atPath: modelPath.path, isDirectory: &isDirectory),
                isDirectory.boolValue
            else {
                throw CocoaError(
                    .fileReadCorruptFile,
                    userInfo: [
                        NSFilePathErrorKey: modelPath.path,
                        NSLocalizedDescriptionKey: "Model path is not a directory: \(name)",
                    ])
            }

            let coremlDataPath = modelPath.appendingPathComponent("coremldata.bin")
            guard FileManager.default.fileExists(atPath: coremlDataPath.path) else {
                logger.error("Missing coremldata.bin in \(name)")
                throw CocoaError(
                    .fileReadCorruptFile,
                    userInfo: [
                        NSFilePathErrorKey: coremlDataPath.path,
                        NSLocalizedDescriptionKey: "Missing coremldata.bin in model: \(name)",
                    ])
            }

            progressHandler?(
                DownloadProgress(
                    fractionCompleted: 0.5 + 0.5 * Double(index) / Double(modelNames.count),
                    phase: .compiling(modelName: name)
                ))

            let start = Date()
            let model = try MLModel(contentsOf: modelPath, configuration: config)
            let elapsed = Date().timeIntervalSince(start)

            models[name] = model

            let ms = elapsed * 1000
            let formatted = String(format: "%.2f", ms)
            logger.info("Compiled model \(name) in \(formatted) ms :: \(SystemInfo.summary())")
        }

        progressHandler?(DownloadProgress(fractionCompleted: 1.0, phase: .compiling(modelName: "")))
        return models
    }

    /// Download a HuggingFace repository using URLSession (does not load models)
    public static func downloadRepo(
        _ repo: Repo,
        to directory: URL,
        variant: String? = nil,
        progressHandler: ProgressHandler? = nil
    ) async throws {
        logger.info("Downloading \(repo.folderName) from HuggingFace...")

        // mVoice: the file list comes from the pinned manifest inside the signed app, not from
        // the server listing. A repo without a manifest is refused before any request or write.
        let manifest = try ModelIntegrity.manifest(for: repo)
        progressHandler?(DownloadProgress(fractionCompleted: 0.0, phase: .listing))

        let repoPath = directory.appendingPathComponent(repo.folderName)
        try FileManager.default.createDirectory(at: repoPath, withIntermediateDirectories: true)

        let requiredModels = ModelNames.getRequiredModelNames(for: repo, variant: variant)
        let subPath = repo.subPath  // e.g., "160ms" for parakeetEou160

        let revision = ModelIntegrity.revision(manifest, forBaseURL: ModelRegistry.baseURL)
        let filesToDownload: [ModelIntegrity.File] = manifest.files
        for file in filesToDownload {
            try validateRemotePath(file.path)
            if let sub = subPath, !file.path.hasPrefix("\(sub)/") {
                throw ModelIntegrity.IntegrityError.unexpectedFile(repo: repo.rawValue, path: file.path)
            }
        }
        logger.info("Found \(filesToDownload.count) files to download at revision \(revision)")

        // Byte-weighted progress from the manifest sizes.
        let totalBytes: Int64 = manifest.totalBytes
        var completedBytes: Int64 = 0

        // Download each file
        for (index, file) in filesToDownload.enumerated() {
            // Strip subPath prefix when saving locally
            var localPath = file.path
            if let sub = subPath, file.path.hasPrefix("\(sub)/") {
                localPath = String(file.path.dropFirst(sub.count + 1))
            }
            let destPath = try validatedDestination(for: localPath, in: repoPath)

            // Skip if already exists
            if FileManager.default.fileExists(atPath: destPath.path) {
                completedBytes += file.size
                continue
            }

            // Create parent directory
            try FileManager.default.createDirectory(
                at: destPath.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            _ = try validatedDestination(for: localPath, in: repoPath)

            // HuggingFace returns 500 for 0-byte files — create empty file locally
            if file.size == 0 {
                FileManager.default.createFile(atPath: destPath.path, contents: Data())
                continue
            }

            // Download file (use original path for HuggingFace URL)
            let encodedFilePath =
                file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path
            let fileURL = try ModelRegistry.resolveModel(repo.remotePath, encodedFilePath, revision: revision)
            let request = authorizedRequest(url: fileURL)

            let tempFileURL: URL
            let httpResponse: HTTPURLResponse

            if let handler = progressHandler {
                let baseBytes = completedBytes
                let fileCount = filesToDownload.count
                let totalBytesSnapshot = totalBytes
                (tempFileURL, httpResponse) = try await downloadWithProgress(
                    request: request,
                    onProgress: { bytesWritten, _ in
                        guard totalBytesSnapshot > 0 else { return }
                        let current = baseBytes + bytesWritten
                        // Download phase occupies 0.0–0.5 of the overall range.
                        let fraction = 0.5 * Double(current) / Double(totalBytesSnapshot)
                        handler(
                            DownloadProgress(
                                fractionCompleted: min(fraction, 0.5),
                                phase: .downloading(completedFiles: index, totalFiles: fileCount)
                            ))
                    }
                )
            } else {
                let (url, response) = try await sharedSession.download(for: request)
                guard let resp = response as? HTTPURLResponse else {
                    throw HuggingFaceDownloadError.invalidResponse
                }
                tempFileURL = url
                httpResponse = resp
            }

            // Validate response
            if httpResponse.statusCode == 429 || httpResponse.statusCode == 503 {
                try? FileManager.default.removeItem(at: tempFileURL)
                throw HuggingFaceDownloadError.rateLimited(
                    statusCode: httpResponse.statusCode,
                    message: "Rate limited while downloading \(file.path)")
            }

            guard (200..<300).contains(httpResponse.statusCode) else {
                try? FileManager.default.removeItem(at: tempFileURL)
                throw HuggingFaceDownloadError.downloadFailed(
                    path: file.path,
                    underlying: NSError(domain: "HTTP", code: httpResponse.statusCode)
                )
            }

            // Recheck after the network wait in case existing filesystem components changed.
            do {
                _ = try validatedDestination(for: localPath, in: repoPath)
            } catch {
                try? FileManager.default.removeItem(at: tempFileURL)
                throw error
            }

            // mVoice: size and SHA-256 are checked while the file is still in the temporary
            // download location; a mismatch deletes it and nothing reaches the models folder.
            do {
                try ModelIntegrity.installVerified(tempFileURL, expected: file, to: destPath)
            } catch {
                logger.error("Integrity check failed for \(repo.rawValue)/\(file.path): \(error.localizedDescription)")
                throw error
            }

            completedBytes += file.size

            if (index + 1) % 10 == 0 || index == filesToDownload.count - 1 {
                logger.info("Downloaded \(index + 1)/\(filesToDownload.count) files")
            }

            progressHandler?(
                DownloadProgress(
                    fractionCompleted: totalBytes > 0
                        ? 0.5 * Double(completedBytes) / Double(totalBytes)
                        : 0.5 * Double(index + 1) / Double(filesToDownload.count),
                    phase: .downloading(completedFiles: index + 1, totalFiles: filesToDownload.count)
                ))
        }

        // Verify required models are present
        for model in requiredModels {
            let modelPath = repoPath.appendingPathComponent(model)
            guard FileManager.default.fileExists(atPath: modelPath.path) else {
                throw HuggingFaceDownloadError.modelNotFound(path: model)
            }
        }

        logger.info("Downloaded all required models for \(repo.folderName)")
    }

    // MARK: - Delegate-based download with per-byte progress

    /// Download a single file using a delegate to get byte-level progress.
    ///
    /// This is a pure transport helper — the caller is responsible for validating
    /// the HTTP status and moving the temporary file to its final destination.
    ///
    /// - Parameters:
    ///   - request: The URLRequest to download.
    ///   - onProgress: Called with `(totalBytesWritten, totalBytesExpected)` as data arrives.
    /// - Returns: The temporary file URL and HTTP response.
    private static func downloadWithProgress(
        request: URLRequest,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> (URL, HTTPURLResponse) {
        let taskHolder = DownloadTaskHolder()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let delegate = DownloadProgressDelegate(
                    onProgress: onProgress,
                    completion: { continuation.resume(with: $0) }
                )
                let session = URLSession(
                    configuration: sharedSession.configuration,
                    delegate: delegate,
                    delegateQueue: nil
                )
                delegate.session = session

                let task = session.downloadTask(with: request)
                taskHolder.setTask(task)
                task.resume()
            }
        } onCancel: {
            taskHolder.cancel()
        }
    }

    /// Download a specific subdirectory from a HuggingFace repository.
    ///
    /// Use this for optional model components that aren't part of the required model set
    /// (e.g., the Mimi encoder for PocketTTS voice cloning).
    ///
    /// - Parameters:
    ///   - repo: The HuggingFace repository.
    ///   - subdirectory: Path within the repo to download (e.g. `"mimi_encoder.mlmodelc"`).
    ///   - repoDirectory: Local directory corresponding to the repo root.
    ///     Files are saved at `repoDirectory/<remote_path>`.
    public static func downloadSubdirectory(
        _ repo: Repo,
        subdirectory: String,
        to repoDirectory: URL
    ) async throws {
        // mVoice: no manifest, no download.
        let manifest = try ModelIntegrity.manifest(for: repo)
        let revision = ModelIntegrity.revision(manifest, forBaseURL: ModelRegistry.baseURL)
        var filesToDownload: [(path: String, size: Int)] = []

        func listFiles(at path: String) async throws {
            let dirURL = try ModelRegistry.apiModels(repo.remotePath, "tree/main/\(path)")
            let (dirData, response) = try await fetchWithAuth(from: dirURL)
            if let httpResponse = response as? HTTPURLResponse,
                httpResponse.statusCode == 429 || httpResponse.statusCode == 503
            {
                throw HuggingFaceDownloadError.rateLimited(
                    statusCode: httpResponse.statusCode,
                    message: "Rate limited while listing files in \(path)")
            }

            // Validate that response is JSON, not HTML error page
            try validateJSONResponse(dirData, path: path)

            guard let items = try JSONSerialization.jsonObject(with: dirData) as? [[String: Any]] else {
                throw HuggingFaceDownloadError.invalidResponse
            }
            for item in items {
                guard let itemPath = item["path"] as? String,
                    let itemType = item["type"] as? String
                else { continue }

                try validateRemotePath(itemPath)

                if itemType == "directory" {
                    try await listFiles(at: itemPath)
                } else if itemType == "file" {
                    let fileSize = item["size"] as? Int ?? -1
                    filesToDownload.append((path: itemPath, size: fileSize))
                }
            }
        }

        try validateRemotePath(subdirectory)
        try await listFiles(at: subdirectory)
        logger.info("Found \(filesToDownload.count) files in \(subdirectory)")

        for (index, file) in filesToDownload.enumerated() {
            let destPath = try validatedDestination(for: file.path, in: repoDirectory)
            guard let expected = manifest.file(at: file.path) else {
                throw ModelIntegrity.IntegrityError.unexpectedFile(repo: repo.rawValue, path: file.path)
            }

            if FileManager.default.fileExists(atPath: destPath.path) {
                continue
            }

            try FileManager.default.createDirectory(
                at: destPath.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            _ = try validatedDestination(for: file.path, in: repoDirectory)

            if expected.size == 0 {
                FileManager.default.createFile(atPath: destPath.path, contents: Data())
                continue
            }

            let encodedPath =
                file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path
            let fileURL = try ModelRegistry.resolveModel(repo.remotePath, encodedPath, revision: revision)
            let request = authorizedRequest(url: fileURL)

            let (tempURL, response) = try await sharedSession.download(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw HuggingFaceDownloadError.invalidResponse
            }

            if httpResponse.statusCode == 429 || httpResponse.statusCode == 503 {
                throw HuggingFaceDownloadError.rateLimited(
                    statusCode: httpResponse.statusCode,
                    message: "Rate limited while downloading \(file.path)")
            }

            guard (200..<300).contains(httpResponse.statusCode) else {
                throw HuggingFaceDownloadError.downloadFailed(
                    path: file.path,
                    underlying: NSError(domain: "HTTP", code: httpResponse.statusCode)
                )
            }

            _ = try validatedDestination(for: file.path, in: repoDirectory)
            try ModelIntegrity.installVerified(tempURL, expected: expected, to: destPath)

            if (index + 1) % 5 == 0 || index == filesToDownload.count - 1 {
                logger.info("Downloaded \(index + 1)/\(filesToDownload.count) \(subdirectory) files")
            }
        }

        logger.info("Downloaded \(subdirectory) from \(repo.folderName)")
    }

    /// Fetch a single file from HuggingFace with retry
    public static func fetchHuggingFaceFile(
        from url: URL,
        description: String,
        maxAttempts: Int = 4,
        minBackoff: TimeInterval = 1.0
    ) async throws -> Data {
        var lastError: Error?
        let request = authorizedRequest(url: url)

        for attempt in 1...maxAttempts {
            do {
                let (data, response) = try await sharedSession.data(for: request)

                guard let httpResponse = response as? HTTPURLResponse else {
                    throw HuggingFaceDownloadError.invalidResponse
                }

                if httpResponse.statusCode == 429 || httpResponse.statusCode == 503 {
                    throw HuggingFaceDownloadError.rateLimited(
                        statusCode: httpResponse.statusCode,
                        message: "HTTP \(httpResponse.statusCode)"
                    )
                }

                guard (200..<300).contains(httpResponse.statusCode) else {
                    throw HuggingFaceDownloadError.invalidResponse
                }

                return data

            } catch {
                lastError = error
                if attempt < maxAttempts {
                    let backoffSeconds = pow(2.0, Double(attempt - 1)) * minBackoff
                    logger.warning(
                        "Download attempt \(attempt) for \(description) failed: \(error.localizedDescription). Retrying in \(String(format: "%.1f", backoffSeconds))s."
                    )
                    try await Task.sleep(nanoseconds: UInt64(backoffSeconds * 1_000_000_000))
                }
            }
        }

        throw lastError ?? HuggingFaceDownloadError.invalidResponse
    }
}

/// Strip credentials on every redirect that leaves the HTTPS Hugging Face host boundary.
private class HuggingFaceRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static func permitsAuthorization(for url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
            return false
        }
        return host == "huggingface.co" || host.hasSuffix(".huggingface.co")
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        var redirectedRequest = request
        if request.url.map({ Self.permitsAuthorization(for: $0) }) != true {
            redirectedRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(redirectedRequest)
    }
}

// MARK: - URLSession download delegate for byte-level progress

private final class DownloadTaskHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var isCancelled = false

    func setTask(_ task: URLSessionDownloadTask) {
        lock.withLock {
            if self.isCancelled {
                task.cancel()
            } else {
                self.task = task
            }
        }
    }

    func cancel() {
        lock.withLock {
            self.isCancelled = true
            self.task?.cancel()
        }
    }
}

/// Delegate-backed downloads are required for continuous `didWriteData` events.
/// Foundation's async download convenience only surfaced file-completion updates here.
private final class DownloadProgressDelegate: HuggingFaceRedirectDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    typealias Completion = @Sendable (Result<(URL, HTTPURLResponse), Error>) -> Void

    private let onProgress: @Sendable (Int64, Int64) -> Void
    private let lock = NSLock()
    private var completion: Completion?
    private var downloadResult: Result<(URL, HTTPURLResponse), Error>?
    weak var session: URLSession?

    init(
        onProgress: @escaping @Sendable (Int64, Int64) -> Void,
        completion: @escaping Completion
    ) {
        self.onProgress = onProgress
        self.completion = completion
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        guard let response = downloadTask.response as? HTTPURLResponse else {
            storeResult(.failure(DownloadUtils.HuggingFaceDownloadError.invalidResponse))
            return
        }

        do {
            let retainedURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("MVoiceAudioDownload-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: location, to: retainedURL)
            storeResult(.success((retainedURL, response)))
        } catch {
            storeResult(.failure(error))
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error {
            finish(.failure(error))
        } else {
            let result = lock.withLock { self.downloadResult }
            finish(result ?? .failure(DownloadUtils.HuggingFaceDownloadError.invalidResponse))
        }
        self.session?.finishTasksAndInvalidate()
    }

    private func storeResult(_ result: Result<(URL, HTTPURLResponse), Error>) {
        lock.withLock {
            self.downloadResult = result
        }
    }

    private func finish(_ result: Result<(URL, HTTPURLResponse), Error>) {
        let completion = lock.withLock { () -> Completion? in
            defer { self.completion = nil }
            return self.completion
        }
        completion?(result)
    }
}
