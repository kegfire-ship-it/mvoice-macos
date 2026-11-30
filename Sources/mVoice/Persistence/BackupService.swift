import Foundation

struct BackupFileVersion: Codable, Equatable {
    let major: Int
    let minor: Int

    static let current = BackupFileVersion(major: 1, minor: 0)
}

struct SettingsBackupPayload: Codable, Equatable {
    /// Retains the legacy JSON shape so settings snapshots can be restored and exported again.
    struct LegacyMeetingRecordingDefaults: Codable, Equatable {
        let isConfigured: Bool
        let mode: String
        let applicationBundleIdentifier: String?
        let applicationDisplayName: String?
        let microphoneCaptureDeviceID: String?
        let microphoneCoreAudioUID: String?
        let microphoneRole: String
        let languageCode: String?
    }

    let selectedSpeechModel: SettingsStore.SpeechModel
    let selectedWhisperLanguageCode: String?
    let selectedAppleSpeechLocaleIdentifier: String?
    // Optional legacy settings carried through the backup format.
    let meetingTranscriptionBackendID: String?
    let hotkeyShortcut: HotkeyShortcut
    // Older backup files only contain hotkeyShortcut; nil restores that legacy single shortcut.
    // swiftlint:disable:next discouraged_optional_collection
    let primaryDictationShortcuts: [HotkeyShortcut]?
    let commandModeHotkeyShortcut: HotkeyShortcut?
    let commandModeShortcutEnabled: Bool
    let commandModeSelectedModel: String?
    let commandModeSelectedProviderID: String
    let commandModeConfirmBeforeExecute: Bool
    let commandModeLinkedToGlobal: Bool
    let meetingRecordingHotkeyShortcut: HotkeyShortcut?
    let meetingRecordingShortcutEnabled: Bool?
    let cancelRecordingHotkeyShortcut: HotkeyShortcut?
    // Optional so older backup files (which predate this setting) still decode.
    let pasteLastTranscriptionHotkeyShortcut: HotkeyShortcut?
    let pasteLastTranscriptionShortcutEnabled: Bool?
    let hideFromDockAndAppSwitcher: Bool
    let showMainWindowAtLoginLaunch: Bool?
    let accentColorOption: SettingsStore.AccentColorOption
    var customAccentColorHex: String? = nil
    let transcriptionStartSound: SettingsStore.TranscriptionStartSound
    let transcriptionSoundVolume: Float
    // Independent Volume was removed, but the key is still written (always false) so backups
    // from this build decode on app versions that require it. Ignored on restore.
    let transcriptionSoundIndependentVolume: Bool?
    let enableDebugLogs: Bool
    let shareAnonymousAnalytics: Bool
    let pressAndHoldMode: Bool
    let hotkeyMode: HotkeyActivationMode?
    var holdSpaceToMute: Bool? = nil
    let enableStreamingPreview: Bool
    // Optional so backups created before incremental Parakeet finalization still decode.
    let experimentalParakeetUnifiedFinalEnabled: Bool?
    // Optional to preserve compatibility with older backups.
    let returnDictationToStartingField: Bool?
    // Optional so backups created before History performance details still decode.
    let showHistoryPerformanceMetrics: Bool?
    // Optional so backups created before the silence filter still decode.
    let skipSilentRecordingsEnabled: Bool?
    let copyTranscriptionToClipboard: Bool
    let textInsertionMode: SettingsStore.TextInsertionMode
    let spokenSendEnabled: Bool?
    let spokenSendImmediatelyEnabled: Bool?
    let spokenSendPhrase: String?
    let spokenSendKey: SettingsStore.SpokenSendKey?
    let preferredInputDeviceUID: String?
    // Optional so backups created before microphone priority ordering still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let microphonePriority: [SettingsStore.MicrophonePriorityEntry]?
    // Optional so backups created before microphone removal history still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let suppressedMicrophoneUIDs: [String]?
    let preferredOutputDeviceUID: String?
    let microphoneSelectionMode: SettingsStore.MicrophoneSelectionMode?
    let visualizerNoiseThreshold: Double
    let overlayBottomOffset: Double
    let overlayGlassOpacity: Double?
    let meetingOverlayPreference: String?
    let userTypingWPM: Int
    let saveTranscriptionHistory: Bool
    let saveAudioWithTranscriptionHistory: Bool?
    let audioHistoryBudgetGB: Double?
    let showPasteCheckAlerts: Bool?
    let weekendsDontBreakStreak: Bool
    let fillerWords: [String]
    let removeFillerWordsEnabled: Bool
    let autoConvertPunctuationEnabled: Bool?
    let literalDictationFormattingEnabled: Bool?
    let punctuationDictionaryPrefix: String?
    // swiftlint:disable:next discouraged_optional_collection
    let punctuationDictionaryRules: [SettingsStore.PunctuationDictionaryRule]?
    // Optional so backups created before spoken formatting actions still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let spokenFormattingActionRules: [SettingsStore.SpokenFormattingActionRule]?
    let gaavModeEnabled: Bool
    let gaavLowercaseFirstLetterEnabled: Bool?
    let gaavRemoveTrailingPeriodEnabled: Bool?
    let continuousDictationModeEnabled: Bool?
    let continuousDictationSpacingEnabled: Bool?
    let contextAwareCapitalizationEnabled: Bool?
    let pauseMediaDuringTranscription: Bool
    let automaticDictionaryLearningEnabled: Bool?
    let automaticDictionarySuggestionFrequency: SettingsStore.AutomaticDictionarySuggestionFrequency?
    let pronunciationMatchingEnabled: Bool?
    let vocabularyBoostingEnabled: Bool
    let customDictionaryEntries: [SettingsStore.CustomDictionaryEntry]
    let fileTranscriptionSpeakerLabelsEnabled: Bool?
    let fileTranscriptionExpectedSpeakerCount: Int?
    // Additive fields: absence in an older backup preserves current preferences.
    var meetingRecordingDefaults: LegacyMeetingRecordingDefaults? = nil
    var automaticDictionaryPromptDelay: SettingsStore.AutomaticDictionaryPromptDelay? = nil
}

struct AppBackupDocument: Codable, Equatable {
    let schemaVersion: BackupFileVersion
    let appVersion: String
    let exportedAt: Date
    let settings: SettingsBackupPayload
    let transcriptionHistory: [TranscriptionHistoryEntry]
    // Optional so backups created before pronunciation matching still decode.
    // swiftlint:disable:next discouraged_optional_collection
    let pronunciationProfiles: [PronunciationDictionaryProfile]?
}

enum BackupServiceError: LocalizedError {
    case unsupportedSchemaVersion(BackupFileVersion)
    case invalidJSON
    case operationInProgress

    var errorDescription: String? {
        switch self {
        case let .unsupportedSchemaVersion(version):
            return String(localized: "Эта резервная копия в неподдерживаемом формате (\(version.major).\(version.minor)).", locale: AppLanguage.current.locale)
        case .invalidJSON:
            return String(localized: "Выбранный файл — не резервная копия mVoice.", locale: AppLanguage.current.locale)
        case .operationInProgress:
            return String(localized: "Копия уже сохраняется или восстанавливается. Дождитесь окончания и повторите.", locale: AppLanguage.current.locale)
        }
    }
}

@MainActor
final class BackupService {
    static let shared = BackupService()

    private var operationInProgress = false

    private init() {}

    private func beginOperation() throws {
        guard !self.operationInProgress else { throw BackupServiceError.operationInProgress }
        self.operationInProgress = true
    }

    func makeBackupDocument() async throws -> AppBackupDocument {
        try self.beginOperation()
        defer { self.operationInProgress = false }
        try Task.checkCancellation()
        try await TranscriptionHistoryStore.shared.waitUntilLoaded()
        try Task.checkCancellation()
        let pronunciationProfiles = await PronunciationDictionaryStore.shared.allProfiles()
        try Task.checkCancellation()
        return AppBackupDocument(
            schemaVersion: .current,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown",
            exportedAt: Date(),
            settings: SettingsStore.shared.makeBackupPayload(),
            transcriptionHistory: TranscriptionHistoryStore.shared.makeBackupPayload(),
            pronunciationProfiles: pronunciationProfiles
        )
    }

    func encode(_ document: AppBackupDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(document)
    }

    func decode(_ data: Data) throws -> AppBackupDocument {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        do {
            let document = try decoder.decode(AppBackupDocument.self, from: data)
            try self.validate(document)
            return document
        } catch let error as BackupServiceError {
            throw error
        } catch {
            throw BackupServiceError.invalidJSON
        }
    }

    func restore(_ document: AppBackupDocument) async throws {
        try self.beginOperation()
        defer { self.operationInProgress = false }
        try Task.checkCancellation()
        try self.validate(document)
        let asr = AppServices.shared.asr
        let activityLease = try asr.beginSettingsBackupRestore()
        defer { asr.releaseExclusiveActivity(activityLease) }
        // A legacy backup represents the complete state from before voice
        // profiles existed. Restoring it must therefore clear newer profiles
        // instead of leaving them attached to restored dictionary entry IDs.
        try await PronunciationDictionaryStore.shared.replaceAllProfiles(
            document.pronunciationProfiles ?? []
        )
        // Profile replacement is a synchronous actor write once admitted. Finish
        // the matching settings/History commit even if cancellation arrives during
        // its actor hop; stopping here would leave a partially restored document.
        SettingsStore.shared.restore(from: document.settings)
        // Commit settings, History and synchronous observers together before
        // yielding to another actor, keeping the settings/History snapshot consistent.
        TranscriptionHistoryStore.shared.restore(from: document.transcriptionHistory)
        // Arm model retirement before reopening admission to the next capture.
        asr.handleSettingsBackupDidRestore()
        NotificationCenter.default.post(name: .settingsBackupDidRestore, object: nil)
    }

    func suggestedFilename(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm"
        return "mVoice_Backup_\(formatter.string(from: date)).json"
    }

    private func validate(_ document: AppBackupDocument) throws {
        guard document.schemaVersion.major == BackupFileVersion.current.major else {
            throw BackupServiceError.unsupportedSchemaVersion(document.schemaVersion)
        }
    }
}

extension Notification.Name {
    static let settingsBackupDidRestore = Notification.Name("SettingsBackupDidRestore")
}
