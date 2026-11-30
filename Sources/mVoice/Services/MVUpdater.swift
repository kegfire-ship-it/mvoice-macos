//
//  MVUpdater.swift
//  mVoice
//
//  Обновления mVoice через Sparkle 2. Лента и публичный ключ EdDSA — в Info.plist
//  (SUFeedURL, SUPublicEDKey). Приватный ключ живёт только в Связке ключей Mac,
//  публикует обновления scripts/publish-update.sh.
//

import Combine
import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class MVUpdater: NSObject, ObservableObject {
    static let shared = MVUpdater()

    /// Можно ли сейчас нажать «Проверить обновления…» (Sparkle не занят другой проверкой).
    @Published private(set) var canCheckForUpdates = false

    /// Отладочные сборки (com.kegfire.mvoice.debug) Макс собирает сам из исходников,
    /// поэтому обновляться им незачем. Для проверки обновлений в отладочной сборке
    /// запустите её с аргументом `-MVUpdaterInDebug YES`.
    static var isEnabled: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "MVUpdaterInDebug")
        #else
        return true
        #endif
    }

    #if canImport(Sparkle)
    private var controller: SPUStandardUpdaterController?
    private var cancellables: Set<AnyCancellable> = []
    #endif

    override private init() {
        super.init()
    }

    /// Запускает Sparkle: фоновая проверка по расписанию (раз в сутки) и ручная по кнопке.
    func start() {
        #if canImport(Sparkle)
        guard Self.isEnabled, self.controller == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }
            .store(in: &self.cancellables)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &self.cancellables)
        #endif
    }

    func checkForUpdates() {
        #if canImport(Sparkle)
        self.controller?.checkForUpdates(nil)
        #endif
    }

    var automaticallyChecksForUpdates: Bool {
        get {
            #if canImport(Sparkle)
            return self.controller?.updater.automaticallyChecksForUpdates ?? false
            #else
            return false
            #endif
        }
        set {
            #if canImport(Sparkle)
            self.controller?.updater.automaticallyChecksForUpdates = newValue
            #endif
        }
    }

    var lastUpdateCheckDate: Date? {
        #if canImport(Sparkle)
        return self.controller?.updater.lastUpdateCheckDate
        #else
        return nil
        #endif
    }
}
