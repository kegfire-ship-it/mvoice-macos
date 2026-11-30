import AppKit
import Combine
import SwiftUI

@MainActor
final class VoiceEngineSettingsViewModel: ObservableObject {
    let settings: SettingsStore
    private let appServices: AppServices
    private var cancellables = Set<AnyCancellable>()
    let installations = SpeechModelInstallationSnapshot.shared

    var asr: ASRService { self.appServices.asr }

    var areSpeechModelActionsBlocked: Bool {
        !self.installations.canUseModelActions
            || self.asr.isRunning
            || self.asr.deletingModelID != nil
            || self.asr.activeExclusiveActivity != nil
            || self.downloadingModel != nil
            || self.asr.hasActiveModelDownload
            || self.asr.hasActiveModelPreparation
            || self.asr.isCancellingModelPreparation
            || (!self.asr.isAsrReady && (self.asr.isDownloadingModel || self.asr.isLoadingModel))
    }

    @Published var selectedSpeechProvider: SettingsStore.SpeechModel.Provider
    @Published var previewSpeechModel: SettingsStore.SpeechModel

    var downloadingModel: SettingsStore.SpeechModel? {
        guard let modelID = self.asr.downloadingModelId else { return nil }
        return SettingsStore.SpeechModel.allCases.first { $0.id == modelID }
    }

    var downloadProgress: Double {
        self.asr.downloadProgress ?? 0.0
    }

    var isCancellingModelDownload: Bool {
        self.asr.isCancellingModelDownload
    }

    init(settings: SettingsStore, appServices: AppServices) {
        self.settings = settings
        self.appServices = appServices
        self.previewSpeechModel = settings.selectedSpeechModel
        self.selectedSpeechProvider = settings.selectedSpeechModel.provider
        appServices.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in
                    self?.objectWillChange.send()
                }
            }
            .store(in: &self.cancellables)
        self.installations.objectWillChange
            .sink { [weak self] _ in
                Task { @MainActor in self?.objectWillChange.send() }
            }
            .store(in: &self.cancellables)
    }

    func onAppear() {
        self.previewSpeechModel = self.settings.selectedSpeechModel
        self.selectedSpeechProvider = self.settings.selectedSpeechModel.provider

        self.installations.refresh()
    }

    func handleSelectedSpeechModelChange(_ newValue: SettingsStore.SpeechModel) {
        self.previewSpeechModel = newValue
        self.setSelectedSpeechProvider(newValue.provider)
    }

    func activateSpeechModel(_ model: SettingsStore.SpeechModel) {
        guard !self.areSpeechModelActionsBlocked else { return }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
            self.settings.selectedSpeechModel = model
            self.previewSpeechModel = model
            self.setSelectedSpeechProvider(model.provider)
        }
        self.asr.resetTranscriptionProvider()
        Task {
            do {
                try await self.asr.ensureAsrReady(source: .settings)
            } catch is CancellationError {
                DebugLogger.shared.info("Model activation cancelled: \(model.displayName)", source: "AISettingsView")
            } catch {
                DebugLogger.shared.error("Failed to prepare model after activation: \(error)", source: "AISettingsView")
                self.asr.errorTitle = String(localized: "Model Activation Failed")
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    /// The analyzer provider binds its locale during preparation, so a new locale needs a
    /// provider reset. Preparation downloads the locale's model when it isn't installed.
    func selectAppleSpeechLocale(_ localeIdentifier: String) {
        guard !self.areSpeechModelActionsBlocked,
              localeIdentifier != self.settings.selectedAppleSpeechLocaleIdentifier
        else { return }
        self.settings.selectedAppleSpeechLocaleIdentifier = localeIdentifier
        self.asr.resetTranscriptionProvider()
        Task {
            do {
                try await self.asr.ensureAsrReady(source: .settings)
            } catch is CancellationError {
                DebugLogger.shared.info("Apple Speech locale change cancelled: \(localeIdentifier)", source: "AISettingsView")
            } catch {
                DebugLogger.shared.error("Failed to prepare Apple Speech locale \(localeIdentifier): \(error)", source: "AISettingsView")
                self.asr.errorTitle = String(localized: "Language Change Failed")
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    func downloadSpeechModel(_ model: SettingsStore.SpeechModel, updateWeights: Bool = false, activateWhenDone: Bool = false) {
        guard !self.areSpeechModelActionsBlocked else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.asr.downloadModel(model, updateWeights: updateWeights, progressHandler: nil)
                DebugLogger.shared.info("Model download completed: \(model.displayName)", source: "VoiceEngineVM")
                if activateWhenDone {
                    // refresh() blocks model actions until the scan settles, so
                    // activating right after it was a silent no-op.
                    await self.installations.refreshAndWait()
                    self.activateSpeechModel(model)
                }
            } catch is CancellationError {
                DebugLogger.shared.info("Model download cancelled: \(model.displayName)", source: "VoiceEngineVM")
            } catch {
                DebugLogger.shared.error("Failed to download model \(model.displayName): \(error)", source: "VoiceEngineVM")
                self.asr.errorTitle = updateWeights ? String(localized: "Model Update Failed") : String(localized: "Model Download Failed")
                self.asr.errorMessage = error.localizedDescription
                self.asr.showError = true
            }
        }
    }

    func cancelSpeechModelDownload() {
        guard self.downloadingModel != nil, !self.isCancellingModelDownload else { return }
        self.asr.cancelModelDownload()
    }

    func cancelActiveModelPreparation() {
        self.asr.cancelModelPreparation()
    }

    func deleteSpeechModel(_ model: SettingsStore.SpeechModel) {
        guard !self.areSpeechModelActionsBlocked else { return }
        Task {
            await self.deleteModels(model)
        }
    }

    func isActiveSpeechModel(_ model: SettingsStore.SpeechModel) -> Bool {
        self.settings.selectedSpeechModel == model
    }

    func isSpeechModelInstalled(_ model: SettingsStore.SpeechModel) -> Bool {
        self.installations.isInstalled(modelID: model.id)
    }

    func isSpeechModelUpdateAvailable(_ model: SettingsStore.SpeechModel) -> Bool {
        self.installations.updateAvailableIDs.contains(model.id)
    }

    func speechModelDownloadSize(_ model: SettingsStore.SpeechModel) -> String {
        self.installations.latestDescriptors[model.id]?.downloadSize ?? model.downloadSize
    }

    func downloadModels() async {
        do {
            try await self.asr.ensureAsrReady(source: .settings)
        } catch is CancellationError {
            DebugLogger.shared.info("Model download cancelled", source: "AISettingsView")
        } catch {
            DebugLogger.shared.error("Failed to download models: \(error)", source: "AISettingsView")
            self.asr.errorTitle = String(localized: "Model Download Failed")
            self.asr.errorMessage = error.localizedDescription
            self.asr.showError = true
        }
    }

    func deleteModels(_ model: SettingsStore.SpeechModel? = nil) async {
        let target = model ?? self.settings.selectedSpeechModel
        do {
            try await self.asr.clearModelCache(for: target)
        } catch {
            DebugLogger.shared.error("Failed to delete model \(target.displayName): \(error)", source: "AISettingsView")
            self.asr.errorTitle = String(localized: "Model Deletion Failed")
            self.asr.errorMessage = error.localizedDescription
            self.asr.showError = true
        }
        // Inactive-model deletion must refresh its card without switching the active model.
        self.objectWillChange.send()
    }

    func setSelectedSpeechProvider(_ provider: SettingsStore.SpeechModel.Provider) {
        self.selectedSpeechProvider = provider
    }
}
