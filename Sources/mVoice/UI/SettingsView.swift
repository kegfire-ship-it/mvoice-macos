//
//  SettingsView.swift
//  mVoice
//
//  App preferences and audio device settings
//

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    private struct ShortcutRowContent {
        let icon: String
        let iconColor: Color
        let title: String
        let description: String
    }

    @EnvironmentObject var appServices: AppServices
    private var asr: ASRService {
        self.appServices.asr
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mvTintedGlass) private var mvTinted
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var updater = MVUpdater.shared
    let selectedSection: SettingsSection
    @State private var isPageScrolled = false
    @State private var languagePreference = AppLanguagePreference.current
    @State private var globeAction = SystemShortcuts.globeKeyAction
    @State private var resetMessage: String?
    let searchResults: [SettingsSearchResult]
    let searchScrollRequest: Int
    @ObservedObject var microphonePreferenceCoordinator: MicrophonePreferenceCoordinator
    @Binding var appear: Bool
    @Binding var visualizerNoiseThreshold: Double
    @Binding var selectedInputUID: String
    @Binding var selectedOutputUID: String
    @Binding var inputDevices: [AudioDevice.Device]
    @Binding var outputDevices: [AudioDevice.Device]
    @Binding var accessibilityEnabled: Bool
    @Binding var primaryDictationShortcuts: [HotkeyShortcut]
    @Binding var activeShortcutRecordingTarget: ShortcutRecordingTarget?
    @Binding var shortcutRecordingMessage: String?
    @Binding var cancelRecordingShortcut: HotkeyShortcut?
    @Binding var pasteLastTranscriptionShortcut: HotkeyShortcut?
    @Binding var pasteLastTranscriptionShortcutEnabled: Bool
    @Binding var hotkeyManagerInitialized: Bool
    @Binding var hotkeyMode: HotkeyActivationMode
    @Binding var copyToClipboard: Bool

    // CRITICAL FIX: Cache default device names to avoid CoreAudio calls during view body evaluation.
    // Querying AudioDevice.getDefaultInputDevice() in the view body triggers HALSystem::InitializeShell()
    // which races with SwiftUI's AttributeGraph metadata processing and causes EXC_BAD_ACCESS crashes.
    @State private var cachedDefaultInputUID: String = ""
    @State private var cachedDefaultOutputName: String = ""

    @State private var audioHistoryBudgetText: String = Self.audioBudgetText(for: SettingsStore.shared.audioHistoryBudgetGB)
    @State private var audioHistoryUsageBytes: Int64 = 0
    /// Microphone row being dragged in place (classic macOS list reorder), its start slot and live drag.
    @State private var draggedMicrophoneUID: String?
    @State private var draggedMicrophoneStartIndex = 0
    @State private var draggedMicrophoneTranslation: CGFloat = 0
    @State private var hoveredMicrophoneUID: String?
    @State private var searchScrollCoordinator = SettingsSearchScrollCoordinator()

    let hotkeyManager: GlobalHotkeyManager?
    let menuBarManager: MenuBarManager
    let startRecording: () -> Void
    let refreshDevices: () -> Void
    let openAccessibilitySettings: () -> Void
    let restartApp: () -> Void
    let revealAppInFinder: () -> Void
    let openApplicationsFolder: () -> Void

    private func isRecording(_ target: ShortcutRecordingTarget) -> Bool {
        self.activeShortcutRecordingTarget == target
    }

    private var currentAppVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? String(localized: "Unknown")
    }

    private var appDisplayName: String {
        Bundle.main.mvAppDisplayName
    }

    private var launchAtStartupBinding: Binding<Bool> {
        Binding(
            get: { self.settings.launchAtStartupEnabled },
            set: { self.settings.setLaunchAtStartup($0) }
        )
    }

    private var languagePreferenceBinding: Binding<AppLanguagePreference> {
        Binding(
            get: { self.languagePreference },
            set: { preference in
                guard preference != self.languagePreference else { return }
                self.languagePreference = preference
                let changesLanguage = AppLanguage.resolve(preference) != AppLanguage.current
                AppLanguage.switchTo(preference)
                if changesLanguage {
                    AppLanguage.applyDictationLanguage(AppLanguage.current, to: self.settings)
                }
            }
        )
    }

    private var languagePreferenceTitle: String {
        switch self.languagePreference {
        case .system: String(localized: "Системный")
        case .russian: "Русский"
        case .english: "English"
        }
    }

    private var languagePreferenceRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Язык")
                    .font(self.theme.typography.bodyStrong)
                Spacer()
                MVDropdownPicker(
                    String(localized: "Язык"),
                    selectedTitle: self.languagePreferenceTitle,
                    selection: self.languagePreferenceBinding
                ) {
                    Text("Системный").tag(AppLanguagePreference.system)
                    Text(verbatim: "Русский").tag(AppLanguagePreference.russian)
                    Text(verbatim: "English").tag(AppLanguagePreference.english)
                }
                .mvDropdownStyle()
                .focusEffectDisabled()
                .fixedSize()
            }
        }
    }

    var body: some View {
        SettingsPersistentScrollView(
            theme: self.theme,
            colorScheme: self.colorScheme,
            searchScrollCoordinator: self.searchScrollCoordinator,
            searchScrollTarget: self.selectedSectionSearchResults.first?.target,
            searchScrollRequest: self.searchScrollRequest,
            onScrolledChange: { self.isPageScrolled = $0 }
        ) {
            VStack(spacing: 16) {
                // mVoice: the chosen model; «Выбрать модель» opens the list right in the card.
                self.modelCard
                    .shownInSettingsSection(.general, selectedSection: self.selectedSection)

                // Theme (mVoice)
                ThemedCard(style: .standard) {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("Оформление", systemImage: "circle.lefthalf.filled")
                            .font(.mvSystem(.headline))
                            .foregroundStyle(.primary)
                        ThemePreferencePicker()
                        Divider().padding(.vertical, 2)
                        WindowGlassPicker()
                    }
                    .padding(16)
                }
                .settingsSearchTarget(.accentColor)
                .shownInSettingsSection(.general, selectedSection: self.selectedSection)

                // App Settings Card
                ThemedCard(style: .standard) {
                    VStack(alignment: .leading, spacing: 14) {
                        // Section header
                        Label("Приложение", systemImage: "power")
                            .font(.mvSystem(.headline))
                            .foregroundStyle(.primary)

                        VStack(spacing: 16) {
                            self.languagePreferenceRow
                                .settingsSearchTarget(.language)
                            Divider().opacity(0.2)

                            // Launch at startup
                            self.settingsToggleRow(
                                title: String(localized: "Открывать при входе"),
                                description: String(localized: "mVoice запускается при входе в систему"),
                                footnote: self.settings.launchAtStartupStatusMessage.isEmpty ? nil : self.settings.launchAtStartupStatusMessage,
                                errorMessage: self.settings.launchAtStartupErrorMessage,
                                isOn: self.launchAtStartupBinding
                            )
                            .settingsSearchTarget(.launchAtStartup)
                            Divider().opacity(0.2)

                            // Show window when launched at login
                            self.settingsToggleRow(
                                title: String(localized: "Показывать окно при входе"),
                                description: String(localized: "Если выключено, при входе mVoice тихо запускается в строке меню. Если открыть приложение самому, окно появится всегда."),
                                isOn: Binding(
                                    get: { SettingsStore.shared.showMainWindowAtLoginLaunch },
                                    set: { SettingsStore.shared.showMainWindowAtLoginLaunch = $0 }
                                )
                            )
                            .settingsSearchTarget(.showWindowAtLogin)
                            Divider().opacity(0.2)

                            // Hide from Dock & App Switcher
                            self.settingsToggleRow(
                                title: String(localized: "Показывать в Dock"),
                                description: String(localized: "Значок в Dock и в Cmd+Tab. Выключено — mVoice только в строке меню"),
                                footnote: String(localized: "Может потребоваться перезапуск приложения."),
                                isOn: Binding(
                                    get: { !SettingsStore.shared.hideFromDockAndAppSwitcher },
                                    set: {
                                        SettingsStore.shared.hideFromDockAndAppSwitcher = !$0
                                        DockIconCleanup.showInDockChanged(to: $0)
                                    }
                                )
                            )
                            .settingsSearchTarget(.dockVisibility)
                        }
                    }
                    .padding(16)
                }
                .shownInSettingsSection(.general, selectedSection: self.selectedSection)

                if MVUpdater.isEnabled {
                    self.updatesCard
                        .shownInSettingsSection(.general, selectedSection: self.selectedSection)
                }

                UsageStatsSettingsCard(titleText: self.settingsTitleText, secondaryText: self.settingsSecondaryText)
                    .shownInSettingsSection(.general, selectedSection: self.selectedSection)

                if self.asr.micStatus != .authorized {
                    // Only surface microphone permission when the user needs to act.
                    ThemedCard(style: .standard) {
                        VStack(alignment: .leading, spacing: 14) {
                            Label("Доступ к микрофону", systemImage: "mic.fill")
                                .font(.mvSystem(.headline))
                                .foregroundStyle(.primary)

                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(self.theme.palette.warning)
                                        .frame(width: 8, height: 8)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(
                                            self.asr.micStatus == .denied
                                                ? String(localized: "Доступ к микрофону запрещён")
                                                : String(localized: "Доступ к микрофону не запрошен")
                                        )
                                        .font(self.theme.typography.bodyStrong)
                                        .foregroundStyle(self.theme.palette.warning)

                                        Text("Микрофон нужен для записи голоса")
                                            .font(self.theme.typography.bodySmall)
                                            .foregroundStyle(self.settingsSecondaryText)
                                    }
                                    Spacer()

                                    if self.asr.micStatus == .notDetermined {
                                        Button {
                                            self.asr.requestMicAccess()
                                        } label: {
                                            Label("Разрешить", systemImage: "mic.fill")
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(self.theme.palette.accent)
                                        .controlSize(.regular)
                                    } else if self.asr.micStatus == .denied {
                                        Button {
                                            self.asr.openSystemSettingsForMic()
                                        } label: {
                                            Label("Открыть Настройки", systemImage: "gear")
                                        }
                                        .mvOutlinedButton()
                                        .controlSize(.regular)
                                    }
                                }

                                self.instructionsBox(
                                    title: String(localized: "Как разрешить доступ к микрофону:"),
                                    steps: self.asr.micStatus == .notDetermined
                                        ? [String(localized: "Нажмите **Разрешить** выше"), String(localized: "Выберите **Разрешить** в системном окне")]
                                        : [
                                            String(localized: "Нажмите **Открыть Настройки** выше"),
                                            String(localized: "Найдите **\(self.appDisplayName)** в списке"),
                                            String(localized: "Включите **\(self.appDisplayName)**"),
                                        ]
                                )
                            }
                        }
                        .padding(16)
                    }
                    .settingsSearchTarget(.microphonePermission)
                    .shownInSettingsSection(.dictation, selectedSection: self.selectedSection)
                }

                // mVoice: «Разрешения» page.
                PermissionsSettingsCard(
                    micStatus: self.asr.micStatus,
                    accessibilityEnabled: self.accessibilityEnabled,
                    requestMicrophone: { self.asr.requestMicAccess() },
                    openMicrophoneSettings: { self.asr.openSystemSettingsForMic() },
                    openAccessibilitySettings: self.openAccessibilitySettings
                )
                .settingsSearchTarget(.permissions)
                .shownInSettingsSection(.general, selectedSection: self.selectedSection)

                // mVoice: thank the author via PayPal, last on «Основные».
                SupportAuthorCard(secondaryText: self.settingsSecondaryText)
                    .shownInSettingsSection(.general, selectedSection: self.selectedSection)

                // mVoice: «Диктовка» — microphone, recording, sounds, insertion, history.
                if self.selectedSection == .dictation {
                    self.microphoneCard
                    if self.accessibilityEnabled {
                        self.dictationCards
                    } else {
                        self.soundsCard
                    }
                }

                // mVoice: «Снимки» — the «Скриншот зоны» block, same row as before in its own card.
                if self.selectedSection == .snapshots && self.accessibilityEnabled {
                    self.screenshotCard
                }

                // Shortcuts (and, without accessibility access, the warning on Диктовка and Снимки)
                if self.selectedSection == .shortcuts || !self.accessibilityEnabled {
                ThemedCard(style: .standard) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Label(self.shortcutCardTitle.title, systemImage: self.shortcutCardTitle.icon)
                                .font(.mvSystem(.headline))
                                .foregroundStyle(.primary)

                            Spacer()

                            if self.selectedSection == .shortcuts && self.accessibilityEnabled {
                                if !self.isRecordingAnyShortcut && !self.hotkeyManagerInitialized {
                                    Text("Запуск…")
                                        .font(.mvSystem(.caption).weight(.semibold))
                                        .foregroundStyle(self.settingsSecondaryText)
                                }
                                Button("Сбросить") { self.resetShortcutsToDefaults() }
                                    .mvOutlinedButton()
                                    .controlSize(.small)
                                    .focusEffectDisabled()
                                    .disabled(self.isRecordingAnyShortcut)
                                    .help("Диктовка — fn, скриншот — ⌘⇧2 и кнопка мыши")
                            }
                        }
                        .settingsSearchTarget(self.selectedSection == .shortcuts ? .globalHotkey : .dictation)

                        if self.accessibilityEnabled {
                            VStack(alignment: .leading, spacing: 12) {
                                if self.selectedSection == .shortcuts {
                                    // The chip itself shows «Нажмите сочетание»; no banner, so the card keeps its size.
                                    if !self.isRecordingAnyShortcut && !self.hotkeyManagerInitialized {
                                        HStack(spacing: 8) {
                                            ProgressView()
                                                .controlSize(.small)
                                                .fixedSize()
                                            Text("Подготовка сочетаний клавиш…")
                                                .font(.mvSystem(.caption))
                                                .foregroundStyle(self.settingsSecondaryText)
                                        }
                                    }

                                    // MARK: - Shortcuts Section

                                    VStack(alignment: .leading, spacing: 16) {
                                        self.activationModeRow
                                        self.shortcutGroupDivider
                                        self.shortcutGroup {
                                            self.primaryDictationShortcutsList()
                                                .settingsSearchTarget(.primaryDictationShortcuts)
                                            self.dictationKeyNote
                                        }
                                        self.shortcutGroupDivider
                                        self.shortcutGroup {
                                            self.shortcutRow(
                                                content: .init(
                                                    icon: "xmark.circle",
                                                    iconColor: .secondary,
                                                    title: String(localized: "Отменить запись"),
                                                    description: String(localized: "Остановить без вставки; запись попадёт в историю, если она включена")
                                                ),
                                                shortcut: self.cancelRecordingShortcut,
                                                isRecording: self.isRecording(.cancel),
                                                isAnyRecordingActive: self.isRecordingAnyShortcut,
                                                recordingMessage: self.isRecording(.cancel) ? self.shortcutRecordingMessage : nil,
                                                onChangePressed: {
                                                    DebugLogger.shared.debug("Starting to record new cancel shortcut", source: "SettingsView")
                                                    self.shortcutRecordingMessage = nil
                                                    self.activeShortcutRecordingTarget = .cancel
                                                },
                                                onRemovePressed: { self.cancelRecordingShortcut = nil }
                                            )
                                            .settingsSearchTarget(.cancelRecordingShortcut)
                                        }
                                    }
                                }
                            }
                        } else {
                            // Hotkey disabled - accessibility not enabled
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(self.theme.palette.warning)
                                        .frame(width: 8, height: 8)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .foregroundStyle(self.theme.palette.warning)
                                            Text("Нужен доступ к универсальному доступу")
                                                .font(self.theme.typography.bodyStrong)
                                                .foregroundStyle(self.theme.palette.warning)
                                        }
                                        Text("Без него не работают сочетания клавиш")
                                            .font(self.theme.typography.bodySmall)
                                            .foregroundStyle(self.settingsSecondaryText)
                                    }
                                    Spacer()

                                    Button("Открыть настройки доступа") {
                                        self.openAccessibilitySettings()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(self.theme.palette.accent)
                                    .controlSize(.regular)
                                }

                                self.instructionsBox(
                                    title: String(localized: "Как включить универсальный доступ:"),
                                    steps: [
                                        String(localized: "Нажмите **Открыть настройки доступа** выше"),
                                        String(localized: "В окне «Универсальный доступ» нажмите **+**"),
                                        String(localized: "Выберите **\(self.appDisplayName)**; если нужно, нажмите **Показать в Finder** ниже"),
                                        String(localized: "Нажмите **Открыть**, затем включите **\(self.appDisplayName)** в списке"),
                                    ],
                                    warningStyle: true
                                )

                                HStack(spacing: 10) {
                                    Button("Показать в Finder") {
                                        self.revealAppInFinder()
                                    }
                                    .mvOutlinedButton()
                                    .controlSize(.small)

                                    Button("Открыть «Программы»") {
                                        self.openApplicationsFolder()
                                    }
                                    .mvOutlinedButton()
                                    .controlSize(.small)
                                }
                            }
                            .settingsSearchTarget(.accessibilityPermission)
                        }
                    }
                    .padding(16)
                }
                .shownInSettingsSection(
                    [.shortcuts, .snapshots].contains(self.selectedSection) ? self.selectedSection : .dictation,
                    selectedSection: self.selectedSection
                )
                }

            }
            // Page inset only (20 pt on every side): extra top/bottom padding made short
            // short sections scroll on first open.
            .mvPageContent(width: .expanding)
            .settingsSearchTarget(self.selectedSection.searchTarget)
            .environment(\.settingsSearchPresentation, self.settingsSearchPresentation)
        }
        .mvScrollTopEdge(scrolled: self.isPageScrolled)
        .id(self.selectedSection)
        .onChange(of: self.selectedSection) { _, _ in
            self.isPageScrolled = false
            // A recording does not follow the user to another section.
            self.activeShortcutRecordingTarget = nil
            self.shortcutRecordingMessage = nil
            self.resetMessage = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.globeAction = SystemShortcuts.globeKeyAction
        }
        .task(id: self.selectedSection) {
            await self.prepareSelectedSection()
        }
        .onChange(of: self.visualizerNoiseThreshold) { _, newValue in
            SettingsStore.shared.visualizerNoiseThreshold = newValue
        }
    }

    private func exportBackup() {
        Task { await self.performBackupExport() }
    }

    private func performBackupExport() async {
        do {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = BackupService.shared.suggestedFilename()

            guard panel.runModal() == .OK, let url = panel.url else { return }

            let document = try await BackupService.shared.makeBackupDocument()
            let data = try BackupService.shared.encode(document)
            try data.write(to: url, options: .atomic)

            self.presentInfoAlert(
                title: String(localized: "Копия сохранена"),
                message: String(localized: "Резервная копия mVoice сохранена:\n\(url.path)")
            )
        } catch {
            self.presentErrorAlert(
                title: String(localized: "Не удалось сохранить копию"),
                message: error.localizedDescription
            )
        }
    }

    private func importBackup() {
        Task { await self.performBackupImport() }
    }

    private func performBackupImport() async {
        do {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json]

            guard panel.runModal() == .OK, let url = panel.url else { return }

            let data = try Data(contentsOf: url)
            let document = try BackupService.shared.decode(data)

            let formatter = DateFormatter()
            formatter.locale = AppLanguage.current.locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .short

            let confirm = NSAlert()
            confirm.messageText = String(localized: "Восстановить из этой копии?")
            confirm.informativeText = String(localized: """
            Текущие настройки, стили правки и статистика будут заменены.

            Создана: \(formatter.string(from: document.exportedAt))
            API-ключи в копию не входят и не изменятся.
            """)
            confirm.alertStyle = .warning
            confirm.addButton(withTitle: String(localized: "Восстановить"))
            confirm.addButton(withTitle: String(localized: "Отменить"))

            guard confirm.runModal() == .alertFirstButtonReturn else { return }

            try await BackupService.shared.restore(document)
            self.syncLocalSettingsAfterBackupRestore()

            self.presentInfoAlert(
                title: String(localized: "Копия восстановлена"),
                message: String(localized: "Настройки, стили правки и статистика восстановлены.")
            )
        } catch {
            self.presentErrorAlert(
                title: String(localized: "Не удалось восстановить копию"),
                message: error.localizedDescription
            )
        }
    }

    private func syncLocalSettingsAfterBackupRestore() {
        self.refreshAudioHistoryUsage()
    }

    private func refreshAudioHistoryUsage() {
        self.audioHistoryUsageBytes = DictationAudioHistoryStore.shared.audioUsageBytes()
        self.audioHistoryBudgetText = Self.audioBudgetText(for: SettingsStore.shared.audioHistoryBudgetGB)
    }

    private func applyAudioHistoryBudget() {
        let normalized = self.audioHistoryBudgetText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), value > 0 else {
            self.presentErrorAlert(title: String(localized: "Неверный лимит"), message: String(localized: "Введите положительное число ГБ."))
            self.refreshAudioHistoryUsage()
            return
        }

        let newBudget = max(0.1, value)
        let newBudgetBytes = DictationAudioHistoryStore.bytes(forGigabytes: newBudget)
        if self.audioHistoryUsageBytes > newBudgetBytes {
            let confirm = NSAlert()
            confirm.messageText = String(localized: "Удалить старое аудио?")
            confirm.informativeText = String(localized: """
            Лимит меньше, чем уже занято. mVoice удалит самое старое аудио, а тексты в истории останутся.
            """)
            confirm.alertStyle = .warning
            confirm.addButton(withTitle: String(localized: "Применить и удалить"))
            confirm.addButton(withTitle: String(localized: "Отменить"))
            guard confirm.runModal() == .alertFirstButtonReturn else {
                self.refreshAudioHistoryUsage()
                return
            }
        }

        SettingsStore.shared.audioHistoryBudgetGB = newBudget
        Task { @MainActor in
            let pruned = await TranscriptionHistoryStore.shared.pruneAudioToBudget()
            self.refreshAudioHistoryUsage()
            if pruned > 0 {
                self.presentInfoAlert(title: String(localized: "Старое аудио удалено"), message: String(localized: "Удалено аудио из записей истории: \(pruned)."))
            }
        }
    }

    private func deleteSavedAudio() {
        let confirm = NSAlert()
        confirm.messageText = String(localized: "Удалить сохранённое аудио?")
        confirm.informativeText = String(localized: "Удалится только аудио диктовок. Тексты в истории останутся.")
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: String(localized: "Удалить аудио"))
        confirm.addButton(withTitle: String(localized: "Отменить"))
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        let removed = TranscriptionHistoryStore.shared.deleteAllSavedAudio()
        self.refreshAudioHistoryUsage()
        self.presentInfoAlert(title: String(localized: "Аудио удалено"), message: String(localized: "Удалено аудио из записей истории: \(removed)."))
    }

    private func exportAudioZip() {
        do {
            guard TranscriptionHistoryStore.shared.entries.contains(where: {
                DictationAudioHistoryStore.shared.audioFileExists(for: $0)
            }) else {
                throw DictationAudioHistoryError.noAudioEntries
            }

            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = DictationAudioHistoryStore.shared.suggestedAudioExportFilename()

            guard panel.runModal() == .OK, let url = panel.url else { return }
            try DictationAudioHistoryStore.shared.exportAudioArchive(
                entries: TranscriptionHistoryStore.shared.entries,
                to: url
            )
            self.presentInfoAlert(title: String(localized: "Аудио экспортировано"), message: String(localized: "Аудио диктовок сохранено:\n\(url.path)"))
        } catch {
            self.presentErrorAlert(title: String(localized: "Не удалось экспортировать аудио"), message: error.localizedDescription)
        }
    }

    private func presentInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    private func presentErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }

    // MARK: - Helper Views

    private func settingsToggleRow(
        title: String,
        description: String,
        footnote: String? = nil,
        errorMessage: String? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.settingsTitleText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(description)
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.settingsSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Toggle(title, isOn: isOn)
                    .toggleStyle(.mvSwitch)
                    .tint(self.theme.palette.accent)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }

            if let footnote = footnote {
                Text(footnote)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage = errorMessage {
                Text(errorMessage)
                    .font(.mvSystem(.caption))
                    .foregroundStyle(self.theme.palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func backupUtilityRow() -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "externaldrive.fill")
                .font(.mvSystem(.headline))
                .foregroundStyle(.primary)
                .frame(width: 24, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text("Резервная копия")
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.settingsTitleText)
                Text("Сохраните или восстановите настройки, стили правки, историю и статистику. Без API-ключей.")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.settingsSecondaryText)
            }

            Spacer(minLength: 16)

            HStack(spacing: 8) {
                Button(action: self.exportBackup) {
                    Label("Сохранить", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.borderedProminent)
                .tint(self.theme.palette.accent)
                .controlSize(.regular)

                Button(action: self.importBackup) {
                    Label("Восстановить", systemImage: "square.and.arrow.down")
                }
                .mvOutlinedButton()
                .controlSize(.regular)
            }
        }
    }

    private func audioHistoryControls() -> some View {
        VStack(spacing: 12) {
            LegacyHistoryRecoveryControls()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Хранение аудио")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.settingsTitleText)
                    Text(
                        "Аудио в истории: \(DictationAudioHistoryStore.formattedGigabytes(self.audioHistoryUsageBytes)) из \(Self.audioBudgetText(for: SettingsStore.shared.audioHistoryBudgetGB)) ГБ"
                    )
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.settingsSecondaryText)

                    ProgressView(value: self.audioHistoryUsageFraction())
                        .progressViewStyle(.linear)
                        .frame(maxWidth: 220)
                }

                Spacer(minLength: 16)

                HStack(spacing: 8) {
                    Text("Лимит")
                        .font(.mvSystem(.caption))
                        .foregroundStyle(self.settingsSecondaryText)

                    TextField("4", text: self.$audioHistoryBudgetText)
                        .textFieldStyle(.mvField)
                        .frame(width: 58)

                    Text("ГБ")
                        .font(.mvSystem(.caption))
                        .foregroundStyle(self.settingsSecondaryText)

                    Button("Применить") {
                        self.applyAudioHistoryBudget()
                    }
                    .controlSize(.small)
                }
            }

            Divider().opacity(0.2)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Экспорт аудио")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.settingsTitleText)
                    Text("ZIP с manifest.jsonl и аудио в WAV.")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.settingsSecondaryText)
                }

                Spacer(minLength: 16)

                Button {
                    self.exportAudioZip()
                } label: {
                    Label("Экспорт ZIP", systemImage: "square.and.arrow.up")
                }
                .controlSize(.small)

                Button(role: .destructive) {
                    self.deleteSavedAudio()
                } label: {
                    Label("Удалить аудио", systemImage: "trash")
                }
                .controlSize(.small)
                .disabled(self.audioHistoryUsageBytes <= 0)
            }
        }
    }

    private static func audioBudgetText(for value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", value)
            : String(format: "%.1f", value)
    }

    private func audioHistoryUsageFraction() -> Double {
        let budget = SettingsStore.shared.audioHistoryBudgetBytes
        guard budget > 0 else { return 0 }
        return min(1, Double(self.audioHistoryUsageBytes) / Double(budget))
    }

    private func optionToggleRow(
        title: String,
        description: String? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.settingsTitleText)
                if let description {
                    Text(description)
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.settingsSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle(title, isOn: isOn)
                .toggleStyle(.mvSwitch)
                .tint(self.theme.palette.accent)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }

    private func instructionsBox(
        title: String,
        steps: [String],
        warningStyle: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(warningStyle ? self.theme.palette.warning : self.theme.palette.accent)
                    .font(.mvSystem(.caption))
                Text(title)
                    .font(self.theme.typography.bodySmallStrong)
                    .foregroundStyle(self.settingsTitleText)
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(index + 1).")
                            .font(.mvSystem(.caption))
                            .foregroundStyle(warningStyle ? self.theme.palette.warning : self.theme.palette.accent)
                            .fontWeight(.semibold)
                            .frame(width: 16, alignment: .trailing)
                        Text(.init(step))
                            .font(.mvSystem(.caption))
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((warningStyle ? self.theme.palette.warning : self.theme.palette.accent).opacity(0.12))
        )
    }

    /// Under the dictation keys: what still gets in the way (🌐 doing something in macOS),
    /// or what «Сбросить» could not restore. Nothing when all is fine.
    @ViewBuilder
    private var dictationKeyNote: some View {
        if let resetMessage {
            Text(resetMessage)
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.theme.palette.warning)
        } else if let globeAction, self.primaryDictationShortcuts.contains(where: SystemShortcuts.usesGlobeKey) {
            HStack(spacing: 8) {
                Text("Сейчас fn ещё \(globeAction). В Настройках → Клавиатура выберите «Ничего не делать».")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Открыть настройки") {
                    if let url = SystemShortcuts.keyboardSettingsURL { NSWorkspace.shared.open(url) }
                }
                .mvOutlinedButton()
                .controlSize(.small)
                .focusEffectDisabled()
            }
        }
    }

    /// Back to the stock keys. A stock key already taken by another action is left as it is.
    private func resetShortcutsToDefaults() {
        var others: [HotkeyShortcut] = []
        if let cancel = self.cancelRecordingShortcut { others.append(cancel) }
        var skipped: [String] = []

        let dictation = SettingsStore.defaultPrimaryDictationShortcut
        if others.contains(where: { $0.hasSameTrigger(as: dictation) }) {
            skipped.append(String(localized: "диктовка"))
        } else {
            self.primaryDictationShortcuts = [dictation]
        }
        others.append(contentsOf: self.primaryDictationShortcuts)

        let screenshot = ScreenshotRegionService.defaultSecondShortcut
        if others.contains(where: { $0.hasSameTrigger(as: screenshot) }) {
            skipped.append(String(localized: "скриншот ⌘⇧2"))
        } else {
            ScreenshotRegionService.secondShortcut = screenshot
        }
        ScreenshotRegionService.shortcut = ScreenshotRegionService.defaultShortcut

        self.resetMessage = skipped.isEmpty ? nil : String(localized: "Не сброшено, клавиша занята другим действием: \(skipped.joined(separator: ", "))")
    }

    private func primaryDictationShortcutsList() -> some View {
        let addTarget = ShortcutRecordingTarget.primaryDictation(.add)
        let isAdding = self.isRecording(addTarget)
        return HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                self.shortcutLabel(
                    icon: "mic",
                    color: self.settingsSecondaryText,
                    title: String(localized: "Диктовка"),
                    description: String(localized: "Сочетание клавиш или кнопка мыши")
                )
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 10) {
                ForEach(Array(self.primaryDictationShortcuts.enumerated()), id: \.offset) { index, shortcut in
                    self.primaryDictationShortcutRow(shortcut: shortcut, index: index)
                }
                if isAdding {
                    self.shortcutControls(
                        shortcut: nil,
                        isRecording: true,
                        title: String(localized: "Новое сочетание для диктовки"),
                        onEdit: {},
                        onRemove: nil
                    )
                } else {
                    // Right edge lines up with the chip above; the gap on the right is the trash slot.
                    HStack(spacing: 8) {
                        Button {
                            self.shortcutRecordingMessage = nil
                            self.activeShortcutRecordingTarget = addTarget
                        } label: {
                            Label("Добавить сочетание", systemImage: "plus")
                        }
                        .buttonStyle(.mvAdd)
                        .frame(height: ShortcutChipMetrics.height)
                        .disabled(self.isRecordingAnyShortcut)
                        Color.clear.frame(width: ShortcutChipMetrics.trashSlot, height: 1)
                    }
                }
                if isAdding, let message = self.shortcutRecordingMessage {
                    Text(message).font(self.theme.typography.bodySmall).foregroundStyle(self.theme.palette.warning)
                }
            }
        }
    }

    private func primaryDictationShortcutRow(shortcut: HotkeyShortcut, index: Int) -> some View {
        let target = ShortcutRecordingTarget.primaryDictation(.replace(index))
        return VStack(alignment: .trailing, spacing: 4) {
            self.shortcutControls(
                shortcut: shortcut,
                isRecording: self.isRecording(target),
                title: String(localized: "Сочетание для диктовки"),
                onEdit: {
                    self.shortcutRecordingMessage = nil
                    self.activeShortcutRecordingTarget = target
                },
                onRemove: {
                    guard self.primaryDictationShortcuts.indices.contains(index) else { return }
                    self.primaryDictationShortcuts.remove(at: index)
                }
            )
            if self.isRecording(target), let message = self.shortcutRecordingMessage {
                Text(message).font(self.theme.typography.bodySmall).foregroundStyle(self.theme.palette.warning)
            }
        }
        .modifier(RowFlashHighlight(key: RowFlash.shortcutKey(index))) // blinks when picked on Главная
    }
}

private extension SettingsView {
    private func shortcutLabel(icon: String, color: Color, title: String, description: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // Same as the rows on Главная: outline symbol, violet, 13 pt.
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(self.theme.typography.bodyStrong).foregroundStyle(self.settingsTitleText)
                Text(description).font(self.theme.typography.bodySmall).foregroundStyle(self.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func shortcutControls(
        shortcut: HotkeyShortcut?,
        isRecording: Bool,
        title: String,
        onEdit: @escaping () -> Void,
        onRemove: (() -> Void)?
    ) -> some View {
        let dimmed = !isRecording && self.isRecordingAnyShortcut
        return HStack(spacing: 8) {
            // The chip is the control: click to record, click again to cancel.
            Button {
                if isRecording {
                    self.shortcutRecordingMessage = nil
                    self.activeShortcutRecordingTarget = nil
                } else {
                    onEdit()
                }
            } label: {
                ShortcutChip(
                    text: shortcut?.displayString ?? String(localized: "Shortcut not set"),
                    isRecording: isRecording,
                    isEmpty: shortcut == nil,
                    accent: self.theme.palette.accent
                )
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help(isRecording ? String(localized: "Отменить") : String(localized: "Задать сочетание"))
            .accessibilityLabel(isRecording ? String(localized: "Нажмите сочетание: \(title)") : String(localized: "\(title): \(shortcut?.displayString ?? String(localized: "не задано"))"))
            .disabled(dimmed)
            .opacity(dimmed ? 0.5 : 1)

            Button {
                onRemove?()
            } label: {
                Image(systemName: "trash").frame(width: 28, height: 28)
            }
            .buttonStyle(MVHoverIconButtonStyle())
            .frame(width: ShortcutChipMetrics.trashSlot)
            .help("Удалить сочетание")
            .accessibilityLabel("Удалить: \(title)")
            .disabled(onRemove == nil || shortcut == nil || self.isRecordingAnyShortcut)
            .opacity(onRemove == nil || shortcut == nil || isRecording ? 0 : 1)
            .accessibilityHidden(onRemove == nil || shortcut == nil || isRecording)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func shortcutRow(
        content: ShortcutRowContent,
        shortcut: HotkeyShortcut?,
        isRecording: Bool,
        isAnyRecordingActive: Bool,
        recordingMessage: String? = nil,
        isEnabled: Binding<Bool>? = nil,
        onChangePressed: @escaping () -> Void,
        onRemovePressed: (() -> Void)? = nil
    ) -> some View {
        let enabledValue = isEnabled?.wrappedValue ?? true
        let remove: (() -> Void)? = onRemovePressed ?? isEnabled.map { binding in
            { binding.wrappedValue = false }
        }
        HStack(alignment: .center, spacing: 20) {
            self.shortcutLabel(
                icon: content.icon,
                color: content.iconColor,
                title: content.title,
                description: content.description
            )
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 4) {
                self.shortcutControls(
                    shortcut: enabledValue ? shortcut : nil,
                    isRecording: isRecording,
                    title: content.title,
                    onEdit: onChangePressed,
                    onRemove: remove
                )
                if isRecording, let recordingMessage, !recordingMessage.isEmpty {
                    Text(recordingMessage).font(self.theme.typography.bodySmall).foregroundStyle(self.theme.palette.warning)
                }
            }
        }
        .padding(.vertical, 6)
    }
}

private extension SettingsView {
    private func shortcutGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
    }

    private var shortcutCardTitle: (title: String, icon: String) {
        switch self.selectedSection {
        case .shortcuts: return (String(localized: "Сочетания клавиш"), "keyboard")
        case .snapshots: return (String(localized: "Скриншот зоны"), "viewfinder")
        default: return (String(localized: "Диктовка"), "mic")
        }
    }

    // MARK: - Model card (Основные)

    private var modelCard: some View {
        SettingsModelCard(secondaryText: self.settingsSecondaryText)
    }

    // MARK: - Screenshot card (Снимки)

    private var screenshotCard: some View {
        ThemedCard(style: .standard) {
            ScreenshotSettingsRow(
                recordingMessage: self.isRecording(.screenshot) ? self.shortcutRecordingMessage : nil,
                secondRecordingMessage: self.isRecording(.screenshotSecond) ? self.shortcutRecordingMessage : nil
            ) { isSecond, shortcut in
                let target: ShortcutRecordingTarget = isSecond ? .screenshotSecond : .screenshot
                self.shortcutControls(
                    shortcut: shortcut,
                    isRecording: self.isRecording(target),
                    title: target.title,
                    onEdit: {
                        self.shortcutRecordingMessage = nil
                        self.activeShortcutRecordingTarget = target
                    },
                    onRemove: isSecond ? { ScreenshotRegionService.secondShortcut = nil } : nil
                )
            }
            .padding(16)
        }
        .settingsSearchTarget(.screenshot)
    }

    private var shortcutGroupDivider: some View {
        Rectangle()
            .fill(self.theme.palette.cardBorder)
            .frame(height: 1)
            .padding(.vertical, 2)
    }

    var isRecordingAnyShortcut: Bool {
        self.activeShortcutRecordingTarget != nil
    }

    var selectedSectionSearchResults: [SettingsSearchResult] {
        self.searchResults.filter { $0.section == self.selectedSection }
    }

    var settingsSearchPresentation: SettingsSearchPresentation? {
        guard let primaryTarget = self.selectedSectionSearchResults.first?.target else { return nil }
        return SettingsSearchPresentation(
            matchedTargets: Set(self.selectedSectionSearchResults.map(\.target)),
            primaryTarget: primaryTarget,
            scrollCoordinator: self.searchScrollCoordinator
        )
    }

    var settingsTitleText: Color {
        Color(nsColor: .labelColor)
    }

    var settingsSecondaryText: Color {
        self.colorScheme == .light ? Color(nsColor: .labelColor).opacity(0.90) : self.theme.palette.primaryText.opacity(0.82)
    }

    var settingsTertiaryText: Color {
        self.colorScheme == .light ? Color(nsColor: .labelColor).opacity(0.85) : self.theme.palette.secondaryText
    }

    var microphonePrioritySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Порядок микрофонов")
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.settingsTitleText)

                Spacer()

                if self.settings.suppressedMicrophoneUIDs.isEmpty == false {
                    Button {
                        self.settings.restoreRemovedMicrophones(with: self.inputDevices)
                        self.refreshActiveInputSelection()
                    } label: {
                        Label("Вернуть удалённые", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.plain)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.accent)
                    .disabled(self.isMicrophonePriorityEditingDisabled)
                }
            }

            VStack(spacing: 0) {
                if self.settings.microphonePriority.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "mic.slash")
                            .foregroundStyle(self.settingsSecondaryText)
                        Text(self.inputDevices.isEmpty ? String(localized: "Нет доступных микрофонов") : String(localized: "Список микрофонов пуст"))
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.settingsSecondaryText)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 42)
                } else {
                    ForEach(Array(self.settings.microphonePriority.enumerated()), id: \.element.uid) { index, entry in
                        if index > 0 {
                            Divider().opacity(0.55)
                        }
                        self.microphonePriorityRow(entry, rank: index + 1)
                    }
                }
            }
            .background(
                // Same well as the segmented controls: the list sits in the card, not on top of it.
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(MVControlColor.well(dark: self.colorScheme == .dark, tinted: self.mvTinted))
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            Text("mVoice пробует микрофоны сверху вниз. Перетащите, чтобы изменить порядок; недоступные сохраняют место.")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.settingsSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func microphonePriorityRow(
        _ entry: SettingsStore.MicrophonePriorityEntry,
        rank: Int
    ) -> some View {
        let connectedDevice = self.inputDevices.first { $0.uid == entry.uid }
        let isAvailable = connectedDevice.map {
            self.appServices.microphonePreferenceCoordinator.isInputDeviceAvailable($0)
        } ?? false
        let isActive = entry.uid == self.microphonePreferenceCoordinator.confirmedActiveInputUID && isAvailable
        let isHovered = self.hoveredMicrophoneUID == entry.uid
        let isDragged = self.draggedMicrophoneUID == entry.uid

        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.mvSystem(size: 11, weight: .semibold))
                .foregroundStyle(self.settingsTertiaryText.opacity(self.isMicrophonePriorityEditingDisabled ? 0.35 : 0.72))
                .frame(width: 18, height: 30)
                .accessibilityHidden(true)

            Text("\(rank).")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.settingsSecondaryText)
                .monospacedDigit()
                .frame(width: 22, alignment: .trailing)

            Text(entry.name)
                .font(self.theme.typography.bodyStrong)
                .foregroundStyle(isAvailable ? self.settingsTitleText : self.settingsSecondaryText)
                .lineLimit(1)

            Spacer(minLength: 8)

            if isHovered {
                Button(role: .destructive) {
                    self.removeMicrophonePriorityEntry(entry)
                } label: {
                    Image(systemName: "trash")
                        .font(.mvSystem(size: 11, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .systemRed).opacity(0.82))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(self.isMicrophonePriorityEditingDisabled)
                .help("Убрать \(entry.name) из списка")
                .accessibilityLabel("Убрать \(entry.name)")
                .transition(.opacity)
            } else if isActive {
                Circle()
                    .fill(Color(nsColor: .systemGreen))
                    .frame(width: 7, height: 7)
                    .shadow(color: Color(nsColor: .systemGreen).opacity(0.45), radius: 3)
                    .accessibilityLabel("Текущий микрофон")
            } else if isAvailable == false {
                Text("Недоступен")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.settingsSecondaryText)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .background(isHovered && !isDragged ? self.theme.palette.primaryText.opacity(0.04) : Color.clear)
        .contentShape(Rectangle())
        .opacity(isAvailable ? 1 : 0.62)
        .onHover { isHovering in
            let animation: Animation? = self.accessibilityReduceMotion ? nil : .easeOut(duration: 0.12)
            withAnimation(animation) {
                if isHovering {
                    self.hoveredMicrophoneUID = entry.uid
                } else if self.hoveredMicrophoneUID == entry.uid {
                    self.hoveredMicrophoneUID = nil
                }
            }
        }
        // Classic macOS reorder: the row lifts as a rounded card right where it is and follows
        // the cursor; the others slide out of its way.
        .background {
            if isDragged {
                // Lifted row: lavender fill and a shadow, no outline (mVoice rule: no coloured frames).
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    // Opaque base so the rows underneath don't show through; on the white light
                    // card the violet needs more weight to read as lavender, not white.
                    .fill(self.theme.palette.cardBackground)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .mvViolet).opacity(self.colorScheme == .dark ? 0.22 : 0.2)))
                    .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.4 : 0.12), radius: 8, y: 3)
            }
        }
        .offset(y: isDragged ? self.draggedMicrophoneVisualOffset(for: entry.uid) : 0)
        .zIndex(isDragged ? 1 : 0)
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { value in self.microphoneDragChanged(entry.uid, translation: value.translation.height) }
                .onEnded { _ in self.microphoneDragEnded() }
        )
        .contextMenu {
            Button("Выше") {
                self.settings.moveMicrophonePriority(uid: entry.uid, by: -1)
                self.refreshActiveInputSelection()
            }
            .disabled(self.isMicrophonePriorityEditingDisabled || rank == 1)

            Button("Ниже") {
                self.settings.moveMicrophonePriority(uid: entry.uid, by: 1)
                self.refreshActiveInputSelection()
            }
            .disabled(self.isMicrophonePriorityEditingDisabled || rank == self.settings.microphonePriority.count)

            Divider()

            Button("Убрать из списка", role: .destructive) {
                self.removeMicrophonePriorityEntry(entry)
            }
            .disabled(self.isMicrophonePriorityEditingDisabled)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Место \(rank), \(entry.name)")
        .accessibilityValue(isActive ? String(localized: "Используется") : (isAvailable ? String(localized: "Доступен") : String(localized: "Недоступен")))
        .accessibilityAction(named: "Выше") {
            guard self.isMicrophonePriorityEditingDisabled == false, rank > 1 else { return }
            self.settings.moveMicrophonePriority(uid: entry.uid, by: -1)
            self.refreshActiveInputSelection()
        }
        .accessibilityAction(named: "Ниже") {
            guard self.isMicrophonePriorityEditingDisabled == false,
                  rank < self.settings.microphonePriority.count
            else { return }
            self.settings.moveMicrophonePriority(uid: entry.uid, by: 1)
            self.refreshActiveInputSelection()
        }
        .accessibilityAction(named: "Убрать из списка") {
            guard self.isMicrophonePriorityEditingDisabled == false else { return }
            self.removeMicrophonePriorityEntry(entry)
        }
    }

    var isMicrophonePriorityEditingDisabled: Bool {
        self.asr.isRunning || self.asr.isStarting
    }

    func refreshActiveInputSelection() {
        // Reuse the existing off-main hardware refresh so the green active
        // indicator and next capture resolve from live Core Audio.
        self.refreshDevices()
    }

    func removeMicrophonePriorityEntry(_ entry: SettingsStore.MicrophonePriorityEntry) {
        self.hoveredMicrophoneUID = nil
        self.settings.removeMicrophoneFromPriority(
            uid: entry.uid,
            isConnected: self.inputDevices.contains { $0.uid == entry.uid }
        )
        self.refreshActiveInputSelection()
    }

    var selectedInputDevice: AudioDevice.Device? {
        guard let confirmedUID = self.microphonePreferenceCoordinator.confirmedActiveInputUID else {
            return nil
        }
        return self.inputDevices.first { $0.uid == confirmedUID }
    }

    @ViewBuilder
    var microphoneQualityGuidance: some View {
        if self.selectedInputDevice?.isBluetooth == true {
            self.microphoneQualityGuidanceRow(
                message: String(localized: "Микрофон Bluetooth может ухудшить звук в наушниках. Если есть, лучше проводной, USB-микрофон или микрофон монитора."),
                systemImage: "exclamationmark.triangle.fill",
                color: self.theme.palette.warning
            )
        } else {
            self.microphoneQualityGuidanceRow(
                message: String(localized: "Порядок действует только в mVoice и не меняет вход в macOS."),
                systemImage: "info.circle",
                color: self.settingsSecondaryText
            )
        }
    }

    func microphoneQualityGuidanceRow(
        message: String,
        systemImage: String,
        color: Color
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
            Text(message)
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension SettingsView {
    func prepareSelectedSection() async {
        do {
            try await Task.sleep(nanoseconds: self.accessibilityReduceMotion ? 120_000_000 : 240_000_000)
        } catch {
            return
        }

        guard !Task.isCancelled else { return }
        switch self.selectedSection {
        case .general:
            self.settings.refreshLaunchAtStartupStatus(clearError: true, logMismatch: false)
        case .dictation:
            // «Звук» is part of «Диктовка» now: load devices, then the history usage.
            await self.prepareAudioSettings()
            await self.refreshAudioHistoryUsageInBackground()
        case .shortcuts, .snapshots:
            break
        }
    }

    func prepareAudioSettings() async {
        // Keep Core Audio initialization out of the navigation transaction.
        await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
        await AudioStartupGate.shared.waitUntilOpen()
        guard !Task.isCancelled else { return }

        self.refreshDevices()

        if !self.inputDevices.isEmpty {
            let defaultInput = AudioDevice.getDefaultInputDevice()
            self.cachedDefaultInputUID = defaultInput?.uid ?? ""
            if let selectedInput = self.appServices.microphonePreferenceCoordinator
                .reconcileMicrophoneSelection(
                    availableInputs: self.inputDevices,
                    defaultInputUID: self.cachedDefaultInputUID
                )
            {
                self.selectedInputUID = selectedInput.uid
            }
        }

        if !self.outputDevices.isEmpty {
            let outputValid = self.outputDevices.contains { $0.uid == self.selectedOutputUID }
            if !outputValid || self.selectedOutputUID.isEmpty {
                if let prefUID = SettingsStore.shared.preferredOutputDeviceUID,
                   self.outputDevices.contains(where: { $0.uid == prefUID })
                {
                    self.selectedOutputUID = prefUID
                } else if let defaultUID = AudioDevice.getDefaultOutputDevice()?.uid,
                          self.outputDevices.contains(where: { $0.uid == defaultUID })
                {
                    self.selectedOutputUID = defaultUID
                } else {
                    self.selectedOutputUID = self.outputDevices.first?.uid ?? ""
                }
            }
        }

        // Cache hardware names outside body evaluation to avoid the Core Audio/AttributeGraph race.
        let defaultInput = AudioDevice.getDefaultInputDevice()
        self.cachedDefaultInputUID = defaultInput?.uid ?? ""
        self.cachedDefaultOutputName = AudioDevice.getDefaultOutputDevice()?.name ?? ""
    }

    func refreshAudioHistoryUsageInBackground() async {
        let usageBytes = await Task.detached(priority: .utility) {
            DictationAudioHistoryStore.shared.audioUsageBytes()
        }.value
        guard !Task.isCancelled else { return }

        self.audioHistoryUsageBytes = usageBytes
        self.audioHistoryBudgetText = Self.audioBudgetText(for: SettingsStore.shared.audioHistoryBudgetGB)
    }
}

// MARK: - Microphone order drag

extension SettingsView {
    /// Row height (42) plus the divider between rows.
    fileprivate static let microphoneRowStep: CGFloat = 43

    fileprivate func draggedMicrophoneVisualOffset(for uid: String) -> CGFloat {
        let current = self.settings.microphonePriority.firstIndex { $0.uid == uid } ?? self.draggedMicrophoneStartIndex
        return self.draggedMicrophoneTranslation - CGFloat(current - self.draggedMicrophoneStartIndex) * Self.microphoneRowStep
    }

    fileprivate func microphoneDragChanged(_ uid: String, translation: CGFloat) {
        guard self.isMicrophonePriorityEditingDisabled == false else { return }
        let entries = self.settings.microphonePriority
        if self.draggedMicrophoneUID == nil {
            guard let start = entries.firstIndex(where: { $0.uid == uid }) else { return }
            self.draggedMicrophoneUID = uid
            self.draggedMicrophoneStartIndex = start
        }
        guard self.draggedMicrophoneUID == uid,
              let current = entries.firstIndex(where: { $0.uid == uid })
        else { return }
        let start = self.draggedMicrophoneStartIndex
        let maxIndex = entries.count - 1
        // Keep the card inside the list.
        let clamped = min(max(translation, -CGFloat(start) * Self.microphoneRowStep),
                          CGFloat(maxIndex - start) * Self.microphoneRowStep)
        self.draggedMicrophoneTranslation = clamped
        let target = min(max(start + Int((clamped / Self.microphoneRowStep).rounded()), 0), maxIndex)
        if target != current {
            withAnimation(self.accessibilityReduceMotion ? nil : .easeInOut(duration: 0.16)) {
                self.settings.reorderMicrophonePriority(
                    fromOffsets: IndexSet(integer: current),
                    toOffset: target > current ? target + 1 : target
                )
            }
        }
    }

    fileprivate func microphoneDragEnded() {
        guard self.draggedMicrophoneUID != nil else { return }
        withAnimation(self.accessibilityReduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.85)) {
            self.draggedMicrophoneUID = nil
            self.draggedMicrophoneTranslation = 0
        }
        self.refreshActiveInputSelection()
    }
}

private extension View {
    @ViewBuilder
    func shownInSettingsSection(_ section: SettingsSection, selectedSection: SettingsSection) -> some View {
        if section == selectedSection {
            self
        }
    }
}

// MARK: - Flow Layout

struct FlowLayout: Layout {
    struct Cache {
        var sizes: [CGSize] = []
        var positions: [CGPoint] = []
        var containerSize: CGSize = .zero
        var lastWidth: CGFloat = 0
    }

    var spacing: CGFloat = 8

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: Array(repeating: .zero, count: subviews.count))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        self.arrangeSubviews(proposal: proposal, subviews: subviews, cache: &cache)
        return cache.containerSize
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        self.arrangeSubviews(proposal: proposal, subviews: subviews, cache: &cache)
        for (index, position) in cache.positions.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y),
                proposal: .unspecified
            )
        }
    }

    private func arrangeSubviews(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout Cache
    ) {
        let proposedWidth = proposal.width ?? 0
        let maxWidth = proposedWidth > 0 ? proposedWidth : 260
        let needsLayout = cache.positions.count != subviews.count || cache.lastWidth != maxWidth

        if needsLayout {
            cache.positions = []
            cache.positions.reserveCapacity(subviews.count)
            cache.sizes = Array(repeating: .zero, count: subviews.count)
        }

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for index in subviews.indices {
            let size: CGSize
            if needsLayout {
                size = subviews[index].sizeThatFits(.unspecified)
                cache.sizes[index] = size
            } else {
                size = cache.sizes[index]
            }

            if x + size.width > maxWidth, x > 0 {
                x = 0
                y += rowHeight + self.spacing
                rowHeight = 0
            }
            if needsLayout {
                cache.positions.append(CGPoint(x: x, y: y))
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + self.spacing
        }

        cache.containerSize = CGSize(width: maxWidth, height: y + rowHeight)
        cache.lastWidth = maxWidth
    }
}

private extension SettingsView {
    var spokenSendSettings: some View {
        Group {
            self.optionToggleRow(
                title: String(localized: "Отправка голосом"),
                description: String(localized: "Скажите фразу в конце диктовки, и сообщение отправится выбранной клавишей Enter."),
                isOn: Binding(
                    get: { self.settings.spokenSendEnabled },
                    set: { self.settings.spokenSendEnabled = $0 }
                )
            )

            if self.settings.spokenSendEnabled {
                VStack(spacing: 10) {
                    self.optionToggleRow(
                        title: String(localized: "Отправлять сразу"),
                        description: String(localized: "Запись останавливается и текст отправляется, как только фраза распознана. Работает не со всеми моделями; лучше Parakeet."),
                        isOn: Binding(
                            get: { self.settings.spokenSendImmediatelyEnabled },
                            set: { self.settings.spokenSendImmediatelyEnabled = $0 }
                        )
                    )

                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Фраза отправки")
                                .font(self.theme.typography.bodyStrong)
                                .foregroundStyle(self.settingsTitleText)
                            Text("Скажите её в конце. Чтобы вставить её как текст, скажите «literal \(self.settings.spokenSendPhrase)».")
                                .font(self.theme.typography.bodySmall)
                                .foregroundStyle(self.settingsSecondaryText)
                        }

                        Spacer()

                        TextField(
                            "отправить",
                            text: Binding(
                                get: { self.settings.spokenSendPhrase },
                                set: { self.settings.spokenSendPhrase = $0 }
                            )
                        )
                        .textFieldStyle(.mvField)
                        .frame(width: 170)
                        .accessibilityLabel("Фраза отправки")
                    }

                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Клавиша отправки")
                                .font(self.theme.typography.bodyStrong)
                                .foregroundStyle(self.settingsTitleText)
                            Text("Выберите сочетание с Enter, которое отправляет сообщение в нужном приложении.")
                                .font(self.theme.typography.bodySmall)
                                .foregroundStyle(self.settingsSecondaryText)
                        }

                        Spacer()

                        MVDropdownPicker(String(localized: "Клавиша отправки"), selectedTitle: self.settings.spokenSendKey.displayName, selection: Binding(
                            get: { self.settings.spokenSendKey },
                            set: { self.settings.spokenSendKey = $0 }
                        )) {
                            ForEach(SettingsStore.SpokenSendKey.allCases) { key in
                                Text(key.displayName).tag(key)
                            }
                        }
                        .mvDropdownStyle()
                        .frame(width: 170, alignment: .trailing)
                        .accessibilityLabel("Клавиша отправки")
                    }
                }
                .padding(.leading, 12)
            }
        }
    }
}

private struct DictionarySuggestionsSettingsRow: View {
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Предлагать слова в словарь")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.theme.palette.primaryText)
                    Text("Когда вы исправляете распознанное слово")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle("Предлагать слова в словарь", isOn: Binding(
                    get: { self.settings.automaticDictionaryLearningEnabled },
                    set: { enabled in
                        self.settings.automaticDictionaryLearningEnabled = enabled
                        if !enabled {
                            AutomaticDictionaryCorrectionTracker.shared.cancel()
                        }
                    }
                ))
                .toggleStyle(.mvSwitch)
                .tint(self.theme.palette.accent)
                .labelsHidden()
            }

            // The threshold only matters while learning is on; keep it visibly subordinate.
            if self.settings.automaticDictionaryLearningEnabled {
                Divider().opacity(0.2)
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Спрашивать после")
                            .font(self.theme.typography.bodyStrong)
                            .foregroundStyle(self.theme.palette.primaryText)
                        Text("Сколько раз исправить одно слово")
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.theme.palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    MVDropdownPicker(
                        String(localized: "Спрашивать после"),
                        selectedTitle: self.settings.automaticDictionarySuggestionFrequency.displayName,
                        selection: self.$settings.automaticDictionarySuggestionFrequency
                    ) {
                        ForEach(SettingsStore.AutomaticDictionarySuggestionFrequency.allCases) { frequency in
                            Text(frequency.displayName).tag(frequency)
                        }
                    }
                    .mvDropdownStyle()
                    .fixedSize()
                }
                Divider().opacity(0.2)
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Задержка вопроса")
                            .font(self.theme.typography.bodyStrong)
                            .foregroundStyle(self.theme.palette.primaryText)
                        Text("Пауза после правки до вопроса")
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.theme.palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    MVDropdownPicker(
                        String(localized: "Задержка вопроса"),
                        selectedTitle: self.settings.automaticDictionaryPromptDelay.displayName,
                        selection: self.$settings.automaticDictionaryPromptDelay
                    ) {
                        ForEach(SettingsStore.AutomaticDictionaryPromptDelay.allCases) { delay in
                            Text(delay.displayName).tag(delay)
                        }
                    }
                    .mvDropdownStyle()
                    .fixedSize()
                }
            }
        }
    }
}

private extension SettingsView {
    /// Режим запуска, top of the Клавиши card.
    var activationModeRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Режим запуска")
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.settingsTitleText)
                Text(self.hotkeyMode.description)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.settingsSecondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            MVDropdownPicker(String(localized: "Режим запуска"), selectedTitle: self.hotkeyMode.displayName, selection: self.$hotkeyMode) {
                ForEach(HotkeyActivationMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .mvDropdownStyle()
            .fixedSize()
        }
        .onChange(of: self.hotkeyMode) { _, newValue in
            SettingsStore.shared.hotkeyMode = newValue
            self.hotkeyManager?.setHotkeyMode(newValue)
        }
        .settingsSearchTarget(.activationMode)
    }

    func dictationCard<Content: View>(_ title: String, systemImage: String, @ViewBuilder content: () -> Content) -> some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 14) {
                Label(title, systemImage: systemImage)
                    .font(.mvSystem(.headline))
                    .foregroundStyle(.primary)
                VStack(spacing: 12, content: content)
            }
            .padding(16)
        }
    }

    /// Диктовка: Запись, Звуки, Вставка, История и исправления (Микрофон идёт отдельно).
    @ViewBuilder
    var dictationCards: some View {
        self.dictationCard(String(localized: "Запись"), systemImage: "waveform") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Вид при записи")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.settingsTitleText)
                    Text("Капля у курсора или карточка со словами")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.settingsSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                RecordingOverlayStylePicker()
            }
            Divider().opacity(0.2)

            self.optionToggleRow(
                title: String(localized: "Пропускать тишину"),
                description: String(localized: "Записи без речи не распознаются"),
                isOn: Binding(
                    get: { SettingsStore.shared.skipSilentRecordingsEnabled },
                    set: { SettingsStore.shared.skipSilentRecordingsEnabled = $0 }
                )
            )
            .settingsSearchTarget(.skipSilentRecordings)
        }

        self.soundsCard

        self.dictationCard(String(localized: "Вставка"), systemImage: "text.cursor") {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Способ вставки")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.settingsTitleText)
                    Text(SettingsStore.shared.textInsertionMode == .standard
                        ? String(localized: "Печатает текст, буфер не трогает")
                        : String(localized: "Через буфер, потом он восстановится"))
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.settingsSecondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                MVDropdownPicker(String(localized: "Способ вставки"), selectedTitle: SettingsStore.shared.textInsertionMode.displayName, selection: Binding(
                    get: { SettingsStore.shared.textInsertionMode },
                    set: { SettingsStore.shared.textInsertionMode = $0 }
                )) {
                    ForEach(SettingsStore.TextInsertionMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .mvDropdownStyle()
                .fixedSize()
            }
            .settingsSearchTarget(.textInsertionMode)
            Divider().opacity(0.2)

            self.optionToggleRow(
                title: String(localized: "Копировать в буфер"),
                description: String(localized: "Текст остаётся в буфере про запас"),
                isOn: self.$copyToClipboard
            )
            .onChange(of: self.copyToClipboard) { _, newValue in
                SettingsStore.shared.copyTranscriptionToClipboard = newValue
            }
            .settingsSearchTarget(.copyToClipboard)
            Divider().opacity(0.2)

            self.optionToggleRow(
                title: "Показывать текст без поля ввода",
                description: SettingsStore.shared.saveTranscriptionHistory
                    ? "Если курсор не в поле ввода, текст появится в окне у курсора"
                    : "Нельзя выключить без истории: иначе текст пропадёт",
                isOn: Binding(
                    get: { SettingsStore.shared.showUndeliveredTextCard || !SettingsStore.shared.saveTranscriptionHistory },
                    set: { SettingsStore.shared.showUndeliveredTextCard = $0 }
                )
            )
            .disabled(!SettingsStore.shared.saveTranscriptionHistory)
            .settingsSearchTarget(.undeliveredTextCard)
        }

        self.dictationCard(String(localized: "История и исправления"), systemImage: "character.book.closed") {
            self.optionToggleRow(
                title: String(localized: "Сохранять историю"),
                description: String(localized: "Тексты видны в Ленте и статистике"),
                isOn: Binding(
                    get: { SettingsStore.shared.saveTranscriptionHistory },
                    set: {
                        SettingsStore.shared.saveTranscriptionHistory = $0
                        self.refreshAudioHistoryUsage()
                    }
                )
            )
            .settingsSearchTarget(.transcriptionHistory)
            Divider().opacity(0.2)

            DictionarySuggestionsSettingsRow()
                .settingsSearchTarget(.dictionarySuggestions)
        }
    }

    /// Диктовка → Микрофон: microphones by priority and quality tips.
    var microphoneCard: some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Микрофон", systemImage: "mic")
                        .font(.mvSystem(.headline))
                        .foregroundStyle(.primary)

                    Spacer()

                    Button {
                        self.refreshDevices()
                        // Update cached default device names on refresh
                        let defaultInput = AudioDevice.getDefaultInputDevice()
                        self.cachedDefaultInputUID = defaultInput?.uid ?? ""
                        self.cachedDefaultOutputName = AudioDevice.getDefaultOutputDevice()?.name ?? ""
                    } label: {
                        Label("Обновить", systemImage: "arrow.clockwise")
                    }
                    .mvOutlinedButton()
                }

                VStack(alignment: .leading, spacing: 12) {
                    self.microphonePrioritySection
                        .settingsSearchTarget(.inputDevicePriority)
                        .onChange(of: self.inputDevices) { _, newDevices in
                            let defaultInput = AudioDevice.getDefaultInputDevice()
                            self.cachedDefaultInputUID = defaultInput?.uid ?? ""
                            guard newDevices.isEmpty == false else { return }
                            if let selectedInput = self.appServices.microphonePreferenceCoordinator
                                .reconcileMicrophoneSelection(
                                    availableInputs: newDevices,
                                    defaultInputUID: self.cachedDefaultInputUID
                                )
                            {
                                self.selectedInputUID = selectedInput.uid
                            }
                        }

                    self.microphoneQualityGuidance
                }
            }
            .padding(16)
        }
    }

    /// Диктовка → Звуки: start / stop sound, volume, ducking, output device.
    var soundsCard: some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Звуки", systemImage: "speaker.wave.2")
                    .font(.mvSystem(.headline))
                    .foregroundStyle(.primary)
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Звук")
                                .font(self.theme.typography.bodyStrong)
                                .foregroundStyle(self.settingsTitleText)
                            Text("Звучит, когда запись начинается и заканчивается.")
                                .fixedSize(horizontal: false, vertical: true)
                                .font(self.theme.typography.bodySmall)
                                .foregroundStyle(self.settingsSecondaryText)
                        }
                        Spacer()
                        MVDropdownPicker(String(localized: "Звук записи"), selectedTitle: SettingsStore.shared.transcriptionStartSound.displayName, selection: Binding(
                            get: { SettingsStore.shared.transcriptionStartSound },
                            set: { newValue in
                                SettingsStore.shared.transcriptionStartSound = newValue
                                TranscriptionSoundPlayer.shared.playPreview(sound: newValue)
                            }
                        )) {
                            ForEach(SettingsStore.TranscriptionStartSound.allCases) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        .mvDropdownStyle()
                        .frame(width: 170, alignment: .trailing)
                    }
                    .settingsSearchTarget(.transcriptionSounds)

                    if SettingsStore.shared.transcriptionStartSound != .none {
                        Divider().opacity(0.2)
                        HStack {
                            Text("Громкость")
                                .font(self.theme.typography.bodyStrong)
                                .foregroundStyle(self.settingsTitleText)
                            Spacer()
                            MVVolumeSlider(
                                value: Binding(
                                    get: { Double(SettingsStore.shared.transcriptionSoundVolume) },
                                    set: { SettingsStore.shared.transcriptionSoundVolume = Float($0) }
                                )
                            ) { editing in
                                if !editing {
                                    TranscriptionSoundPlayer.shared.playPreviewAtVolume(
                                        SettingsStore.shared.transcriptionSoundVolume
                                    )
                                }
                            }
                            .frame(width: 210)
                        }
                    }
                    Divider().opacity(0.2)
                    self.optionToggleRow(
                        title: String(localized: "Приглушать звук"),
                        description: String(localized: "Тише на время записи, потом вернётся"),
                        isOn: Binding(
                            get: { SettingsStore.shared.duckOutputDuringRecording },
                            set: { SettingsStore.shared.duckOutputDuringRecording = $0 }
                        )
                    )
                    .settingsSearchTarget(.pauseMedia)
                    Divider().opacity(0.2)

                    HStack {
                        Text("Выход")
                            .font(self.theme.typography.bodyStrong)
                            .foregroundStyle(self.settingsTitleText)
                        Spacer()
                        MVDropdownPicker(
                            String(localized: "Выход"),
                            selectedTitle: self.outputDevices.first(where: { $0.uid == self.selectedOutputUID }).map { $0.name == self.cachedDefaultOutputName ? String(localized: "\($0.name) (по умолчанию)") : $0.name } ?? String(localized: "Загрузка…"),
                            selection: self.$selectedOutputUID
                        ) {
                            // Handle empty state gracefully
                            if self.outputDevices.isEmpty {
                                Text("Загрузка…").tag("")
                            } else {
                                ForEach(self.outputDevices, id: \.uid) { dev in
                                    // Add "(по умолчанию)" tag using cached name to avoid CoreAudio calls during layout
                                    let isSystemDefault = !self.cachedDefaultOutputName.isEmpty && dev.name == self.cachedDefaultOutputName
                                    Text(isSystemDefault ? String(localized: "\(dev.name) (по умолчанию)") : dev.name).tag(dev.uid)
                                }
                            }
                        }
                        .mvDropdownStyle()
                        .fixedSize()
                        .disabled(self.asr.isRunning) // Disable device changes during recording
                        .onChange(of: self.selectedOutputUID) { oldUID, newUID in
                            guard !newUID.isEmpty else { return }

                            // Prevent device changes during active recording
                            if self.asr.isRunning {
                                DebugLogger.shared.warning("Cannot change output device during recording", source: "SettingsView")
                                // Revert to previous value
                                self.selectedOutputUID = oldUID
                                return
                            }

                            SettingsStore.shared.preferredOutputDeviceUID = newUID
                            _ = AudioDevice.setDefaultOutputDevice(uid: newUID)
                        }
                        // Sync selection when devices load or change
                        .onChange(of: self.outputDevices) { _, newDevices in
                            // Update cached default device name when device list changes
                            self.cachedDefaultOutputName = AudioDevice.getDefaultOutputDevice()?.name ?? ""

                            if !newDevices.isEmpty {
                                let currentValid = newDevices.contains { $0.uid == self.selectedOutputUID }
                                if !currentValid {
                                    if let prefUID = SettingsStore.shared.preferredOutputDeviceUID,
                                       newDevices.contains(where: { $0.uid == prefUID })
                                    {
                                        self.selectedOutputUID = prefUID
                                    } else if let defaultUID = AudioDevice.getDefaultOutputDevice()?.uid,
                                              newDevices.contains(where: { $0.uid == defaultUID })
                                    {
                                        self.selectedOutputUID = defaultUID
                                    } else {
                                        self.selectedOutputUID = newDevices.first?.uid ?? ""
                                    }
                                }
                            }
                        }
                    }
                    .settingsSearchTarget(.outputDevice)
                }
            }
            .padding(16)
        }
    }

    var returnToStartingFieldToggle: some View {
        self.settingsToggleRow(
            title: String(localized: "Вставлять в исходное поле"),
            description: String(localized: "Текст вставляется в поле, где началась запись, даже если вы перешли в другое приложение."),
            footnote: String(localized: "По умолчанию выключено: текст вставляется туда, где сейчас курсор. Только для диктовки."),
            isOn: Binding(
                get: { SettingsStore.shared.returnDictationToStartingField },
                set: { SettingsStore.shared.returnDictationToStartingField = $0 }
            )
        )
        .settingsSearchTarget(.returnToStartingField)
    }
}

/// Routes the shared color panel's live changes into the custom accent setting.
@MainActor
private final class AccentColorPanelTarget: NSObject {
    static let shared = AccentColorPanelTarget()

    func open(with color: Color) {
        let panel = NSColorPanel.shared
        panel.mode = .wheel
        panel.showsAlpha = false
        panel.setTarget(nil) // avoid writing the seed color back as a custom choice
        panel.color = NSColor(color)
        panel.setTarget(self)
        panel.setAction(#selector(self.colorChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorChanged(_ panel: NSColorPanel) {
        SettingsStore.shared.customAccentColorHex = Color(nsColor: panel.color).hexString
    }
}

/// Observes only the recovery status, without making the entire Settings page observe history edits.
private struct LegacyHistoryRecoveryControls: View {
    @ObservedObject private var history = TranscriptionHistoryStore.shared
    @Environment(\.theme) private var theme
    @State private var isRecovering = false

    var body: some View {
        if self.history.audioPruningDeferred {
            VStack(alignment: .leading, spacing: 8) {
                Label("Очистка аудио приостановлена", systemImage: "exclamationmark.triangle")
                    .font(self.theme.typography.bodyStrong)
                Text("Старую историю нужно восстановить. Записи пока хранятся, даже сверх лимита.")
                    .font(self.theme.typography.bodySmall)
                Button(self.isRecovering ? String(localized: "Сохранение копии…") : String(localized: "Варианты восстановления…"), action: self.reviewRecovery)
                    .mvOutlinedButton()
                    .disabled(self.isRecovering)
            }
            .foregroundStyle(self.theme.palette.primaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("history-audio-recovery")
        }
    }

    private func reviewRecovery() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Возобновить очистку аудио?")
        alert.informativeText = String(localized: """
        Сначала перезапустите mVoice, чтобы импортировать читаемую старую историю. Если предупреждение останется, сохраните нечитаемую историю и всё аудио в папку восстановления и возобновите очистку.

        Тексты останутся. Очистка может удалить старое аудио из приложения, но в копии сохранятся все записи, и она не входит в лимит.
        """)
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "Отменить"))
        alert.addButton(withTitle: String(localized: "Сохранить копию и продолжить"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        self.isRecovering = true
        Task { @MainActor in
            defer { self.isRecovering = false }
            do {
                let directory = try await self.history.archiveLegacyHistoryAndResumeAudioCleanup()
                NSWorkspace.shared.open(directory)
            } catch {
                let failure = NSAlert()
                failure.messageText = String(localized: "Очистка аудио всё ещё на паузе")
                failure.informativeText = error.localizedDescription
                failure.runModal()
            }
        }
    }
}

/// «Стекло»: how much of the desktop shows through the main window, plus its strength.
/// The slider row always keeps its place (dimmed for «Обычное»), so nothing jumps.
private struct WindowGlassPicker: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Стекло")
                    .font(.system(size: 13, weight: .semibold))
                Text("Сколько рабочего стола видно сквозь окно mVoice.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 18) {
                ForEach(SettingsStore.WindowGlass.allCases) { glass in
                    MVPreviewTile(title: glass.displayName, selected: self.settings.windowGlass == glass) {
                        withAnimation(.easeOut(duration: 0.25)) { self.settings.windowGlass = glass }
                    } thumb: {
                        Self.thumb(glass, dark: self.colorScheme == .dark)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Text("Прозрачность")
                    .font(.system(size: 13))
                Spacer(minLength: 12)
                Image(systemName: "circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Slider(value: Binding(
                    get: { self.settings.windowGlassTransparency },
                    set: { self.settings.windowGlassTransparency = $0 }
                ), in: 0 ... 1)
                    .frame(width: 200)
                    .focusEffectDisabled()
                Image(systemName: "circle.dotted")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .disabled(self.settings.windowGlass == .solid)
            .opacity(self.settings.windowGlass == .solid ? 0.4 : 1)
        }
    }

    /// A gradient wallpaper; the mVoice window covers its right part. «Обычное» hides the gradient,
    /// «Прозрачное» shows it softened, «Тонированное» softened and violet. Drawn for the current theme (design/ui/glass-icons.html, вариант А).
    private static func thumb(_ glass: SettingsStore.WindowGlass, dark: Bool) -> some View {
        let size = MVPreviewTile<EmptyView>.size
        let win = CGRect(x: 34, y: 8, width: size.width - 34 + 10, height: size.height - 8 + 10)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return ZStack(alignment: .topLeading) {
            Self.wallpaper(dark: dark)
            ZStack(alignment: .topLeading) {
                if glass != .solid {
                    Self.wallpaper(dark: dark)
                        .blur(radius: 5, opaque: true)
                        .saturation(1.3)
                        .offset(x: -win.minX, y: -win.minY)
                }
                shape.fill(Self.glassFill(glass, dark: dark))
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().fill(Self.line(glass, dark: dark)).frame(width: 40, height: 5)
                    Capsule().fill(Self.line(glass, dark: dark)).frame(width: 56, height: 5)
                    Capsule().fill(glass == .tinted ? Color.white : Color(nsColor: .mvViolet)).frame(width: 28, height: 5)
                }
                .padding(.leading, 10)
                .padding(.top, 13)
            }
            .frame(width: win.width, height: win.height, alignment: .topLeading)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Self.edge(glass, dark: dark), lineWidth: 0.5))
            .shadow(color: .black.opacity(dark ? 0.4 : 0.12), radius: 2, x: -1, y: 0)
            .offset(x: win.minX, y: win.minY)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    private static func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
        Color(red: r / 255, green: g / 255, blue: b / 255).opacity(a)
    }

    /// Just a vivid gradient: outside the window it is bright, through the glass it is softened.
    private static func wallpaper(dark: Bool) -> some View {
        LinearGradient(colors: dark
                           ? [rgb(0xc2, 0x4e, 0x8a), rgb(0x5a, 0x3d, 0xb0), rgb(0x1a, 0x5a, 0x9a)]
                           : [rgb(0xff, 0x8c, 0x66), rgb(0x9a, 0x7a, 0xff), rgb(0x3c, 0xb8, 0xff)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .frame(width: MVPreviewTile<EmptyView>.size.width, height: MVPreviewTile<EmptyView>.size.height)
    }

    private static func glassFill(_ glass: SettingsStore.WindowGlass, dark: Bool) -> Color {
        switch glass {
        case .solid: return dark ? rgb(0x26, 0x26, 0x2c) : rgb(0xfa, 0xfa, 0xfd)
        case .clear: return dark ? rgb(30, 30, 36, 0.35) : Color.white.opacity(0.38)
        case .tinted: return dark ? rgb(80, 50, 190, 0.5) : rgb(123, 92, 255, 0.42)
        }
    }

    private static func edge(_ glass: SettingsStore.WindowGlass, dark: Bool) -> Color {
        switch glass {
        case .solid: return .clear
        case .clear: return Color.white.opacity(dark ? 0.22 : 0.8)
        case .tinted: return Color.white.opacity(dark ? 0.22 : 0.55)
        }
    }

    private static func line(_ glass: SettingsStore.WindowGlass, dark: Bool) -> Color {
        if glass == .tinted { return Color.white.opacity(0.6) }
        return dark ? Color.white.opacity(0.3) : Color.black.opacity(0.18)
    }
}

/// «Как в системе / Светлая / Тёмная» as three window thumbnails, like System Settings → Appearance.
/// Theme thumbnails in the macOS 26 style (design/ui/settings-glass.html): a wallpaper gradient,
/// a translucent sidebar, a content pane with three lines. «Как в системе» is cut diagonally.
private struct ThemePreferencePicker: View {
    @ObservedObject private var settings = SettingsStore.shared

    private static let size = MVPreviewTile<EmptyView>.size

    var body: some View {
        HStack(spacing: 18) {
            ForEach(SettingsStore.ThemePreference.allCases) { pref in
                MVPreviewTile(title: pref.displayName, selected: self.settings.themePreference == pref) {
                    self.settings.themePreference = pref
                } thumb: {
                    Self.thumb(pref)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private static func thumb(_ pref: SettingsStore.ThemePreference) -> some View {
        switch pref {
        case .light: self.window(dark: false)
        case .dark: self.window(dark: true)
        case .system:
            ZStack {
                self.window(dark: false)
                self.window(dark: true).clipShape(ThemeThumbDiagonal())
            }
        }
    }

    private static func window(dark: Bool) -> some View {
        let line = dark ? Color.white.opacity(0.3) : Color.black.opacity(0.18)
        return ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: dark
                    ? [Color(red: 0x5a / 255, green: 0x3d / 255, blue: 0x8a / 255), Color(red: 0x1a / 255, green: 0x3a / 255, blue: 0x6a / 255)]
                    : [Color(red: 0xff / 255, green: 0xb0 / 255, blue: 0x8a / 255), Color(red: 0xa9 / 255, green: 0x9b / 255, blue: 0xff / 255)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            // Sidebar
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(dark ? Color(red: 80 / 255, green: 80 / 255, blue: 95 / 255).opacity(0.55) : Color.white.opacity(0.6))
                .frame(width: 30, height: self.size.height - 12)
                .offset(x: 6, y: 6)
            // Content pane
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(dark ? Color(red: 30 / 255, green: 30 / 255, blue: 36 / 255).opacity(0.92) : Color(red: 250 / 255, green: 250 / 255, blue: 253 / 255).opacity(0.92))
                .frame(width: self.size.width - 46, height: self.size.height - 12)
                .offset(x: 40, y: 6)
            Capsule().fill(line).frame(width: 40, height: 5).offset(x: 44, y: 20)
            Capsule().fill(line).frame(width: 56, height: 5).offset(x: 44, y: 31)
            Capsule().fill(Color(nsColor: .mvViolet)).frame(width: 28, height: 5).offset(x: 44, y: 42)
        }
        .frame(width: self.size.width, height: self.size.height, alignment: .topLeading)
    }
}

/// Lower-right triangle: the dark half of «Как в системе».
private struct ThemeThumbDiagonal: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// One picture-choice tile for every «pick a look» row (тема, стекло), as in
/// design/ui/settings-glass.html: 118×76 thumbnail, 14 pt corners, caption below.
/// Hover: a slightly deeper shadow. Press: spring scale to 0.95. Selected: a 3 pt violet ring
/// just outside the thumbnail with a violet shadow and a semibold caption. No focus ring.
struct MVPreviewTile<Thumb: View>: View {
    static var size: CGSize { CGSize(width: 118, height: 76) }
    static var cornerRadius: CGFloat { 14 }

    let title: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let thumb: () -> Thumb

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: self.action) {
            VStack(spacing: 8) {
                self.thumb()
                    .frame(width: Self.size.width, height: Self.size.height)
                    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                            .strokeBorder(Color.black.opacity(self.selected ? 0 : 0.12), lineWidth: 0.5)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Self.cornerRadius + 3, style: .continuous)
                            .strokeBorder(Color(nsColor: .mvViolet), lineWidth: 3)
                            .padding(-3)
                            .opacity(self.selected ? 1 : 0)
                    )
                    .shadow(color: self.shadowColor, radius: self.isHovered || self.selected ? 7 : 5, y: 3)
                Text(self.title)
                    .font(.system(size: 12.5, weight: self.selected ? .semibold : .regular))
                    .foregroundStyle(self.selected || self.isHovered ? .primary : .secondary)
            }
            .padding(.top, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(MVPreviewTilePressStyle(reduceMotion: self.reduceMotion))
        .focusEffectDisabled()
        .onHover { self.isHovered = $0 }
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.2), value: self.isHovered)
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.25), value: self.selected)
        .accessibilityAddTraits(self.selected ? .isSelected : [])
    }

    private var shadowColor: Color {
        if self.selected { return Color(nsColor: .mvViolet).opacity(0.3) }
        return Color.black.opacity(self.isHovered ? 0.2 : 0.12)
    }
}

private struct MVPreviewTilePressStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !self.reduceMotion ? 0.95 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Shortcut chip

enum ShortcutChipMetrics {
    static let height: CGFloat = 32
    static let trashSlot: CGFloat = 36
    static var recordingTitle: String { String(localized: "Нажмите сочетание") }
}

/// The shortcut as separate keycaps (⌃ ⌥ D), like keys on a keyboard. Recording swaps them for
/// one violet pill; both share the frame, so the row and the card never change size.
struct ShortcutChip: View {
    let text: String
    let isRecording: Bool
    let isEmpty: Bool
    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mvTintedGlass) private var tinted
    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .trailing) {
            Group {
                if self.isEmpty {
                    Text(self.text)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: ShortcutChipMetrics.height)
                        .background(Capsule().fill(Color.primary.opacity(self.isHovered ? 0.11 : 0.07)))
                } else {
                    HStack(spacing: 5) {
                        ForEach(Array(MVKeycap.keys(self.text).enumerated()), id: \.offset) { _, key in
                            MVKeycap(key: key, hovered: self.isHovered)
                        }
                    }
                }
            }
            .opacity(self.isRecording ? 0 : 1)

            Text(ShortcutChipMetrics.recordingTitle)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: ShortcutChipMetrics.height)
                .background(Capsule().fill(self.accent))
                .shadow(color: self.accent.opacity(0.35), radius: 6)
                .opacity(self.isRecording ? 1 : 0)
                .fixedSize()
        }
        .font(.mvSystem(size: 13, weight: .regular))
        .lineLimit(1)
        .contentShape(Rectangle())
        .onHover { self.isHovered = $0 }
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.16), value: self.isRecording)
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: self.isHovered)
    }

}

// MARK: - Обновления (Sparkle)

private extension SettingsView {
    var updatesCard: some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Обновления", systemImage: "arrow.triangle.2.circlepath")
                    .font(.mvSystem(.headline))
                    .foregroundStyle(.primary)

                VStack(spacing: 16) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Версия \(self.currentAppVersion)")
                                .font(self.theme.typography.bodyStrong)
                                .foregroundStyle(self.settingsTitleText)
                                .textSelection(.enabled)
                            Text(self.lastUpdateCheckText)
                                .font(self.theme.typography.bodySmall)
                                .foregroundStyle(self.settingsSecondaryText)
                        }
                        Spacer()
                        if let pending = self.updater.pendingActionTitle {
                            Button(pending) {
                                self.updater.performPendingAction()
                            }
                            .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                            .focusEffectDisabled()
                        } else {
                            Button("Проверить обновления…") {
                                self.updater.checkForUpdates()
                            }
                            .mvOutlinedButton()
                            .focusEffectDisabled()
                            .disabled(!self.updater.canCheckForUpdates)
                        }
                    }
                    Divider().opacity(0.2)
                    self.settingsToggleRow(
                        title: String(localized: "Устанавливать автоматически"),
                        description: String(localized: "Новая версия скачивается в фоне и ставится при выходе из mVoice или выключении Mac. Диктовку не прерывает"),
                        isOn: Binding(
                            get: { self.updater.automaticallyInstallsUpdates },
                            set: { value in
                                self.updater.automaticallyInstallsUpdates = value
                                if value { self.updater.automaticallyChecksForUpdates = true }
                            }
                        )
                    )
                    Divider().opacity(0.2)
                    self.settingsToggleRow(
                        title: String(localized: "Проверять автоматически"),
                        description: String(localized: "Раз в день. Если автоустановка выключена, mVoice спросит, ставить ли новую версию"),
                        isOn: Binding(
                            get: { self.updater.automaticallyChecksForUpdates },
                            set: { value in
                                self.updater.automaticallyChecksForUpdates = value
                                if !value { self.updater.automaticallyInstallsUpdates = false }
                            }
                        )
                    )
                }
            }
            .padding(16)
        }
        .settingsSearchTarget(.updates)
    }

    var lastUpdateCheckText: String {
        if let info = self.updater.pendingUpdate {
            return self.updater.pendingIsDownloaded
                ? String(localized: "Версия \(info.version) скачана и установится при перезапуске")
                : String(localized: "Доступна версия \(info.version)")
        }
        guard let date = self.updater.lastUpdateCheckDate else { return String(localized: "Ещё не проверяли") }
        return String(localized: "Проверено \(date.formatted(.dateTime.day().month(.wide).hour().minute().locale(AppLanguage.current.locale)))")
    }
}

/// «Модель» at the top of Основные: the chosen model and «Выбрать модель», which opens the list
/// right in the card. Its own view so the open state lives inside the page's scroll view:
/// a state change from outside reaches that hosting view without the animation.
private struct SettingsModelCard: View {
    let secondaryText: Color

    @EnvironmentObject private var appServices: AppServices
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.theme) private var theme
    @State private var isOpen = false

    var body: some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Модель", systemImage: "waveform")
                            .font(.mvSystem(.headline))
                            .foregroundStyle(.primary)
                        Text(self.caption)
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.secondaryText)
                            .lineLimit(1)
                            // Смена модели: буквы перетекают, старая и новая подписи не накладываются.
                            .contentTransition(.interpolate)
                    }
                    Spacer(minLength: 12)
                    MVModelPickerToggle(isOpen: self.$isOpen, title: String(localized: "Выбрать модель"))
                }
                .padding(16)
                if self.isOpen {
                    MVModelPickerPanel(appServices: self.appServices, theme: self.theme)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 4)
                        .transition(.modifier(active: MVRevealDown(collapsed: true), identity: MVRevealDown(collapsed: false)))
                }
            }
        }
    }

    /// Same caption as the model row on Главная.
    private var caption: String {
        let asr = self.appServices.asr
        if asr.downloadingModelId != nil {
            let percent = Int(((asr.downloadProgress ?? 0) * 100).rounded())
            return String(localized: "Скачивается · \(percent) %")
        }
        return self.settings.selectedSpeechModel.mvCaption
    }
}
