import AppKit
import ApplicationServices
import Combine
import Foundation
import ServiceManagement
import SwiftUI
#if canImport(MVoiceAudio)
import MVoiceAudio
#endif

// swiftlint:disable file_length type_body_length
final class SettingsStore: ObservableObject {
    static let microphonePriorityMigrationVersion = 4

    static let shared = SettingsStore()
    private static let automaticWhisperLanguageCode = "auto"
    private static let forcedOnboardingResetIntroducedAt = Date(timeIntervalSince1970: 1_782_091_732)
    private let defaults = UserDefaults.standard
    /// The defaults this store reads and writes (`TestHostIsolationTests` checks it is not Max's domain).
    var userDefaults: UserDefaults { self.defaults }
    private(set) var launchAtStartupEnabled = false
    private(set) var launchAtStartupErrorMessage: String?
    private(set) var launchAtStartupStatusMessage = ""

    private init() {
        SettingsKeyMigration.runOnce()
        self.migrateTranscriptionStartSoundIfNeeded()
        self.migrateTranscriptionProviderIfNeeded()
        self.ensureDebugLoggingDefaults()
        self.keepRightCommandForExistingUsersIfNeeded()
        // The new-user default key is stored in bootstrapOnboardingState, after the install is
        // classified: storing it here made every fresh install look like an existing user.
        Self.migrateModifierOnlyCancelShortcutIfNeeded(defaults: self.defaults)
        self.repairForcedOnboardingResetIfNeeded()
        self.migrateOverlayBottomOffsetTo50IfNeeded()
        Self.migrateTextInsertionModeToReliablePasteIfNeeded(defaults: self.defaults)
        self.removeRetiredKeySoundsIfNeeded()
        self.removeRetiredAIProviderSecrets()
        self.enableLaunchAtStartupOnFirstRunIfNeeded()
        self.refreshLaunchAtStartupStatus(clearError: true, logMismatch: false)
    }

    enum MicrophoneSelectionMode: String, Codable, CaseIterable, Identifiable {
        case system
        case manual

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .system:
                return String(localized: "Как в macOS", locale: AppLanguage.current.locale)
            case .manual:
                return String(localized: "Выбранный микрофон", locale: AppLanguage.current.locale)
            }
        }
    }

    struct MicrophonePriorityEntry: Codable, Hashable, Identifiable {
        let uid: String
        var name: String

        var id: String {
            self.uid
        }
    }

    /// Show the main window when macOS launches mVoice at login (default: ON, matching
    /// current behavior). When off, login launches boot silently in the menu bar. Manual
    /// launches always show the window. Default-true semantics so existing installs keep
    /// their current behavior.
    var showMainWindowAtLoginLaunch: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.showMainWindowAtLoginLaunch)
            if value == nil { return true }
            return self.defaults.bool(forKey: Keys.showMainWindowAtLoginLaunch)
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.showMainWindowAtLoginLaunch)
        }
    }

    /// Detailed anonymous analytics toggle (default: ON). The daily activity signal is always enabled.
    /// Uses default-true semantics so existing installs upgrading to analytics do not default to OFF.
    var shareDetailedAnalytics: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.shareAnonymousAnalytics)
            if value == nil { return true }
            return self.defaults.bool(forKey: Keys.shareAnonymousAnalytics)
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.shareAnonymousAnalytics)
        }
    }

    var enableDebugLogs: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.enableDebugLogs)
            if value == nil { return true }
            return self.defaults.bool(forKey: Keys.enableDebugLogs)
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.enableDebugLogs)
        }
    }

    private func ensureDebugLoggingDefaults() {
        if self.defaults.object(forKey: Keys.enableDebugLogs) == nil {
            self.defaults.set(true, forKey: Keys.enableDebugLogs)
        }
    }

    var hotkeyShortcut: HotkeyShortcut {
        get {
            self.primaryDictationShortcuts.first ?? Self.defaultPrimaryDictationShortcut
        }
        set {
            objectWillChange.send()
            let shortcuts = Self.normalizedPrimaryDictationShortcuts([newValue])
            self.storePrimaryDictationShortcuts(shortcuts)
            if let first = shortcuts.first { self.storeLegacyHotkeyShortcut(first) }
        }
    }

    var primaryDictationShortcutDisplayString: String {
        let displays = self.primaryDictationShortcuts
            .map(\.displayString)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return displays.isEmpty ? String(localized: "Выкл", locale: AppLanguage.current.locale) : displays.joined(separator: " / ")
    }

    var primaryDictationShortcuts: [HotkeyShortcut] {
        get {
            let fallback = self.legacyHotkeyShortcut
            if let data = defaults.data(forKey: Keys.primaryDictationShortcutsKey),
               let shortcuts = try? JSONDecoder().decode([HotkeyShortcut].self, from: data)
            {
                return Self.normalizedPrimaryDictationShortcuts(shortcuts)
            }
            return Self.normalizedPrimaryDictationShortcuts([fallback])
        }
        set {
            objectWillChange.send()
            let shortcuts = Self.normalizedPrimaryDictationShortcuts(newValue)
            self.storePrimaryDictationShortcuts(shortcuts)
            if let first = shortcuts.first { self.storeLegacyHotkeyShortcut(first) }
        }
    }

    /// mVoice: fn when only Apple keyboards are connected (elsewhere fn never reaches macOS),
    /// otherwise Right ⌘. Offered on the onboarding step «Клавиши»; Settings → «Сбросить» returns to it.
    static var defaultPrimaryDictationShortcut: HotkeyShortcut {
        SystemShortcuts.onlyAppleKeyboardsConnected
            ? HotkeyShortcut(keyCode: 63, modifierFlags: [], modifierKeyCodes: [63]) // fn / 🌐
            : HotkeyShortcut(keyCode: 54, modifierFlags: [], modifierKeyCodes: [54]) // Right ⌘
    }

    /// A new user gets the default stored once, on first launch, so plugging in another keyboard
    /// later never moves their dictation key on its own.
    private func storeDefaultDictationKeyForNewUserIfNeeded() {
        guard self.defaults.data(forKey: Keys.primaryDictationShortcutsKey) == nil,
              self.defaults.data(forKey: Keys.hotkeyShortcutKey) == nil,
              self.defaults.object(forKey: Keys.onboardingCompleted) as? Bool != true
        else { return }
        let shortcut = Self.defaultPrimaryDictationShortcut
        self.storePrimaryDictationShortcuts([shortcut])
        self.storeLegacyHotkeyShortcut(shortcut)
    }

    /// The default used to be Right ⌘. Someone who finished onboarding and never picked a key was
    /// running on that default: keep it, so the update does not silently move them to fn.
    private func keepRightCommandForExistingUsersIfNeeded() {
        guard self.defaults.data(forKey: Keys.primaryDictationShortcutsKey) == nil,
              self.defaults.data(forKey: Keys.hotkeyShortcutKey) == nil,
              self.defaults.object(forKey: Keys.onboardingCompleted) as? Bool == true
        else { return }
        let rightCommand = HotkeyShortcut(keyCode: 54, modifierFlags: [], modifierKeyCodes: [54])
        self.storePrimaryDictationShortcuts([rightCommand])
        self.storeLegacyHotkeyShortcut(rightCommand)
    }

    private var legacyHotkeyShortcut: HotkeyShortcut {
        if let data = defaults.data(forKey: Keys.hotkeyShortcutKey),
           let shortcut = try? JSONDecoder().decode(HotkeyShortcut.self, from: data)
        {
            return shortcut
        }
        return Self.defaultPrimaryDictationShortcut
    }

    private static func normalizedPrimaryDictationShortcuts(
        _ shortcuts: [HotkeyShortcut]
    ) -> [HotkeyShortcut] {
        var unique: [HotkeyShortcut] = []
        for shortcut in shortcuts where !shortcut.requiresModifierForRecording && !unique.contains(shortcut) {
            unique.append(shortcut)
        }
        return unique
    }

    private func storePrimaryDictationShortcuts(_ shortcuts: [HotkeyShortcut]) {
        if let data = try? JSONEncoder().encode(shortcuts) {
            self.defaults.set(data, forKey: Keys.primaryDictationShortcutsKey)
        }
    }

    private func storeLegacyHotkeyShortcut(_ shortcut: HotkeyShortcut) {
        if let data = try? JSONEncoder().encode(shortcut) {
            self.defaults.set(data, forKey: Keys.hotkeyShortcutKey)
        }
    }

    var pressAndHoldMode: Bool {
        get { self.defaults.object(forKey: Keys.hotkeyMode) != nil ? self.hotkeyMode == .hold : self.defaults.bool(forKey: Keys.pressAndHoldMode) } set { self.hotkeyMode = newValue ? .hold : .toggle }
    }

    var hotkeyMode: HotkeyActivationMode {
        get { self.defaults.string(forKey: Keys.hotkeyMode).flatMap(HotkeyActivationMode.init(rawValue:)) ?? (self.defaults.object(forKey: Keys.pressAndHoldMode) == nil ? .automatic : (self.defaults.bool(forKey: Keys.pressAndHoldMode) ? .hold : .toggle)) }
        set { objectWillChange.send(); self.defaults.set(newValue.rawValue, forKey: Keys.hotkeyMode); self.defaults.set(newValue == .hold, forKey: Keys.pressAndHoldMode) }
    }

    /// Reuses finalized Parakeet windows so long recordings only process their remaining tail at stop.
    /// Experimental and enabled by default; users can fall back to full-buffer finalization.
    var experimentalParakeetUnifiedFinalEnabled: Bool {
        get { self.defaults.object(forKey: Keys.experimentalParakeetUnifiedFinalEnabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.experimentalParakeetUnifiedFinalEnabled)
        }
    }

    /// Opt in to restoring the field captured at recording start.
    var returnDictationToStartingField: Bool {
        get { self.defaults.bool(forKey: Keys.returnDictationToStartingField) }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.returnDictationToStartingField)
        }
    }

    /// Shows ASR and AI performance details by default; users can hide them.
    var showHistoryPerformanceMetrics: Bool {
        get { self.defaults.object(forKey: Keys.showHistoryPerformanceMetrics) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.showHistoryPerformanceMetrics)
        }
    }

    /// Skips clearly silent recordings up to four seconds before invoking ASR.
    /// Opt-in so quiet speech keeps the existing transcription behavior by default.
    var skipSilentRecordingsEnabled: Bool {
        get { self.defaults.object(forKey: Keys.skipSilentRecordingsEnabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.skipSilentRecordingsEnabled)
        }
    }

    /// Direct Core Audio is the required capture backend. Legacy persisted
    /// preferences are intentionally ignored because AVAudioEngine can block or
    /// crash while audio devices are changing.
    var experimentalDirectAudioCaptureEnabled: Bool {
        true
    }

    var copyTranscriptionToClipboard: Bool {
        get { self.defaults.bool(forKey: Keys.copyTranscriptionToClipboard) }
        set { self.defaults.set(newValue, forKey: Keys.copyTranscriptionToClipboard) }
    }

    var preferredInputDeviceUID: String? {
        get { self.defaults.string(forKey: Keys.preferredInputDeviceUID) }
        set { self.defaults.set(newValue, forKey: Keys.preferredInputDeviceUID) }
    }

    var microphonePriority: [MicrophonePriorityEntry] {
        get {
            guard let data = self.defaults.data(forKey: Keys.microphonePriority),
                  let entries = try? JSONDecoder().decode([MicrophonePriorityEntry].self, from: data)
            else { return [] }
            return Self.normalizedMicrophonePriority(entries)
        }
        set {
            let entries = Self.normalizedMicrophonePriority(newValue)
            guard entries != self.microphonePriority else { return }
            objectWillChange.send()
            if let data = try? JSONEncoder().encode(entries) {
                self.defaults.set(data, forKey: Keys.microphonePriority)
            } else {
                self.defaults.removeObject(forKey: Keys.microphonePriority)
            }
            if let firstUID = entries.first?.uid {
                self.preferredInputDeviceUID = firstUID
            }
        }
    }

    var suppressedMicrophoneUIDs: Set<String> {
        get { Set(self.defaults.stringArray(forKey: Keys.suppressedMicrophoneUIDs) ?? []) }
        set {
            if newValue.isEmpty {
                self.defaults.removeObject(forKey: Keys.suppressedMicrophoneUIDs)
            } else {
                self.defaults.set(newValue.sorted(), forKey: Keys.suppressedMicrophoneUIDs)
            }
        }
    }

    var preferredOutputDeviceUID: String? {
        get { self.defaults.string(forKey: Keys.preferredOutputDeviceUID) }
        set { self.defaults.set(newValue, forKey: Keys.preferredOutputDeviceUID) }
    }

    var storedMicSelectionModeForMigration: MicrophoneSelectionMode {
        guard let rawValue = self.defaults.string(forKey: Keys.microphoneSelectionMode),
              let mode = MicrophoneSelectionMode(rawValue: rawValue)
        else { return .system }
        return mode
    }

    var hasStoredMicSelectionModeForMigration: Bool {
        self.defaults.object(forKey: Keys.microphoneSelectionMode) != nil
    }

    var microphoneSelectionMode: MicrophoneSelectionMode {
        get {
            guard let rawValue = self.defaults.string(forKey: Keys.microphoneSelectionMode),
                  let mode = MicrophoneSelectionMode(rawValue: rawValue)
            else { return .manual }
            return mode
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.microphoneSelectionMode)
        }
    }

    func recordInputDeviceSelection(_ uid: String, name: String? = nil) {
        guard uid.isEmpty == false else { return }

        var suppressedUIDs = self.suppressedMicrophoneUIDs
        suppressedUIDs.remove(uid)
        self.suppressedMicrophoneUIDs = suppressedUIDs

        var entries = self.microphonePriority.filter { $0.uid != uid }
        let existingName = self.microphonePriority.first { $0.uid == uid }?.name
        entries.insert(
            MicrophonePriorityEntry(uid: uid, name: name ?? existingName ?? "Microphone"),
            at: 0
        )
        self.microphonePriority = entries
        self.microphoneSelectionMode = .manual
    }

    func reconcileMicrophonePriority(with devices: [AudioDevice.Device]) {
        var entries = self.microphonePriority
        let preferredUID = self.preferredInputDeviceUID
        let suppressedUIDs = self.suppressedMicrophoneUIDs

        if entries.isEmpty,
           let preferredUID,
           preferredUID.isEmpty == false
        {
            let name = devices.first { $0.uid == preferredUID }?.name ?? "Ранее выбранный микрофон"
            entries.append(MicrophonePriorityEntry(uid: preferredUID, name: name))
        }

        var knownUIDs = Set(entries.map(\.uid))
        let newEntries = devices.compactMap { device -> MicrophonePriorityEntry? in
            guard suppressedUIDs.contains(device.uid) == false,
                  knownUIDs.insert(device.uid).inserted
            else { return nil }
            return MicrophonePriorityEntry(uid: device.uid, name: device.name)
        }
        if newEntries.isEmpty == false {
            // Keep the user's first choice stable while making a newly connected
            // microphone the immediate fallback. Its position remains persisted
            // when the device later disconnects. iPhone / Bluetooth / AirPlay microphones
            // wake slowly on every recording: they go to the end instead.
            let slowUIDs = Set(devices.filter(\.startsSlowly).map(\.uid))
            entries.insert(contentsOf: newEntries.filter { !slowUIDs.contains($0.uid) }, at: min(1, entries.count))
            entries.append(contentsOf: newEntries.filter { slowUIDs.contains($0.uid) })
        }

        let namesByUID = Dictionary(
            devices.map { ($0.uid, $0.name) },
            uniquingKeysWith: { current, _ in current }
        )
        entries = entries.map { entry in
            MicrophonePriorityEntry(uid: entry.uid, name: namesByUID[entry.uid] ?? entry.name)
        }
        self.microphonePriority = entries
    }

    func removeMicrophoneFromPriority(uid: String, isConnected: Bool) {
        guard uid.isEmpty == false else { return }

        var suppressedUIDs = self.suppressedMicrophoneUIDs
        if isConnected {
            suppressedUIDs.insert(uid)
        } else {
            suppressedUIDs.remove(uid)
        }
        self.suppressedMicrophoneUIDs = suppressedUIDs

        let entries = self.microphonePriority.filter { $0.uid != uid }
        self.microphonePriority = entries
        if entries.isEmpty {
            self.preferredInputDeviceUID = nil
        }
    }

    func restoreRemovedMicrophones(with devices: [AudioDevice.Device]) {
        self.suppressedMicrophoneUIDs = []
        self.reconcileMicrophonePriority(with: devices)
    }

    func reorderMicrophonePriority(fromOffsets: IndexSet, toOffset: Int) {
        var entries = self.microphonePriority
        entries.move(fromOffsets: fromOffsets, toOffset: toOffset)
        self.microphonePriority = entries
    }

    func moveMicrophonePriority(uid: String, before targetUID: String) {
        guard uid != targetUID else { return }
        var entries = self.microphonePriority
        guard let sourceIndex = entries.firstIndex(where: { $0.uid == uid }),
              let targetIndex = entries.firstIndex(where: { $0.uid == targetUID })
        else { return }

        let entry = entries.remove(at: sourceIndex)
        let adjustedTargetIndex = sourceIndex < targetIndex ? targetIndex - 1 : targetIndex
        entries.insert(entry, at: adjustedTargetIndex)
        self.microphonePriority = entries
    }

    func moveMicrophonePriority(uid: String, by offset: Int) {
        var entries = self.microphonePriority
        guard let sourceIndex = entries.firstIndex(where: { $0.uid == uid }) else { return }
        let destination = min(max(sourceIndex + offset, 0), entries.count - 1)
        guard destination != sourceIndex else { return }
        entries.swapAt(sourceIndex, destination)
        self.microphonePriority = entries
    }

    private static func normalizedMicrophonePriority(
        _ entries: [MicrophonePriorityEntry]
    ) -> [MicrophonePriorityEntry] {
        var seen = Set<String>()
        return entries.filter { entry in
            entry.uid.isEmpty == false &&
                AudioDevice.isSystemTemporaryAggregate(uid: entry.uid, name: entry.name) == false &&
                seen.insert(entry.uid).inserted
        }
    }

    var microphoneSelectionMigrationVersion: Int {
        get { self.defaults.integer(forKey: Keys.microphoneSelectionMigrationVersion) }
        set { self.defaults.set(newValue, forKey: Keys.microphoneSelectionMigrationVersion) }
    }

    var visualizerNoiseThreshold: Double {
        get {
            let value = self.defaults.double(forKey: Keys.visualizerNoiseThreshold)
            return value == 0.0 ? 0.4 : value // Default to 0.4 if not set
        }
        set {
            // Clamp between 0.0 and 0.95 to avoid division by zero issues in visualizers
            let clamped = max(min(newValue, 0.95), 0.0)
            self.defaults.set(clamped, forKey: Keys.visualizerNoiseThreshold)
        }
    }

    // MARK: - Overlay Position

    static let overlayGlassOpacityRange = 0.25...1.0
    static let defaultOverlayGlassOpacity = 0.8

    /// Vertical offset for the bottom overlay (distance from bottom of screen/dock)
    var overlayBottomOffset: Double {
        get {
            let value = self.defaults.double(forKey: Keys.overlayBottomOffset)
            return value == 0.0 ? 50.0 : value // Default to 50.0
        }
        set {
            objectWillChange.send()
            // Clamp between a safe range (20px to 1000px)
            // Even though slider is 20-500, we clamp for safety
            let clamped = max(min(newValue, 1000.0), 10.0)
            self.defaults.set(clamped, forKey: Keys.overlayBottomOffset)

            // Post notification for live update if overlay is visible
            NotificationCenter.default.post(name: NSNotification.Name("OverlayOffsetChanged"), object: nil)
        }
    }

    var overlayGlassOpacity: Double {
        get {
            guard self.defaults.object(forKey: Keys.overlayGlassOpacity) != nil else {
                return Self.defaultOverlayGlassOpacity
            }
            return Self.normalizedOverlayGlassOpacity(self.defaults.double(forKey: Keys.overlayGlassOpacity))
        }
        set {
            let normalized = Self.normalizedOverlayGlassOpacity(newValue)
            guard normalized != self.overlayGlassOpacity else { return }
            objectWillChange.send()
            self.defaults.set(normalized, forKey: Keys.overlayGlassOpacity)
        }
    }

    private static func normalizedOverlayGlassOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return self.defaultOverlayGlassOpacity }
        return min(max(value, self.overlayGlassOpacityRange.lowerBound), self.overlayGlassOpacityRange.upperBound)
    }

    // MARK: - Preferences Settings

    enum AccentColorOption: String, CaseIterable, Identifiable, Codable {
        case cyan = "Cyan"
        case green = "Green"
        case blue = "Blue"
        case purple = "Purple"
        case orange = "Orange"

        var id: String {
            self.rawValue
        }

        var hex: String {
            switch self {
            case .cyan: return "#3AC8C6"
            case .green: return "#22C55E"
            case .blue: return "#3B82F6"
            case .purple: return "#A855F7"
            case .orange: return "#F59E0B"
            }
        }
    }

    enum ThemePreference: String, CaseIterable, Identifiable, Codable {
        case system
        case light
        case dark

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .system: return String(localized: "Как в системе", locale: AppLanguage.current.locale)
            case .light: return String(localized: "Светлая", locale: AppLanguage.current.locale)
            case .dark: return String(localized: "Тёмная", locale: AppLanguage.current.locale)
            }
        }

        var systemImageName: String {
            switch self {
            case .system: return "circle.lefthalf.filled"
            case .light: return "sun.max"
            case .dark: return "moon"
            }
        }

        var preferredColorScheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
    }

    enum TranscriptionStartSound: String, CaseIterable, Identifiable, Codable {
        case none
        case mvSfx0 = "cue_original"
        case mvSfx1 = "cue_ember"
        case mvSfx2 = "cue_rise"
        case mvSfx3 = "cue_drift"
        case mvSfx4 = "cue_echo"
        case cream, thock, petal

        /// Old defaults and backup payloads use the pre-rename identifiers.
        init?(storedValue: String) {
            let legacy = ["fluid_sfx_0", "fluid_sfx_1", "fluid_sfx_2", "fluid_sfx_3", "fluid_sfx_4"]
            let current: [Self] = [.mvSfx0, .mvSfx1, .mvSfx2, .mvSfx3, .mvSfx4]
            if let index = legacy.firstIndex(of: storedValue) {
                self = current[index]
            } else {
                self.init(rawValue: storedValue)
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let value = Self(storedValue: raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown transcription sound: \(raw)")
            }
            self = value
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(self.rawValue)
        }

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .none: return String(localized: "None", locale: AppLanguage.current.locale)
            case .mvSfx0: return String(localized: "Original", locale: AppLanguage.current.locale)
            case .mvSfx1: return String(localized: "Ember", locale: AppLanguage.current.locale)
            case .mvSfx2: return String(localized: "Rise", locale: AppLanguage.current.locale)
            case .mvSfx3: return String(localized: "Drift", locale: AppLanguage.current.locale)
            case .mvSfx4: return String(localized: "Echo", locale: AppLanguage.current.locale)
            case .cream: return String(localized: "Cream", locale: AppLanguage.current.locale)
            case .thock: return String(localized: "Thock", locale: AppLanguage.current.locale)
            case .petal: return String(localized: "Petal", locale: AppLanguage.current.locale)
            }
        }

        var startSoundFileName: String? {
            switch self {
            case .none: return nil
            case .mvSfx0: return "cue_original_start"
            case .mvSfx1: return "cue_ember_start"
            case .mvSfx2: return "cue_rise_start"
            case .mvSfx3: return "cue_drift_start"
            case .mvSfx4: return "cue_echo_start"
            case .cream: return "cue_cream_start"
            case .thock: return "cue_thock_start"
            case .petal: return "cue_petal_start"
            }
        }

        var stopSoundFileName: String? {
            switch self {
            case .mvSfx0: return "cue_original_stop"
            case .cream: return "cue_cream_stop"
            case .thock: return "cue_thock_stop"
            case .petal: return "cue_petal_stop"
            case .mvSfx1: return "cue_ember_stop"
            case .mvSfx2: return "cue_rise_stop"
            case .mvSfx3: return "cue_drift_stop"
            case .mvSfx4: return "cue_echo_stop"
            case .none: return nil
            }
        }
    }

    var accentColorOption: AccentColorOption {
        get {
            guard let raw = self.defaults.string(forKey: Keys.accentColorOption),
                  let option = AccentColorOption(rawValue: raw)
            else {
                return .cyan
            }
            return option
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.accentColorOption)
            self.defaults.removeObject(forKey: Keys.customAccentColorHex)
        }
    }

    /// Overrides the preset when set. Kept separate from `AccentColorOption` so backups stay readable by older builds.
    var customAccentColorHex: String? {
        get { self.defaults.string(forKey: Keys.customAccentColorHex) }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.customAccentColorHex)
        }
    }

    /// mVoice always uses its violet accent.
    var accentColor: Color { .mvGreen }

    var themePreference: ThemePreference {
        get {
            guard let raw = self.defaults.string(forKey: Keys.themePreference),
                  let preference = ThemePreference(rawValue: raw)
            else {
                return .system
            }
            return preference
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.themePreference)
        }
    }

    /// mVoice: glass behind the main window content (Настройки → Основные → Оформление).
    enum WindowGlass: String, CaseIterable, Identifiable {
        case solid, clear, tinted
        var id: String { self.rawValue }
        var displayName: String {
            switch self {
            case .solid: return String(localized: "Обычное", locale: AppLanguage.current.locale)
            case .clear: return String(localized: "Прозрачное", locale: AppLanguage.current.locale)
            case .tinted: return String(localized: "Тонированное", locale: AppLanguage.current.locale)
            }
        }
    }

    var windowGlass: WindowGlass {
        get {
            let raw = self.defaults.string(forKey: "MVWindowGlass")
            if raw == "dark" { return .tinted } // «Тёмное» removed
            return raw.flatMap(WindowGlass.init(rawValue:)) ?? .solid
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: "MVWindowGlass")
        }
    }

    /// 0 — почти непрозрачно, 1 — максимально прозрачно.
    var windowGlassTransparency: Double {
        get { self.defaults.object(forKey: "MVWindowGlassTransparency") as? Double ?? 0.5 }
        set {
            objectWillChange.send()
            self.defaults.set(min(max(newValue, 0), 1), forKey: "MVWindowGlassTransparency")
        }
    }

    var enableTranscriptionSounds: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.enableTranscriptionSounds)
            return value as? Bool ?? true
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.enableTranscriptionSounds)
        }
    }

    var transcriptionSoundVolume: Float {
        get {
            let value = self.defaults.object(forKey: Keys.transcriptionSoundVolume)
            return (value as? Float) ?? 0.3
        }
        set {
            objectWillChange.send()
            let clamped = max(0.0, min(1.0, newValue))
            self.defaults.set(clamped, forKey: Keys.transcriptionSoundVolume)
        }
    }

    var transcriptionStartSound: TranscriptionStartSound {
        get {
            self.migrateTranscriptionStartSoundIfNeeded()
            guard let raw = self.defaults.string(forKey: Keys.transcriptionStartSound),
                  let option = TranscriptionStartSound(storedValue: raw)
            else {
                return .petal
            }
            return option
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.transcriptionStartSound)
        }
    }

    var launchAtStartup: Bool {
        get { self.launchAtStartupEnabled }
        set {
            self.setLaunchAtStartup(newValue)
        }
    }

    func applyLaunchAtStartupStatus(enabled: Bool, statusMessage: String, errorMessage: String?) {
        objectWillChange.send()
        self.launchAtStartupEnabled = enabled
        self.launchAtStartupStatusMessage = statusMessage
        self.launchAtStartupErrorMessage = errorMessage
    }

    func applyLaunchAtStartupErrorMessage(_ message: String?) {
        objectWillChange.send()
        self.launchAtStartupErrorMessage = message
    }

    // MARK: - Initialization Methods

    func initializeAppSettings() {
        #if os(macOS)
        self.refreshLaunchAtStartupStatus(clearError: true)

        // Apply dock visibility setting on app launch
        let dockVisible = self.showInDock
        DebugLogger.shared.info("Initializing app with dock visibility: \(dockVisible)", source: "SettingsStore")

        // Set activation policy based on saved preference
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(dockVisible ? .regular : .accessory)
        }
        #endif
    }

    var showInDock: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.showInDock)
            return value as? Bool ?? false // mVoice: по умолчанию без значка в Dock, только строка меню
        }
        set {
            self.defaults.set(newValue, forKey: Keys.showInDock)
            // Update dock visibility
            self.updateDockVisibility(newValue)
        }
    }

    /// Issue #162 wording: hide app from Dock and Cmd+Tab when enabled.
    /// Backed by existing `showInDock` storage to keep this change minimal.
    var hideFromDockAndAppSwitcher: Bool {
        get { !self.showInDock }
        set { self.showInDock = !newValue }
    }

    var playgroundUsed: Bool {
        get { self.defaults.bool(forKey: Keys.playgroundUsed) }
        set { self.defaults.set(newValue, forKey: Keys.playgroundUsed) }
    }

    var onboardingCompleted: Bool {
        get {
            if self.defaults.object(forKey: Keys.onboardingCompleted) == nil {
                return true
            }
            return self.defaults.bool(forKey: Keys.onboardingCompleted)
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.onboardingCompleted)
            if newValue {
                self.defaults.set(false, forKey: Keys.manualOnboardingResetRequested)
                self.defaults.removeObject(forKey: Keys.manualOnboardingResetRequestedAt)
            }
        }
    }

    var onboardingCurrentStep: Int {
        get {
            let raw = self.defaults.integer(forKey: Keys.onboardingCurrentStep)
            return max(0, min(5, raw))
        }
        set {
            objectWillChange.send()
            let clamped = max(0, min(5, newValue))
            self.defaults.set(clamped, forKey: Keys.onboardingCurrentStep)
        }
    }

    var onboardingPlaygroundValidated: Bool {
        get { self.defaults.bool(forKey: Keys.onboardingPlaygroundValidated) }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.onboardingPlaygroundValidated)
        }
    }

    var onboardingPlaygroundSkipped: Bool {
        get { self.defaults.bool(forKey: Keys.onboardingPlaygroundSkipped) }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.onboardingPlaygroundSkipped)
        }
    }

    var onboardingSelectedLanguageID: String {
        get {
            let stored = self.defaults.string(forKey: Keys.onboardingSelectedLanguageID)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty {
                return stored
            }
            return "en"
        }
        set {
            objectWillChange.send()
            let normalized = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            self.defaults.set(normalized.isEmpty ? "en" : normalized, forKey: Keys.onboardingSelectedLanguageID)
        }
    }

    var selectedAppleSpeechLocaleIdentifier: String {
        get {
            let stored = self.defaults.string(forKey: Keys.selectedAppleSpeechLocaleIdentifier)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty {
                return stored
            }
            return Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        }
        set {
            objectWillChange.send()
            let normalized = newValue
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "_", with: "-")
            self.defaults.set(normalized.isEmpty ? "en-US" : normalized, forKey: Keys.selectedAppleSpeechLocaleIdentifier)
        }
    }

    var selectedAppleSpeechLocale: Locale {
        Locale(identifier: self.selectedAppleSpeechLocaleIdentifier)
    }

    var shouldShowOnboarding: Bool {
        !self.onboardingCompleted
    }

    var analyticsOnboardingOrigin: AnalyticsOnboardingOrigin {
        self.defaults.bool(forKey: Keys.manualOnboardingResetRequested) ? .manualRestart : .firstRun
    }

    var shouldPromptAccessibilityOnLaunch: Bool {
        !self.shouldShowOnboarding
    }

    func bootstrapOnboardingState(isTrueFirstOpen: Bool) {
        guard self.defaults.object(forKey: Keys.onboardingCompleted) == nil else { return }

        objectWillChange.send()

        let hasLegacyUsageSignals = self.hasLegacyUsageSignals()
        let shouldShowForThisInstall = isTrueFirstOpen && !hasLegacyUsageSignals

        if shouldShowForThisInstall {
            self.defaults.set(false, forKey: Keys.onboardingCompleted)
            self.defaults.set(0, forKey: Keys.onboardingCurrentStep)
            self.defaults.set(false, forKey: Keys.onboardingPlaygroundValidated)
            self.defaults.set(false, forKey: Keys.onboardingPlaygroundSkipped)
            self.defaults.set(AppLanguage.current.code, forKey: Keys.onboardingSelectedLanguageID)
            // New installs start with tinted glass at about a third of the transparency range.
            // Stored here, not as the getters' fallback, so existing users keep the look they have.
            if self.defaults.object(forKey: "MVWindowGlass") == nil {
                self.defaults.set(WindowGlass.tinted.rawValue, forKey: "MVWindowGlass")
            }
            if self.defaults.object(forKey: "MVWindowGlassTransparency") == nil {
                self.defaults.set(1.0 / 3.0, forKey: "MVWindowGlassTransparency")
            }
        } else {
            self.defaults.set(true, forKey: Keys.onboardingCompleted)
            self.defaults.set(0, forKey: Keys.onboardingCurrentStep)
            self.defaults.set(false, forKey: Keys.onboardingPlaygroundValidated)
            self.defaults.set(false, forKey: Keys.onboardingPlaygroundSkipped)
            self.defaults.set("en", forKey: Keys.onboardingSelectedLanguageID)
            self.keepRightCommandForExistingUsersIfNeeded()
        }
        // Classified first, then the default key: the key itself counts as a usage signal.
        self.storeDefaultDictationKeyForNewUserIfNeeded()
    }

    func resetOnboardingProgress() {
        objectWillChange.send()
        self.defaults.set(false, forKey: Keys.onboardingCompleted)
        self.defaults.set(true, forKey: Keys.manualOnboardingResetRequested)
        self.defaults.set(Date(), forKey: Keys.manualOnboardingResetRequestedAt)
        self.defaults.set(0, forKey: Keys.onboardingCurrentStep)
        self.defaults.set(false, forKey: Keys.onboardingPlaygroundValidated)
        self.defaults.set(false, forKey: Keys.onboardingPlaygroundSkipped)
        self.defaults.set(AppLanguage.current.code, forKey: Keys.onboardingSelectedLanguageID)
        self.defaults.set(false, forKey: Keys.playgroundUsed)
    }

    private func repairForcedOnboardingResetIfNeeded() {
        // 1.6.2 briefly used OnboardingGeneration to force every install through onboarding.
        // Restore existing users who were reset by that migration while keeping fresh installs intact.
        let hadOpenedBeforeForcedReset = AnalyticsIdentityStore.shared.firstOpenAt.map {
            $0 < Self.forcedOnboardingResetIntroducedAt
        } ?? false
        let hasExistingInstallSignal = self.hasLegacyUsageSignals() || hadOpenedBeforeForcedReset
        let hasCurrentManualReset = self.defaults.bool(forKey: Keys.manualOnboardingResetRequested)
            && self.defaults.object(forKey: Keys.manualOnboardingResetRequestedAt) != nil
        guard self.defaults.object(forKey: Keys.onboardingGeneration) != nil,
              self.defaults.bool(forKey: Keys.onboardingCompleted) == false,
              !hasCurrentManualReset,
              hasExistingInstallSignal
        else { return }

        objectWillChange.send()
        self.defaults.set(true, forKey: Keys.onboardingCompleted)
        self.defaults.set(false, forKey: Keys.manualOnboardingResetRequested)
        self.defaults.removeObject(forKey: Keys.manualOnboardingResetRequestedAt)
        self.defaults.set(0, forKey: Keys.onboardingCurrentStep)
        self.defaults.set(false, forKey: Keys.onboardingPlaygroundValidated)
        self.defaults.set(false, forKey: Keys.onboardingPlaygroundSkipped)
    }

    private func hasLegacyUsageSignals() -> Bool {
        if self.defaults.object(forKey: Keys.playgroundUsed) != nil { return true }
        if self.defaults.object(forKey: Keys.hotkeyShortcutKey) != nil { return true }
        if self.defaults.object(forKey: Keys.primaryDictationShortcutsKey) != nil { return true }
        if let rawSpeechModel = self.defaults.string(forKey: Keys.selectedSpeechModel),
           rawSpeechModel != SpeechModel.defaultModel.rawValue
        {
            return true
        }
        if self.defaults.object(forKey: Keys.selectedProviderID) != nil { return true }
        if self.defaults.object(forKey: Keys.customDictionaryEntries) != nil { return true }
        return false
    }

    var cancelRecordingHotkeyShortcut: HotkeyShortcut? {
        get {
            if let data = defaults.data(forKey: Keys.cancelRecordingHotkeyShortcut) {
                do { return try JSONDecoder().decode(HotkeyShortcut?.self, from: data) } catch {}
            }
            return HotkeyShortcut(keyCode: 53, modifierFlags: [])
        }
        set {
            objectWillChange.send()
            // Old backups can still contain a modifier-only Cancel binding.
            let shortcut = newValue?.isModifierOnlyShortcut == true ? HotkeyShortcut(keyCode: 53, modifierFlags: []) : newValue
            if let data = try? JSONEncoder().encode(shortcut) {
                self.defaults.set(data, forKey: Keys.cancelRecordingHotkeyShortcut)
            }
        }
    }

    static func migrateModifierOnlyCancelShortcutIfNeeded(defaults: UserDefaults) {
        guard let data = defaults.data(forKey: Keys.cancelRecordingHotkeyShortcut),
              let shortcut = try? JSONDecoder().decode(HotkeyShortcut.self, from: data),
              shortcut.isModifierOnlyShortcut,
              let replacement = try? JSONEncoder().encode(HotkeyShortcut(keyCode: 53, modifierFlags: []))
        else { return }
        defaults.set(replacement, forKey: Keys.cancelRecordingHotkeyShortcut)
    }

    // MARK: - Paste Last Transcription Settings

    /// Whether the "Paste Last Transcription" global hotkey is active. Opt-in and off by default.
    var pasteLastTranscriptionShortcutEnabled: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.pasteLastTranscriptionShortcutEnabled)
            return value as? Bool ?? false
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.pasteLastTranscriptionShortcutEnabled)
        }
    }

    /// The shortcut that re-inserts the most recent transcription into the focused field.
    /// Unbound (nil) by default so it never collides with an existing shortcut until the user assigns one.
    var pasteLastTranscriptionHotkeyShortcut: HotkeyShortcut? {
        get {
            if let data = defaults.data(forKey: Keys.pasteLastTranscriptionHotkeyShortcut),
               let shortcut = try? JSONDecoder().decode(HotkeyShortcut.self, from: data)
            {
                return shortcut
            }
            return nil
        }
        set {
            objectWillChange.send()
            guard let newValue else {
                self.defaults.removeObject(forKey: Keys.pasteLastTranscriptionHotkeyShortcut)
                return
            }
            if let data = try? JSONEncoder().encode(newValue) {
                self.defaults.set(data, forKey: Keys.pasteLastTranscriptionHotkeyShortcut)
            }
        }
    }

    // MARK: - Stats Settings

    /// User's typing speed in words per minute (for time saved calculation)
    var userTypingWPM: Int {
        get {
            let value = self.defaults.integer(forKey: Keys.userTypingWPM)
            return value > 0 ? value : 40 // Default to 40 WPM
        }
        set {
            objectWillChange.send()
            self.defaults.set(max(1, min(200, newValue)), forKey: Keys.userTypingWPM) // Clamp 1-200
        }
    }

    /// When enabled, weekends (Saturday/Sunday) don't break the usage streak
    var weekendsDontBreakStreak: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.weekendsDontBreakStreak)
            return value as? Bool ?? true // Default to true (weekends don't break streak)
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.weekendsDontBreakStreak)
        }
    }

    /// Whether to save transcription history for stats tracking
    /// When disabled, transcriptions are not stored and stats won't update
    var saveTranscriptionHistory: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.saveTranscriptionHistory)
            return value as? Bool ?? true // Default to true (save history)
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.saveTranscriptionHistory)
        }
    }

    /// Stores actual microphone audio locally alongside dictation history.
    var saveAudioWithTranscriptionHistory: Bool {
        get {
            // mVoice: audio is never stored with history.
            false
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.saveAudioWithTranscriptionHistory)
        }
    }

    var audioHistoryBudgetGB: Double {
        get {
            let value = self.defaults.double(forKey: Keys.audioHistoryBudgetGB)
            return value > 0 ? max(0.1, value) : 4.0
        }
        set {
            objectWillChange.send()
            self.defaults.set(max(0.1, newValue), forKey: Keys.audioHistoryBudgetGB)
        }
    }

    var audioHistoryBudgetBytes: Int64 {
        DictationAudioHistoryStore.bytes(forGigabytes: self.audioHistoryBudgetGB)
    }

    /// Whether a card is shown when a paste could not be confirmed in the target field.
    /// Enabled by default for strong unchanged-field results; explicit user choices persist.
    var showPasteCheckAlerts: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.showPasteCheckAlerts)
            return value as? Bool ?? true
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.showPasteCheckAlerts)
        }
    }

    /// mVoice: the window near the caret with the dictated text when there is nowhere
    /// to paste it (no text field, paste did not land). On by default.
    var showUndeliveredTextCard: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.showUndeliveredTextCard)
            return value as? Bool ?? true
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.showUndeliveredTextCard)
        }
    }

    func makeBackupPayload() -> SettingsBackupPayload {
        let legacyMeetingShortcut = self.defaults.data(forKey: Keys.meetingRecordingHotkeyShortcut).flatMap {
            try? JSONDecoder().decode(HotkeyShortcut.self, from: $0)
        }
        return SettingsBackupPayload(
            selectedSpeechModel: self.selectedSpeechModel,
            selectedWhisperLanguageCode: Self.whisperLanguageBackupValue(for: self.selectedWhisperLanguageCode),
            selectedAppleSpeechLocaleIdentifier: self.selectedAppleSpeechLocaleIdentifier,
            meetingTranscriptionBackendID: self.defaults.string(forKey: Keys.meetingTranscriptionBackendID),
            hotkeyShortcut: self.hotkeyShortcut,
            primaryDictationShortcuts: self.primaryDictationShortcuts,
            // Command Mode was removed; its fields keep their old defaults so older builds can read this backup.
            commandModeHotkeyShortcut: nil,
            commandModeShortcutEnabled: false,
            commandModeSelectedModel: nil,
            commandModeSelectedProviderID: "",
            commandModeConfirmBeforeExecute: true,
            commandModeLinkedToGlobal: true,
            meetingRecordingHotkeyShortcut: legacyMeetingShortcut,
            meetingRecordingShortcutEnabled: (self.defaults.object(forKey: Keys.meetingRecordingShortcutEnabled) as? Bool)
                ?? legacyMeetingShortcut.map { _ in true },
            cancelRecordingHotkeyShortcut: self.cancelRecordingHotkeyShortcut,
            pasteLastTranscriptionHotkeyShortcut: self.pasteLastTranscriptionHotkeyShortcut,
            pasteLastTranscriptionShortcutEnabled: self.pasteLastTranscriptionShortcutEnabled,
            hideFromDockAndAppSwitcher: self.hideFromDockAndAppSwitcher,
            showMainWindowAtLoginLaunch: self.showMainWindowAtLoginLaunch,
            accentColorOption: self.accentColorOption,
            customAccentColorHex: self.customAccentColorHex,
            transcriptionStartSound: self.transcriptionStartSound,
            transcriptionSoundVolume: self.transcriptionSoundVolume,
            transcriptionSoundIndependentVolume: false,
            enableDebugLogs: self.enableDebugLogs,
            shareAnonymousAnalytics: self.shareDetailedAnalytics,
            pressAndHoldMode: self.pressAndHoldMode,
            hotkeyMode: self.hotkeyMode,
            holdSpaceToMute: self.defaults.object(forKey: Keys.holdSpaceToMute) as? Bool,
            enableStreamingPreview: self.defaults.object(forKey: Keys.enableStreamingPreview) as? Bool ?? true,
            experimentalParakeetUnifiedFinalEnabled: self.experimentalParakeetUnifiedFinalEnabled,
            returnDictationToStartingField: self.returnDictationToStartingField,
            showHistoryPerformanceMetrics: self.showHistoryPerformanceMetrics,
            skipSilentRecordingsEnabled: self.skipSilentRecordingsEnabled,
            copyTranscriptionToClipboard: self.copyTranscriptionToClipboard,
            textInsertionMode: self.textInsertionMode,
            spokenSendEnabled: self.spokenSendEnabled,
            spokenSendImmediatelyEnabled: self.spokenSendImmediatelyEnabled,
            spokenSendPhrase: self.spokenSendPhrase,
            spokenSendKey: self.spokenSendKey,
            preferredInputDeviceUID: self.preferredInputDeviceUID,
            microphonePriority: self.microphonePriority,
            suppressedMicrophoneUIDs: self.suppressedMicrophoneUIDs.sorted(),
            preferredOutputDeviceUID: self.preferredOutputDeviceUID,
            // Kept in the backup schema for compatibility with older builds.
            // Current builds always resolve microphones from the priority list.
            microphoneSelectionMode: .manual,
            visualizerNoiseThreshold: self.visualizerNoiseThreshold,
            overlayBottomOffset: self.overlayBottomOffset,
            overlayGlassOpacity: self.overlayGlassOpacity,
            meetingOverlayPreference: self.defaults.string(forKey: Keys.meetingOverlayPreference),
            userTypingWPM: self.userTypingWPM,
            saveTranscriptionHistory: self.saveTranscriptionHistory,
            saveAudioWithTranscriptionHistory: self.saveAudioWithTranscriptionHistory,
            audioHistoryBudgetGB: self.audioHistoryBudgetGB,
            showPasteCheckAlerts: self.showPasteCheckAlerts,
            weekendsDontBreakStreak: self.weekendsDontBreakStreak,
            fillerWords: self.fillerWords,
            removeFillerWordsEnabled: self.removeFillerWordsEnabled,
            autoConvertPunctuationEnabled: self.autoConvertPunctuationEnabled,
            literalDictationFormattingEnabled: self.literalDictationFormattingEnabled,
            punctuationDictionaryPrefix: self.punctuationDictionaryPrefix,
            punctuationDictionaryRules: self.punctuationDictionaryRules,
            spokenFormattingActionRules: self.spokenFormattingActionRules,
            gaavModeEnabled: self.gaavModeEnabled,
            gaavLowercaseFirstLetterEnabled: self.gaavLowercaseFirstLetterEnabled,
            gaavRemoveTrailingPeriodEnabled: self.gaavRemoveTrailingPeriodEnabled,
            continuousDictationModeEnabled: self.continuousDictationModeEnabled,
            continuousDictationSpacingEnabled: self.continuousDictationSpacingEnabled,
            contextAwareCapitalizationEnabled: self.contextAwareCapitalizationEnabled,
            pauseMediaDuringTranscription: self.pauseMediaDuringTranscription,
            automaticDictionaryLearningEnabled: self.automaticDictionaryLearningEnabled,
            automaticDictionarySuggestionFrequency: self.automaticDictionarySuggestionFrequency,
            pronunciationMatchingEnabled: self.pronunciationMatchingEnabled,
            vocabularyBoostingEnabled: self.vocabularyBoostingEnabled,
            customDictionaryEntries: self.customDictionaryEntries,
            fileTranscriptionSpeakerLabelsEnabled: self.defaults.bool(forKey: Keys.fileTranscriptionSpeakerLabelsEnabled),
            fileTranscriptionExpectedSpeakerCount: self.defaults.integer(forKey: Keys.fileTranscriptionExpectedSpeakerCount),
            meetingRecordingDefaults: self.defaults.data(forKey: Keys.meetingRecordingDefaults).flatMap {
                try? JSONDecoder().decode(SettingsBackupPayload.LegacyMeetingRecordingDefaults.self, from: $0)
            },
            automaticDictionaryPromptDelay: self.automaticDictionaryPromptDelay
        )
    }

    func restore(from payload: SettingsBackupPayload) {
        self.selectedSpeechModel = payload.selectedSpeechModel
        if let selectedWhisperLanguageCode = payload.selectedWhisperLanguageCode {
            self.selectedWhisperLanguageCode = Self.whisperLanguageCode(fromBackupValue: selectedWhisperLanguageCode)
        }
        if let selectedAppleSpeechLocaleIdentifier = payload.selectedAppleSpeechLocaleIdentifier {
            self.selectedAppleSpeechLocaleIdentifier = selectedAppleSpeechLocaleIdentifier
        }
        // Keep legacy values available for re-export without activating any meeting settings.
        if let backendID = payload.meetingTranscriptionBackendID {
            self.defaults.set(backendID, forKey: Keys.meetingTranscriptionBackendID)
        }
        if let recordingDefaults = payload.meetingRecordingDefaults,
           let data = try? JSONEncoder().encode(recordingDefaults)
        {
            self.defaults.set(data, forKey: Keys.meetingRecordingDefaults)
        }
        self.primaryDictationShortcuts = payload.primaryDictationShortcuts ?? [payload.hotkeyShortcut]
        if let enabled = payload.meetingRecordingShortcutEnabled {
            self.defaults.set(enabled, forKey: Keys.meetingRecordingShortcutEnabled)
            if !enabled, payload.meetingRecordingHotkeyShortcut == nil {
                self.defaults.removeObject(forKey: Keys.meetingRecordingHotkeyShortcut)
            }
        }
        if let shortcut = payload.meetingRecordingHotkeyShortcut, let data = try? JSONEncoder().encode(shortcut) {
            self.defaults.set(data, forKey: Keys.meetingRecordingHotkeyShortcut)
        }
        self.cancelRecordingHotkeyShortcut = payload.cancelRecordingHotkeyShortcut
        // Both guarded so restoring an older backup (which predates these fields) doesn't wipe a
        // currently-configured shortcut or leave the feature enabled with no shortcut bound.
        if let pasteLastTranscriptionHotkeyShortcut = payload.pasteLastTranscriptionHotkeyShortcut {
            self.pasteLastTranscriptionHotkeyShortcut = pasteLastTranscriptionHotkeyShortcut
        }
        if let pasteLastTranscriptionShortcutEnabled = payload.pasteLastTranscriptionShortcutEnabled {
            self.pasteLastTranscriptionShortcutEnabled = pasteLastTranscriptionShortcutEnabled
        }
        self.hideFromDockAndAppSwitcher = payload.hideFromDockAndAppSwitcher
        self.showMainWindowAtLoginLaunch = payload.showMainWindowAtLoginLaunch ?? true
        self.accentColorOption = payload.accentColorOption
        self.customAccentColorHex = payload.customAccentColorHex
        self.transcriptionStartSound = payload.transcriptionStartSound
        self.transcriptionSoundVolume = payload.transcriptionSoundVolume
        self.enableDebugLogs = payload.enableDebugLogs
        self.shareDetailedAnalytics = payload.shareAnonymousAnalytics
        self.hotkeyMode = payload.hotkeyMode ?? (payload.pressAndHoldMode ? .hold : .toggle)
        if let holdSpaceToMute = payload.holdSpaceToMute {
            self.defaults.set(holdSpaceToMute, forKey: Keys.holdSpaceToMute)
        }
        self.defaults.set(payload.enableStreamingPreview, forKey: Keys.enableStreamingPreview)
        if let experimentalParakeetUnifiedFinalEnabled = payload.experimentalParakeetUnifiedFinalEnabled {
            self.experimentalParakeetUnifiedFinalEnabled = experimentalParakeetUnifiedFinalEnabled
        }
        if let returnDictationToStartingField = payload.returnDictationToStartingField {
            self.returnDictationToStartingField = returnDictationToStartingField
        }
        if let showHistoryPerformanceMetrics = payload.showHistoryPerformanceMetrics {
            self.showHistoryPerformanceMetrics = showHistoryPerformanceMetrics
        }
        if let skipSilentRecordingsEnabled = payload.skipSilentRecordingsEnabled {
            self.skipSilentRecordingsEnabled = skipSilentRecordingsEnabled
        }
        self.copyTranscriptionToClipboard = payload.copyTranscriptionToClipboard
        self.textInsertionMode = payload.textInsertionMode
        if let spokenSendEnabled = payload.spokenSendEnabled {
            self.spokenSendEnabled = spokenSendEnabled
        }
        if let spokenSendImmediatelyEnabled = payload.spokenSendImmediatelyEnabled {
            self.spokenSendImmediatelyEnabled = spokenSendImmediatelyEnabled
        }
        if let spokenSendPhrase = payload.spokenSendPhrase {
            self.spokenSendPhrase = spokenSendPhrase
        }
        if let spokenSendKey = payload.spokenSendKey {
            self.spokenSendKey = spokenSendKey
        }
        self.preferredInputDeviceUID = payload.preferredInputDeviceUID
        self.suppressedMicrophoneUIDs = Set(payload.suppressedMicrophoneUIDs ?? [])
        if let microphonePriority = payload.microphonePriority {
            self.microphonePriority = microphonePriority
        } else {
            self.microphonePriority = []
        }
        self.preferredOutputDeviceUID = payload.preferredOutputDeviceUID
        if payload.microphonePriority != nil {
            self.microphoneSelectionMode = .manual
            self.microphoneSelectionMigrationVersion = Self.microphonePriorityMigrationVersion
        } else if payload.microphoneSelectionMode == .system {
            self.microphoneSelectionMode = .system
            self.microphoneSelectionMigrationVersion = 0
        } else {
            self.microphoneSelectionMode = .manual
        }
        self.visualizerNoiseThreshold = payload.visualizerNoiseThreshold
        self.overlayBottomOffset = payload.overlayBottomOffset
        if let overlayGlassOpacity = payload.overlayGlassOpacity {
            self.overlayGlassOpacity = overlayGlassOpacity
        }
        if let meetingOverlayPreference = payload.meetingOverlayPreference {
            self.defaults.set(meetingOverlayPreference, forKey: Keys.meetingOverlayPreference)
        }
        self.userTypingWPM = payload.userTypingWPM
        self.saveTranscriptionHistory = payload.saveTranscriptionHistory
        if let saveAudioWithTranscriptionHistory = payload.saveAudioWithTranscriptionHistory {
            self.saveAudioWithTranscriptionHistory = saveAudioWithTranscriptionHistory
        }
        if let audioHistoryBudgetGB = payload.audioHistoryBudgetGB {
            self.audioHistoryBudgetGB = audioHistoryBudgetGB
        }
        if let showPasteCheckAlerts = payload.showPasteCheckAlerts {
            self.showPasteCheckAlerts = showPasteCheckAlerts
        }
        self.weekendsDontBreakStreak = payload.weekendsDontBreakStreak
        self.fillerWords = payload.fillerWords
        self.removeFillerWordsEnabled = payload.removeFillerWordsEnabled
        if let autoConvertPunctuationEnabled = payload.autoConvertPunctuationEnabled {
            self.autoConvertPunctuationEnabled = autoConvertPunctuationEnabled
        }
        if let literalDictationFormattingEnabled = payload.literalDictationFormattingEnabled {
            self.literalDictationFormattingEnabled = literalDictationFormattingEnabled
        }
        if let punctuationDictionaryPrefix = payload.punctuationDictionaryPrefix {
            self.punctuationDictionaryPrefix = punctuationDictionaryPrefix
        }
        if let punctuationDictionaryRules = payload.punctuationDictionaryRules {
            self.punctuationDictionaryRules = punctuationDictionaryRules
        }
        if let spokenFormattingActionRules = payload.spokenFormattingActionRules {
            self.spokenFormattingActionRules = spokenFormattingActionRules
        }
        let restoredGaavModeEnabled = payload.gaavModeEnabled
        let restoredContinuousDictationModeEnabled = payload.continuousDictationModeEnabled ?? false
        self.gaavModeEnabled = restoredGaavModeEnabled
        self.gaavLowercaseFirstLetterEnabled = payload.gaavLowercaseFirstLetterEnabled ?? restoredGaavModeEnabled
        self.gaavRemoveTrailingPeriodEnabled = payload.gaavRemoveTrailingPeriodEnabled ?? restoredGaavModeEnabled
        self.continuousDictationModeEnabled = restoredContinuousDictationModeEnabled
        self.continuousDictationSpacingEnabled = payload.continuousDictationSpacingEnabled ?? restoredContinuousDictationModeEnabled
        self.contextAwareCapitalizationEnabled = payload.contextAwareCapitalizationEnabled ?? restoredContinuousDictationModeEnabled
        self.pauseMediaDuringTranscription = payload.pauseMediaDuringTranscription
        if let automaticDictionaryPromptDelay = payload.automaticDictionaryPromptDelay {
            self.automaticDictionaryPromptDelay = automaticDictionaryPromptDelay
        }
        if let automaticDictionaryLearningEnabled = payload.automaticDictionaryLearningEnabled {
            self.automaticDictionaryLearningEnabled = automaticDictionaryLearningEnabled
        }
        if let automaticDictionarySuggestionFrequency = payload.automaticDictionarySuggestionFrequency {
            self.automaticDictionarySuggestionFrequency = automaticDictionarySuggestionFrequency
        }
        if let pronunciationMatchingEnabled = payload.pronunciationMatchingEnabled {
            self.pronunciationMatchingEnabled = pronunciationMatchingEnabled
        }
        self.vocabularyBoostingEnabled = payload.vocabularyBoostingEnabled
        self.customDictionaryEntries = payload.customDictionaryEntries

        if let fileTranscriptionSpeakerLabelsEnabled = payload.fileTranscriptionSpeakerLabelsEnabled {
            self.defaults.set(fileTranscriptionSpeakerLabelsEnabled, forKey: Keys.fileTranscriptionSpeakerLabelsEnabled)
        }
        if let fileTranscriptionExpectedSpeakerCount = payload.fileTranscriptionExpectedSpeakerCount {
            self.defaults.set(fileTranscriptionExpectedSpeakerCount, forKey: Keys.fileTranscriptionExpectedSpeakerCount)
        }
    }

    // MARK: - Private Methods

    private func migrateTranscriptionStartSoundIfNeeded() {
        if let raw = self.defaults.string(forKey: Keys.transcriptionStartSound),
           let sound = TranscriptionStartSound(storedValue: raw), raw != sound.rawValue {
            self.defaults.set(sound.rawValue, forKey: Keys.transcriptionStartSound)
        }
        guard let legacyEnabled = self.defaults.object(forKey: Keys.enableTranscriptionSounds) as? Bool else { return }
        if legacyEnabled == false {
            self.defaults.set(TranscriptionStartSound.none.rawValue, forKey: Keys.transcriptionStartSound)
        }
        self.defaults.removeObject(forKey: Keys.enableTranscriptionSounds)
    }

    private func migrateOverlayBottomOffsetTo50IfNeeded() {
        if self.defaults.bool(forKey: Keys.overlayBottomOffsetMigratedTo50) {
            return
        }

        self.defaults.set(50.0, forKey: Keys.overlayBottomOffset)
        self.defaults.set(true, forKey: Keys.overlayBottomOffsetMigratedTo50)
        NotificationCenter.default.post(name: NSNotification.Name("OverlayOffsetChanged"), object: nil)
    }

    private func updateDockVisibility(_ visible: Bool) {
        #if os(macOS)
        // IMPORTANT: This is a simplified implementation for development
        // In production, consider these approaches:
        // 1. Use LSUIElement in Info.plist to control default dock visibility
        // 2. Implement a proper helper app or service for dock management
        // 3. Use NSApplication.shared.setActivationPolicy() for better control

        // For now, we'll try multiple approaches with fallbacks

        DebugLogger.shared.debug(
            "Attempting to update dock visibility to: \(visible ? "visible" : "hidden")",
            source: "SettingsStore"
        )

        // Method 1: Try the deprecated TransformProcessType (may not work on all systems)
        let transformState = visible ? ProcessApplicationTransformState(kProcessTransformToForegroundApplication)
            : ProcessApplicationTransformState(kProcessTransformToUIElementApplication)

        var psn = ProcessSerialNumber(highLongOfPSN: 0, lowLongOfPSN: UInt32(kCurrentProcess))
        let result = TransformProcessType(&psn, transformState)

        if result == 0 {
            DebugLogger.shared.info("✓ Dock visibility updated using TransformProcessType", source: "SettingsStore")
        } else {
            DebugLogger.shared
                .warning(
                    "⚠️ TransformProcessType failed (error: \(result)). This is expected on some macOS versions.",
                    source: "SettingsStore"
                )
            DebugLogger.shared.debug(
                "   The setting is saved and will be applied when possible.",
                source: "SettingsStore"
            )
        }

        // Method 2: Try to notify the system of the change
        // This may help with some system caches
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSApp.setActivationPolicy(visible ? .regular : .accessory)
            DebugLogger.shared.info(
                "✓ Activation policy updated to: \(visible ? "regular" : "accessory")",
                source: "SettingsStore"
            )
        }

        // Store the intended state for reference
        UserDefaults.standard.set(visible, forKey: "IntendedDockVisibility")
        DebugLogger.shared.info("✓ Dock visibility preference saved: \(visible)", source: "SettingsStore")
        #endif
    }

    // MARK: - Filler Words

    static let defaultFillerWords = [
        "um",
        "uh",
        "er",
        "ah",
        "eh",
        "umm",
        "uhh",
        "err",
        "ahh",
        "ehh",
        "hmm",
        "hm",
        "mm",
        "mmm",
        "erm",
        "urm",
        "ugh",
    ]

    var fillerWords: [String] {
        get {
            if let stored = defaults.array(forKey: Keys.fillerWords) as? [String] {
                return stored
            }
            return Self.defaultFillerWords
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.fillerWords)
        }
    }

    var removeFillerWordsEnabled: Bool {
        get { self.defaults.object(forKey: Keys.removeFillerWordsEnabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.removeFillerWordsEnabled)
        }
    }

    var autoConvertPunctuationEnabled: Bool {
        get { self.defaults.object(forKey: Keys.autoConvertPunctuationEnabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.autoConvertPunctuationEnabled)
        }
    }

    var literalDictationFormattingEnabled: Bool {
        get { self.defaults.object(forKey: Keys.literalDictationFormattingEnabled) as? Bool ?? false }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.literalDictationFormattingEnabled)
        }
    }

    static let defaultPunctuationDictionaryPrefix = "literal"

    enum SpokenFormattingAction: String, Codable, CaseIterable, Identifiable {
        case newLine
        case newParagraph
        case tab
        case space

        var id: Self {
            self
        }

        var title: String {
            switch self {
            case .newLine: return String(localized: "Новая строка", locale: AppLanguage.current.locale)
            case .newParagraph: return String(localized: "Новый абзац", locale: AppLanguage.current.locale)
            case .tab: return String(localized: "Табуляция", locale: AppLanguage.current.locale)
            case .space: return String(localized: "Пробел", locale: AppLanguage.current.locale)
            }
        }

        var displaySymbol: String {
            switch self {
            case .newLine: return "⏎"
            case .newParagraph: return "¶"
            case .tab: return "⇥"
            case .space: return "␣"
            }
        }

        var output: String {
            switch self {
            case .newLine: return "\n"
            case .newParagraph: return "\n\n"
            case .tab: return "\t"
            case .space: return " "
            }
        }
    }

    struct SpokenFormattingActionRule: Codable, Identifiable, Hashable {
        var action: SpokenFormattingAction
        var aliases: [String]
        var isEnabled: Bool

        var id: SpokenFormattingAction {
            self.action
        }

        init(action: SpokenFormattingAction, aliases: [String], isEnabled: Bool = true) {
            self.action = action
            self.aliases = PunctuationDictionaryRule.normalizedAliases(aliases)
            self.isEnabled = isEnabled && !self.aliases.isEmpty
        }
    }

    static let defaultSpokenFormattingActionRules: [SpokenFormattingActionRule] = [
        SpokenFormattingActionRule(action: .newLine, aliases: ["new line", "next line"]),
        SpokenFormattingActionRule(action: .newParagraph, aliases: ["new paragraph", "next paragraph"]),
        SpokenFormattingActionRule(action: .tab, aliases: ["tab"]),
        SpokenFormattingActionRule(action: .space, aliases: ["space"]),
    ]

    static let defaultPunctuationDictionaryRules: [PunctuationDictionaryRule] = [
        PunctuationDictionaryRule(aliases: ["comma"], symbol: ","),
        PunctuationDictionaryRule(aliases: ["period", "full stop"], symbol: "."),
        PunctuationDictionaryRule(aliases: ["dot"], symbol: "."),
        PunctuationDictionaryRule(aliases: ["question mark", "questionmark"], symbol: "?"),
        PunctuationDictionaryRule(aliases: ["exclamation mark", "exclamation point", "bang"], symbol: "!"),
        PunctuationDictionaryRule(aliases: ["colon"], symbol: ":"),
        PunctuationDictionaryRule(aliases: ["semicolon", "semi colon"], symbol: ";"),
        PunctuationDictionaryRule(aliases: ["ellipsis", "dot dot dot", "three dots"], symbol: "..."),
        PunctuationDictionaryRule(aliases: ["slash", "forward slash", "forwardslash"], symbol: "/"),
        PunctuationDictionaryRule(aliases: ["backslash", "back slash"], symbol: "\\"),
        PunctuationDictionaryRule(aliases: ["hyphen"], symbol: "-"),
        PunctuationDictionaryRule(aliases: ["dash", "minus sign"], symbol: "-"),
        PunctuationDictionaryRule(aliases: ["em dash", "long dash"], symbol: "—"),
        PunctuationDictionaryRule(aliases: ["en dash"], symbol: "–"),
        PunctuationDictionaryRule(
            aliases: ["open parenthesis", "open parentheses", "left parenthesis", "left parentheses", "open paren", "left paren"],
            symbol: "("
        ),
        PunctuationDictionaryRule(
            aliases: ["close parenthesis", "close parentheses", "right parenthesis", "right parentheses", "close paren", "right paren"],
            symbol: ")"
        ),
        PunctuationDictionaryRule(aliases: ["open bracket", "left bracket", "open square bracket", "left square bracket"], symbol: "["),
        PunctuationDictionaryRule(aliases: ["close bracket", "right bracket", "close square bracket", "right square bracket"], symbol: "]"),
        PunctuationDictionaryRule(
            aliases: ["open brace", "left brace", "open curly brace", "left curly brace", "open curly bracket", "left curly bracket"],
            symbol: "{"
        ),
        PunctuationDictionaryRule(
            aliases: ["close brace", "right brace", "close curly brace", "right curly brace", "close curly bracket", "right curly bracket"],
            symbol: "}"
        ),
        PunctuationDictionaryRule(aliases: ["open angle bracket", "left angle bracket", "less than sign"], symbol: "<"),
        PunctuationDictionaryRule(aliases: ["close angle bracket", "right angle bracket", "greater than sign"], symbol: ">"),
        PunctuationDictionaryRule(aliases: ["quote", "quotes", "quotation mark", "double quote"], symbol: "\""),
        PunctuationDictionaryRule(aliases: ["open quote", "opening quote", "open double quote", "opening double quote"], symbol: "\""),
        PunctuationDictionaryRule(aliases: ["close quote", "closing quote", "close double quote", "closing double quote"], symbol: "\""),
        PunctuationDictionaryRule(aliases: ["single quote"], symbol: "'"),
        PunctuationDictionaryRule(aliases: ["apostrophe"], symbol: "'"),
        PunctuationDictionaryRule(aliases: ["at the rate", "at sign", "commercial at"], symbol: "@"),
        PunctuationDictionaryRule(aliases: ["ampersand", "and sign"], symbol: "&"),
        PunctuationDictionaryRule(aliases: ["plus sign", "plus"], symbol: "+"),
        PunctuationDictionaryRule(aliases: ["equals sign", "equal sign", "equal", "equals"], symbol: "="),
        PunctuationDictionaryRule(aliases: ["percent sign", "percentage sign", "percent"], symbol: "%"),
        PunctuationDictionaryRule(aliases: ["dollar sign", "dollar"], symbol: "$"),
        PunctuationDictionaryRule(aliases: ["hash", "hash sign", "hashtag", "pound sign", "number sign"], symbol: "#"),
        PunctuationDictionaryRule(aliases: ["asterisk", "star symbol"], symbol: "*"),
        PunctuationDictionaryRule(aliases: ["underscore"], symbol: "_"),
        PunctuationDictionaryRule(aliases: ["pipe", "vertical bar"], symbol: "|"),
        PunctuationDictionaryRule(aliases: ["tilde"], symbol: "~"),
        PunctuationDictionaryRule(aliases: ["caret"], symbol: "^"),
        PunctuationDictionaryRule(aliases: ["backtick", "back tick"], symbol: "`"),
    ]

    struct PunctuationDictionaryRule: Codable, Identifiable, Hashable {
        let id: UUID
        var aliases: [String]
        var symbol: String

        init(aliases: [String], symbol: String) {
            self.id = UUID()
            self.aliases = Self.normalizedAliases(aliases)
            self.symbol = Self.normalizedSymbol(symbol) ?? symbol
        }

        init(id: UUID, aliases: [String], symbol: String) {
            self.id = id
            self.aliases = Self.normalizedAliases(aliases)
            self.symbol = Self.normalizedSymbol(symbol) ?? symbol
        }

        static func normalizedAlias(_ value: String) -> String? {
            let alias = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return alias.isEmpty ? nil : alias
        }

        static func normalizedAliases(_ values: [String]) -> [String] {
            var seen: Set<String> = []
            var aliases: [String] = []
            aliases.reserveCapacity(values.count)

            for value in values {
                guard let alias = self.normalizedAlias(value), !seen.contains(alias) else { continue }
                seen.insert(alias)
                aliases.append(alias)
            }

            return aliases
        }

        static func normalizedSymbol(_ value: String) -> String? {
            let symbol = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return symbol.isEmpty ? nil : symbol
        }
    }

    static func normalizedPunctuationDictionaryPrefix(_ value: String) -> String? {
        let prefix = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return prefix.isEmpty ? nil : prefix
    }

    var punctuationDictionaryPrefix: String {
        get {
            guard let stored = self.defaults.string(forKey: Keys.punctuationDictionaryPrefix),
                  let normalized = Self.normalizedPunctuationDictionaryPrefix(stored)
            else {
                return Self.defaultPunctuationDictionaryPrefix
            }
            return normalized
        }
        set {
            objectWillChange.send()
            self.defaults.set(
                Self.normalizedPunctuationDictionaryPrefix(newValue) ?? Self.defaultPunctuationDictionaryPrefix,
                forKey: Keys.punctuationDictionaryPrefix
            )
        }
    }

    var punctuationDictionaryRules: [PunctuationDictionaryRule] {
        get {
            guard let data = defaults.data(forKey: Keys.punctuationDictionaryRules),
                  let decoded = try? JSONDecoder().decode([PunctuationDictionaryRule].self, from: data)
            else {
                return Self.defaultPunctuationDictionaryRules
            }
            return decoded.compactMap { rule in
                let aliases = PunctuationDictionaryRule.normalizedAliases(rule.aliases)
                guard !aliases.isEmpty,
                      let symbol = PunctuationDictionaryRule.normalizedSymbol(rule.symbol)
                else {
                    return nil
                }
                return PunctuationDictionaryRule(id: rule.id, aliases: aliases, symbol: symbol)
            }
        }
        set {
            objectWillChange.send()
            let normalizedRules = newValue.compactMap { rule -> PunctuationDictionaryRule? in
                let aliases = PunctuationDictionaryRule.normalizedAliases(rule.aliases)
                guard !aliases.isEmpty,
                      let symbol = PunctuationDictionaryRule.normalizedSymbol(rule.symbol)
                else {
                    return nil
                }
                return PunctuationDictionaryRule(id: rule.id, aliases: aliases, symbol: symbol)
            }
            if let encoded = try? JSONEncoder().encode(normalizedRules) {
                self.defaults.set(encoded, forKey: Keys.punctuationDictionaryRules)
            }
        }
    }

    var spokenFormattingActionRules: [SpokenFormattingActionRule] {
        get {
            guard let data = defaults.data(forKey: Keys.spokenFormattingActionRules),
                  let decoded = try? JSONDecoder().decode([SpokenFormattingActionRule].self, from: data)
            else {
                return Self.defaultSpokenFormattingActionRules
            }

            var rulesByAction: [SpokenFormattingAction: SpokenFormattingActionRule] = [:]
            for rule in decoded where rulesByAction[rule.action] == nil {
                rulesByAction[rule.action] = rule
            }
            let orderedRules = SpokenFormattingAction.allCases.map { action in
                guard let rule = rulesByAction[action] else {
                    return Self.defaultSpokenFormattingActionRules.first { $0.action == action }
                        ?? SpokenFormattingActionRule(action: action, aliases: [], isEnabled: false)
                }
                return SpokenFormattingActionRule(
                    action: action,
                    aliases: rule.aliases,
                    isEnabled: rule.isEnabled
                )
            }
            return self.removingDuplicateSpokenFormattingAliases(from: orderedRules)
        }
        set {
            objectWillChange.send()
            var rulesByAction: [SpokenFormattingAction: SpokenFormattingActionRule] = [:]
            for rule in newValue where rulesByAction[rule.action] == nil {
                rulesByAction[rule.action] = rule
            }
            let orderedRules = SpokenFormattingAction.allCases.map { action in
                guard let rule = rulesByAction[action] else {
                    return SpokenFormattingActionRule(action: action, aliases: [], isEnabled: false)
                }
                return SpokenFormattingActionRule(
                    action: action,
                    aliases: rule.aliases,
                    isEnabled: rule.isEnabled
                )
            }
            let normalizedRules = self.removingDuplicateSpokenFormattingAliases(from: orderedRules)
            if let encoded = try? JSONEncoder().encode(normalizedRules) {
                self.defaults.set(encoded, forKey: Keys.spokenFormattingActionRules)
            }
        }
    }

    private func removingDuplicateSpokenFormattingAliases(
        from rules: [SpokenFormattingActionRule]
    ) -> [SpokenFormattingActionRule] {
        var claimedAliases = Set(self.punctuationDictionaryRules.flatMap(\.aliases))
        return rules.map { rule in
            let uniqueAliases = rule.aliases.filter { claimedAliases.insert($0).inserted }
            return SpokenFormattingActionRule(
                action: rule.action,
                aliases: uniqueAliases,
                isEnabled: rule.isEnabled
            )
        }
    }

    // MARK: - GAAV Mode

    /// Legacy combined GAAV setting. New behavior uses the split formatting toggles below.
    var gaavModeEnabled: Bool {
        get { self.defaults.object(forKey: Keys.gaavModeEnabled) as? Bool ?? false }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.gaavModeEnabled)
        }
    }

    var gaavLowercaseFirstLetterEnabled: Bool {
        get {
            self.defaults.object(forKey: Keys.gaavLowercaseFirstLetterEnabled) as? Bool ?? self.gaavModeEnabled
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.gaavLowercaseFirstLetterEnabled)
        }
    }

    var gaavRemoveTrailingPeriodEnabled: Bool {
        get {
            self.defaults.object(forKey: Keys.gaavRemoveTrailingPeriodEnabled) as? Bool ?? self.gaavModeEnabled
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.gaavRemoveTrailingPeriodEnabled)
        }
    }

    // MARK: - Continuous Dictation Mode

    /// Legacy combined continuous-dictation setting. New behavior uses the split toggles below.
    var continuousDictationModeEnabled: Bool {
        get { self.defaults.object(forKey: Keys.continuousDictationModeEnabled) as? Bool ?? false }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.continuousDictationModeEnabled)
        }
    }

    var continuousDictationSpacingEnabled: Bool {
        get {
            self.defaults.object(forKey: Keys.continuousDictationSpacingEnabled) as? Bool ?? true
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.continuousDictationSpacingEnabled)
        }
    }

    var contextAwareCapitalizationEnabled: Bool {
        get {
            self.defaults.object(forKey: Keys.contextAwareCapitalizationEnabled) as? Bool ?? true
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.contextAwareCapitalizationEnabled)
        }
    }

    var needsDictationFormattingContext: Bool {
        self.continuousDictationSpacingEnabled || self.contextAwareCapitalizationEnabled
    }

    // MARK: - Media Playback Control

    /// mVoice: lower the system output volume to 20% while recording, then fade it back.
    var duckOutputDuringRecording: Bool {
        get { self.defaults.object(forKey: Keys.duckOutputDuringRecording) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.duckOutputDuringRecording)
        }
    }

    /// When enabled, automatically pauses system media playback when transcription starts.
    /// Only resumes if mVoice was the one that paused it.
    var pauseMediaDuringTranscription: Bool {
        get { self.defaults.object(forKey: Keys.pauseMediaDuringTranscription) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.pauseMediaDuringTranscription)
        }
    }

    // MARK: - Custom Dictionary

    /// A custom dictionary entry that maps multiple misheard/alternate spellings to a correct replacement.
    /// For example: ["m voice", "em voice"] -> "mVoice"
    nonisolated struct CustomDictionaryEntry: Codable, Identifiable, Hashable, Sendable {
        let id: UUID
        /// Words/phrases to look for (case-insensitive matching)
        var triggers: [String]
        /// The correct replacement text
        var replacement: String

        init(triggers: [String], replacement: String) {
            self.id = UUID()
            self.triggers = triggers.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            self.replacement = replacement
        }

        init(id: UUID, triggers: [String], replacement: String) {
            self.id = id
            self.triggers = triggers.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            self.replacement = replacement
        }

        /// Trims padding around visible replacement text while preserving an intentional
        /// all-whitespace payload such as a newline, space, or tab.
        static func sanitizedReplacement(_ text: String) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? text : trimmed
        }
    }

    var vocabularyBoostingEnabled: Bool {
        get {
            let value = self.defaults.object(forKey: Keys.vocabularyBoostingEnabled)
            return value as? Bool ?? false
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.vocabularyBoostingEnabled)
            NotificationCenter.default.post(name: .parakeetVocabularyDidChange, object: nil)
        }
    }

    enum AutomaticDictionarySuggestionFrequency: Int, Codable, CaseIterable, Identifiable {
        case first = 1
        case second = 2
        case third = 3

        var id: Int { self.rawValue }

        var displayName: String {
            switch self {
            case .first: String(localized: "1 исправления", locale: AppLanguage.current.locale)
            case .second: String(localized: "2 исправлений", locale: AppLanguage.current.locale)
            case .third: String(localized: "3 исправлений", locale: AppLanguage.current.locale)
            }
        }
    }

    enum AutomaticDictionaryPromptDelay: Int, Codable, CaseIterable, Identifiable {
        case threeQuarters = 750
        case one = 1000
        case two = 2000
        case three = 3000

        var id: Int { self.rawValue }
        var displayName: String {
            switch self {
            case .threeQuarters: String(localized: "0,75 секунды", locale: AppLanguage.current.locale)
            case .one: String(localized: "1 секунда", locale: AppLanguage.current.locale)
            case .two: String(localized: "2 секунды", locale: AppLanguage.current.locale)
            case .three: String(localized: "3 секунды", locale: AppLanguage.current.locale)
            }
        }

        var inactivityNanoseconds: UInt64 { UInt64(self.rawValue) * 1_000_000 }
        // Leaving the corrected word should never wait longer than inactivity.
        var completionNanoseconds: UInt64 { min(self.inactivityNanoseconds, 1_000_000_000) }
    }

    var automaticDictionaryPromptDelay: AutomaticDictionaryPromptDelay {
        get {
            AutomaticDictionaryPromptDelay(rawValue: self.defaults.integer(forKey: Keys.automaticDictionaryPromptDelay)) ?? .three
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.automaticDictionaryPromptDelay)
        }
    }

    var automaticDictionaryLearningEnabled: Bool {
        get { self.defaults.object(forKey: Keys.automaticDictionaryLearningEnabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.automaticDictionaryLearningEnabled)
        }
    }

    var automaticDictionarySuggestionFrequency: AutomaticDictionarySuggestionFrequency {
        get {
            let stored = self.defaults.integer(forKey: Keys.automaticDictionarySuggestionFrequency)
            return AutomaticDictionarySuggestionFrequency(rawValue: stored) ?? .first
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.automaticDictionarySuggestionFrequency)
        }
    }

    var pronunciationMatchingEnabled: Bool {
        get { self.defaults.object(forKey: Keys.pronunciationMatchingEnabled) as? Bool ?? false }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.pronunciationMatchingEnabled)
        }
    }

    /// Custom dictionary entries for word replacement
    var customDictionaryEntries: [CustomDictionaryEntry] {
        get {
            guard let data = defaults.data(forKey: Keys.customDictionaryEntries),
                  let decoded = try? JSONDecoder().decode([CustomDictionaryEntry].self, from: data)
            else {
                return []
            }
            return decoded
        }
        set {
            objectWillChange.send()
            if let encoded = try? JSONEncoder().encode(newValue) {
                self.defaults.set(encoded, forKey: Keys.customDictionaryEntries)
            }
        }
    }

    // MARK: - Speech Model (Unified ASR Model Selection)

    /// Unified speech recognition model selection.
    /// Replaces the old TranscriptionProviderOption + WhisperModelSize dual-setting.
    enum SpeechModel: String, CaseIterable, Identifiable, Codable {
        /// Temporarily disabled in UI/runtime while Parakeet word boosting work is prioritized.
        /// Flip to `true` in a future round to re-enable Qwen without deleting implementation.
        static let qwenPreviewEnabled = false

        // MARK: - MVoiceAudio Models (Apple Silicon Only)

        case parakeetTDT = "parakeet-tdt"
        case parakeetTDTv2 = "parakeet-tdt-v2"
        case parakeetRealtime = "parakeet-realtime"
        case qwen3Asr = "qwen3-asr"

        // MARK: - Apple Native

        case appleSpeech = "apple-speech"
        case appleSpeechAnalyzer = "apple-speech-analyzer"

        // MARK: - Whisper Models (Universal)

        case whisperTiny = "whisper-tiny"
        case whisperBase = "whisper-base"
        case whisperSmall = "whisper-small"
        case whisperMedium = "whisper-medium"
        case whisperLargeTurbo = "whisper-large-turbo"
        case whisperLarge = "whisper-large"

        // MARK: - Other transcribe.cpp Models

        case qwen3Asr17B = "qwen3-asr-1.7b"

        var parakeetDescriptor: ParakeetSpeechModelCatalog.Descriptor? {
            ParakeetSpeechModelCatalog.descriptor(forModelID: self.rawValue)
        }

        /// Relative product ratings for display and sorting, not benchmark accuracy.
        var hasPerformanceRatings: Bool {
            guard let descriptor = self.parakeetDescriptor else { return true }
            return descriptor.performanceRatings != nil
        }

        var id: String {
            rawValue
        }

        /// Backups may name a model that was removed; decode it as the default model instead of failing.
        init(from decoder: Decoder) throws {
            let rawValue = try decoder.singleValueContainer().decode(String.self)
            self = SpeechModel(rawValue: rawValue) ?? .defaultModel
        }

        // MARK: - Display Properties

        var displayName: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.displayName ?? self.rawValue
            case .parakeetRealtime: return String(localized: "Parakeet Flash (бета)", locale: AppLanguage.current.locale)
            case .qwen3Asr: return String(localized: "Qwen3 ASR (бета)", locale: AppLanguage.current.locale)
            case .appleSpeech: return String(localized: "Apple ASR (старая)", locale: AppLanguage.current.locale)
            case .appleSpeechAnalyzer: return String(localized: "Apple Speech — macOS 26+", locale: AppLanguage.current.locale)
            case .whisperTiny: return String(localized: "Whisper Tiny", locale: AppLanguage.current.locale)
            case .whisperBase: return String(localized: "Whisper Base", locale: AppLanguage.current.locale)
            case .whisperSmall: return String(localized: "Whisper Small", locale: AppLanguage.current.locale)
            case .whisperMedium: return String(localized: "Whisper Medium", locale: AppLanguage.current.locale)
            case .whisperLargeTurbo: return String(localized: "Whisper Large Turbo", locale: AppLanguage.current.locale)
            case .whisperLarge: return String(localized: "Whisper Large", locale: AppLanguage.current.locale)
            case .qwen3Asr17B: return String(localized: "Qwen3 ASR 1.7B", locale: AppLanguage.current.locale)
            }
        }

        var languageSupport: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.languageSupport ?? String(localized: "Только английский", locale: AppLanguage.current.locale)
            case .parakeetRealtime: return String(localized: "Только английский (потоково)", locale: AppLanguage.current.locale)
            case .qwen3Asr, .qwen3Asr17B: return String(localized: "30 языков", locale: AppLanguage.current.locale)
            case .appleSpeech: return String(localized: "Языки системы", locale: AppLanguage.current.locale)
            case .appleSpeechAnalyzer: return "EN, ES, FR, DE, IT, JA, KO, PT, ZH"
            case .whisperTiny, .whisperBase, .whisperSmall, .whisperMedium, .whisperLargeTurbo, .whisperLarge:
                return String(localized: "99 языков", locale: AppLanguage.current.locale)
            }
        }

        var downloadSize: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.downloadSize ?? ""
            case .parakeetRealtime: return "~428.4 MiB"
            case .qwen3Asr: return "~2.0 GiB"
            case .appleSpeech: return String(localized: "Встроена", locale: AppLanguage.current.locale)
            case .appleSpeechAnalyzer: return String(localized: "Встроена", locale: AppLanguage.current.locale)
            case .whisperTiny: return "~43.9 MiB"
            case .whisperBase: return "~81.0 MiB"
            case .whisperSmall: return "~257.3 MiB"
            case .whisperMedium: return "~793.0 MiB"
            case .whisperLargeTurbo: return "~845.3 MiB"
            case .whisperLarge: return "~1.55 GiB"
            case .qwen3Asr17B: return "~2.03 GiB"
            }
        }

        var expectedDownloadBytes: Int64 {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.expectedDownloadBytes ?? 0
            case .parakeetRealtime: return 449_190_189
            case .qwen3Asr: return 2000 * 1024 * 1024
            case .whisperTiny: return 45_981_088
            case .whisperBase: return 84_962_880
            case .whisperSmall: return 269_751_136
            case .whisperMedium: return 831_538_144
            case .whisperLargeTurbo: return 886_381_728
            case .whisperLarge: return 1_668_741_440
            case .qwen3Asr17B: return 2_185_030_624
            case .appleSpeech, .appleSpeechAnalyzer: return 0
            }
        }

        var requiresAppleSilicon: Bool {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime, .qwen3Asr, .qwen3Asr17B: return true
            default: return false
            }
        }

        var isWhisperModel: Bool {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime, .qwen3Asr, .qwen3Asr17B, .appleSpeech,
                 .appleSpeechAnalyzer: return false
            default: return true
            }
        }

        /// The GGUF filename for transcribe.cpp Whisper models.
        var whisperModelFile: String? {
            switch self {
            case .whisperTiny: return "whisper-tiny-Q8_0.gguf"
            case .whisperBase: return "whisper-base-Q8_0.gguf"
            case .whisperSmall: return "whisper-small-Q8_0.gguf"
            case .whisperMedium: return "whisper-medium-Q8_0.gguf"
            case .whisperLargeTurbo: return "whisper-large-v3-turbo-Q8_0.gguf"
            case .whisperLarge: return "whisper-large-v3-Q8_0.gguf"
            case .qwen3Asr17B: return "Qwen3-ASR-1.7B-Q8_0.gguf"
            default: return nil
            }
        }

        var legacyWhisperModelFile: String? {
            switch self {
            case .whisperTiny: return "ggml-tiny.bin"
            case .whisperBase: return "ggml-base.bin"
            case .whisperSmall: return "ggml-small.bin"
            case .whisperMedium: return "ggml-medium.bin"
            case .whisperLargeTurbo: return "ggml-large-v3-turbo.bin"
            case .whisperLarge: return "ggml-large-v3.bin"
            default: return nil
            }
        }

        static let legacyWhisperModelFiles: Set<String> = [
            "ggml-tiny.bin",
            "ggml-base.bin",
            "ggml-small.bin",
            "ggml-medium.bin",
            "ggml-large-v3-turbo.bin",
            "ggml-large-v3.bin",
        ]

        /// The short model name for whisper.cpp internal usage
        var whisperModelName: String? {
            switch self {
            case .whisperTiny: return "tiny"
            case .whisperBase: return "base"
            case .whisperSmall: return "small"
            case .whisperMedium: return "medium"
            case .whisperLargeTurbo: return "large-v3-turbo"
            case .whisperLarge: return "large-v3"
            default: return nil
            }
        }

        // MARK: - Architecture Filtering

        /// Requires macOS 26 (Tahoe) or later
        var requiresMacOS26: Bool {
            switch self {
            case .appleSpeechAnalyzer: return true
            default: return false
            }
        }

        /// Requires macOS 15 or later.
        var requiresMacOS15: Bool {
            switch self {
            case .qwen3Asr: return true
            default: return false
            }
        }

        /// Returns models available for the current Mac's architecture and OS
        /// mVoice: только две модели — Parakeet v3 (по умолчанию) и Whisper turbo.
        static let mVoiceModels: Set<SpeechModel> = [.parakeetTDT, .whisperLargeTurbo]

        /// Модели, которые Макс сам добавил на экран «Модель» (кнопка «Добавить модель»).
        static let mVoiceExtraModelsKey = "MVExtraSpeechModels"

        static var mVoiceExtraModels: [SpeechModel] {
            get {
                let raw = UserDefaults.standard.stringArray(forKey: Self.mVoiceExtraModelsKey) ?? []
                return raw.compactMap { SpeechModel(rawValue: $0) }
                    .filter { !Self.mVoiceModels.contains($0) }
            }
            set {
                var seen = Set<SpeechModel>()
                let unique = newValue.filter { !Self.mVoiceModels.contains($0) && seen.insert($0).inserted }
                UserDefaults.standard.set(unique.map(\.rawValue), forKey: Self.mVoiceExtraModelsKey)
                Task { @MainActor in SettingsStore.shared.objectWillChange.send() }
            }
        }

        /// Модели, которые можно добавить: работают на этом Mac и ещё не в списке.
        static var mVoiceAddableModels: [SpeechModel] {
            let extra = Set(Self.mVoiceExtraModels)
            return allCases.filter {
                !Self.mVoiceModels.contains($0) && !extra.contains($0)
                    && Self.isSupportedOnThisMac($0)
            }
        }

        static var availableModels: [SpeechModel] {
            let extra = Set(Self.mVoiceExtraModels)
            return allCases.filter { model in
                (Self.mVoiceModels.contains(model) || extra.contains(model)) && Self.isSupportedOnThisMac(model)
            }
        }

        static func isSupportedOnThisMac(_ model: SpeechModel) -> Bool {
            if model == .whisperLargeTurbo, !CPUArchitecture.isAppleSilicon {
                return false
            }
            if model == .whisperLarge, !CPUArchitecture.isAppleSilicon {
                return false
            }
            if model == .qwen3Asr, !Self.qwenPreviewEnabled {
                return false
            }
            // Filter by Apple Silicon requirement
            if model.requiresAppleSilicon, !CPUArchitecture.isAppleSilicon {
                return false
            }
            // Filter by macOS 15 requirement
            if model.requiresMacOS15, #unavailable(macOS 15.0) {
                return false
            }
            // Filter by macOS 26 requirement
            if model.requiresMacOS26 {
                if #available(macOS 26.0, *) {
                    return true
                } else {
                    return false
                }
            }
            return true
        }

        /// Default model for the current architecture
        static var defaultModel: SpeechModel {
            CPUArchitecture.isAppleSilicon ? .parakeetTDT : .whisperBase
        }

        // MARK: - UI Card Metadata

        /// Human-readable marketing name for the card UI
        var humanReadableName: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.humanReadableName ?? self.rawValue
            case .parakeetRealtime: return String(localized: "Быстрая диктовка", locale: AppLanguage.current.locale)
            case .qwen3Asr: return String(localized: "Qwen3 — многоязычная", locale: AppLanguage.current.locale)
            case .appleSpeech: return String(localized: "Apple ASR (старая)", locale: AppLanguage.current.locale)
            case .appleSpeechAnalyzer: return String(localized: "Apple Speech — macOS 26+", locale: AppLanguage.current.locale)
            case .whisperTiny: return String(localized: "Быстрая и лёгкая", locale: AppLanguage.current.locale)
            case .whisperBase: return String(localized: "Стандартная", locale: AppLanguage.current.locale)
            case .whisperSmall: return String(localized: "Баланс скорости и точности", locale: AppLanguage.current.locale)
            case .whisperMedium: return String(localized: "Среднее качество", locale: AppLanguage.current.locale)
            case .whisperLargeTurbo: return String(localized: "Выше качество, быстрее", locale: AppLanguage.current.locale)
            case .whisperLarge: return String(localized: "Максимальная точность", locale: AppLanguage.current.locale)
            case .qwen3Asr17B: return String(localized: "Qwen3 — многоязычная 1.7B", locale: AppLanguage.current.locale)
            }
        }

        /// One-line description for the card UI
        var cardDescription: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2:
                return self.parakeetDescriptor?.cardDescription ?? ""
            case .parakeetRealtime:
                return String(localized: "Потоковая диктовка на английском прямо на Mac: текст появляется сразу, конец фразы определяется сам.", locale: AppLanguage.current.locale)
            case .qwen3Asr:
                return String(localized: "Многоязычное распознавание Qwen3. Качество выше, памяти нужно больше.", locale: AppLanguage.current.locale)
            case .appleSpeech:
                return String(localized: "Встроенное распознавание речи macOS. Ничего скачивать не нужно.", locale: AppLanguage.current.locale)
            case .appleSpeechAnalyzer:
                return String(localized: "Современное распознавание на устройстве для новых версий macOS.", locale: AppLanguage.current.locale)
            case .whisperTiny:
                return String(localized: "Почти не нагружает Mac. Для старых Mac и экономии батареи.", locale: AppLanguage.current.locale)
            case .whisperBase:
                return String(localized: "Хороший баланс скорости и точности. Работает на любом Mac.", locale: AppLanguage.current.locale)
            case .whisperSmall:
                return String(localized: "Точнее, чем Base. Умеренная нагрузка.", locale: AppLanguage.current.locale)
            case .whisperMedium:
                return String(localized: "Высокая точность для сложных задач. Нужно больше памяти.", locale: AppLanguage.current.locale)
            case .whisperLargeTurbo:
                return String(localized: "Почти максимальная точность при хорошей скорости.", locale: AppLanguage.current.locale)
            case .whisperLarge:
                return String(localized: "Наивысшая точность. Большой файл, много памяти.", locale: AppLanguage.current.locale)
            case .qwen3Asr17B:
                return String(localized: "Сама определяет 30 языков. Распознаёт на Mac после окончания записи.", locale: AppLanguage.current.locale)
            }
        }

        /// Minimum recommended RAM in GB for this model to run safely
        var requiredMemoryGB: Double {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime:
                return 4.0
            case .qwen3Asr:
                return 8.0
            case .appleSpeech, .appleSpeechAnalyzer:
                return 2.0 // Built-in, minimal overhead
            case .whisperTiny:
                return 2.0
            case .whisperBase:
                return 3.0
            case .whisperSmall:
                return 4.0
            case .whisperMedium:
                return 5.0
            case .whisperLargeTurbo:
                return 6.0
            case .whisperLarge:
                return 8.0
            case .qwen3Asr17B:
                return 6.0
            }
        }

        /// Warning text for models with high memory requirements, nil if no warning needed
        var memoryWarning: String? {
            switch self {
            case .qwen3Asr:
                return String(localized: "⚠️ Нужно от 8 ГБ памяти. Лучше на новых Mac с Apple Silicon.", locale: AppLanguage.current.locale)
            case .whisperLarge:
                return String(localized: "⚠️ Нужно от 10 ГБ памяти. При нехватке памяти может завершиться с ошибкой.", locale: AppLanguage.current.locale)
            case .whisperLargeTurbo:
                return String(localized: "⚠️ Нужно от 8 ГБ памяти. На некоторых Mac работает нестабильно.", locale: AppLanguage.current.locale)
            case .whisperMedium:
                return String(localized: "Для стабильной работы нужно от 6 ГБ памяти.", locale: AppLanguage.current.locale)
            default:
                return nil
            }
        }

        /// Speed rating (1-5, higher is faster)
        var speedRating: Int {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.performanceRatings?.speedRating ?? 0
            case .parakeetRealtime: return 5
            case .qwen3Asr: return 3
            case .appleSpeech: return 4
            case .appleSpeechAnalyzer: return 4
            case .whisperTiny: return 4
            case .whisperBase: return 4
            case .whisperSmall: return 3
            case .whisperMedium: return 2
            case .whisperLargeTurbo: return 3
            case .whisperLarge: return 1
            case .qwen3Asr17B: return 3
            }
        }

        /// Accuracy rating (1-5, higher is more accurate)
        var accuracyRating: Int {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.performanceRatings?.accuracyRating ?? 0
            case .parakeetRealtime: return 4
            case .qwen3Asr: return 4
            case .appleSpeech: return 4
            case .appleSpeechAnalyzer: return 4
            case .whisperTiny: return 2
            case .whisperBase: return 3
            case .whisperSmall: return 4
            case .whisperMedium: return 4
            case .whisperLargeTurbo: return 5
            case .whisperLarge: return 5
            case .qwen3Asr17B: return 5
            }
        }

        /// Exact speed percentage (0.0 - 1.0) for the liquid bars
        var speedPercent: Double {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.performanceRatings?.speedPercent ?? 0
            case .parakeetRealtime: return 1.0
            case .qwen3Asr: return 0.45
            case .appleSpeech: return 0.60
            case .appleSpeechAnalyzer: return 0.85
            case .whisperTiny: return 0.90
            case .whisperBase: return 0.80
            case .whisperSmall: return 0.60
            case .whisperMedium: return 0.40
            case .whisperLargeTurbo: return 0.65
            case .whisperLarge: return 0.20
            case .qwen3Asr17B: return 0.50
            }
        }

        /// Exact accuracy percentage (0.0 - 1.0) for the liquid bars
        var accuracyPercent: Double {
            switch self {
            case .parakeetTDT, .parakeetTDTv2: return self.parakeetDescriptor?.performanceRatings?.accuracyPercent ?? 0
            case .parakeetRealtime: return 0.75
            case .qwen3Asr: return 0.90
            case .appleSpeech: return 0.60
            case .appleSpeechAnalyzer: return 0.80
            case .whisperTiny: return 0.40
            case .whisperBase: return 0.60
            case .whisperSmall: return 0.70
            case .whisperMedium: return 0.80
            case .whisperLargeTurbo: return 0.95
            case .whisperLarge: return 1.00
            case .qwen3Asr17B: return 1.00
            }
        }

        /// Optional badge text for the card (e.g., "Выбор mVoice")
        var badgeText: String? {
            switch self {
            case .parakeetTDT: return String(localized: "Выбор mVoice", locale: AppLanguage.current.locale)
            case .parakeetTDTv2: return String(localized: "Выбор mVoice", locale: AppLanguage.current.locale)
            case .parakeetRealtime: return String(localized: "Бета", locale: AppLanguage.current.locale)
            case .qwen3Asr: return String(localized: "Бета", locale: AppLanguage.current.locale)
            case .qwen3Asr17B: return nil
            case .appleSpeechAnalyzer: return String(localized: "Новая", locale: AppLanguage.current.locale)
            default: return nil
            }
        }

        /// Optimization level for Apple Silicon (for display)
        var appleSiliconOptimized: Bool {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime, .qwen3Asr, .appleSpeechAnalyzer:
                return true
            default:
                return false
            }
        }

        /// Whether this model supports real-time streaming/chunk processing.
        /// Large Whisper models are too slow for streaming, so they only do final transcription on stop.
        var supportsStreaming: Bool {
            switch self {
            case .qwen3Asr, .qwen3Asr17B, .whisperMedium, .whisperLargeTurbo, .whisperLarge:
                return false // Too slow for real-time chunk processing
            default:
                return true // All other models support streaming
            }
        }

        var supportsPronunciationMatching: Bool {
            #if arch(arm64)
            switch self {
            case .parakeetTDT, .parakeetTDTv2:
                return true
            default:
                return false
            }
            #else
            return false
            #endif
        }

        /// Preview update cadence for real-time transcription.
        /// Models without native incremental decoding should use a slower interval.
        var streamingPreviewIntervalSeconds: Double {
            switch self {
            case .parakeetRealtime:
                return 0.2
            default:
                return 0.6
            }
        }

        /// Minimum audio required before attempting a preview decode.
        var minimumStreamingPreviewSeconds: Double {
            switch self {
            case .parakeetRealtime:
                return 0.2
            default:
                return 1.0
            }
        }

        /// Provider category for tab grouping
        enum Provider: String, CaseIterable {
            case nvidia = "NVIDIA"
            case apple = "Apple"
            case openai = "OpenAI"
            case qwen = "Qwen"
        }

        /// Which provider this model belongs to
        var provider: Provider {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime:
                return .nvidia
            case .appleSpeech, .appleSpeechAnalyzer:
                return .apple
            case .qwen3Asr, .qwen3Asr17B:
                return .qwen
            case .whisperTiny, .whisperBase, .whisperSmall, .whisperMedium, .whisperLargeTurbo, .whisperLarge:
                return .openai
            }
        }

        /// Get models filtered by provider
        static func models(for provider: Provider) -> [SpeechModel] {
            self.availableModels.filter { $0.provider == provider }
        }

        /// Whether this model is built-in or already downloaded on disk
        var isInstalled: Bool {
            switch self {
            case .appleSpeech, .appleSpeechAnalyzer:
                return true
            case .parakeetTDT, .parakeetTDTv2:
                #if canImport(MVoiceAudio)
                guard let descriptor = self.parakeetDescriptor else { return false }
                return Self.parakeetModelsExist(descriptor: descriptor)
                #else
                return false
                #endif
            case .parakeetRealtime:
                #if canImport(MVoiceAudio)
                return Self.parakeetRealtimeModelsExist()
                #else
                return false
                #endif
            case .qwen3Asr:
                #if canImport(MVoiceAudio) && ENABLE_QWEN
                if #available(macOS 15.0, *) {
                    return Qwen3AsrModels.modelsExist(at: Qwen3AsrModels.defaultCacheDirectory())
                }
                return false
                #else
                return false
                #endif
            default:
                // Whisper models
                guard let whisperFile = self.whisperModelFile else { return false }
                let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                    .appendingPathComponent("WhisperModels")
                let modelURL = directory?.appendingPathComponent(whisperFile)
                guard
                    let modelURL,
                    let attributes = try? FileManager.default.attributesOfItem(atPath: modelURL.path),
                    let size = attributes[.size] as? NSNumber,
                    size.int64Value > 0
                else {
                    return false
                }
                return size.int64Value == self.expectedDownloadBytes
            }
        }

        #if canImport(MVoiceAudio)
        private static func parakeetModelsExist(descriptor: ParakeetSpeechModelCatalog.Descriptor) -> Bool {
            let modelsDirectory = AsrModels.defaultCacheDirectory().deletingLastPathComponent()
            let directory = descriptor.cacheDirectory(in: modelsDirectory)
            return descriptor.artifactsAreComplete(at: directory)
        }

        private static func parakeetRealtimeModelsExist() -> Bool {
            let modelsDirectory = AsrModels.defaultCacheDirectory().deletingLastPathComponent()
            let modelDirectory = modelsDirectory
                .appendingPathComponent("parakeet-eou-streaming", isDirectory: true)
                .appendingPathComponent(Repo.parakeetEou160.folderName, isDirectory: true)

            return ModelNames.ParakeetEOU.requiredModels.allSatisfy { modelName in
                let artifact = modelDirectory.appendingPathComponent(modelName)
                return HuggingFaceModelDownloader.artifactIsComplete(
                    at: artifact,
                    isDirectory: modelName.hasSuffix(".mlmodelc")
                )
            }
        }
        #endif

        /// Brand/provider name for the model (NVIDIA, Apple, OpenAI)
        var brandName: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime:
                return "NVIDIA"
            case .qwen3Asr, .qwen3Asr17B:
                return "Qwen"
            case .appleSpeech, .appleSpeechAnalyzer:
                return "Apple"
            case .whisperTiny, .whisperBase, .whisperSmall, .whisperMedium, .whisperLargeTurbo, .whisperLarge:
                return "OpenAI"
            }
        }

        /// Whether this model uses Apple's SF Symbol for branding (apple.logo)
        var usesAppleLogo: Bool {
            switch self {
            case .appleSpeech, .appleSpeechAnalyzer: return true
            default: return false
            }
        }

        /// Brand color for the provider badge
        var brandColorHex: String {
            switch self {
            case .parakeetTDT, .parakeetTDTv2, .parakeetRealtime:
                return "#76B900"
            case .qwen3Asr, .qwen3Asr17B:
                return "#E67E22"
            case .appleSpeech, .appleSpeechAnalyzer:
                return "#A2AAAD" // Apple Gray
            case .whisperTiny, .whisperBase, .whisperSmall, .whisperMedium, .whisperLargeTurbo, .whisperLarge:
                return "#10A37F" // OpenAI Teal
            }
        }
    }

    // MARK: - Transcription Provider (ASR)

    /// Available transcription providers
    enum TranscriptionProviderOption: String, CaseIterable, Identifiable {
        case auto
        case coreML
        case whisper

        init?(storedValue: String) {
            self.init(rawValue: storedValue == "fluidAudio" ? "coreML" : storedValue)
        }

        var id: String {
            rawValue
        }

        var displayName: String {
            switch self {
            case .auto: return String(localized: "Автоматически (рекомендуется)", locale: AppLanguage.current.locale)
            case .coreML: return String(localized: "CoreML (Apple Silicon)", locale: AppLanguage.current.locale)
            case .whisper: return String(localized: "Whisper (Intel/Universal)", locale: AppLanguage.current.locale)
            }
        }

        var description: String {
            switch self {
            case .auto: return String(localized: "CoreML на Apple Silicon, Whisper на Intel", locale: AppLanguage.current.locale)
            case .coreML: return String(localized: "Быстрое распознавание на CoreML для чипов серии M", locale: AppLanguage.current.locale)
            case .whisper: return String(localized: "whisper.cpp на процессоре, работает на любом Mac", locale: AppLanguage.current.locale)
            }
        }
    }

    /// Selected transcription provider - defaults to "auto" which picks based on architecture
    var selectedTranscriptionProvider: TranscriptionProviderOption {
        get {
            self.migrateTranscriptionProviderIfNeeded()
            return self.defaults.string(forKey: Keys.selectedTranscriptionProvider)
                .flatMap(TranscriptionProviderOption.init(rawValue:)) ?? .auto
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.selectedTranscriptionProvider)
        }
    }

    private func migrateTranscriptionProviderIfNeeded() {
        guard let rawValue = self.defaults.string(forKey: Keys.selectedTranscriptionProvider),
              let option = TranscriptionProviderOption(storedValue: rawValue),
              rawValue != option.rawValue else { return }
        self.defaults.set(option.rawValue, forKey: Keys.selectedTranscriptionProvider)
    }

    /// Selected Whisper model size - defaults to "base"
    var whisperModelSize: WhisperModelSize {
        get {
            guard let rawValue = defaults.string(forKey: Keys.whisperModelSize),
                  let size = WhisperModelSize(rawValue: rawValue)
            else {
                return .base
            }
            return size
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.whisperModelSize)
        }
    }
}

// swiftlint:enable type_body_length

private extension SettingsStore {
    /// Keys
    enum Keys {
        static let enableAIProcessing = "EnableAIProcessing"
        static let showMainWindowAtLoginLaunch = "ShowMainWindowAtLoginLaunch"
        static let fileTranscriptionSpeakerLabelsEnabled = "FileTranscriptionSpeakerLabelsEnabled"
        static let fileTranscriptionExpectedSpeakerCount = "FileTranscriptionExpectedSpeakerCount"
        static let dictationPromptOff = "DictationPromptOff"
        static let enableDebugLogs = "EnableDebugLogs"
        static let availableAIModels = "AvailableAIModels"
        static let availableModelsByProvider = "AvailableModelsByProvider"
        static let selectedAIModel = "SelectedAIModel"
        static let selectedModelByProvider = "SelectedModelByProvider"
        static let selectedProviderID = "SelectedProviderID"
        static let providerAPIKeys = "ProviderAPIKeys"
        static let providerAPIKeyIdentifiers = "ProviderAPIKeyIdentifiers"
        static let savedProviders = "SavedProviders"
        static let verifiedProviderFingerprints = "VerifiedProviderFingerprints"
        static let shareAnonymousAnalytics = "ShareAnonymousAnalytics"
        static let hotkeyShortcutKey = "HotkeyShortcutKey"
        static let primaryDictationShortcutsKey = "PrimaryDictationShortcuts"
        static let preferredInputDeviceUID = "PreferredInputDeviceUID"
        static let microphonePriority = "MicrophonePriority"
        static let suppressedMicrophoneUIDs = "SuppressedMicrophoneUIDs"
        static let preferredOutputDeviceUID = "PreferredOutputDeviceUID"
        static let meetingRecordingDefaults = "MeetingRecordingDefaults"
        static let meetingTranscriptionBackendID = "MeetingTranscriptionBackendID"
        static let microphoneSelectionMode = "MicrophoneSelectionMode"
        // Keep the original persisted key so existing installs migrate in place.
        static let microphoneSelectionMigrationVersion = "AppOnlyMicrophoneSelectionMigrationVersion"
        static let showPasteCheckAlerts = "ShowPasteCheckAlerts"
        static let showUndeliveredTextCard = "ShowUndeliveredTextCard"
        static let visualizerNoiseThreshold = "VisualizerNoiseThreshold"
        static let launchAtStartup = "LaunchAtStartup"
        static let showInDock = "ShowInDock"
        static let accentColorOption = "AccentColorOption"
        static let customAccentColorHex = "CustomAccentColorHex"
        static let themePreference = "ThemePreference"
        static let enableTranscriptionSounds = "EnableTranscriptionSounds"
        static let transcriptionStartSound = "TranscriptionStartSound"
        static let transcriptionSoundVolume = "TranscriptionSoundVolume"
        static let pressAndHoldMode = "PressAndHoldMode"
        static let hotkeyMode = "HotkeyMode"
        static let holdSpaceToMute = "HoldSpaceToMute"
        static let enableStreamingPreview = "EnableStreamingPreview"
        static let experimentalParakeetUnifiedFinalEnabled = "ExperimentalParakeetUnifiedFinalEnabled"
        static let returnDictationToStartingField = "ReturnDictationToStartingField"
        static let showHistoryPerformanceMetrics = "ShowHistoryPerformanceMetrics"
        static let skipSilentRecordingsEnabled = "SkipSilentRecordingsEnabled"
        static let enableAIStreaming = "EnableAIStreaming"
        static let copyTranscriptionToClipboard = "CopyTranscriptionToClipboard"
        static let textInsertionMode = "TextInsertionMode"
        static let spokenSendEnabled = "SpokenSendEnabled"
        static let spokenSendImmediatelyEnabled = "SpokenSendImmediatelyEnabled"
        static let spokenSendPhrase = "SpokenSendPhrase"
        static let spokenSendKey = "SpokenSendKey"
        static let reliablePasteMigrationV1 = "TextInsertionModeMigratedToReliablePasteV1"
        static let playgroundUsed = "PlaygroundUsed"
        static let onboardingCompleted = "OnboardingCompleted"
        static let onboardingGeneration = "OnboardingGeneration"
        static let manualOnboardingResetRequested = "ManualOnboardingResetRequested"
        static let manualOnboardingResetRequestedAt = "ManualOnboardingResetRequestedAt"
        static let onboardingCurrentStep = "OnboardingCurrentStep"
        static let onboardingPlaygroundValidated = "OnboardingPlaygroundValidated"
        static let onboardingPlaygroundSkipped = "OnboardingPlaygroundSkipped"
        static let onboardingSelectedLanguageID = "OnboardingSelectedLanguageID"

        static let meetingRecordingHotkeyShortcut = "MeetingRecordingHotkeyShortcut"
        static let meetingRecordingShortcutEnabled = "MeetingRecordingShortcutEnabled"
        static let cancelRecordingHotkeyShortcut = "CancelRecordingHotkeyShortcut"
        static let pasteLastTranscriptionHotkeyShortcut = "PasteLastTranscriptionHotkeyShortcut"
        static let pasteLastTranscriptionShortcutEnabled = "PasteLastTranscriptionShortcutEnabled"

        // Prompt Mode Keys (Transcribe with Prompt)
        static let promptModeHotkeyShortcut = "PromptModeHotkeyShortcut"
        static let promptModeShortcutEnabled = "PromptModeShortcutEnabled"
        static let promptModeSelectedPromptID = "PromptModeSelectedPromptID"
        static let secondaryDictationPromptOff = "SecondaryDictationPromptOff"
        static let secondaryPromptShortcutRemoved = "SecondaryPromptShortcutRemoved"
        static let legacySecondaryPromptShortcutRetired = "LegacySecondaryPromptShortcutRetired"
        static let dictationPromptConfigurations = "DictationPromptConfigurations"

        // Rewrite Mode Keys
        static let rewriteModeHotkeyShortcut = "RewriteModeHotkeyShortcut"
        static let rewriteModeSelectedModel = "RewriteModeSelectedModel"
        static let rewriteModeSelectedProviderID = "RewriteModeSelectedProviderID"
        static let rewriteModeLinkedToGlobal = "RewriteModeLinkedToGlobal"

        // Model Reasoning Config Keys
        static let modelReasoningConfigs = "ModelReasoningConfigs"
        static let rewriteModeShortcutEnabled = "RewriteModeShortcutEnabled"
        static let showThinkingTokens = "ShowThinkingTokens"

        // Stats Keys
        static let userTypingWPM = "UserTypingWPM"
        static let saveTranscriptionHistory = "SaveTranscriptionHistory"
        static let saveAudioWithTranscriptionHistory = "SaveAudioWithTranscriptionHistory"
        static let audioHistoryBudgetGB = "AudioHistoryBudgetGB"
        static let notifyAIProcessingFailures = "NotifyAIProcessingFailures"

        // Filler Words
        static let fillerWords = "FillerWords"
        static let removeFillerWordsEnabled = "RemoveFillerWordsEnabled"
        static let autoConvertPunctuationEnabled = "AutoConvertPunctuationEnabled"
        static let literalDictationFormattingEnabled = "LiteralDictationFormattingEnabled"
        static let punctuationDictionaryPrefix = "PunctuationDictionaryPrefix"
        static let punctuationDictionaryRules = "PunctuationDictionaryRules"
        static let spokenFormattingActionRules = "SpokenFormattingActionRules"

        /// GAAV Mode (removes capitalization and trailing punctuation)
        static let gaavModeEnabled = "GAAVModeEnabled"
        static let gaavLowercaseFirstLetterEnabled = "GAAVLowercaseFirstLetterEnabled"
        static let gaavRemoveTrailingPeriodEnabled = "GAAVRemoveTrailingPeriodEnabled"

        /// Continuous Dictation Mode (append trailing space + smart caps for chaining)
        static let continuousDictationModeEnabled = "ContinuousDictationModeEnabled"
        static let continuousDictationSpacingEnabled = "ContinuousDictationSpacingEnabled"
        static let contextAwareCapitalizationEnabled = "ContextAwareCapitalizationEnabled"

        // Custom Dictionary
        static let customDictionaryEntries = "CustomDictionaryEntries"
        static let automaticDictionaryLearningEnabled = "AutomaticDictionaryLearningEnabled"
        static let automaticDictionarySuggestionFrequency = "AutomaticDictionarySuggestionFrequency"
        static let automaticDictionaryPromptDelay = "AutomaticDictionaryPromptDelay"
        static let vocabularyBoostingEnabled = "VocabularyBoostingEnabled"
        static let pronunciationMatchingEnabled = "PronunciationMatchingEnabled"

        // Transcription Provider (ASR)
        static let selectedTranscriptionProvider = "SelectedTranscriptionProvider"
        static let whisperModelSize = "WhisperModelSize"

        /// Unified Speech Model (replaces above two)
        static let selectedSpeechModel = "SelectedSpeechModel"
        static let selectedWhisperLanguageCode = "SelectedWhisperLanguageCode"
        static let selectedAppleSpeechLocaleIdentifier = "SelectedAppleSpeechLocaleIdentifier"

        // Overlay Position
        static let overlayBottomOffset = "OverlayBottomOffset"
        static let overlayBottomOffsetMigratedTo50 = "OverlayBottomOffsetMigratedTo50"
        static let overlayGlassOpacity = "OverlayGlassOpacity"
        static let meetingOverlayPreference = "MeetingOverlayPreference"

        /// Media Playback Control
        static let pauseMediaDuringTranscription = "PauseMediaDuringTranscription"
        static let duckOutputDuringRecording = "DuckOutputDuringRecording"

        /// Custom Dictation Prompt
        static let customDictationPrompt = "CustomDictationPrompt"

        // Dictation Prompt Profiles (multi-prompt system)
        static let dictationPromptProfiles = "DictationPromptProfiles"
        static let appPromptBindings = "AppPromptBindings"
        static let selectedDictationPromptID = "SelectedDictationPromptID"
        static let sendCustomPromptOnly = "SendCustomPromptOnly"
        static let editPromptOff = "EditPromptOff"
        static let selectedEditPromptID = "SelectedEditPromptID"
        static let selectedWritePromptID = "SelectedWritePromptID" // legacy fallback key
        static let selectedRewritePromptID = "SelectedRewritePromptID" // legacy fallback key

        // Default Dictation Prompt Override (optional)
        // nil   => use built-in default prompt
        // ""    => use empty system prompt
        // other => use custom default prompt text
        static let defaultDictationPromptOverride = "DefaultDictationPromptOverride"
        static let defaultEditPromptOverride = "DefaultEditPromptOverride"
        static let defaultWritePromptOverride = "DefaultWritePromptOverride" // legacy fallback key
        static let defaultRewritePromptOverride = "DefaultRewritePromptOverride" // legacy fallback key

        /// Streak Settings
        static let weekendsDontBreakStreak = "WeekendsDontBreakStreak"
    }
}

extension SettingsStore {
    enum SpokenSendKey: String, CaseIterable, Identifiable, Codable {
        case enter
        case shiftEnter
        case commandEnter

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .enter:
                return String(localized: "Enter", locale: AppLanguage.current.locale)
            case .shiftEnter:
                return String(localized: "Shift + Enter", locale: AppLanguage.current.locale)
            case .commandEnter:
                return String(localized: "Command + Enter", locale: AppLanguage.current.locale)
            }
        }

        var eventFlags: CGEventFlags {
            switch self {
            case .enter:
                return []
            case .shiftEnter:
                return .maskShift
            case .commandEnter:
                return .maskCommand
            }
        }
    }

    var spokenSendEnabled: Bool {
        get { self.defaults.object(forKey: Keys.spokenSendEnabled) as? Bool ?? false }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.spokenSendEnabled)
        }
    }

    var spokenSendImmediatelyEnabled: Bool {
        get { self.defaults.object(forKey: Keys.spokenSendImmediatelyEnabled) as? Bool ?? true }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.spokenSendImmediatelyEnabled)
        }
    }

    var spokenSendPhrase: String {
        get { self.defaults.string(forKey: Keys.spokenSendPhrase) ?? "send it" }
        set {
            objectWillChange.send()
            self.defaults.set(newValue, forKey: Keys.spokenSendPhrase)
        }
    }

    var spokenSendKey: SpokenSendKey {
        get {
            guard let raw = self.defaults.string(forKey: Keys.spokenSendKey),
                  let key = SpokenSendKey(rawValue: raw)
            else {
                return .enter
            }
            return key
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.spokenSendKey)
        }
    }

    static func migrateTextInsertionModeToReliablePasteIfNeeded(defaults: UserDefaults) {
        guard !defaults.bool(forKey: Keys.reliablePasteMigrationV1) else { return }
        defaults.set(TextInsertionMode.reliablePaste.rawValue, forKey: Keys.textInsertionMode)
        defaults.set(true, forKey: Keys.reliablePasteMigrationV1)
    }

    enum TextInsertionMode: String, CaseIterable, Identifiable, Codable {
        case reliablePaste
        case standard

        var id: String {
            self.rawValue
        }

        var displayName: String {
            switch self {
            case .standard:
                return String(localized: "Прямая вставка", locale: AppLanguage.current.locale)
            case .reliablePaste:
                return String(localized: "Через буфер обмена", locale: AppLanguage.current.locale)
            }
        }

        var description: String {
            switch self {
            case .standard:
                return String(localized: "Текст вводится напрямую, буфер обмена не меняется. Некоторые редакторы могут его обрезать.", locale: AppLanguage.current.locale)
            case .reliablePaste:
                return String(localized: "Быстро и надёжно: текст временно кладётся в буфер обмена, затем буфер восстанавливается.", locale: AppLanguage.current.locale)
            }
        }
    }

    var textInsertionMode: TextInsertionMode {
        get {
            guard let raw = self.defaults.string(forKey: Keys.textInsertionMode),
                  let mode = TextInsertionMode(rawValue: raw)
            else {
                return .reliablePaste
            }
            return mode
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.textInsertionMode)
        }
    }

    /// Available Whisper model sizes
    enum WhisperModelSize: String, CaseIterable, Identifiable {
        case tiny = "ggml-tiny.bin"
        case base = "ggml-base.bin"
        case small = "ggml-small.bin"
        case medium = "ggml-medium.bin"
        case large = "ggml-large-v3.bin"

        var id: String {
            rawValue
        }

        var displayName: String {
            switch self {
            case .tiny: return String(localized: "Tiny (~75 MB)", locale: AppLanguage.current.locale)
            case .base: return String(localized: "Base (~142 MB)", locale: AppLanguage.current.locale)
            case .small: return String(localized: "Small (~466 MB)", locale: AppLanguage.current.locale)
            case .medium: return String(localized: "Medium (~1.5 GB)", locale: AppLanguage.current.locale)
            case .large: return String(localized: "Large (~2.9 GB)", locale: AppLanguage.current.locale)
            }
        }

        var description: String {
            switch self {
            case .tiny: return String(localized: "Быстрее всего, точность ниже", locale: AppLanguage.current.locale)
            case .base: return String(localized: "Balanced speed and accuracy", locale: AppLanguage.current.locale)
            case .small: return String(localized: "Точнее, но медленнее", locale: AppLanguage.current.locale)
            case .medium: return String(localized: "Высокая точность, нужно больше памяти", locale: AppLanguage.current.locale)
            case .large: return String(localized: "Наивысшая точность, большой файл", locale: AppLanguage.current.locale)
            }
        }
    }
}

extension SettingsStore.SpeechModel {
    var supportsCustomVocabulary: Bool {
        switch self {
        case .parakeetTDT, .parakeetTDTv2:
            return true
        default:
            return false
        }
    }

    var supportedLanguageCodes: String? {
        switch self {
        case .parakeetTDT:
            return "BG, HR, CS, DA, NL, EN, ET, FI, FR, DE, EL, HU, IT, LV, LT, MT, PL, PT, RO, SK, SL, ES, SV, RU, UK"
        case .parakeetRealtime:
            return "EN"
        case .qwen3Asr, .qwen3Asr17B:
            // https://huggingface.co/Qwen/Qwen3-ASR-1.7B#released-models-description-and-download
            return "ZH, EN, YUE, AR, DE, FR, ES, PT, ID, IT, KO, RU, TH, VI, JA, TR, HI, MS, NL, SV, DA, FI, PL, CS, FIL, FA, EL, HU, MK, RO"
        case .appleSpeechAnalyzer:
            return "EN, ES, FR, DE, IT, JA, KO, PT, ZH"
        default:
            return nil
        }
    }

    var supportedLanguageNames: String? {
        switch self {
        case .parakeetTDT:
            return String(localized: """
            болгарский, хорватский, чешский, датский, нидерландский, английский, эстонский, финский, французский, немецкий, греческий, венгерский, итальянский, латышский, литовский, мальтийский, польский, португальский, румынский, словацкий, словенский, испанский, шведский, русский и украинский
            """, locale: AppLanguage.current.locale)
        case .qwen3Asr, .qwen3Asr17B:
            return String(localized: "китайский, английский, кантонский, арабский, немецкий, французский, испанский, португальский, индонезийский, итальянский, корейский, русский, тайский, ", locale: AppLanguage.current.locale) +
                String(localized: "вьетнамский, японский, турецкий, хинди, малайский, нидерландский, шведский, датский, финский, польский, чешский, филиппинский, персидский, греческий, ", locale: AppLanguage.current.locale) +
                String(localized: "венгерский, македонский и румынский", locale: AppLanguage.current.locale)
        default:
            return nil
        }
    }
}

extension SettingsStore {
    // MARK: - Unified Speech Model Selection

    /// The selected speech recognition model.
    /// This unified setting replaces the old TranscriptionProviderOption + WhisperModelSize combination.
    var selectedSpeechModel: SpeechModel {
        get {
            // Check if already using new system
            if let rawValue = defaults.string(forKey: Keys.selectedSpeechModel),
               let model = SpeechModel(rawValue: rawValue)
            {
                // If Qwen was previously selected, transparently fall back while preview is disabled.
                if model == .qwen3Asr, !SpeechModel.qwenPreviewEnabled {
                    return SpeechModel.defaultModel
                }
                let requiresAppleSiliconWhisper = model == .whisperLargeTurbo || model == .whisperLarge
                if requiresAppleSiliconWhisper, !CPUArchitecture.isAppleSilicon {
                    return .whisperBase
                }
                // Validate model is available on this architecture
                if model.requiresAppleSilicon && !CPUArchitecture.isAppleSilicon {
                    return .whisperBase
                }
                if model.requiresMacOS15, #unavailable(macOS 15.0) {
                    return .whisperBase
                }
                if model.requiresMacOS26, #unavailable(macOS 26.0) {
                    return .whisperBase
                }
                return model
            }

            // A saved model that no longer exists (removed Nemotron/Cohere) falls back to the default.
            if self.defaults.string(forKey: Keys.selectedSpeechModel) != nil {
                let fallback = SpeechModel.defaultModel
                self.defaults.set(fallback.rawValue, forKey: Keys.selectedSpeechModel)
                return fallback
            }

            // Migration: Convert old settings to new SpeechModel
            return self.migrateToSpeechModel()
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue.rawValue, forKey: Keys.selectedSpeechModel)
        }
    }

    /// The language Whisper should transcribe, or `nil` to detect it from each recording.
    /// Existing installs keep automatic detection until the user selects a language.
    var selectedWhisperLanguageCode: String? {
        get {
            Self.whisperLanguageCode(fromStoredValue: self.defaults.string(forKey: Keys.selectedWhisperLanguageCode))
        }
        set {
            objectWillChange.send()
            self.defaults.set(newValue ?? Self.automaticWhisperLanguageCode, forKey: Keys.selectedWhisperLanguageCode)
        }
    }

    static func whisperLanguageCode(fromStoredValue value: String?) -> String? {
        guard let value, value != self.automaticWhisperLanguageCode else { return nil }
        return VoiceEngineLanguageCatalog.whisperLanguage(forCode: value) == nil ? nil : value
    }

    static func whisperLanguageBackupValue(for languageCode: String?) -> String {
        languageCode ?? self.automaticWhisperLanguageCode
    }

    static func whisperLanguageCode(fromBackupValue value: String) -> String? {
        value == self.automaticWhisperLanguageCode ? nil : value
    }

    /// Migrates old TranscriptionProviderOption + WhisperModelSize settings to new SpeechModel
    private func migrateToSpeechModel() -> SpeechModel {
        let oldProvider = self.selectedTranscriptionProvider
        let oldWhisperSize = self.defaults.string(forKey: Keys.whisperModelSize) ?? "ggml-base.bin"

        let newModel: SpeechModel

        switch oldProvider {
        case .whisper:
            // Map old whisper size to new model
            switch oldWhisperSize {
            case "ggml-tiny.bin": newModel = .whisperTiny
            case "ggml-base.bin": newModel = .whisperBase
            case "ggml-small.bin": newModel = .whisperSmall
            case "ggml-medium.bin": newModel = .whisperMedium
            case "ggml-large-v3.bin": newModel = CPUArchitecture.isAppleSilicon ? .whisperLarge : .whisperBase
            default: newModel = .whisperBase
            }
        case .coreML:
            newModel = CPUArchitecture.isAppleSilicon ? .parakeetTDT : .whisperBase
        case .auto:
            newModel = SpeechModel.defaultModel
        }

        // Persist the migrated value
        self.defaults.set(newModel.rawValue, forKey: Keys.selectedSpeechModel)
        DebugLogger.shared.info("Migrated speech model settings: \(oldProvider.rawValue)/\(oldWhisperSize) -> \(newModel.rawValue)", source: "SettingsStore")

        return newModel
    }
}

extension Notification.Name {
}
