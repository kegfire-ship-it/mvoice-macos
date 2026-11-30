//
//  SettingsSearch.swift
//  mVoice
//
//  Search metadata and fuzzy matching for the Settings sidebar.
//

import AppKit
import AVFoundation
import Foundation
import SwiftUI

enum SettingsSearchTarget: Hashable {
    case general
    case language
    case launchAtStartup
    case showWindowAtLogin
    case dockVisibility
    case accentColor
    case transcriptionSounds
    case updates

    case dictation
    case shortcuts
    case microphonePermission
    case globalHotkey
    case primaryDictationShortcuts
    case cancelRecordingShortcut
    case pasteLastTranscriptionShortcut
    case activationMode
    case copyToClipboard
    case textInsertionMode
    case undeliveredTextCard
    case spokenSend
    case transcriptionHistory
    case audioHistory
    case usageStreak
    case skipSilentRecordings
    case pauseMedia
    case dictionarySuggestions
    case accessibilityPermission
    case textFormatting
    case spokenFormatting
    case fillerWords

    case notifications
    case pasteCheck

    case audio
    case inputDevicePriority
    case outputDevice


    case dataAndDiagnostics
    case backupAndRestore
    case audioStorage
    case debugLogs
    case experimental
    case returnToStartingField
    case fasterLongDictation
    case dictionaryMatcherExperiments
    case historyPerformance
    case permissions
    case screenshot

    var section: SettingsSection {
        switch self {
        case .general,
             .language,
             .launchAtStartup,
             .showWindowAtLogin,
             .dockVisibility,
             .accentColor,
             .permissions,
             .updates:
            return .general

        case .screenshot:
            return .snapshots

        case .dictation,
             .transcriptionSounds,
             .pauseMedia,
             .audio,
             .inputDevicePriority,
             .outputDevice,
             .microphonePermission,
             .copyToClipboard,
             .textInsertionMode,
             .undeliveredTextCard,
             .spokenSend,
             .transcriptionHistory,
             .audioHistory,
             .audioStorage,
             .usageStreak,
             .skipSilentRecordings,
             .dictionarySuggestions,
             .accessibilityPermission:
            return .dictation

        case .textFormatting, .spokenFormatting, .fillerWords:
            return .general // mVoice: раздел убран

        case .shortcuts, .globalHotkey, .primaryDictationShortcuts, .activationMode,
             .cancelRecordingShortcut,
             .pasteLastTranscriptionShortcut:
            return .shortcuts

        case .notifications, .pasteCheck:
            return .general // mVoice: раздел убран

        case .dataAndDiagnostics, .backupAndRestore, .debugLogs:
            return .general // mVoice: раздел убран

        case .experimental, .returnToStartingField, .fasterLongDictation, .dictionaryMatcherExperiments, .historyPerformance:
            return .general // mVoice: раздел убран
        }
    }
}

extension SettingsSection {
    var searchTarget: SettingsSearchTarget {
        switch self {
        case .general: return .general
        case .dictation: return .dictation
        case .shortcuts: return .shortcuts
        case .snapshots: return .screenshot
        }
    }
}

struct SettingsSearchResult: Identifiable, Equatable {
    let target: SettingsSearchTarget
    let score: Int

    var id: SettingsSearchTarget {
        self.target
    }

    var section: SettingsSection {
        self.target.section
    }
}

struct SettingsSearchAvailability {
    let microphoneAuthorized: Bool
    let accessibilityEnabled: Bool
    let savesTranscriptionHistory: Bool
    let savesAudioWithTranscriptionHistory: Bool

    static var current: Self {
        let settings = SettingsStore.shared
        return Self(
            microphoneAuthorized: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            accessibilityEnabled: AXIsProcessTrusted(),
            savesTranscriptionHistory: settings.saveTranscriptionHistory,
            savesAudioWithTranscriptionHistory: settings.saveAudioWithTranscriptionHistory
        )
    }

    func includes(_ target: SettingsSearchTarget) -> Bool {
        switch target {
        case .microphonePermission:
            return !self.microphoneAuthorized
        case .accessibilityPermission:
            return !self.accessibilityEnabled
        case .primaryDictationShortcuts,
             .cancelRecordingShortcut,
             .pasteLastTranscriptionShortcut,
             .activationMode,
             .copyToClipboard,
             .textInsertionMode,
             .undeliveredTextCard,
             .spokenSend,
             .transcriptionHistory,
             .audioHistory,
             .usageStreak,
             .skipSilentRecordings,
             .dictionarySuggestions:
            return self.accessibilityEnabled
        case .audioStorage:
            return self.accessibilityEnabled &&
                self.savesTranscriptionHistory &&
                self.savesAudioWithTranscriptionHistory
        default:
            return true
        }
    }
}

enum SettingsSearchIndex {
    private static let queryStopWords: Set<String> = ["and", "for", "from", "in", "of", "or", "the", "to", "with"]

    private struct Entry {
        let target: SettingsSearchTarget
        let title: String
        let terms: [String]
    }

    private struct WeightedField {
        let text: String
        let weight: Int
    }

    private static let entries: [Entry] = [
        .init(
            target: .language,
            title: String(localized: "Язык"),
            terms: ["язык интерфейс русский английский системный перезапуск", "language interface Russian English system restart"]
        ),
        .init(target: .general, title: String(localized: "Основные"), terms: ["основные приложение настройки", "general app settings preferences"]),
        .init(
            target: .launchAtStartup,
            title: String(localized: "Открывать при входе"),
            terms: ["автозапуск запуск вход в систему при старте", "Automatically start mVoice when you log in", "login startup boot open"]
        ),
        .init(
            target: .showWindowAtLogin,
            title: String(localized: "Показывать окно при входе"),
            terms: ["окно при входе тихо строка меню", "starts silently in the menu bar", "login window visibility"]
        ),
        .init(
            target: .dockVisibility,
            title: String(localized: "Показывать в Dock"),
            terms: ["док значок показывать скрыть строка меню переключатель приложений", "menu bar only", "dock icon command tab cmd tab app switcher"]
        ),
        .init(
            target: .accentColor,
            title: String(localized: "Оформление"),
            terms: ["тема оформление светлая тёмная темная системная тонированное стекло прозрачность цвет окна вид", "appearance theme dark light mode glass tint window"]
        ),
        .init(
            target: .returnToStartingField,
            title: String(localized: "Вставлять в исходное поле"),
            terms: ["исходное поле вставка другое приложение курсор вернуть", "return starting field paste original app"]
        ),
        .init(
            target: .updates,
            title: String(localized: "Обновления"),
            terms: ["обновления обновить версия новая проверить автоматически", "updates check for updates version sparkle"]
        ),
        .init(
            target: .transcriptionSounds,
            title: String(localized: "Звук записи"),
            terms: ["звук громкость сигнал старт стоп", "recording sound cue volume start end audio"]
        ),

        .init(target: .dictation, title: String(localized: "Диктовка"), terms: ["диктовка набор распознавание клавиатура", "dictation speech recognition typing transcription keyboard preferences"]),
        .init(
            target: .microphonePermission,
            title: String(localized: "Доступ к микрофону"),
            terms: ["микрофон доступ разрешение конфиденциальность", "microphone mic access permission authorization privacy grant denied system settings"]
        ),
        .init(target: .shortcuts, title: String(localized: "Сочетания клавиш"), terms: ["сочетания клавиши горячие клавиши умная правка ИИ", "keyboard shortcuts hotkeys"]),
        .init(target: .globalHotkey, title: String(localized: "Сочетания клавиш"), terms: ["горячая клавиша сочетание универсальный доступ", "keyboard shortcut activation accessibility"]),
        .init(
            target: .primaryDictationShortcuts,
            title: String(localized: "Сочетания для диктовки"),
            terms: ["сочетание клавиш кнопка мыши запись", "dictation key keyboard shortcut mouse button record hotkey"]
        ),
        .init(
            target: .cancelRecordingShortcut,
            title: String(localized: "Отменить запись"),
            terms: ["отмена остановить закрыть сочетание", "cancel recording dismiss overlay stop hotkey shortcut"]
        ),
        .init(target: .activationMode, title: String(localized: "Режим запуска"), terms: ["удерживать нажатие переключение двойное", "activation mode press hold double tap toggle hotkey behavior"]),
        .init(
            target: .copyToClipboard,
            title: String(localized: "Копировать в буфер обмена"),
            terms: ["буфер обмена копировать текст", "automatically copy transcribed text pasteboard backup"]
        ),
        .init(
            target: .textInsertionMode,
            title: String(localized: "Способ вставки"),
            terms: ["вставка текста буфер обмена ввод", "type text copy paste clipboard reliable insertion delivery"]
        ),
        .init(
            target: .undeliveredTextCard,
            title: "Показывать текст без поля ввода",
            terms: ["окно текст курсор поле некуда вставить скопировать", "nowhere to paste no text field text window copy card"]
        ),
        .init(
            target: .transcriptionHistory,
            title: String(localized: "Сохранять историю"),
            terms: ["история статистика приватность тексты", "save history stats tracking privacy remember transcript"]
        ),
        .init(
            target: .skipSilentRecordings,
            title: String(localized: "Пропускать тишину"),
            terms: ["тишина тихие записи пропуск", "skip silent recordings silence quiet speech avoid transcription"]
        ),
        .init(
            target: .pauseMedia,
            title: String(localized: "Приглушать звук"),
            terms: ["приглушить громкость музыка видео тише запись", "duck volume lower music audio video playback recording"]
        ),
        .init(
            target: .dictionarySuggestions,
            title: String(localized: "Предлагать слова в словарь"),
            terms: ["исправления словарь обучение задержка вопрос", "automatic corrections suggest words learn words custom dictionary frequency ignore prompt delay timing seconds"]
        ),
        .init(
            target: .accessibilityPermission,
            title: String(localized: "Универсальный доступ"),
            terms: ["универсальный доступ разрешение сочетания клавиш", "accessibility permission global hotkey access macOS system settings authorize"]
        ),

        .init(
            target: .permissions,
            title: String(localized: "Разрешения"),
            terms: ["разрешения доступ права микрофон универсальный доступ запись экрана конфиденциальность", "permissions privacy microphone accessibility screen recording system settings"]
        ),

        .init(
            target: .screenshot,
            title: String(localized: "Скриншот зоны"),
            terms: ["скриншот снимок экрана зона затвор лоток буфер", "screenshot region capture shutter tray clipboard"]
        ),

        .init(target: .audio, title: String(localized: "Микрофон и звуки"), terms: ["звук звуки аудио устройства микрофон динамики громкость", "sound devices microphone speaker"]),
        .init(
            target: .inputDevicePriority,
            title: String(localized: "Порядок микрофонов"),
            terms: ["микрофон порядок вход устройство", "microphone mic order drag reorder default restore removed unavailable active"]
        ),
        .init(
            target: .outputDevice,
            title: String(localized: "Выход"),
            terms: ["выход динамики наушники устройство", "output device speaker headphones audio system default refresh loading"]
        ),
    ]

    static func results(for query: String) -> [SettingsSearchResult] {
        let normalizedQuery = self.normalize(query)
        guard !normalizedQuery.isEmpty else { return [] }

        let rankedResults: [(index: Int, result: SettingsSearchResult)] = self.entries.enumerated().compactMap { index, entry in
            guard let score = self.score(entry, for: normalizedQuery) else { return nil }
            return (index, SettingsSearchResult(target: entry.target, score: score))
        }

        return rankedResults.sorted { lhs, rhs in
            if lhs.result.score == rhs.result.score {
                return lhs.index < rhs.index
            }
            return lhs.result.score > rhs.result.score
        }
        .map(\.result)
    }

    static func results(
        for query: String,
        availability: SettingsSearchAvailability
    ) -> [SettingsSearchResult] {
        self.results(for: query).filter { availability.includes($0.target) }
    }

    static func title(for target: SettingsSearchTarget) -> String {
        self.entries.first { $0.target == target }?.title ?? target.section.title
    }

    static func matchingSections(for query: String) -> [SettingsSection] {
        let matchingSections = Set(self.results(for: query).map(\.section))
        return SettingsSection.allCases.filter(matchingSections.contains)
    }

    static func preferredSection(
        current: SettingsSection?,
        results: [SettingsSearchResult]
    ) -> SettingsSection? {
        guard !results.isEmpty else { return current }
        if let current, results.contains(where: { $0.section == current }) {
            return current
        }
        return results.first?.section
    }

    private static func score(_ entry: Entry, for query: String) -> Int? {
        let fields = [
            WeightedField(text: entry.title, weight: 100),
            WeightedField(text: entry.target.section.title, weight: 45),
        ] + entry.terms.map { WeightedField(text: $0, weight: 55) }

        let allQueryTokens = self.tokens(in: query)
        let meaningfulQueryTokens = allQueryTokens.filter { !self.queryStopWords.contains($0) }
        let queryTokens = meaningfulQueryTokens.isEmpty ? allQueryTokens : meaningfulQueryTokens
        let compactQuery = self.compact(query)
        let compactCandidates = fields.flatMap { field in
            var candidates = [self.compact(self.normalize(field.text))]
            for token in self.tokens(in: field.text) {
                candidates.append(self.compact(token))
            }
            return candidates
        }
        let hasCompactFuzzyMatch = compactQuery.count >= 4 &&
            compactCandidates.contains(where: { self.isFuzzyMatch(query: compactQuery, candidate: $0) })
        var score = 0

        for queryToken in queryTokens {
            let bestTokenScore = fields.compactMap { field -> Int? in
                self.tokens(in: field.text)
                    .compactMap { self.tokenScore(query: queryToken, candidate: $0) }
                    .max()
                    .map { $0 + field.weight }
            }.max()

            if let bestTokenScore {
                score += bestTokenScore
            } else if !hasCompactFuzzyMatch {
                return nil
            }
        }

        let normalizedTitle = self.normalize(entry.title)
        let normalizedSection = self.normalize(entry.target.section.title)
        score += self.phraseBonus(query: query, candidate: normalizedTitle, exactBonus: 1000)
        score += self.phraseBonus(query: query, candidate: normalizedSection, exactBonus: 400)

        for term in entry.terms {
            score += self.phraseBonus(query: query, candidate: self.normalize(term), exactBonus: 220)
        }

        if hasCompactFuzzyMatch {
            score += 180
        }

        return score
    }

    private static func phraseBonus(query: String, candidate: String, exactBonus: Int) -> Int {
        if candidate == query {
            return exactBonus
        }
        if candidate.hasPrefix(query) {
            return exactBonus * 3 / 5
        }
        if query.count >= 3, candidate.contains(query) {
            return exactBonus * 2 / 5
        }
        return 0
    }

    private static func tokenScore(query: String, candidate: String) -> Int? {
        if candidate == query {
            return 120
        }
        if candidate.hasPrefix(query) {
            return 105
        }
        if query.count >= 3, candidate.contains(query) {
            return 90
        }
        if self.isFuzzyMatch(query: query, candidate: candidate) {
            return 70 - (self.editDistance(query, candidate) * 8)
        }
        return nil
    }

    private static func isFuzzyMatch(query: String, candidate: String) -> Bool {
        let tolerance: Int
        switch query.count {
        case 0...3:
            return false
        case 4...6:
            tolerance = 1
        default:
            tolerance = 2
        }

        guard abs(query.count - candidate.count) <= tolerance else { return false }
        return self.editDistance(query, candidate) <= tolerance
    }

    private static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var previous = Array(0...right.count)
        for (leftIndex, leftCharacter) in left.enumerated() {
            var current = [leftIndex + 1]
            current.reserveCapacity(right.count + 1)

            for (rightIndex, rightCharacter) in right.enumerated() {
                current.append(min(
                    current[rightIndex] + 1,
                    previous[rightIndex + 1] + 1,
                    previous[rightIndex] + (leftCharacter == rightCharacter ? 0 : 1)
                ))
            }
            previous = current
        }
        return previous[right.count]
    }

    private static func normalize(_ value: String) -> String {
        let folded = value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: AppLanguage.current.locale
        )
        let separated = folded.map { character in
            character.isLetter || character.isNumber ? character : " "
        }
        return String(separated)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func tokens(in value: String) -> [String] {
        self.normalize(value).split(separator: " ").map(String.init)
    }

    private static func compact(_ value: String) -> String {
        value.filter { !$0.isWhitespace }
    }
}

/// An `NSSearchField` for a sidebar. Esc clears it. Up, Down and Return are handed
/// to `onCommand` so a results list can be driven from the keyboard, and Cmd+F
/// (`Notification.Name.sidebarSearchFocusRequested`) focuses whichever instance
/// is active.
struct SidebarSearchField: View {
    @Environment(\.theme) private var theme
    @Binding var text: String
    let placeholder: String
    let isActive: Bool
    var onCommand: (Selector) -> Bool = { _ in false }
    @State private var isFocused = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SidebarSearchInput(
                text: self.$text,
                placeholder: self.placeholder,
                isActive: self.isActive,
                onCommand: self.onCommand,
                isFocused: self.$isFocused
            )
            if !self.text.isEmpty {
                Button {
                    self.text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Очистить поиск")
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, self.theme.metrics.spacing.sm)
        .frame(height: 32)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                .fill(Color.primary.opacity(0.08))
        )
    }

    static func owns(_ editor: NSTextView, in window: NSWindow) -> Bool {
        SidebarSearchInput.owns(editor, in: window)
    }

    static func resignFocusIfNeeded(from searchField: NSSearchField, isActive: Bool) {
        SidebarSearchInput.resignFocusIfNeeded(from: searchField, isActive: isActive)
    }
}

private final class SidebarSearchNativeField: NSSearchField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { self.onFocus?() }
        return accepted
    }
}

private struct SidebarSearchInput: NSViewRepresentable {
    private static let identifier = NSUserInterfaceItemIdentifier("mVoice.SidebarSearchField")

    @Binding var text: String
    let placeholder: String
    let isActive: Bool
    var onCommand: (Selector) -> Bool = { _ in false }

    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let searchField = SidebarSearchNativeField()
        searchField.onFocus = { [weak coordinator = context.coordinator] in
            coordinator?.parent.isFocused = true
        }
        searchField.delegate = context.coordinator
        searchField.placeholderString = self.placeholder
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.controlSize = .large
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        (searchField.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        (searchField.cell as? NSSearchFieldCell)?.cancelButtonCell = nil
        searchField.font = .systemFont(ofSize: 14)
        searchField.identifier = Self.identifier
        searchField.setAccessibilityLabel(self.placeholder)
        context.coordinator.observeFocusRequests(for: searchField)
        return searchField
    }

    func updateNSView(_ searchField: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if searchField.stringValue != self.text {
            searchField.stringValue = self.text
        }
        Self.resignFocusIfNeeded(from: searchField, isActive: self.isActive)
    }

    static func resignFocusIfNeeded(from searchField: NSSearchField, isActive: Bool) {
        guard !isActive,
              searchField.currentEditor() != nil,
              let window = searchField.window
        else { return }

        window.makeFirstResponder(nil)
    }

    static func owns(_ editor: NSTextView, in window: NSWindow) -> Bool {
        guard editor.isFieldEditor, let contentView = window.contentView else { return false }
        var views = [contentView]
        while let view = views.popLast() {
            if let searchField = view as? NSSearchField,
               searchField.identifier == Self.identifier,
               searchField.currentEditor() === editor
            {
                return true
            }
            views.append(contentsOf: view.subviews)
        }
        return false
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SidebarSearchInput
        private var focusObserver: NSObjectProtocol?

        init(_ parent: SidebarSearchInput) {
            self.parent = parent
        }

        deinit {
            self.focusObserver.map(NotificationCenter.default.removeObserver)
        }

        func observeFocusRequests(for searchField: NSSearchField) {
            self.focusObserver = NotificationCenter.default.addObserver(
                forName: .sidebarSearchFocusRequested, object: nil, queue: .main
            ) { [weak self, weak searchField] _ in
                guard let self, self.parent.isActive, let searchField else { return }
                searchField.window?.makeFirstResponder(searchField)
            }
        }

        func controlTextDidBeginEditing(_: Notification) {
            self.parent.isFocused = true
        }

        func controlTextDidEndEditing(_: Notification) {
            self.parent.isFocused = false
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let searchField = notification.object as? NSSearchField else { return }
            self.parent.text = searchField.stringValue
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
                return self.parent.onCommand(commandSelector)
            }
            textView.string = ""
            control.stringValue = ""
            self.parent.text = ""
            return true
        }
    }
}

extension Notification.Name {
    static let sidebarSearchFocusRequested = Notification.Name("mVoice.sidebarSearchFocusRequested")
}
