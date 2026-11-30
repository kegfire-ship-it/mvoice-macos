import MVoiceAudio
import Foundation

/// mVoice: откуда качаются модели распознавания.
///
/// Основной источник — Hugging Face, оригинальные открытые репозитории авторов
/// (FluidInference для Parakeet, handy-computer для Whisper и т.д.), без входа.
/// Запасной — зеркало mVoice: те же пути, что у Hugging Face
/// (`/api/models/<repo>/tree/main/...` и `/<repo>/resolve/main/<файл>`), поэтому
/// переключение — это только замена базового адреса. Как устроено зеркало: docs/MODEL_SOURCES.md.
nonisolated enum ModelMirror {
    static let huggingFace = "https://huggingface.co"
    static let mirror = "https://maxkegfire.com/mvoice/models"

    /// Для проверки запасного пути: `MVOICE_MODEL_PRIMARY=https://127.0.0.1:9` в окружении
    /// делает основной источник недоступным. Только в отладочной сборке и только https.
    static var primary: String {
        #if DEBUG
        let value = ProcessInfo.processInfo.environment["MVOICE_MODEL_PRIMARY"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty, URL(string: value)?.scheme?.lowercased() == "https" else {
            return self.huggingFace
        }
        return value
        #else
        return self.huggingFace
        #endif
    }

    /// Ошибка проверки подлинности модели → понятный текст для карточки загрузки.
    /// Остальные ошибки проходят как есть.
    static func userFacing(_ error: Error) -> Error {
        guard let integrityError = error as? ModelIntegrity.IntegrityError else { return error }
        let message: String
        switch integrityError {
        case .mismatch, .unexpectedFile:
            message = String(localized: "Скачанная модель не прошла проверку подлинности и удалена. Попробуйте позже.")
        case .unverifiedModel:
            message = String(localized: "Эту модель нельзя проверить в текущей версии mVoice, поэтому она не скачивается. Обновите приложение.")
        }
        return NSError(
            domain: "mVoice.ModelIntegrity",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey: message,
                NSUnderlyingErrorKey: integrityError,
                NSDebugDescriptionErrorKey: integrityError.localizedDescription,
            ]
        )
    }

    /// Порядок попыток: основной, затем зеркало.
    static var bases: [String] { [self.primary, self.mirror] }

    static func isCancellation(_ error: Error) -> Bool {
        if Task.isCancelled || error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    /// Выполняет `body` с каждым источником по очереди, пока один не сработает.
    /// Отмена не переключает источник. Перед повтором вызывается `beforeRetry` —
    /// убрать недокачанное или битое, чтобы зеркало качало заново.
    static func withFallback<T>(
        _ label: String,
        bases: [String] = ModelMirror.bases,
        beforeRetry: () -> Void = {},
        _ body: (String) async throws -> T
    ) async throws -> T {
        var lastError: Error?
        for (index, base) in bases.enumerated() {
            if index > 0 {
                DebugLogger.shared.warning(
                    "ModelMirror: \(label) — источник не сработал (\(lastError?.localizedDescription ?? "?")), пробуем \(base)",
                    source: "ModelMirror"
                )
                beforeRetry()
            }
            do {
                return try await body(base)
            } catch {
                if self.isCancellation(error) { throw error }
                lastError = error
            }
        }
        throw self.userFacing(lastError ?? URLError(.cannotFindHost))
    }

    /// Загрузка через пакет MVoiceAudio: он строит адреса от `ModelRegistry.baseURL`.
    /// Загрузки моделей идут по одной, поэтому общая настройка пакета меняется безопасно.
    static func withMVoiceAudio<T>(
        _ label: String,
        beforeRetry: () -> Void = {},
        _ body: () async throws -> T
    ) async throws -> T {
        defer { ModelRegistry.baseURL = self.primary }
        return try await self.withFallback(label, beforeRetry: beforeRetry) { base in
            ModelRegistry.baseURL = base
            return try await body()
        }
    }
}
