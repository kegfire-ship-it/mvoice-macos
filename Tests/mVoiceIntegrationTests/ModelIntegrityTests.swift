@testable import mVoice
import CryptoKit
import Foundation
import MVoiceAudio
import XCTest

/// Проверка подлинности моделей (находка №9): скачанный файл попадает к моделям,
/// только если совпали размер и SHA-256 из манифеста внутри приложения. Без сети.
@MainActor
final class ModelIntegrityTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        self.directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModelIntegrityTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: self.directory)
    }

    // MARK: - Совпадение

    func testMatchingFileIsMovedIntoPlace() throws {
        let payload = Data("weights".utf8)
        let downloaded = try self.write(payload, named: "download.tmp")
        let destination = self.directory.appendingPathComponent("model/weight.bin")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        try ModelIntegrity.installVerified(downloaded, expected: self.expected(for: payload), to: destination)

        XCTAssertEqual(try Data(contentsOf: destination), payload)
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloaded.path))
    }

    func testStreamingHashMatchesCryptoKitForMultiChunkFile() throws {
        // Больше одного блока чтения (4 MB), чтобы проверить потоковый подсчёт.
        let payload = Data((0..<(9 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let url = try self.write(payload, named: "big.bin")
        XCTAssertEqual(try ModelIntegrity.sha256(ofFileAt: url), Self.sha256(payload))
    }

    // MARK: - Несовпадение

    func testHashMismatchDeletesDownloadAndKeepsDestinationUntouched() throws {
        let original = Data("good".utf8)
        let tampered = Data("evil".utf8)  // тот же размер, другое содержимое
        let downloaded = try self.write(tampered, named: "download.tmp")
        let destination = try self.write(original, named: "installed.bin")

        XCTAssertThrowsError(
            try ModelIntegrity.installVerified(downloaded, expected: self.expected(for: original, path: "installed.bin"), to: destination)
        ) { error in
            XCTAssertEqual(error as? ModelIntegrity.IntegrityError, .mismatch(path: "installed.bin"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloaded.path), "подменённый файл должен быть удалён")
        XCTAssertEqual(try Data(contentsOf: destination), original, "установленная модель не должна меняться")
    }

    func testSizeMismatchIsRejectedAndNothingIsInstalled() throws {
        let expectedPayload = Data("12345".utf8)
        let downloaded = try self.write(Data("1234".utf8), named: "short.tmp")
        let destination = self.directory.appendingPathComponent("absent.bin")

        XCTAssertThrowsError(
            try ModelIntegrity.installVerified(downloaded, expected: self.expected(for: expectedPayload), to: destination)
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: downloaded.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testMismatchBecomesReadableDownloadError() {
        let error = ModelMirror.userFacing(ModelIntegrity.IntegrityError.mismatch(path: "Encoder.mlmodelc/weights/weight.bin")) as NSError
        XCTAssertEqual(error.domain, "mVoice.ModelIntegrity")
        XCTAssertFalse(error.localizedDescription.contains("weight.bin"), "пользователю — понятный текст, не путь к файлу")
        XCTAssertFalse(error.localizedDescription.isEmpty)
        let network = URLError(.timedOut)
        XCTAssertEqual((ModelMirror.userFacing(network) as? URLError)?.code, .timedOut, "прочие ошибки не подменяются")
    }

    // MARK: - Нет хэша: отказ

    func testRepoWithoutManifestIsRefused() {
        XCTAssertThrowsError(try ModelIntegrity.manifest(for: Repo.kokoro)) { error in
            XCTAssertEqual(error as? ModelIntegrity.IntegrityError, .unverifiedModel(repo: Repo.kokoro.rawValue))
        }
    }

    func testDownloadOfRepoWithoutManifestFailsBeforeAnyRequestOrWrite() async {
        let root = self.directory.appendingPathComponent("models", isDirectory: true)
        do {
            try await DownloadUtils.downloadRepo(.qwen3Asr, to: root)
            XCTFail("модель без манифеста не должна качаться")
        } catch {
            XCTAssertEqual(error as? ModelIntegrity.IntegrityError, .unverifiedModel(repo: Repo.qwen3Asr.rawValue))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testGGUFWithoutManifestIsRefused() {
        XCTAssertThrowsError(try WhisperProvider.expectedModelFile(forModelFile: "whisper-unknown-Q8_0.gguf")) { error in
            XCTAssertEqual(error as? ModelIntegrity.IntegrityError, .unverifiedModel(repo: "handy-computer/whisper-unknown-gguf"))
        }
        XCTAssertThrowsError(try WhisperProvider.expectedModelFile(forModelFile: "ggml-base.bin"))
    }

    func testFileMissingFromKnownManifestIsUnexpected() throws {
        let manifest = try ModelIntegrity.manifest(for: Repo.vad)
        XCTAssertNil(manifest.file(at: "silero-vad-unified-256ms-v6.0.0.mlmodelc/extra.bin"))
    }

    // MARK: - Все предлагаемые модели закреплены

    func testEveryOfferedCoreMLModelHasPinnedManifest() throws {
        let required: [Repo: Set<String>] = [
            .parakeet: ModelNames.ASR.requiredModels,
            .parakeetV2: ModelNames.ASR.requiredModels,
            .parakeetCtc110m: ModelNames.CTC.requiredModels,
            .vad: ModelNames.VAD.requiredModels,
            .parakeetEou160: ModelNames.ParakeetEOU.requiredModels,
        ]
        for (repo, models) in required {
            let manifest = try ModelIntegrity.manifest(for: repo)
            XCTAssertEqual(manifest.revision.count, 40, "\(repo): ревизия должна быть коммитом")
            XCTAssertFalse(manifest.files.isEmpty)
            for file in manifest.files {
                XCTAssertEqual(file.sha256.count, 64, "\(repo)/\(file.path)")
                XCTAssertTrue(file.sha256.allSatisfy(\.isHexDigit), "\(repo)/\(file.path)")
            }
            for model in models {
                let prefix = repo.subPath.map { "\($0)/\(model)" } ?? model
                XCTAssertTrue(
                    manifest.files.contains { $0.path == prefix || $0.path.hasPrefix(prefix + "/") },
                    "\(repo): в манифесте нет \(model)"
                )
            }
        }
        // В каталоге размер Parakeet приблизительный (для текста «~… MiB»), сверяем с допуском 1%.
        for (repo, descriptor) in [(Repo.parakeet, ParakeetSpeechModelCatalog.v3), (.parakeetV2, ParakeetSpeechModelCatalog.v2)] {
            let total = Double(try ModelIntegrity.manifest(for: repo).totalBytes)
            XCTAssertEqual(total, Double(descriptor.expectedDownloadBytes), accuracy: total * 0.01, "\(repo)")
        }
        XCTAssertEqual(try ModelIntegrity.manifest(for: Repo.parakeetEou160).totalBytes, SettingsStore.SpeechModel.parakeetRealtime.expectedDownloadBytes)
    }

    func testEveryOfferedGGUFModelHasPinnedHashMatchingExpectedSize() throws {
        let models = SettingsStore.SpeechModel.allCases.filter { $0.whisperModelFile != nil }
        XCTAssertTrue(models.contains(.whisperLargeTurbo))
        XCTAssertTrue(models.contains(.qwen3Asr17B))
        for model in models {
            let file = try XCTUnwrap(model.whisperModelFile)
            let expected = try WhisperProvider.expectedModelFile(forModelFile: file)
            XCTAssertEqual(expected.file.size, model.expectedDownloadBytes, "\(model)")
            XCTAssertEqual(expected.file.sha256.count, 64)
            XCTAssertEqual(expected.revision.count, 40)
        }
    }

    func testHuggingFaceUsesPinnedRevisionAndMirrorUsesMain() throws {
        let manifest = try ModelIntegrity.manifest(for: Repo.parakeet)
        XCTAssertEqual(ModelIntegrity.revision(manifest, forBaseURL: "https://huggingface.co"), manifest.revision)
        XCTAssertEqual(ModelIntegrity.revision(manifest, forBaseURL: ModelMirror.mirror), "main")

        let file = "whisper-base-Q8_0.gguf"
        let pinned = try WhisperProvider.expectedModelFile(forModelFile: file).revision
        XCTAssertEqual(
            try WhisperProvider.modelDownloadURL(forModelFile: file, base: ModelMirror.huggingFace).absoluteString,
            "https://huggingface.co/handy-computer/whisper-base-gguf/resolve/\(pinned)/\(file)"
        )
        XCTAssertEqual(
            try WhisperProvider.modelDownloadURL(forModelFile: file, base: ModelMirror.mirror).absoluteString,
            "\(ModelMirror.mirror)/handy-computer/whisper-base-gguf/resolve/main/\(file)"
        )
    }

    // MARK: - Helpers

    private func write(_ data: Data, named name: String) throws -> URL {
        let url = self.directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func expected(for data: Data, path: String = "weight.bin") -> ModelIntegrity.File {
        ModelIntegrity.File(path: path, size: Int64(data.count), sha256: Self.sha256(data))
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
