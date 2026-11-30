import CryptoKit
import Foundation

/// mVoice: проверка подлинности скачанных моделей.
///
/// Для каждой модели, которую предлагает mVoice, в приложение вшит манифест
/// (`ModelIntegrityManifest.swift`, генерирует `scripts/model-manifest.py`): закреплённая ревизия
/// Hugging Face и размер с SHA-256 каждого файла. Загрузчик качает ровно эти файлы и до переноса
/// в папку моделей сверяет каждый с манифестом. Не совпал — скачанное удаляется, загрузка падает
/// с понятной ошибкой. Модель без манифеста не качается совсем: подлинность нечем проверить.
public enum ModelIntegrity {
    public struct File: Sendable, Equatable {
        public let path: String
        public let size: Int64
        public let sha256: String

        public init(path: String, size: Int64, sha256: String) {
            self.path = path
            self.size = size
            self.sha256 = sha256.lowercased()
        }
    }

    public struct Manifest: Sendable, Equatable {
        /// Коммит Hugging Face, с которого сняты хэши.
        public let revision: String
        public let files: [File]

        public init(revision: String, files: [File]) {
            self.revision = revision
            self.files = files
        }

        public func file(at path: String) -> File? {
            self.files.first { $0.path == path }
        }

        public var totalBytes: Int64 {
            self.files.reduce(0) { $0 + $1.size }
        }
    }

    public enum IntegrityError: LocalizedError, Equatable {
        /// Для модели нет манифеста: проверить нечем, поэтому не качаем.
        case unverifiedModel(repo: String)
        /// Файла нет в манифесте модели.
        case unexpectedFile(repo: String, path: String)
        /// Скачанный файл отличается от ожидаемого размером или содержимым.
        case mismatch(path: String)

        public var errorDescription: String? {
            switch self {
            case .unverifiedModel(let repo):
                return "\(repo) has no pinned checksums in this version of mVoice, so it was not downloaded."
            case .unexpectedFile(let repo, let path):
                return "\(repo) offered an unexpected file \(path); the download was stopped."
            case .mismatch(let path):
                return "Downloaded file \(path) failed the integrity check and was deleted."
            }
        }
    }

    /// Манифесты по ключу `Repo.rawValue` (репозиторий[/subPath]) или репозиторию GGUF.
    public static var manifests: [String: Manifest] { self.generatedManifests }

    public static func manifest(for key: String) throws -> Manifest {
        guard let manifest = self.manifests[key] else {
            throw IntegrityError.unverifiedModel(repo: key)
        }
        return manifest
    }

    public static func manifest(for repo: Repo) throws -> Manifest {
        try self.manifest(for: repo.rawValue)
    }

    /// Hugging Face отдаёт любую ревизию — берём закреплённую. Зеркало mVoice статическое
    /// и хранит одну копию под `main`; что там те же файлы, гарантирует сверка хэшей.
    public static func revision(_ manifest: Manifest, forBaseURL baseURL: String) -> String {
        guard let host = URL(string: baseURL)?.host?.lowercased(),
            host == "huggingface.co" || host.hasSuffix(".huggingface.co")
        else { return "main" }
        return manifest.revision
    }

    public static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Сверяет размер (дёшево) и SHA-256 файла с ожидаемыми.
    public static func verify(fileAt url: URL, expected: File) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size == expected.size, try self.sha256(ofFileAt: url) == expected.sha256 else {
            throw IntegrityError.mismatch(path: expected.path)
        }
    }

    /// Проверяет скачанный во временную папку файл и только потом переносит его на место.
    /// При несовпадении временный файл удаляется, а на месте назначения ничего не появляется.
    public static func installVerified(_ downloadedURL: URL, expected: File, to destination: URL) throws {
        do {
            try self.verify(fileAt: downloadedURL, expected: expected)
        } catch {
            try? FileManager.default.removeItem(at: downloadedURL)
            throw error
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: downloadedURL, to: destination)
    }
}
