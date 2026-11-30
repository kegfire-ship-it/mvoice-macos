// Existing UI composition; splitting it is outside this integration fix.
// swiftlint:disable file_length
//
//  CustomDictionaryView.swift
//  mVoice
//
//  Custom dictionary for correcting commonly misheard words.
//  Created: 2025-12-21
//

import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

// This legacy screen still owns several dictionary editors; split them into standalone views incrementally.
// swiftlint:disable:next type_body_length
struct CustomDictionaryView: View {
    var formattingOnly = false
    @State private var wordSearch = ""
    @State private var wordFilter: DictionaryWordFilter = .all
    @State private var voiceEntryIDs = Set<UUID>()
    /// What the inline editor is open for; nil while only the cards show.
    @State private var editorTarget: DictionaryEditorTarget?
    @State private var editorScrollRequest = 0
    /// Grid state changes only when a column appears or goes, or once the width has settled,
    /// never on every frame of the sidebar animation.
    @State private var gridColumns = 1
    /// Card width, held fixed while the page is resizing (sidebar animation, window drag).
    @State private var gridCardWidth: CGFloat = 0
    @State private var gridSettler = DictionaryGridSettler()
    @State private var pageHeight: CGFloat = 0
    @State private var isCardsScrolled = false
    @State private var newVariantDraft = ""
    @State private var variantError: String?
    @State private var composerError: String?
    @FocusState private var composerWordFocused: Bool
    @State private var drawerDeletion: SettingsStore.CustomDictionaryEntry?
    /// A variant the voice just learned; its chip glows violet for a moment.
    @State private var freshVariant: String?
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var appServices: AppServices
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var modelInstallations = SpeechModelInstallationSnapshot.shared
    @State private var pronunciationRevisionNotice: String?
    @State private var pronunciationRevisionNoticeRefresh: UInt64 = 0

    /// A row picked in the sidebar search. Opening it is the reveal; the binding is
    /// cleared so the same row can be picked again later.
    @Binding var revealTarget: AppSearchHit.Target?

    @State private var entries: [SettingsStore.CustomDictionaryEntry] = SettingsStore.shared.customDictionaryEntries
    @State private var boostTerms: [ParakeetVocabularyStore.VocabularyConfig.Term] = []
    @State private var editingEntry: SettingsStore.CustomDictionaryEntry?

    @State private var boostStatusMessage = String(localized: "Добавьте свои слова, чтобы Parakeet лучше их распознавал.", locale: AppLanguage.current.locale)
    @State private var boostHasError = false
    @State private var vocabBoostingEnabled: Bool = SettingsStore.shared.vocabularyBoostingEnabled
    @State private var isCustomWordsPresented = false
    @State private var isBoostWordEditorPresented = false
    @State private var editingBoostTermIndex: Int?
    @State private var boostTermText = ""
    @State private var boostTermStrength: BoostStrengthPreset = .balanced

    @State private var wizardStep: DictionaryWordWizardStep = .spelling
    @State private var trainingReplacement = ""
    @State private var trainingSaveID: UUID?
    @State private var trainingVariants: [String] = []
    @State private var manualTrainingSpellings = Set<String>()
    @AppStorage("DictionarySharedFeatureMatcherEnabled") private var pronunciationEnabled = DictionaryMatcherExperiment.defaultEnabled
    @State private var pronunciationMatchingEnabled = SettingsStore.shared.pronunciationMatchingEnabled
    @State private var trainingPronunciationEnrollments: [PronunciationEnrollmentCapture] = []
    @State private var trainingSampleCount = 0
    @State private var lastTrainingOutput = ""
    @State private var trainingAttempts: [String] = []
    /// Voice capture of each attempt, index-aligned with `trainingAttempts`, so one attempt can be removed.
    @State private var trainingAttemptEnrollments: [PronunciationEnrollmentCapture?] = []
    @State private var lastTrainingOutputIsCovered = false
    @State private var consecutiveCoveredCaptures = 0
    @State private var trainingStatusMessage = String(localized: "Введите правильное написание.", locale: AppLanguage.current.locale)
    @State private var trainingHasError = false
    @State private var isTrainingActive = false
    @State private var isTrainingStarting = false
    @State private var isTrainingRecording = false
    @State private var trainingStopRequestedDuringStart = false
    @State private var isTrainingProcessing = false
    @State private var isAutomaticTrainingEnabled = false
    @StateObject private var trainingRestart = DictionaryTrainingRestart()
    @State private var isTrainedReplacementButtonHovered = false
    @State private var isTrainedReplacementGlowExpanded = false
    @State private var replacementConfirmation: ReplacementConfirmation?
    @State private var composerMode: DictionaryComposerMode = .train
    @State private var manualTriggerDraft = ""
    @State private var manualReplacement = ""
    @State private var isYourDictionaryPresented = false
    @State private var isPunctuationDictionaryPresented = false
    @State private var punctuationAutoConvertEnabled = SettingsStore.shared.autoConvertPunctuationEnabled
    @State private var punctuationPrefix = SettingsStore.shared.punctuationDictionaryPrefix
    @State private var punctuationRules = SettingsStore.shared.punctuationDictionaryRules
    @State private var formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
    @State private var editingFormattingAction: SettingsStore.SpokenFormattingAction?
    @State private var formattingActionAliasesText = ""
    @State private var isFormattingResetAlertPresented = false
    @State private var isPunctuationInfoExpanded = false
    @State private var isPunctuationRuleEditorPresented = false
    @State private var editingPunctuationRuleID: UUID?
    @State private var punctuationAliasesText = ""
    @State private var punctuationSymbolText = ""
    private var normalizedTrainingReplacement: String {
        self.trainingReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activePronunciationMatching: Bool {
        self.pronunciationEnabled && SettingsStore.shared.selectedSpeechModel.supportsPronunciationMatching
    }

    private var pronunciationMatchingBinding: Binding<Bool> {
        Binding(
            get: { self.activePronunciationMatching },
            set: { self.pronunciationMatchingEnabled = $0 }
        )
    }

    private var trainingTargetReference: String {
        DictionaryTrainingCopy.target(for: self.normalizedTrainingReplacement)
    }

    private var composerModeDetail: String {
        DictionaryTrainingCopy.composerDetail(mode: self.composerMode, target: self.trainingTargetReference)
    }

    private var canUseTrainingRecorderButton: Bool {
        if self.isAutomaticTrainingEnabled {
            return true
        }
        guard !self.trainingStopRequestedDuringStart, !self.isTrainingProcessing else { return false }
        return self.isTrainingRecording || (self.canRecordTrainingSample || self.canRetryTrainingAfterMaximum)
    }

    private var trainingRecorderIsStop: Bool {
        self.isAutomaticTrainingEnabled || self.isTrainingRecording || self.isTrainingStarting
    }

    private var trainingRecorderButtonTitle: String {
        if self.trainingRecorderIsStop {
            return String(localized: "Остановить", locale: AppLanguage.current.locale)
        }
        return self.canRetryTrainingAfterMaximum ? String(localized: "Ещё раз", locale: AppLanguage.current.locale) : String(localized: "Начать", locale: AppLanguage.current.locale)
    }

    private var trainingProgress: DictionaryTrainingProgress {
        DictionaryTrainingProgress(
            spellingCount: self.trainingSampleCount,
            pronunciationCount: self.trainingPronunciationEnrollments.count,
            pronunciationEnabled: self.activePronunciationMatching
        )
    }

    private var trainingFinalOutputIsReady: Bool {
        self.trainingProgress.spellingReady
    }

    private var trainingAlreadyCorrectWithoutReplacement: Bool {
        !self.trainingProgress.pronunciationReady && self.trainingProgress.spellingAlreadyCorrect(
            variants: self.trainingVariants,
            lastOutput: self.lastTrainingOutput,
            target: self.normalizedTrainingReplacement
        )
    }

    private var trainingReadinessProgress: Int {
        if self.activePronunciationMatching {
            return min(self.trainingPronunciationEnrollments.count, CustomDictionaryTrainingMerge.readyCoveredCount)
        }
        guard !self.trainingAlreadyCorrectWithoutReplacement else {
            return CustomDictionaryTrainingMerge.readyCoveredCount
        }
        guard self.trainingOutputIsCovered else { return 0 }
        return min(self.consecutiveCoveredCaptures, CustomDictionaryTrainingMerge.readyCoveredCount)
    }

    private var trainingOutputIsCovered: Bool {
        self.lastTrainingOutputIsCovered || (self.activePronunciationMatching && !self.trainingPronunciationEnrollments.isEmpty)
    }

    private var trainingFinalOutputText: String {
        guard !self.lastTrainingOutput.isEmpty else { return String(localized: "Запишите, чтобы проверить", locale: AppLanguage.current.locale) }
        return self.trainingOutputIsCovered ? self.normalizedTrainingReplacement : self.lastTrainingOutput
    }

    private var canRecordTrainingSample: Bool {
        !self.normalizedTrainingReplacement.isEmpty &&
            !self.isTrainingProcessing &&
            !self.asr.isRunning &&
            self.trainingSampleCount < CustomDictionaryTrainingMerge.maxSamples
    }

    private var canRetryTrainingAfterMaximum: Bool {
        !self.normalizedTrainingReplacement.isEmpty &&
            !self.trainingFinalOutputIsReady &&
            !self.trainingAlreadyCorrectWithoutReplacement &&
            !self.isTrainingRecording &&
            !self.isTrainingProcessing &&
            !self.asr.isRunning &&
            self.trainingSampleCount >= CustomDictionaryTrainingMerge.maxSamples
    }

    private var canAddTrainedReplacement: Bool {
        !self.normalizedTrainingReplacement.isEmpty &&
            (!self.trainingVariants.isEmpty || self.trainingProgress.pronunciationReady) &&
            !self.isTrainingRecording &&
            !self.isTrainingProcessing &&
            self.trainingFinalOutputIsReady
    }

    private var shouldPulseTrainedReplacementButton: Bool {
        self.shouldEmphasizeTrainedReplacementButton &&
            !self.isTrainedReplacementButtonHovered &&
            !self.reduceMotion
    }

    private var manualTriggers: [String] {
        CustomDictionaryManualEntry.normalizedDraftTriggers(self.manualTriggerDraft)
    }

    private var manualDuplicateTriggers: [String] {
        self.manualTriggers.filter { self.allExistingTriggers().contains($0) }
    }

    private var sanitizedManualReplacement: String {
        CustomDictionaryManualEntry.sanitizedReplacement(self.manualReplacement)
    }

    private var canAddManualReplacement: Bool {
        !self.manualTriggers.isEmpty &&
            !self.sanitizedManualReplacement.isEmpty &&
            self.manualDuplicateTriggers.isEmpty
    }

    private var isManualEntryBlocked: Bool {
        self.isTrainingStarting || self.isTrainingRecording || self.isTrainingProcessing || self.isAutomaticTrainingEnabled
    }

    private var punctuationEditorTitle: String {
        self.editingPunctuationRuleID == nil ? String(localized: "Добавить правило", locale: AppLanguage.current.locale) : String(localized: "Изменить правило", locale: AppLanguage.current.locale)
    }

    private var normalizedPunctuationAliases: [String] {
        SettingsStore.PunctuationDictionaryRule.normalizedAliases(
            self.punctuationAliasesText.components(separatedBy: .newlines)
        )
    }

    private var normalizedPunctuationSymbol: String? {
        SettingsStore.PunctuationDictionaryRule.normalizedSymbol(self.punctuationSymbolText)
    }

    private var canSavePunctuationRule: Bool {
        !self.normalizedPunctuationAliases.isEmpty && self.normalizedPunctuationSymbol != nil
    }

    private var punctuationPreviewPrefix: String {
        SettingsStore.normalizedPunctuationDictionaryPrefix(self.punctuationPrefix) ?? SettingsStore.defaultPunctuationDictionaryPrefix
    }

    private var boostEditorTitle: String {
        self.editingBoostTermIndex == nil ? String(localized: "Добавить слово", locale: AppLanguage.current.locale) : String(localized: "Изменить слово", locale: AppLanguage.current.locale)
    }

    private var normalizedBoostTermText: String {
        self.boostTermText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isBoostTermDuplicate: Bool {
        self.existingBoostTerms(excludingIndex: self.editingBoostTermIndex)
            .contains(self.normalizedBoostTermText.lowercased())
    }

    private var canSaveBoostTerm: Bool {
        !self.normalizedBoostTermText.isEmpty && !self.isBoostTermDuplicate
    }

    private enum DictionaryHeaderControlLayout {
        static let controlsWidth: CGFloat = 194
        static let toggleColumnWidth: CGFloat = 54
        static let actionButtonWidth: CGFloat = 128
        static let actionButtonLabelWidth: CGFloat = 104
        static let controlHeight: CGFloat = 36
    }

    var body: some View {
        Group {
            if self.formattingOnly {
                self.punctuationDictionarySection
            } else {
                self.dictionaryCardsPage
            }
        }
        .dismissTextFocusOnBackgroundTap()
        .task(id: self.revealTarget) {
            self.revealSearchTarget()
        }
        .task(id: self.pronunciationRevisionNoticeRequest) {
            self.pronunciationRevisionNotice = nil
            guard !self.formattingOnly,
                  let descriptor = self.modelInstallations.installedDescriptor(for: self.settings.selectedSpeechModel),
                  descriptor.variant != .v2 && descriptor.variant != .v3
            else { return }
            let entryIDs = Set(self.settings.customDictionaryEntries.map(\.id))
            let profiles = await PronunciationDictionaryStore.shared.allProfiles()
            guard !Task.isCancelled,
                  descriptor.pronunciationModelKey == self.modelInstallations.installedDescriptor(for: self.settings.selectedSpeechModel)?.pronunciationModelKey
            else { return }
            self.pronunciationRevisionNotice = DictionaryPronunciationRevisionPolicy.notice(profiles: profiles, descriptor: descriptor, entryIDs: entryIDs)
        }
        .overlay {
            if let confirmation = self.replacementConfirmation {
                ReplacementConfirmationToast(confirmation: confirmation)
                    .padding(self.theme.metrics.spacing.xl)
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .onChange(of: self.editingEntry) { _, entry in
            // Search results and older entry points ask for an entry; edit it inline.
            guard let entry else { return }
            self.editingEntry = nil
            self.openEditor(for: entry)
        }
        .onAppear {
            if !self.formattingOnly {
                self.entries = SettingsStore.shared.customDictionaryEntries
                self.loadBoostTerms()
                self.pronunciationMatchingEnabled = SettingsStore.shared.pronunciationMatchingEnabled
            }
            self.punctuationAutoConvertEnabled = SettingsStore.shared.autoConvertPunctuationEnabled
            self.formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
        }
        .onReceive(NotificationCenter.default.publisher(for: .parakeetVocabularyDidChange)) { _ in
            guard !self.formattingOnly else { return }
            self.entries = SettingsStore.shared.customDictionaryEntries
            self.pronunciationRevisionNoticeRefresh &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .settingsBackupDidRestore)) { _ in
            guard !self.formattingOnly else { return }
            self.pronunciationRevisionNoticeRefresh &+= 1
        }
        .onReceive(self.asr.$isDictionaryTrainingCaptureActive.removeDuplicates().dropFirst()) { active in
            guard !self.formattingOnly, !active else { return }
            self.handleTrainingCaptureEndedElsewhere()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            guard self.trainingRestart.isWaiting else { return }
            self.trainingRestart.cancel()
            self.isAutomaticTrainingEnabled = false
        }
        .onChange(of: self.pronunciationEnabled) { _, enabled in
            guard !enabled else { return }
            self.trainingRestart.cancel()
            self.isAutomaticTrainingEnabled = false
            self.trainingPronunciationEnrollments = []
            if self.trainingSaveID != nil {
                self.trainingSaveID = nil
                self.isTrainingProcessing = false
                self.trainingHasError = true
                self.trainingStatusMessage = String(localized: "Обучение произношению выключено. Попробуйте ещё раз сохранить исправления написания.", locale: AppLanguage.current.locale)
            }
        }
        .onDisappear {
            guard !self.formattingOnly else { return }
            self.trainingRestart.cancel()
            if self.trainingSaveID != nil {
                self.trainingSaveID = nil
                self.isTrainingProcessing = false
            }
            self.isAutomaticTrainingEnabled = false
            DictionaryTrainingEndpointMonitor.shared.stop()
            guard self.isTrainingRecording else { return }
            Task { @MainActor in
                await self.stopTrainingSample()
            }
        }
    }

    // MARK: - Word cards

    private var filteredEntries: [SettingsStore.CustomDictionaryEntry] {
        self.entries.filter { entry in
            let matchesSearch = self.wordSearch.isEmpty || entry.replacement.localizedCaseInsensitiveContains(self.wordSearch)
                || entry.triggers.contains { $0.localizedCaseInsensitiveContains(self.wordSearch) }
            guard matchesSearch else { return false }
            switch self.wordFilter {
            case .all: return true
            case .voice: return self.voiceEntryIDs.contains(entry.id)
            case .noVoice: return !self.voiceEntryIDs.contains(entry.id)
            }
        }
    }

    private var dictionaryCardsPage: some View {
        VStack(spacing: 0) {
        // Filters, search and «Новое слово» stay put; only the cards scroll under them.
        VStack(alignment: .leading, spacing: 14) {
            if let notice = self.pronunciationRevisionNotice {
                Text(notice)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            self.dictionaryFilterRow
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        ScrollViewReader { proxy in
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 0) {
                    if self.editorTarget == .newWord {
                        self.revealedEditor(gap: .bottom)
                    }
                    self.dictionaryGrid
                }
                if self.filteredEntries.isEmpty, !self.entries.isEmpty {
                    Text(String(localized: "Ничего не найдено.", locale: AppLanguage.current.locale))
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Text(self.dictionaryFooter)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)
            .padding(.top, 2)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: self.pageHeight, alignment: .top)
            .background(self.editorDismissArea)
        }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, scrolled in
            self.isCardsScrolled = scrolled
        }
        .mvScrollTopEdge(scrolled: self.isCardsScrolled)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.pageHeight = $0 }
        .onChange(of: self.editorScrollRequest) { _, _ in
            withAnimation(self.editorOpenAnimation) { proxy.scrollTo(DictionaryEditorMetrics.scrollID) }
        }
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: self.voiceProfilesRequest) {
            let profiles = await PronunciationDictionaryStore.shared.allProfiles()
            guard !Task.isCancelled else { return }
            self.voiceEntryIDs = Set(profiles.map(\.dictionaryEntryID))
        }
        .alert(String(localized: "Удалить слово?", locale: AppLanguage.current.locale), isPresented: Binding(
            get: { self.drawerDeletion != nil },
            set: { if !$0 { self.drawerDeletion = nil } }
        )) {
            Button(String(localized: "Отменить", locale: AppLanguage.current.locale), role: .cancel) { self.drawerDeletion = nil }
            Button(String(localized: "Удалить", locale: AppLanguage.current.locale), role: .destructive) {
                if let entry = self.drawerDeletion {
                    if self.editorTarget == .entry(entry.id) {
                        withAnimation(self.editorCloseAnimation) { self.editorTarget = nil } completion: {
                            self.resetEditorState()
                        }
                    }
                    self.deleteEntry(entry)
                }
                self.drawerDeletion = nil
            }
        } message: {
            Text(String(localized: "Будут удалены варианты и записи голоса этого слова.", locale: AppLanguage.current.locale))
        }
    }

    /// All cards in one layout, so a word's editor can open right under its own row and a card
    /// keeps its identity when the column count changes (it only moves; it is never rebuilt).
    private var dictionaryGrid: some View {
        let columns = self.gridColumns
        let entries = self.filteredEntries
        let cardWidth = self.gridCardWidth > 0 ? self.gridCardWidth : DictionaryEditorMetrics.cardMinWidth
        var items = entries.map { DictionaryGridItem.card($0) }
        if let id = self.editingEntryID, let index = entries.firstIndex(where: { $0.id == id }) {
            let rowEnd = min((index / columns + 1) * columns, entries.count)
            items.insert(.editor, at: rowEnd)
        }
        // mVoice: while the page is resizing, cards keep their width and a column is added
        // or removed when it fits; once the width settles the cards stretch once to fill the row.
        return DictionaryGridLayout(columns: columns, cardWidth: cardWidth, spacing: DictionaryEditorMetrics.gridSpacing) {
            ForEach(items) { item in
                switch item {
                case let .card(entry):
                    DictionaryWordCard(
                        entry: entry,
                        hasVoice: self.voiceEntryIDs.contains(entry.id),
                        isSelected: self.editorTarget == .entry(entry.id),
                        onEdit: { self.openEditor(for: entry) },
                        onDelete: { self.drawerDeletion = entry }
                    )
                case .editor:
                    self.revealedEditor(gap: .top, notchX: self.editorNotchX(entries: entries, columns: columns, cardWidth: cardWidth))
                        .layoutValue(key: DictionaryGridFullWidth.self, value: true)
                }
            }
        }
        // The layout reports whatever width it is offered (zero when asked for its minimum),
        // so fixed-width cards never push the page, or the window, wider.
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            self.gridWidthChanged(width)
        }
    }

    /// Centre of the open card, so the editor's notch points at the word it edits.
    private func editorNotchX(entries: [SettingsStore.CustomDictionaryEntry], columns: Int, cardWidth: CGFloat) -> CGFloat? {
        guard let id = self.editingEntryID, let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let column = CGFloat(index % max(1, columns))
        return column * (cardWidth + DictionaryEditorMetrics.gridSpacing) + cardWidth / 2
    }

    /// Live: only the column count follows the width (cards keep their size).
    /// After 0.15 s without changes: one pass that fits the cards to the row exactly.
    private func gridWidthChanged(_ width: CGFloat) {
        guard width > 0 else { return }
        let spacing = DictionaryEditorMetrics.gridSpacing
        let settle = {
            let columns = max(1, Int((width + spacing) / (DictionaryEditorMetrics.cardMinWidth + spacing)))
            let cardWidth = ((width - spacing * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
            guard self.gridColumns != columns || abs(self.gridCardWidth - cardWidth) > 0.5 else { return }
            // The first fit is instant; later ones glide, so the extra column slides in.
            let animation: Animation? = self.gridCardWidth == 0 || self.reduceMotion ? nil : .easeOut(duration: 0.22)
            withAnimation(animation) {
                self.gridColumns = columns
                self.gridCardWidth = cardWidth
            }
        }
        if self.gridCardWidth == 0 {
            settle()
            return
        }
        let live = max(1, Int((width + spacing) / (self.gridCardWidth + spacing)))
        if live != self.gridColumns { self.gridColumns = live }
        self.gridSettler.schedule(after: 0.15, settle)
    }

    /// The editor unrolls from its top edge while the cards below slide down with it.
    /// The gap travels inside the revealed area, so nothing jumps when it appears.
    private func revealedEditor(gap: Edge, notchX: CGFloat? = nil) -> some View {
        self.wordComposerCard(notchX: notchX)
            .padding(gap == .top ? .top : .bottom, DictionaryEditorMetrics.gridSpacing)
            .id(DictionaryEditorMetrics.scrollID)
            .transition(
                .modifier(
                    active: DictionaryEditorReveal(progress: 0),
                    identity: DictionaryEditorReveal(progress: 1)
                )
            )
    }

    /// A click on empty space folds an untouched editor away; edits stay open.
    private var editorDismissArea: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { self.closeEditorIfUnchanged() }
    }

    private var voiceProfilesRequest: String {
        "\(self.entries.map(\.id.uuidString).joined()):\(self.pronunciationRevisionNoticeRefresh)"
    }

    private var dictionaryFooter: String {
        let count = self.entries.count
        let base = self.wordSearch.isEmpty && self.wordFilter == .all
            ? DictionaryWordCount.words(count)
            : String(localized: "Показано \(self.filteredEntries.count) из \(count)", locale: AppLanguage.current.locale)
        return base + String(localized: ". Замены работают в диктовке.", locale: AppLanguage.current.locale)
    }

    private var dictionaryFilterRow: some View {
        HStack(spacing: 10) {
            // Same MVSegment as on Главная, not the system one.
            MVSegment(
                options: DictionaryWordFilter.allCases.map(\.title),
                selection: DictionaryWordFilter.allCases.firstIndex(of: self.wordFilter),
                select: { self.wordFilter = DictionaryWordFilter.allCases[$0] }
            )
            .accessibilityLabel(String(localized: "Фильтр", locale: AppLanguage.current.locale))

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(String(localized: "Поиск по словам", locale: AppLanguage.current.locale), text: self.$wordSearch)
                    .textFieldStyle(.plain)
                if !self.wordSearch.isEmpty {
                    Button { self.wordSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Очистить поиск", locale: AppLanguage.current.locale))
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            // Shrinks on a narrow window instead of pushing the window wider.
            .frame(minWidth: 120, maxWidth: 250, minHeight: 28, maxHeight: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))

            Button(action: self.openNewWordEditor) {
                Label(String(localized: "Новое слово", locale: AppLanguage.current.locale), systemImage: "plus")
            }
            .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
            .disabled(self.isManualEntryBlocked || self.editorTarget == .newWord)
            .opacity(self.editorTarget == .newWord ? 0.5 : 1)

            Menu {
                Button(String(localized: "Импортировать…", locale: AppLanguage.current.locale)) { self.importDictionary() }
                Button(String(localized: "Экспортировать…", locale: AppLanguage.current.locale)) { self.exportDictionary() }
                Divider()
                Button(String(localized: "Свои слова для распознавания…", locale: AppLanguage.current.locale)) { self.presentCustomWords() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(String(localized: "Импорт, экспорт и свои слова", locale: AppLanguage.current.locale))
            .accessibilityLabel(String(localized: "Действия со словарём", locale: AppLanguage.current.locale))
            .popover(isPresented: self.$isCustomWordsPresented) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                    Toggle(String(localized: "Усиливать свои слова", locale: AppLanguage.current.locale), isOn: self.$vocabBoostingEnabled)
                        .toggleStyle(.mvSwitch)
                        .onChange(of: self.vocabBoostingEnabled) { _, enabled in
                            SettingsStore.shared.vocabularyBoostingEnabled = enabled
                        }
                    self.customWordsPopover
                }
                .padding(self.theme.metrics.spacing.md)
            }
        }
    }

    // MARK: - New word composer

    private var trainingIsBusy: Bool {
        self.isTrainingRecording || self.isTrainingProcessing || self.isTrainingStarting || self.trainingRestart.isWaiting
    }

    private var editingEntryID: UUID? {
        if case let .entry(id) = self.editorTarget { return id }
        return nil
    }

    private var editingOriginalEntry: SettingsStore.CustomDictionaryEntry? {
        self.editingEntryID.flatMap { id in self.entries.first { $0.id == id } }
    }

    /// Height reveal: ease-out 240 ms in, ease-in 170 ms out.
    private var editorOpenAnimation: Animation {
        self.reduceMotion ? .easeOut(duration: 0.12) : .timingCurve(0.22, 1, 0.36, 1, duration: 0.24)
    }

    private var editorCloseAnimation: Animation {
        self.reduceMotion ? .easeIn(duration: 0.1) : .timingCurve(0.4, 0, 1, 1, duration: 0.17)
    }

    private var composerHasChanges: Bool {
        if !self.composerDraftVariant.isEmpty || !self.trainingAttempts.isEmpty || self.trainingIsBusy { return true }
        if let original = self.editingOriginalEntry {
            let renamed = CustomDictionaryManualEntry.sanitizedReplacement(self.trainingReplacement) != original.replacement
            let variantsChanged = Set(self.trainingVariants.map { $0.lowercased() }) != Set(original.triggers.map { $0.lowercased() })
            return renamed || variantsChanged
        }
        return !self.normalizedTrainingReplacement.isEmpty || !self.trainingVariants.isEmpty
    }

    private var composerDraftVariant: String {
        self.newVariantDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var composerNewTriggers: [String] {
        let existing = self.allExistingTriggers(excluding: self.editingEntryID)
        return self.trainingVariants.filter { !existing.contains($0.lowercased()) }
    }

    private var canSaveComposer: Bool {
        guard !self.normalizedTrainingReplacement.isEmpty, !self.trainingIsBusy, !self.isAutomaticTrainingEnabled else { return false }
        if let original = self.editingOriginalEntry {
            let renamed = CustomDictionaryManualEntry.sanitizedReplacement(self.trainingReplacement) != original.replacement
            let variantsChanged = Set(self.trainingVariants.map { $0.lowercased() }) != Set(original.triggers.map { $0.lowercased() })
            return renamed || variantsChanged || !self.composerDraftVariant.isEmpty || self.trainingProgress.pronunciationReady
        }
        return self.canAddTrainedReplacement || !self.composerNewTriggers.isEmpty || !self.composerDraftVariant.isEmpty
    }

    private func wordComposerCard(notchX: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Switching words crossfades the fields in place: the old ones fade out,
            // the new ones fade in just after, never both at full strength.
            ZStack(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 0) {
                    self.composerWordColumn
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.trailing, 20)
                    self.composerVoiceColumn
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .padding(16)
                .id(self.editorTarget)
                .transition(
                    .asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.1)),
                        removal: .opacity.animation(.easeIn(duration: 0.12))
                    )
                )
            }

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)

            HStack(spacing: 8) {
                if let original = self.editingOriginalEntry {
                    Button { self.drawerDeletion = original } label: {
                        Label(String(localized: "Удалить", locale: AppLanguage.current.locale), systemImage: "trash")
                    }
                    .mvGlassAction(tone: Color(nsColor: .systemRed), quiet: true)
                    .disabled(self.trainingIsBusy)
                }
                if let composerError {
                    Text(composerError)
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if self.composerError == nil, self.canSaveComposer {
                    Text(String(localized: "Есть изменения", locale: AppLanguage.current.locale))
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .transition(.opacity)
                }
                Button(String(localized: "Отменить", locale: AppLanguage.current.locale), action: self.closeEditor)
                    .mvGlassAction(quiet: true)
                    .keyboardShortcut(.cancelAction)
                // Not .disabled: macOS turns a disabled glass button white. Keep it violet, dimmed.
                Button(String(localized: "Сохранить", locale: AppLanguage.current.locale)) {
                    guard self.canSaveComposer else { return }
                    Task { await self.saveWordComposer() }
                }
                    .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                    .opacity(self.canSaveComposer ? 1 : 0.45)
                    .allowsHitTesting(self.canSaveComposer)
                    .accessibilityAddTraits(self.canSaveComposer ? [] : .isStaticText)
            }
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: self.canSaveComposer)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        // The open card's surface (white, soft shadow) with a notch pointing at that card.
        // No outline: mVoice marks the open word with lift, not a frame.
        .background(
            DictionaryEditorBubble(notchX: notchX)
                .fill(self.colorScheme == .dark ? Color.white.opacity(0.12) : Color.white)
                .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.35 : 0.08), radius: 8, y: 3)
        )
        .contentShape(Rectangle())
        .onTapGesture {}
        .task { await DictionaryTrainingEndpointMonitor.shared.prepare() }
    }

    /// Section label shared by both editor columns, so their rows line up.
    private func editorLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private var composerWordColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            self.editorLabel(String(localized: "Слово", locale: AppLanguage.current.locale))
                .frame(height: 28, alignment: .leading)
            TextField(String(localized: "Например, Palermo", locale: AppLanguage.current.locale), text: self.$trainingReplacement)
                .textFieldStyle(.plain)
                // Same type as the word on its card: you edit what you see.
                .font(.system(size: 17, weight: .semibold))
                .focused(self.$composerWordFocused)
                .dictionaryInputChrome(minHeight: DictionaryEditorMetrics.rowHeight)
                .frame(height: DictionaryEditorMetrics.rowHeight)
                .disabled(self.trainingIsBusy || self.isAutomaticTrainingEnabled)
                .onChange(of: self.trainingReplacement) { oldValue, newValue in
                    self.handleTrainingReplacementChange(oldValue: oldValue, newValue: newValue)
                    self.composerError = nil
                }
                .accessibilityLabel(String(localized: "Правильное написание", locale: AppLanguage.current.locale))

            self.editorLabel(String(localized: "Как слышится", locale: AppLanguage.current.locale))
                .padding(.top, 8)
            FlowLayout(spacing: 5) {
                ForEach(self.trainingVariants, id: \.self) { variant in
                    HStack(spacing: 3) {
                        Text(variant).font(.system(size: 12))
                        Button { self.removeTrainingVariant(variant) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .frame(width: 14, height: 14)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .disabled(self.isManualEntryBlocked)
                        .accessibilityLabel(String(localized: "Убрать вариант \(variant)", locale: AppLanguage.current.locale))
                    }
                    .foregroundStyle(self.freshVariant == variant ? Color(nsColor: .mvViolet) : Color.secondary)
                    .padding(.leading, 8)
                    .padding(.trailing, 4)
                    .frame(height: 22)
                    .background(Capsule().fill(self.freshVariant == variant ? Color(nsColor: .mvViolet).opacity(0.16) : Color.primary.opacity(0.06)))
                    .animation(self.reduceMotion ? nil : .easeOut(duration: 0.3), value: self.freshVariant)
                }
                HStack(spacing: 3) {
                    Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    TextField(String(localized: "вариант", locale: AppLanguage.current.locale), text: self.$newVariantDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 84)
                        .onSubmit(self.addComposerVariant)
                        .disabled(self.isManualEntryBlocked || self.normalizedTrainingReplacement.isEmpty)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
            }
            Text(String(localized: "Enter добавляет вариант. Голос тоже добавит сюда то, что услышит.", locale: AppLanguage.current.locale))
                .font(.system(size: 11.5))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let variantError {
                Text(variantError)
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Violet voice panel: live wave while listening, a three-part strip for the last attempts.
    /// Every state draws into the same frame, so the editor never changes height.
    private var composerVoiceColumn: some View {
        let violet = Color(nsColor: .mvViolet)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(String(localized: "Голос", locale: AppLanguage.current.locale))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(violet)
                Spacer(minLength: 8)
                if !self.trainingAttempts.isEmpty, !self.trainingIsBusy, !self.isAutomaticTrainingEnabled {
                    Button(String(localized: "Сбросить", locale: AppLanguage.current.locale)) { self.resetTrainingVerificationAttempts() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(violet.opacity(0.8))
                        .focusEffectDisabled()
                }
            }
            .frame(height: 28)

            ZStack(alignment: .topLeading) {
                if self.microphoneAuthorized {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 12) {
                            DictionaryVoiceMicButton(
                                isStop: self.trainingRecorderIsStop,
                                isListening: self.isTrainingRecording && !self.isTrainingStarting,
                                title: self.composerRecordTitle,
                                isEnabled: self.canUseTrainingRecorderButton
                            ) {
                                Task { await self.toggleAutomaticTraining() }
                            }
                            // Two lines: where it stands, then what to do next.
                            VStack(alignment: .leading, spacing: 2) {
                                Text(self.voiceStatus.title)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(self.trainingHasError ? Color.orange : Color.primary)
                                if let detail = self.voiceStatus.detail {
                                    Text(detail)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .contentTransition(.opacity)
                            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.14), value: self.voiceStatus.title)
                            Spacer(minLength: 8)
                            DictionaryLiveWave(
                                active: self.isTrainingRecording && !self.isTrainingStarting,
                                levels: self.asr.audioLevelPublisher
                            )
                            .frame(width: 96, height: 26)
                        }
                        self.voiceAttemptStrip
                    }
                } else {
                    self.microphoneAccessHint
                }
            }
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(violet.opacity(0.08))
        )
        .onChange(of: self.trainingVariants) { old, new in
            // A variant the voice training just learned glows for a moment.
            guard self.trainingIsBusy || self.isAutomaticTrainingEnabled,
                  let added = new.last, !old.contains(added) else { return }
            self.freshVariant = added
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.6))
                if self.freshVariant == added { self.freshVariant = nil }
            }
        }
    }

    private var microphoneAuthorized: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private var microphoneAccessHint: some View {
        let undetermined = AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        return VStack(alignment: .leading, spacing: 10) {
            Text(undetermined ? String(localized: "Чтобы записать голос, разрешите доступ к микрофону.", locale: AppLanguage.current.locale) : String(localized: "Доступ к микрофону выключен в настройках macOS.", locale: AppLanguage.current.locale))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(undetermined ? String(localized: "Разрешить", locale: AppLanguage.current.locale) : String(localized: "Открыть настройки", locale: AppLanguage.current.locale)) {
                if undetermined { self.asr.requestMicAccess() } else { self.asr.openSystemSettingsForMic() }
            }
            .mvGlassAction(tone: Color(nsColor: .mvViolet), quiet: true)
        }
    }

    /// The last three attempts as pills: what the model heard, a check when it heard the word
    /// right, «Слушаю…» in the slot being recorded, a soft empty slot for the rest.
    private var voiceAttemptStrip: some View {
        let violet = Color(nsColor: .mvViolet)
        let dark = self.colorScheme == .dark
        let first = self.firstVisibleAttempt
        return HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { offset in
                let index = first + offset
                let heard = self.trainingAttempts.indices.contains(index) ? self.trainingAttempts[index] : nil
                let current = heard == nil && index == self.trainingAttempts.count
                let listening = current && self.composerPendingStatus != nil
                let failed = current && self.trainingHasError
                let matches = heard.map { $0.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame } ?? false
                HStack(spacing: 4) {
                    if matches { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)) }
                    Text(heard ?? (listening ? (self.composerPendingStatus ?? "") : String(localized: "попытка \(index + 1)", locale: AppLanguage.current.locale)))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.system(size: 12, weight: matches ? .semibold : .regular))
                .foregroundStyle(
                    matches || listening ? AnyShapeStyle(violet)
                        : heard != nil ? AnyShapeStyle(.primary)
                        : failed ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary)
                )
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
                .background(
                    Capsule().fill(
                        heard != nil || listening
                            ? (dark ? Color.white.opacity(0.11) : Color.white.opacity(0.85))
                            : violet.opacity(dark ? 0.1 : 0.07)
                    )
                )
                .phaseAnimator(listening && !self.reduceMotion ? [0.6, 1.0] : [1.0]) { pill, phase in
                    pill.opacity(phase)
                } animation: { _ in .easeInOut(duration: 0.6) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Попытка \(index + 1)", locale: AppLanguage.current.locale))
                .accessibilityValue(heard.map { matches ? String(localized: "Распознано верно: \($0)", locale: AppLanguage.current.locale) : String(localized: "Распознано: \($0)", locale: AppLanguage.current.locale) } ?? (listening ? String(localized: "Слушаю", locale: AppLanguage.current.locale) : String(localized: "Ещё не записана", locale: AppLanguage.current.locale)))
            }
        }
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.2), value: self.trainingAttempts)
    }

    /// Voice status in two lines: where it stands, and what to do next.
    private var voiceStatus: (title: String, detail: String?) {
        if self.trainingHasError, !self.trainingStatusMessage.isEmpty { return (String(localized: "Не получилось", locale: AppLanguage.current.locale), self.trainingStatusMessage) }
        if let pending = self.composerPendingStatus {
            let word = self.normalizedTrainingReplacement
            return (pending, self.isTrainingRecording && !word.isEmpty ? String(localized: "Скажите «\(word)»", locale: AppLanguage.current.locale) : nil)
        }
        if self.trainingFinalOutputIsReady || self.trainingAlreadyCorrectWithoutReplacement {
            return (String(localized: "Голос готов", locale: AppLanguage.current.locale), String(localized: "Сохраните, чтобы mVoice запомнил", locale: AppLanguage.current.locale))
        }
        if let last = self.trainingAttempts.last {
            let left = max(0, 3 - self.trainingAttempts.count)
            let heard = last.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame
                ? String(localized: "Услышал правильно", locale: AppLanguage.current.locale)
                : String(localized: "Услышал «\(last)», добавил в варианты", locale: AppLanguage.current.locale)
            return (left > 0 ? String(localized: "Ещё \(left) раз", locale: AppLanguage.current.locale) : String(localized: "Готово", locale: AppLanguage.current.locale), heard)
        }
        if self.normalizedTrainingReplacement.isEmpty { return (String(localized: "Сначала введите слово", locale: AppLanguage.current.locale), nil) }
        if let id = self.editingEntryID, self.voiceEntryIDs.contains(id) { return (String(localized: "Голос записан", locale: AppLanguage.current.locale), String(localized: "Можно записать заново", locale: AppLanguage.current.locale)) }
        return (String(localized: "Голос не записан", locale: AppLanguage.current.locale), String(localized: "Скажите слово три раза, mVoice запомнит, как вы его произносите", locale: AppLanguage.current.locale))
    }

    private var composerRecordTitle: String {
        if self.trainingRecorderIsStop { return String(localized: "Стоп", locale: AppLanguage.current.locale) }
        if self.trainingSampleCount > 0 { return String(localized: "Ещё раз", locale: AppLanguage.current.locale) }
        if let id = self.editingEntryID, self.voiceEntryIDs.contains(id) { return String(localized: "Записать заново", locale: AppLanguage.current.locale) }
        return String(localized: "Записать", locale: AppLanguage.current.locale)
    }

    private var composerPendingStatus: String? {
        if self.isTrainingRecording && !self.isTrainingStarting { return String(localized: "Слушаю…", locale: AppLanguage.current.locale) }
        if self.isTrainingProcessing { return String(localized: "Проверяю…", locale: AppLanguage.current.locale) }
        if self.isTrainingStarting || self.trainingRestart.isWaiting { return String(localized: "Готовлюсь…", locale: AppLanguage.current.locale) }
        return nil
    }

    private var firstVisibleAttempt: Int {
        let shown = self.trainingAttempts.count + (self.composerPendingStatus == nil ? 0 : 1)
        return max(0, shown - 3)
    }

    /// One short line under the attempts, only when there is something to say.
    private var composerVoiceHint: String? {
        if self.trainingHasError, !self.trainingStatusMessage.isEmpty { return self.trainingStatusMessage }
        if self.normalizedTrainingReplacement.isEmpty { return nil }
        if self.trainingProgress.spellingReady, !self.trainingProgress.pronunciationReady,
           let notice = self.trainingProgress.pronunciationNotice, self.activePronunciationMatching
        {
            return notice
        }
        if self.trainingFinalOutputIsReady || self.trainingAlreadyCorrectWithoutReplacement {
            return self.trainingReadinessCaption
        }
        if self.trainingAttempts.isEmpty, let id = self.editingEntryID, self.voiceEntryIDs.contains(id) {
            return String(localized: "Голос записан.", locale: AppLanguage.current.locale)
        }
        return self.trainingAttempts.isEmpty ? String(localized: "Скажите слово три раза.", locale: AppLanguage.current.locale) : nil
    }

    private func resetEditorState() {
        self.resetTraining(statusMessage: "")
        self.newVariantDraft = ""
        self.variantError = nil
        self.composerError = nil
        self.wizardStep = .spelling
    }

    private func openNewWordEditor() {
        guard !self.isManualEntryBlocked else { return }
        self.resetEditorState()
        withAnimation(self.editorOpenAnimation) { self.editorTarget = .newWord } completion: {
            self.editorScrollRequest &+= 1
        }
        Task { @MainActor in
            await Task.yield()
            self.composerWordFocused = true
        }
    }

    private func openEditor(for entry: SettingsStore.CustomDictionaryEntry) {
        // A second click on the open card folds its editor, same as «Отменить».
        if self.editorTarget == .entry(entry.id) {
            self.closeEditor()
            return
        }
        guard !self.isManualEntryBlocked else { return }
        // Switching to another card swaps the editor's content in place, unsaved.
        self.resetEditorState()
        self.trainingReplacement = entry.replacement
        self.trainingVariants = entry.triggers
        self.manualTrainingSpellings = Set(entry.triggers)
        withAnimation(self.editorOpenAnimation) { self.editorTarget = .entry(entry.id) } completion: {
            self.editorScrollRequest &+= 1
        }
    }

    private func closeEditor() {
        guard self.trainingIsBusy || self.isAutomaticTrainingEnabled else {
            self.foldEditor()
            return
        }
        Task { @MainActor in
            await self.pauseAutomaticTraining()
            self.foldEditor()
        }
    }

    private func foldEditor() {
        withAnimation(self.editorCloseAnimation) { self.editorTarget = nil } completion: {
            guard self.editorTarget == nil else { return }
            self.resetEditorState()
        }
    }

    private func closeEditorIfUnchanged() {
        guard self.editorTarget != nil, !self.composerHasChanges else { return }
        self.closeEditor()
    }

    /// Folds the editor away after a save.
    private func finishEditor() {
        self.pronunciationRevisionNoticeRefresh &+= 1
        Task { @MainActor in
            await Task.yield()
            withAnimation(self.editorCloseAnimation) { self.editorTarget = nil } completion: {
                guard self.editorTarget == nil else { return }
                self.resetEditorState()
            }
        }
    }

    private func addComposerVariant() {
        let draft = self.newVariantDraft
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let error = self.addManualTrainingSpelling(draft) {
            self.variantError = error
        } else {
            self.variantError = nil
            self.newVariantDraft = ""
        }
    }

    private func saveWordComposer() async {
        guard self.canSaveComposer else { return }
        // A variant typed but not yet confirmed with Return still counts.
        if !self.composerDraftVariant.isEmpty {
            self.addComposerVariant()
            guard self.variantError == nil else { return }
        }
        if let original = self.editingOriginalEntry {
            self.saveEditedEntry(original)
            return
        }
        let word = self.normalizedTrainingReplacement
        if self.canAddTrainedReplacement {
            await self.addTrainedReplacement()
            guard self.wizardStep == .saved, self.trainingReplacement.isEmpty else {
                self.composerError = self.trainingHasError ? self.trainingStatusMessage : nil
                return
            }
        } else {
            self.manualReplacement = word
            self.manualTriggerDraft = self.composerNewTriggers.joined(separator: ", ")
            guard self.canAddManualReplacement else {
                self.composerError = String(localized: "Эти варианты уже есть в словаре.", locale: AppLanguage.current.locale)
                return
            }
            self.addManualReplacementIfValid()
            // The editor folding into the new card is the confirmation.
            self.replacementConfirmation = nil
        }
        self.finishEditor()
    }

    private func saveEditedEntry(_ original: SettingsStore.CustomDictionaryEntry) {
        let word = CustomDictionaryManualEntry.sanitizedReplacement(self.trainingReplacement)
        let triggers = CustomDictionaryTrainingMerge.normalizedTriggers(from: self.trainingVariants, intendedReplacement: word)
        let taken = self.allExistingTriggers(excluding: original.id)
        let duplicates = triggers.filter { taken.contains($0.lowercased()) }
        guard duplicates.isEmpty else {
            self.composerError = String(localized: "Уже есть у другого слова: \(duplicates.joined(separator: ", ")).", locale: AppLanguage.current.locale)
            return
        }
        let discardVoice = PronunciationProfileEditPolicy.shouldDiscardProfile(
            previousReplacement: original.replacement,
            updatedReplacement: word
        )
        let newVoice = self.trainingProgress.pronunciationReady ? self.trainingPronunciationEnrollments : []
        let keepsVoice = self.voiceEntryIDs.contains(original.id) && !discardVoice
        guard !triggers.isEmpty || keepsVoice || !newVoice.isEmpty else {
            self.composerError = String(localized: "Добавьте вариант или запишите голос.", locale: AppLanguage.current.locale)
            return
        }
        guard let index = self.entries.firstIndex(where: { $0.id == original.id }) else { return }
        var updated = self.entries[index]
        updated.replacement = word
        updated.triggers = triggers.map { $0.lowercased() }
        self.entries[index] = updated
        self.saveEntries()

        let entryID = original.id
        let generation = DictionaryMatcherExperiment.generation
        Task {
            if discardVoice {
                try? await PronunciationDictionaryStore.shared.delete(dictionaryEntryID: entryID)
            } else {
                try? await PronunciationDictionaryStore.shared.updateLabel(dictionaryEntryID: entryID, label: word)
            }
            if let modelKey = newVoice.first?.modelKey {
                try? await PronunciationDictionaryStore.shared.upsert(
                    dictionaryEntryID: entryID,
                    label: word,
                    modelKey: modelKey,
                    enrollments: newVoice,
                    automaticMatchingEnabled: true,
                    canPersist: {
                        DictionaryMatcherExperiment.sharedFeaturesEnabled &&
                            DictionaryMatcherExperiment.generation == generation
                    }
                )
            }
            await MainActor.run { self.pronunciationRevisionNoticeRefresh &+= 1 }
        }
        self.finishEditor()
    }

    private func settingsIconTile(systemName: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.82))
                .overlay(
                    LinearGradient(
                        colors: [.white.opacity(0.1), .clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.accent.opacity(0.35), lineWidth: 1)
                )

            Image(systemName: systemName)
                .font(.mvSystem(size: 15, weight: .semibold))
                .foregroundStyle(self.theme.palette.accent)
        }
        .frame(width: 34, height: 34)
    }

    private var dictionaryComposerModePicker: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            self.dictionaryComposerModeSegmented

            Text(self.composerModeDetail)
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dictionaryComposerModeSegmented: some View {
        HStack(spacing: 2) {
            ForEach(DictionaryComposerMode.allCases) { mode in
                DictionaryComposerModeTab(
                    mode: mode,
                    isSelected: self.composerMode == mode,
                    isDisabled: self.isTrainingRecording || self.isTrainingProcessing
                ) {
                    self.selectComposerMode(mode)
                }
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var trainReplacementComposer: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            TextField(String(localized: "Правильное написание, например mVoice", locale: AppLanguage.current.locale), text: self.$trainingReplacement)
                .dictionaryInputChrome()
                .disabled(self.isTrainingRecording || self.isTrainingProcessing)
                .onChange(of: self.trainingReplacement) { oldValue, newValue in
                    self.handleTrainingReplacementChange(oldValue: oldValue, newValue: newValue)
                }

            self.voiceMatchingSettingsRow

            self.trainingRecorderPanel

            self.trainingFinalOutputPanel

            if !self.trainingVariants.isEmpty {
                self.trainingHeardSection
            }

            self.trainingFooter

            Spacer(minLength: 0)

            Button {
                Task { await self.addTrainedReplacement() }
            } label: {
                Label(
                    self.trainedReplacementButtonTitle,
                    systemImage: self.shouldEmphasizeTrainedReplacementButton
                        ? "sparkles"
                        : (self.trainingAlreadyCorrectWithoutReplacement ? "checkmark" : "plus")
                )
                .frame(maxWidth: .infinity)
                .frame(height: 38)
            }
            .mvButton(self.shouldEmphasizeTrainedReplacementButton ? .accent : .compact, size: .small)
            .disabled(!self.canAddTrainedReplacement)
            .opacity(self.canAddTrainedReplacement ? 1 : 0.62)
            .overlay(self.trainedReplacementButtonReadyOutline)
            .shadow(
                color: self.shouldEmphasizeTrainedReplacementButton
                    ? self.theme.palette.accent.opacity(self.isTrainedReplacementGlowExpanded ? 0.34 : 0.14)
                    : .clear,
                radius: self.shouldEmphasizeTrainedReplacementButton
                    ? (self.isTrainedReplacementGlowExpanded ? 18 : 8)
                    : 0,
                x: 0,
                y: 4
            )
            .onHover { self.isTrainedReplacementButtonHovered = $0 }
            .onAppear { self.updateTrainedReplacementGlow() }
            .onChange(of: self.shouldPulseTrainedReplacementButton) { _, _ in
                self.updateTrainedReplacementGlow()
            }
        }
        .task {
            await DictionaryTrainingEndpointMonitor.shared.prepare()
        }
    }

    private var trainedReplacementButtonReadyOutline: some View {
        RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
            .stroke(
                self.shouldEmphasizeTrainedReplacementButton ? self.theme.palette.success.opacity(0.72) : .clear,
                lineWidth: 1.5
            )
            .padding(-3)
            .allowsHitTesting(false)
    }

    private var voiceMatchingSettingsRow: some View {
        Text(self.pronunciationEnabled
            ? String(localized: "Сверка произношения включена в диктовке.", locale: AppLanguage.current.locale)
            : String(localized: "Обучение голосом выключено. Включите его: «Настройки» → «Эксперименты».", locale: AppLanguage.current.locale))
            .font(self.theme.typography.caption)
            .foregroundStyle(self.theme.palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var pronunciationRevisionNoticeRequest: String {
        "\(self.settings.selectedSpeechModel.rawValue):\(self.modelInstallations.installedArchiveHashes[self.settings.selectedSpeechModel.id] ?? ""): \(self.pronunciationRevisionNoticeRefresh)"
    }

    private var trainingRecorderPanel: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(String(localized: "Научите mVoice вашему произношению", locale: AppLanguage.current.locale))
                .font(self.theme.typography.bodySmallStrong)

            if self.trainingAlreadyCorrectWithoutReplacement {
                Label(String(localized: "mVoice уже правильно распознаёт \(self.trainingTargetReference).", locale: AppLanguage.current.locale), systemImage: "checkmark.circle.fill")
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.accent)
            } else if self.trainingFinalOutputIsReady {
                Label(
                    self.activePronunciationMatching
                        ? String(localized: "Записали \(self.trainingTargetReference) 3 раза — голосовой профиль готов.", locale: AppLanguage.current.locale)
                        : String(localized: "Исправление срабатывает в последних 3 записях.", locale: AppLanguage.current.locale),
                    systemImage: "checkmark.circle.fill"
                )
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.accent)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    self.trainingInstruction(
                        number: 1,
                        text: String(localized: "Введите в поле выше слово, которому хотите научить.", locale: AppLanguage.current.locale)
                    )
                    self.trainingInstruction(
                        number: 2,
                        text: String(localized: "Нажмите «Начать» один раз.", locale: AppLanguage.current.locale)
                    )
                    self.trainingInstruction(
                        number: 3,
                        text: String(localized: "Произнесите \(self.trainingTargetReference) как обычно и сделайте паузу. mVoice сам запишет и снова начнёт слушать.", locale: AppLanguage.current.locale)
                    )
                    self.trainingInstruction(
                        number: 4,
                        text: self.activePronunciationMatching
                            ? String(localized: "Повторите 3 раза, чтобы записать произношение.", locale: AppLanguage.current.locale)
                            : String(localized: "Повторяйте, пока круг не покажет 3/3.", locale: AppLanguage.current.locale)
                    )
                }
            }

            HStack(spacing: self.theme.metrics.spacing.md) {
                DictionaryTrainingReadinessRing(
                    progress: self.trainingReadinessProgress,
                    total: CustomDictionaryTrainingMerge.readyCoveredCount,
                    isReady: self.trainingFinalOutputIsReady || self.trainingAlreadyCorrectWithoutReplacement,
                    usesVoiceMatching: self.activePronunciationMatching
                )

                Text(self.trainingReadinessCaption)
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(
                        self.trainingFinalOutputIsReady
                            ? self.theme.palette.accent
                            : self.theme.palette.secondaryText
                    )
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                Button {
                    Task { await self.toggleAutomaticTraining() }
                } label: {
                    Label(
                        self.trainingRecorderButtonTitle,
                        systemImage: self.trainingRecorderIsStop ? "stop.fill" : "mic.fill"
                    )
                }
                .mvButton(self.trainingRecorderIsStop ? .destructive : .accent, size: .small)
                .disabled(!self.canUseTrainingRecorderButton)
                .opacity(self.canUseTrainingRecorderButton ? 1 : 0.45)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(
                            self.trainingFinalOutputIsReady
                                ? self.theme.palette.accent.opacity(0.26)
                                : self.theme.palette.cardBorder.opacity(0.25),
                            lineWidth: 1
                        )
                )
        )
    }

    private var trainingReadinessCaption: String {
        DictionaryTrainingCopy.readinessCaption(
            target: self.trainingTargetReference,
            isAlreadyCorrect: self.trainingAlreadyCorrectWithoutReplacement,
            isReady: self.trainingFinalOutputIsReady,
            usesVoiceMatching: self.activePronunciationMatching
        )
    }

    private var trainingHeardSection: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Text(String(localized: "Записано", locale: AppLanguage.current.locale))
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.secondaryText)

            HStack(spacing: 6) {
                ForEach(Array(self.trainingVariants.prefix(5).enumerated()), id: \.element) { index, variant in
                    TrainingVariantChip(number: index + 1, variant: variant) {
                        self.removeTrainingVariant(variant)
                    }
                }

                if self.trainingVariants.count > 5 {
                    Text("+\(self.trainingVariants.count - 5)")
                        .font(self.theme.typography.captionStrong)
                        .foregroundStyle(self.theme.palette.tertiaryText)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(self.theme.palette.cardBackground.opacity(0.65))
                        )
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, self.theme.metrics.spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var trainingFinalOutputPanel: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
            VStack(alignment: .leading, spacing: 5) {
                Text(self.activePronunciationMatching ? String(localized: "Что сохранится", locale: AppLanguage.current.locale) : String(localized: "Итоговый текст", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.secondaryText)

                Text(self.activePronunciationMatching ? self.normalizedTrainingReplacement : self.trainingFinalOutputText)
                    .font(self.theme.typography.bodySmallStrong)
                    .foregroundStyle(self.lastTrainingOutput.isEmpty ? self.theme.palette.tertiaryText : self.theme.palette.primaryText)
                    .lineLimit(1)

                if !self.lastTrainingOutput.isEmpty, self.lastTrainingOutput.caseInsensitiveCompare(self.trainingFinalOutputText) != .orderedSame {
                    Text(String(localized: "Услышано: \(self.lastTrainingOutput)", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.tertiaryText)
                        .lineLimit(1)
                }
            }

            Spacer()
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, self.theme.metrics.spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.42))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(
                            self.trainingFinalOutputIsReady ? self.theme.palette.success.opacity(0.28) : self.theme.palette.cardBorder.opacity(0.22),
                            lineWidth: 1
                        )
                )
        )
    }

    @ViewBuilder
    private var trainingFooter: some View {
        if self.trainingHasError || self.isTrainingActive || !self.trainingVariants.isEmpty {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                if self.trainingHasError {
                    Label(self.trainingStatusMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.warning)
                }

                if self.isTrainingActive || !self.trainingVariants.isEmpty || !self.normalizedTrainingReplacement.isEmpty {
                    Spacer()

                    Button(String(localized: "Очистить", locale: AppLanguage.current.locale)) {
                        self.resetTraining()
                    }
                    .mvButton(.compact, size: .compact)
                    .disabled(self.isTrainingRecording || self.isTrainingProcessing)
                    .opacity(self.isTrainingRecording || self.isTrainingProcessing ? 0.45 : 1)
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Your Dictionary

    private var yourDictionarySection: some View {
        ThemedCard(style: .standard, hoverEffect: false) {
            HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
                self.settingsIconTile(systemName: "book.closed.fill")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(String(localized: "Мой словарь", locale: AppLanguage.current.locale))
                            .font(self.theme.typography.sectionTitle)
                        if !self.entries.isEmpty {
                            Text("(\(self.entries.count))")
                                .font(self.theme.typography.captionSmall)
                                .foregroundStyle(self.theme.palette.tertiaryText)
                        }
                    }
                    Text(String(localized: "Слова и фразы, которые mVoice исправляет автоматически.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                self.yourDictionaryControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var yourDictionaryControls: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
            Button {
                self.presentYourDictionary()
            } label: {
                Label(String(localized: "Изменить", locale: AppLanguage.current.locale), systemImage: "slider.horizontal.3")
            }
            .mvGlassAction()
            .help(String(localized: "Изменить замены в словаре", locale: AppLanguage.current.locale))
            .popover(isPresented: self.$isYourDictionaryPresented, arrowEdge: .top) {
                self.yourDictionaryPopover
            }

            Color.clear
                .frame(width: Self.DictionaryHeaderControlLayout.toggleColumnWidth)
                .accessibilityHidden(true)
        }
        .frame(width: Self.DictionaryHeaderControlLayout.controlsWidth, height: Self.DictionaryHeaderControlLayout.controlHeight, alignment: .leading)
    }

    private var punctuationDictionarySection: some View {
        ThemedCard(style: .standard, hoverEffect: false) {
            HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
                self.settingsIconTile(systemName: "textformat")

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(String(localized: "Голосовое форматирование", locale: AppLanguage.current.locale))
                            .font(self.theme.typography.sectionTitle)
                        Text(String(localized: "Команд: \(SettingsStore.SpokenFormattingAction.allCases.count) · знаков: \(self.punctuationRules.count)", locale: AppLanguage.current.locale))
                            .font(self.theme.typography.captionSmall)
                            .foregroundStyle(self.theme.palette.tertiaryText)
                    }
                    Text(String(localized: "Начинайте с ключевого слова, чтобы вставлять форматирование, знаки препинания и символы без ошибок.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                self.punctuationDictionaryControls
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var punctuationDictionaryControls: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.md) {
            Button {
                self.presentPunctuationDictionary()
            } label: {
                Label(String(localized: "Изменить", locale: AppLanguage.current.locale), systemImage: "slider.horizontal.3")
                    .frame(width: Self.DictionaryHeaderControlLayout.actionButtonLabelWidth)
            }
            .frame(width: Self.DictionaryHeaderControlLayout.actionButtonWidth)
            .mvButton(.compact, size: .medium)
            .help(String(localized: "Изменить голосовое форматирование", locale: AppLanguage.current.locale))
            .popover(isPresented: self.$isPunctuationDictionaryPresented, arrowEdge: .top) {
                self.punctuationDictionaryPopover
            }

            self.punctuationDictionaryToggle
        }
        .frame(width: Self.DictionaryHeaderControlLayout.controlsWidth, height: Self.DictionaryHeaderControlLayout.controlHeight, alignment: .leading)
    }

    private var punctuationDictionaryToggle: some View {
        Toggle(String(localized: "Голосовое форматирование", locale: AppLanguage.current.locale), isOn: self.$punctuationAutoConvertEnabled)
            .labelsHidden()
            .toggleStyle(.mvSwitch)
            .onChange(of: self.punctuationAutoConvertEnabled) { _, newValue in
                SettingsStore.shared.autoConvertPunctuationEnabled = newValue
            }
            .frame(width: Self.DictionaryHeaderControlLayout.toggleColumnWidth, alignment: .trailing)
            .help(String(localized: "Включить или выключить голосовое форматирование.", locale: AppLanguage.current.locale))
    }

    private var entriesListView: some View {
        VStack(spacing: self.theme.metrics.spacing.sm) {
            ForEach(self.entries) { entry in
                DictionaryEntryRow(
                    entry: entry,
                    onEdit: {
                        self.closeYourDictionary()
                        self.editingEntry = entry
                    },
                    onDelete: { self.deleteEntry(entry) }
                )
            }
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var yourDictionaryPopover: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Мой словарь", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.sectionTitle)

                    Text(String(localized: "mVoice автоматически исправляет эти слова и фразы.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }

                Spacer()

                Button {
                    self.closeYourDictionary()
                } label: {
                    Image(systemName: "xmark")
                        .font(.mvSystem(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(SquareIconButtonStyle())
                .help(String(localized: "Закрыть", locale: AppLanguage.current.locale))
            }

            self.yourDictionaryHelpNote

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Сохранённые замены", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.captionStrong)
                    Text("Работают в диктовке.")
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }

                if self.entries.isEmpty {
                    self.dictionaryEmptyState(
                        title: String(localized: "Замен пока нет", locale: AppLanguage.current.locale),
                        detail: String(localized: "Добавьте первое слово по шагам.", locale: AppLanguage.current.locale)
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        self.entriesListView
                    }
                    .frame(maxHeight: 235)
                }
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 640, alignment: .leading)
    }

    private var yourDictionaryHelpNote: some View {
        Label {
            Text(String(localized: "Добавьте слово по шагам: запишите голос или введите известную ошибку.", locale: AppLanguage.current.locale))
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
        } icon: {
            Image(systemName: "info.circle")
                .font(.mvSystem(size: 12, weight: .semibold))
                .foregroundStyle(self.theme.palette.accent)
        }
        .padding(self.theme.metrics.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    // MARK: - Custom Words

    private var customWordsPopover: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(localized: "Свои слова", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.sectionTitle)

                    Text(String(localized: "Лучше всего подходит для редких имён и терминов, которые звучат не как обычные слова.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }

                Spacer()

                Button {
                    self.closeCustomWords()
                } label: {
                    Image(systemName: "xmark")
                        .font(.mvSystem(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                }
                .mvGlassAction(circular: true)
                .help(String(localized: "Закрыть", locale: AppLanguage.current.locale))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(String(localized: "Используйте осторожно", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.captionStrong)
                    .foregroundStyle(self.theme.palette.primaryText)
                Text(String(localized: "Иногда mVoice может вставить эти слова вместо похожих по звучанию.", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if self.isBoostWordEditorPresented {
                self.boostWordEditor
            } else {
                HStack {
                    Button {
                        self.startAddingBoostTerm()
                    } label: {
                        Label(String(localized: "Добавить слово", locale: AppLanguage.current.locale), systemImage: "plus")
                    }
                    .mvGlassAction(prominent: true, tone: self.theme.palette.accent)

                    Spacer()
                }
            }

            VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Сохранённые слова", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.captionStrong)
                    Text(String(localized: "Пока усиление включено, эти слова распознаются увереннее.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }

                if self.boostTerms.isEmpty {
                    self.dictionaryEmptyState(
                        title: String(localized: "Своих слов пока нет", locale: AppLanguage.current.locale),
                        detail: String(localized: "Добавьте имя или термин, которые распознаются плохо.", locale: AppLanguage.current.locale)
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(spacing: self.theme.metrics.spacing.sm) {
                            ForEach(Array(self.boostTerms.enumerated()), id: \.offset) { index, term in
                                BoostTermRow(
                                    term: term,
                                    onEdit: {
                                        self.editBoostTerm(at: index)
                                    },
                                    onDelete: {
                                        self.deleteBoostTerm(at: index)
                                    }
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 235)
                }
            }

            if self.boostHasError {
                Label(self.boostStatusMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
            }
        }
        .padding(self.theme.metrics.spacing.lg)
        .frame(width: 640, alignment: .leading)
        .onDisappear {
            self.dismissBoostTermEditor()
        }
    }

    private var boostWordEditor: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.boostEditorTitle)
                .font(self.theme.typography.captionStrong)

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Слово или фраза", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.captionStrong)
                TextField("mVoice", text: self.$boostTermText)
                    .font(self.theme.typography.bodySmall)
                    .dictionaryInputChrome()
                    .onSubmit { self.saveBoostTermIfValid() }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(String(localized: "Приоритет слова", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.captionStrong)
                MVSegment(
                    options: BoostStrengthPreset.allCases.map(\.title),
                    selection: BoostStrengthPreset.allCases.firstIndex(of: self.boostTermStrength),
                    select: { self.boostTermStrength = BoostStrengthPreset.allCases[$0] }
                )
                .accessibilityLabel(String(localized: "Приоритет слова", locale: AppLanguage.current.locale))
                Text(self.boostTermStrength.hint)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }

            if self.isBoostTermDuplicate {
                Text(String(localized: "Такое слово уже есть.", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.warning)
            }

            HStack {
                Spacer()

                Button(String(localized: "Очистить", locale: AppLanguage.current.locale)) {
                    self.clearBoostTermFields()
                }
                .mvGlassAction()

                Spacer()

                Button(String(localized: "Отменить", locale: AppLanguage.current.locale)) {
                    self.dismissBoostTermEditor()
                }
                .mvGlassAction()

                Button(String(localized: "Сохранить слово", locale: AppLanguage.current.locale)) {
                    self.saveBoostTermIfValid()
                }
                .mvGlassAction(prominent: true, tone: self.theme.palette.accent)
                .disabled(!self.canSaveBoostTerm)
                .opacity(self.canSaveBoostTerm ? 1 : 0.45)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var punctuationDictionaryPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(String(localized: "Голосовое форматирование", locale: AppLanguage.current.locale))
                            .font(self.theme.typography.sectionTitle)

                        Button {
                            withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.14)) {
                                self.isPunctuationInfoExpanded.toggle()
                            }
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.mvSystem(size: 12, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(SquareIconButtonStyle())
                        .help(String(localized: "О голосовом форматировании", locale: AppLanguage.current.locale))
                        .accessibilityLabel(String(localized: "О голосовом форматировании", locale: AppLanguage.current.locale))
                    }

                    Text(String(localized: "Одно ключевое слово для команд форматирования, знаков препинания и символов.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }

                Spacer()

                Button {
                    self.closePunctuationDictionary()
                } label: {
                    Image(systemName: "xmark")
                        .font(.mvSystem(size: 11, weight: .bold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(SquareIconButtonStyle())
                .help(String(localized: "Закрыть", locale: AppLanguage.current.locale))
            }
            .padding(.horizontal, self.theme.metrics.spacing.lg)
            .padding(.top, self.theme.metrics.spacing.lg)
            .padding(.bottom, self.theme.metrics.spacing.md)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
                    self.spokenFormattingStatusRow

                    if self.isPunctuationInfoExpanded {
                        self.punctuationDictionaryInfoPanel
                    }

                    HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "Ключевое слово", locale: AppLanguage.current.locale))
                                .font(self.theme.typography.captionStrong)
                            Text(String(localized: "Скажите его первым, чтобы обычные слова не менялись.", locale: AppLanguage.current.locale))
                                .font(self.theme.typography.caption)
                                .foregroundStyle(self.theme.palette.secondaryText)
                            TextField("literal", text: self.$punctuationPrefix)
                                .dictionaryInputChrome()
                                .onSubmit { self.savePunctuationDictionaryPrefix() }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)

                        VStack(alignment: .leading, spacing: 6) {
                            Text(String(localized: "Попробуйте сказать", locale: AppLanguage.current.locale))
                                .font(self.theme.typography.captionStrong)
                            Text(String(localized: "Что напечатает mVoice.", locale: AppLanguage.current.locale))
                                .font(self.theme.typography.caption)
                                .foregroundStyle(self.theme.palette.secondaryText)
                            self.punctuationTrySayingPreview
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }

                    self.formattingActionsSection
                    self.punctuationRulesSection

                    HStack {
                        Spacer()
                        Button(String(localized: "Сбросить к стандартным", locale: AppLanguage.current.locale)) {
                            self.isFormattingResetAlertPresented = true
                        }
                        .mvButton(.compact, size: .compact)
                    }
                }
                .padding(.horizontal, self.theme.metrics.spacing.lg)
                .padding(.bottom, self.theme.metrics.spacing.lg)
            }
            .frame(maxHeight: 650)
        }
        .frame(width: 680, alignment: .leading)
        .onDisappear {
            self.savePunctuationDictionaryPrefix()
        }
        .alert(
            String(localized: "Сбросить голосовое форматирование?", locale: AppLanguage.current.locale),
            isPresented: self.$isFormattingResetAlertPresented
        ) {
            Button(String(localized: "Сбросить к стандартным", locale: AppLanguage.current.locale), role: .destructive) {
                self.resetPunctuationDictionary()
            }
            Button(String(localized: "Отменить", locale: AppLanguage.current.locale), role: .cancel) {}
        } message: {
            Text(String(localized: "Ключевое слово, фразы и состояние команд форматирования, а также все правила пунктуации вернутся к стандартным.", locale: AppLanguage.current.locale))
        }
    }

    private var spokenFormattingStatusRow: some View {
        HStack(spacing: self.theme.metrics.spacing.md) {
            Image(systemName: self.punctuationAutoConvertEnabled ? "checkmark.circle.fill" : "pause.circle.fill")
                .foregroundStyle(
                    self.punctuationAutoConvertEnabled
                        ? self.theme.palette.accent
                        : self.theme.palette.secondaryText
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(self.punctuationAutoConvertEnabled ? String(localized: "Голосовое форматирование включено", locale: AppLanguage.current.locale) : String(localized: "Голосовое форматирование выключено", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.bodySmallStrong)
                Text(
                    self.punctuationAutoConvertEnabled
                        ? String(localized: "Команды и знаки срабатывают после ключевого слова.", locale: AppLanguage.current.locale)
                        : String(localized: "Правила сохранены, но текст диктовки не меняют.", locale: AppLanguage.current.locale)
                )
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
            }

            Spacer()

            Toggle(String(localized: "Голосовое форматирование", locale: AppLanguage.current.locale), isOn: self.$punctuationAutoConvertEnabled)
                .labelsHidden()
                .toggleStyle(.mvSwitch)
                .tint(self.theme.palette.accent)
                .accessibilityLabel(String(localized: "Голосовое форматирование", locale: AppLanguage.current.locale))
                .onChange(of: self.punctuationAutoConvertEnabled) { _, newValue in
                    SettingsStore.shared.autoConvertPunctuationEnabled = newValue
                }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var formattingActionsSection: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "Команды форматирования", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.bodySmallStrong)
                Text(String(localized: "Встроенные действия без видимого символа. Фразы для них можно менять.", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }

            VStack(spacing: self.theme.metrics.spacing.sm) {
                ForEach(SettingsStore.SpokenFormattingAction.allCases) { action in
                    self.formattingActionRow(action)
                }
            }

            if let action = self.editingFormattingAction {
                self.formattingActionEditor(action)
            }
        }
    }

    private var punctuationRulesSection: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Пунктуация", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.bodySmallStrong)
                    Text(String(localized: "Названия знаков, которые после ключевого слова превращаются в символы.", locale: AppLanguage.current.locale))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }

                Spacer()

                if !self.isPunctuationRuleEditorPresented {
                    Button {
                        self.startAddingPunctuationRule()
                    } label: {
                        Label(String(localized: "Добавить правило", locale: AppLanguage.current.locale), systemImage: "plus")
                    }
                    .mvButton(.accent, size: .small)
                }
            }

            if self.isPunctuationRuleEditorPresented {
                self.punctuationRuleEditor
            }

            if self.punctuationRules.isEmpty {
                self.dictionaryEmptyState(
                    title: String(localized: "Правил пунктуации нет", locale: AppLanguage.current.locale),
                    detail: String(localized: "Добавьте, что вы говорите и что должен напечатать mVoice.", locale: AppLanguage.current.locale)
                )
            } else {
                LazyVStack(spacing: self.theme.metrics.spacing.sm) {
                    ForEach(self.punctuationRules) { rule in
                        PunctuationDictionaryRuleRow(
                            rule: rule,
                            onEdit: { self.editPunctuationRule(rule) },
                            onDelete: { self.deletePunctuationRule(rule) }
                        )
                    }
                }
            }
        }
    }

    private func formattingActionRow(_ action: SettingsStore.SpokenFormattingAction) -> some View {
        let rule = self.formattingActionRule(for: action)
        return HStack(spacing: self.theme.metrics.spacing.md) {
            Text(action.displaySymbol)
                .font(.mvSystem(size: 18, weight: .semibold, design: .rounded))
                .foregroundStyle(self.theme.palette.accent)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                        .fill(self.theme.palette.contentBackground.opacity(0.7))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(self.theme.typography.bodySmallStrong)
                Text(rule.aliases.isEmpty ? String(localized: "Фразы не заданы", locale: AppLanguage.current.locale) : rule.aliases.joined(separator: ", "))
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: self.theme.metrics.spacing.md)

            Button(String(localized: "Изменить", locale: AppLanguage.current.locale)) {
                self.startEditingFormattingAction(action)
            }
            .mvButton(.compact, size: .compact)

            Toggle(action.title, isOn: self.formattingActionEnabledBinding(for: action))
                .labelsHidden()
                .toggleStyle(.mvSwitch)
                .tint(self.theme.palette.accent)
                .disabled(rule.aliases.isEmpty)
                .help(rule.aliases.isEmpty ? String(localized: "Чтобы включить команду, добавьте фразу.", locale: AppLanguage.current.locale) : String(localized: "Включить: \(action.title)", locale: AppLanguage.current.locale))
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private func formattingActionEditor(_ action: SettingsStore.SpokenFormattingAction) -> some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.sm) {
            Text(String(localized: "Фразы для «\(action.title)»", locale: AppLanguage.current.locale))
                .font(self.theme.typography.captionStrong)
            Text(String(localized: "Одна фраза на строку. Если удалить все фразы, команда выключится.", locale: AppLanguage.current.locale))
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)

            TextEditor(text: self.$formattingActionAliasesText)
                .font(self.theme.typography.bodySmall)
                .frame(minHeight: 68, maxHeight: 92)
                .scrollContentBackground(.hidden)
                .dictionaryInputChrome(minHeight: 68)
                .accessibilityLabel(String(localized: "Фразы для «\(action.title)»", locale: AppLanguage.current.locale))

            HStack {
                Spacer()
                Button(String(localized: "Отменить", locale: AppLanguage.current.locale)) {
                    self.dismissFormattingActionEditor()
                }
                .mvButton(.compact, size: .compact)

                Button(String(localized: "Сохранить фразы", locale: AppLanguage.current.locale)) {
                    self.saveFormattingActionAliases(action)
                }
                .mvButton(.accent, size: .small)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.accent.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private var punctuationDictionaryInfoPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Сначала скажите ключевое слово, затем команду или название знака.", locale: AppLanguage.current.locale))
            Text(String(localized: "Скажете «\(self.punctuationPreviewPrefix) next line» — начнётся новая строка.", locale: AppLanguage.current.locale))
            Text(String(localized: "Скажете «\(self.punctuationPreviewPrefix) comma» — появится «,».", locale: AppLanguage.current.locale))
            Text(String(localized: "Одна фраза на строку. Результат команд форматирования не меняется.", locale: AppLanguage.current.locale))
        }
        .font(self.theme.typography.caption)
        .foregroundStyle(self.theme.palette.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(self.theme.metrics.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var punctuationTrySayingPreview: some View {
        VStack(alignment: .leading, spacing: 4) {
            self.punctuationExampleText(
                spoken: "\(self.punctuationPreviewPrefix) comma",
                typed: ","
            )
            self.punctuationExampleText(
                spoken: "\(self.punctuationPreviewPrefix) next line",
                typed: String(localized: "новая строка", locale: AppLanguage.current.locale)
            )
        }
        .font(self.theme.typography.caption)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private func punctuationExampleText(spoken: String, typed: String) -> Text {
        Text(String(localized: "Скажете ", locale: AppLanguage.current.locale))
            .foregroundStyle(self.theme.palette.secondaryText) +
            Text("«\(spoken)»")
            .foregroundStyle(self.theme.palette.accent) +
            Text(String(localized: " — будет ", locale: AppLanguage.current.locale))
            .foregroundStyle(self.theme.palette.secondaryText) +
            Text("«\(typed)»")
            .foregroundStyle(self.theme.palette.accent)
    }

    private var punctuationRuleEditor: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
            Text(self.punctuationEditorTitle)
                .font(self.theme.typography.captionStrong)

            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: self.theme.metrics.spacing.md) {
                    self.punctuationAliasesEditor
                    self.punctuationSymbolEditor
                }

                VStack(alignment: .leading, spacing: self.theme.metrics.spacing.md) {
                    self.punctuationAliasesEditor
                    self.punctuationSymbolEditor
                }
            }

            HStack {
                Spacer()

                Button(String(localized: "Очистить", locale: AppLanguage.current.locale)) {
                    self.clearPunctuationRuleFields()
                }
                .mvButton(.compact, size: .compact)

                Spacer()

                Button(String(localized: "Отменить", locale: AppLanguage.current.locale)) {
                    self.dismissPunctuationRuleEditor()
                }
                .mvButton(.compact, size: .compact)

                Button(String(localized: "Сохранить правило", locale: AppLanguage.current.locale)) {
                    self.savePunctuationRuleIfValid()
                }
                .mvButton(.accent, size: .small)
                .disabled(!self.canSavePunctuationRule)
                .opacity(self.canSavePunctuationRule ? 1 : 0.45)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private var punctuationAliasesEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Что вы говорите", locale: AppLanguage.current.locale))
                .font(self.theme.typography.captionStrong)
            Text(String(localized: "Один вариант на строку, например «запятая» или «точка».", locale: AppLanguage.current.locale))
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
            TextEditor(text: self.$punctuationAliasesText)
                .font(self.theme.typography.bodySmall)
                .frame(minHeight: 64, maxHeight: 86)
                .scrollContentBackground(.hidden)
                .dictionaryInputChrome(minHeight: 64)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var punctuationSymbolEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Что печатается", locale: AppLanguage.current.locale))
                .font(self.theme.typography.captionStrong)
            TextField(",", text: self.$punctuationSymbolText)
                .font(self.theme.typography.bodySmallStrong)
                .dictionaryInputChrome()
                .frame(width: 92)
            Text(String(localized: "Один знак, например , или ?", locale: AppLanguage.current.locale))
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
        }
    }

    private func dictionaryEmptyState(
        title: String,
        detail: String,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Image(systemName: "plus.circle")
                .font(.mvSystem(.title3))
                .foregroundStyle(self.theme.palette.tertiaryText)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(self.theme.typography.bodySmallStrong)
                Text(detail)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }

            if let action {
                Spacer()

                Button(String(localized: "Добавить", locale: AppLanguage.current.locale), action: action)
                    .mvButton(.compact, size: .compact)
            }
        }
        .padding(self.theme.metrics.spacing.md)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.md, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.25), lineWidth: 1)
                )
        )
    }

    // MARK: - Actions

    private func saveEntries() {
        SettingsStore.shared.customDictionaryEntries = self.entries
        // Invalidate cached regex patterns so changes take effect immediately
        ASRService.invalidateDictionaryCache()
        NotificationCenter.default.post(name: .parakeetVocabularyDidChange, object: nil)
    }

    private func updateTrainedReplacementGlow() {
        guard self.shouldPulseTrainedReplacementButton else {
            withAnimation(.easeOut(duration: 0.16)) {
                self.isTrainedReplacementGlowExpanded = false
            }
            return
        }

        self.isTrainedReplacementGlowExpanded = false
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) {
            self.isTrainedReplacementGlowExpanded = true
        }
    }

    private func addReplacementEntry(_ entry: SettingsStore.CustomDictionaryEntry) {
        self.entries.insert(entry, at: 0)
        self.saveEntries()
        self.showReplacementConfirmation(
            title: String(localized: "Замена добавлена", locale: AppLanguage.current.locale),
            detail: String(localized: "Она в начале списка.", locale: AppLanguage.current.locale)
        )
    }

    private func selectComposerMode(_ mode: DictionaryComposerMode) {
        guard !self.isTrainingRecording, !self.isTrainingProcessing else { return }
        self.composerMode = mode
    }

    private func addManualReplacementIfValid() {
        guard self.canAddManualReplacement else { return }
        let entry = SettingsStore.CustomDictionaryEntry(
            triggers: self.manualTriggers,
            replacement: self.sanitizedManualReplacement
        )
        self.addReplacementEntry(entry)
        self.wizardStep = .saved
        self.manualTriggerDraft = ""
        self.manualReplacement = ""
    }

    /// Opens the editor for the row the sidebar search matched, so the screen lands on
    /// that word or rule instead of the top of the dictionary.
    private func revealSearchTarget() {
        switch self.revealTarget {
        case let .dictionaryEntry(id):
            self.entries = SettingsStore.shared.customDictionaryEntries
            self.editingEntry = self.entries.first { $0.id == id }
        case let .vocabulary(text):
            self.presentCustomWords()
            if let index = self.boostTerms.firstIndex(where: { $0.text == text }) {
                self.editBoostTerm(at: index)
            }
        case let .punctuation(id):
            self.presentPunctuationDictionary()
            if let rule = self.punctuationRules.first(where: { $0.id == id }) {
                self.editPunctuationRule(rule)
            }
        default:
            return
        }
        self.revealTarget = nil
    }

    private func presentYourDictionary() {
        self.entries = SettingsStore.shared.customDictionaryEntries
        self.isYourDictionaryPresented = true
    }

    private func closeYourDictionary() {
        self.isYourDictionaryPresented = false
    }

    private func presentPunctuationDictionary() {
        self.punctuationPrefix = SettingsStore.shared.punctuationDictionaryPrefix
        self.punctuationRules = SettingsStore.shared.punctuationDictionaryRules
        self.formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
        self.isPunctuationInfoExpanded = false
        self.dismissFormattingActionEditor()
        self.dismissPunctuationRuleEditor()
        self.isPunctuationDictionaryPresented = true
    }

    private func closePunctuationDictionary() {
        self.savePunctuationDictionaryPrefix()
        self.isPunctuationInfoExpanded = false
        self.isPunctuationDictionaryPresented = false
    }

    private func savePunctuationDictionaryPrefix() {
        SettingsStore.shared.punctuationDictionaryPrefix = self.punctuationPrefix
        self.punctuationPrefix = SettingsStore.shared.punctuationDictionaryPrefix
    }

    private func savePunctuationRules() {
        SettingsStore.shared.punctuationDictionaryRules = self.punctuationRules
        self.punctuationRules = SettingsStore.shared.punctuationDictionaryRules
    }

    private func formattingActionRule(
        for action: SettingsStore.SpokenFormattingAction
    ) -> SettingsStore.SpokenFormattingActionRule {
        self.formattingActionRules.first { $0.action == action }
            ?? SettingsStore.SpokenFormattingActionRule(action: action, aliases: [], isEnabled: false)
    }

    private func formattingActionEnabledBinding(
        for action: SettingsStore.SpokenFormattingAction
    ) -> Binding<Bool> {
        Binding(
            get: { self.formattingActionRule(for: action).isEnabled },
            set: { isEnabled in
                guard let index = self.formattingActionRules.firstIndex(where: { $0.action == action }) else { return }
                self.formattingActionRules[index].isEnabled = isEnabled
                self.saveFormattingActionRules()
            }
        )
    }

    private func startEditingFormattingAction(_ action: SettingsStore.SpokenFormattingAction) {
        self.editingFormattingAction = action
        self.formattingActionAliasesText = self.formattingActionRule(for: action).aliases.joined(separator: "\n")
    }

    private func dismissFormattingActionEditor() {
        self.editingFormattingAction = nil
        self.formattingActionAliasesText = ""
    }

    private func saveFormattingActionAliases(_ action: SettingsStore.SpokenFormattingAction) {
        let aliases = SettingsStore.PunctuationDictionaryRule.normalizedAliases(
            self.formattingActionAliasesText.components(separatedBy: .newlines)
        )
        guard let index = self.formattingActionRules.firstIndex(where: { $0.action == action }) else { return }
        self.formattingActionRules[index] = SettingsStore.SpokenFormattingActionRule(
            action: action,
            aliases: aliases,
            isEnabled: aliases.isEmpty ? false : self.formattingActionRules[index].isEnabled
        )
        self.saveFormattingActionRules()
        self.dismissFormattingActionEditor()
    }

    private func saveFormattingActionRules() {
        SettingsStore.shared.spokenFormattingActionRules = self.formattingActionRules
        self.formattingActionRules = SettingsStore.shared.spokenFormattingActionRules
    }

    private func startAddingPunctuationRule() {
        self.editingPunctuationRuleID = nil
        self.clearPunctuationRuleFields()
        self.isPunctuationRuleEditorPresented = true
    }

    private func savePunctuationRuleIfValid() {
        guard self.canSavePunctuationRule, let symbol = self.normalizedPunctuationSymbol else { return }
        self.savePunctuationDictionaryPrefix()
        let rule = SettingsStore.PunctuationDictionaryRule(
            id: self.editingPunctuationRuleID ?? UUID(),
            aliases: self.normalizedPunctuationAliases,
            symbol: symbol
        )

        if let editingID = self.editingPunctuationRuleID,
           let index = self.punctuationRules.firstIndex(where: { $0.id == editingID })
        {
            self.punctuationRules[index] = rule
        } else {
            self.punctuationRules.insert(rule, at: 0)
        }

        self.savePunctuationRules()
        self.dismissPunctuationRuleEditor()
    }

    private func editPunctuationRule(_ rule: SettingsStore.PunctuationDictionaryRule) {
        self.editingPunctuationRuleID = rule.id
        self.punctuationAliasesText = rule.aliases.joined(separator: "\n")
        self.punctuationSymbolText = rule.symbol
        self.isPunctuationRuleEditorPresented = true
    }

    private func deletePunctuationRule(_ rule: SettingsStore.PunctuationDictionaryRule) {
        self.punctuationRules.removeAll { $0.id == rule.id }
        if self.editingPunctuationRuleID == rule.id {
            self.dismissPunctuationRuleEditor()
        }
        self.savePunctuationRules()
    }

    private func resetPunctuationDictionary() {
        self.punctuationPrefix = SettingsStore.defaultPunctuationDictionaryPrefix
        self.punctuationRules = SettingsStore.defaultPunctuationDictionaryRules
        self.formattingActionRules = SettingsStore.defaultSpokenFormattingActionRules
        self.dismissFormattingActionEditor()
        self.dismissPunctuationRuleEditor()
        self.savePunctuationDictionaryPrefix()
        self.savePunctuationRules()
        self.saveFormattingActionRules()
    }

    private func clearPunctuationRuleFields() {
        self.punctuationAliasesText = ""
        self.punctuationSymbolText = ""
    }

    private func dismissPunctuationRuleEditor() {
        self.editingPunctuationRuleID = nil
        self.clearPunctuationRuleFields()
        self.isPunctuationRuleEditorPresented = false
    }

    private func presentCustomWords() {
        self.loadBoostTerms()
        self.dismissBoostTermEditor()
        self.isCustomWordsPresented = true
    }

    private func closeCustomWords() {
        self.dismissBoostTermEditor()
        self.isCustomWordsPresented = false
    }

    private func startAddingBoostTerm() {
        self.editingBoostTermIndex = nil
        self.clearBoostTermFields()
        self.isBoostWordEditorPresented = true
    }

    private func editBoostTerm(at index: Int) {
        guard self.boostTerms.indices.contains(index) else { return }
        let term = self.boostTerms[index]
        self.editingBoostTermIndex = index
        self.boostTermText = term.text
        self.boostTermStrength = BoostStrengthPreset.nearest(for: term.weight ?? BoostStrengthPreset.balanced.weight)
        self.isBoostWordEditorPresented = true
    }

    private func saveBoostTermIfValid() {
        guard self.canSaveBoostTerm else { return }
        let updatedTerm = ParakeetVocabularyStore.VocabularyConfig.Term(
            text: self.normalizedBoostTermText,
            weight: self.boostTermStrength.weight,
            aliases: []
        )

        if let index = self.editingBoostTermIndex,
           self.boostTerms.indices.contains(index)
        {
            self.boostTerms[index] = ParakeetVocabularyStore.VocabularyConfig.Term(
                text: updatedTerm.text,
                weight: updatedTerm.weight,
                aliases: self.boostTerms[index].aliases
            )
        } else {
            self.boostTerms.append(updatedTerm)
        }

        self.saveBoostTerms()
        self.dismissBoostTermEditor()
    }

    private func clearBoostTermFields() {
        self.boostTermText = ""
        self.boostTermStrength = .balanced
    }

    private func dismissBoostTermEditor() {
        self.editingBoostTermIndex = nil
        self.clearBoostTermFields()
        self.isBoostWordEditorPresented = false
    }

    private func toggleAutomaticTraining() async {
        if self.isAutomaticTrainingEnabled {
            await self.pauseAutomaticTraining()
            return
        }
        await self.startAutomaticTrainingIfIdle()
    }

    private func pauseAutomaticTraining() async {
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false
        if self.isTrainingRecording {
            await self.stopTrainingSample()
        }
    }

    private func startAutomaticTrainingIfIdle() async {
        guard !self.isAutomaticTrainingEnabled, !self.isTrainingStarting,
              !self.isTrainingRecording, !self.isTrainingProcessing, !self.trainingRestart.isWaiting
        else { return }
        if self.canRetryTrainingAfterMaximum {
            self.resetTrainingVerificationAttempts()
        }
        guard self.canRecordTrainingSample else { return }
        self.isAutomaticTrainingEnabled = true
        await self.startTrainingSample()
    }

    private func startTrainingSample() async {
        guard self.isAutomaticTrainingEnabled, self.canRecordTrainingSample else {
            self.isAutomaticTrainingEnabled = false
            return
        }
        self.isTrainingActive = true
        self.trainingHasError = false
        self.trainingStatusMessage = ""
        self.trainingStopRequestedDuringStart = false
        self.isTrainingStarting = true
        self.isTrainingRecording = true

        await self.asr.start(forDictionaryTraining: true, requiresPronunciation: false)
        self.isTrainingStarting = false
        if !self.asr.isRunning {
            self.isTrainingRecording = false
            self.trainingStopRequestedDuringStart = false
            self.isAutomaticTrainingEnabled = false
            self.trainingHasError = true
            self.trainingStatusMessage = String(localized: "Не удалось начать запись. Проверьте доступ к микрофону и попробуйте ещё раз.", locale: AppLanguage.current.locale)
            return
        }

        if self.trainingStopRequestedDuringStart {
            await self.finishTrainingSampleStop()
            return
        }
        DictionaryTrainingEndpointMonitor.shared.start(asr: self.asr) {
            self.handleAutomaticTrainingSpeechEnd()
        }
    }

    private func stopTrainingSample() async {
        DictionaryTrainingEndpointMonitor.shared.stop()
        guard self.isTrainingRecording else { return }
        guard !self.trainingStopRequestedDuringStart else { return }

        guard !self.isTrainingStarting, self.asr.isRunning else {
            self.trainingStopRequestedDuringStart = true
            self.trainingHasError = false
            self.trainingStatusMessage = String(localized: "Остановка…", locale: AppLanguage.current.locale)
            return
        }

        await self.finishTrainingSampleStop()
    }

    /// Our own stop clears `isTrainingRecording` before the recorder stops, so reaching here with it
    /// still set means something else ended the capture, such as Escape. Leave the screen idle.
    private func handleTrainingCaptureEndedElsewhere() {
        guard self.isTrainingRecording, !self.isTrainingStarting, !self.isTrainingProcessing else { return }
        DictionaryTrainingEndpointMonitor.shared.stop()
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false
        self.isTrainingRecording = false
        self.trainingStopRequestedDuringStart = false
        self.trainingHasError = true
        self.trainingStatusMessage = String(localized: "Запись остановлена. Чтобы продолжить, начните запись снова.", locale: AppLanguage.current.locale)
        DebugLogger.shared.info("DICTIONARY_TRAINING capture ended outside the editor; returning to idle", source: "CustomDictionary")
    }

    private func handleAutomaticTrainingSpeechEnd() {
        guard self.isAutomaticTrainingEnabled, self.isTrainingRecording else { return }
        Task { await self.stopTrainingSample() }
    }

    private func finishTrainingSampleStop() async {
        guard self.isTrainingRecording else { return }
        DictionaryTrainingEndpointMonitor.shared.stop()
        self.isTrainingRecording = false
        self.isTrainingStarting = false
        self.trainingStopRequestedDuringStart = false
        self.isTrainingProcessing = true
        self.trainingHasError = false
        self.trainingStatusMessage = ""

        let pronunciationGeneration = DictionaryMatcherExperiment.generation
        let transcript = await self.asr.stop(forDictionaryTraining: true, captureDictionaryPronunciation: self.activePronunciationMatching)
        self.isTrainingProcessing = false
        guard !CustomDictionaryTrainingMerge.isOversizedResponse(transcript, intendedReplacement: self.normalizedTrainingReplacement) else {
            self.isAutomaticTrainingEnabled = false
            self.trainingHasError = true
            self.trainingStatusMessage = String(localized: "Слишком длинно. Скажите только «\(self.normalizedTrainingReplacement)» и сделайте паузу. Эта попытка не сохранена.", locale: AppLanguage.current.locale)
            return
        }
        var capturedEnrollment: PronunciationEnrollmentCapture?
        if self.activePronunciationMatching,
           DictionaryMatcherExperiment.generation == pronunciationGeneration,
           CustomDictionaryTrainingMerge.normalizedTrigger(transcript) != nil,
           let enrollment = self.asr.lastDictionaryTrainingResult?.pronunciationEnrollment
        {
            self.trainingPronunciationEnrollments.append(enrollment)
            capturedEnrollment = enrollment
        }
        self.addTrainingVariant(from: transcript, enrollment: capturedEnrollment)
        if self.trainingHasError {
            self.isAutomaticTrainingEnabled = false
            return
        }
        if self.trainingFinalOutputIsReady || self.trainingAlreadyCorrectWithoutReplacement {
            self.isAutomaticTrainingEnabled = false
            self.wizardStep = .review
        }
        self.continueAutomaticTrainingIfNeeded()
    }

    private var canContinueAutomaticTraining: Bool {
        NSApp.isActive && self.isAutomaticTrainingEnabled && !self.trainingFinalOutputIsReady &&
            !self.trainingAlreadyCorrectWithoutReplacement &&
            self.trainingSampleCount < CustomDictionaryTrainingMerge.maxSamples
    }

    private func continueAutomaticTrainingIfNeeded() {
        guard self.canContinueAutomaticTraining else {
            self.trainingRestart.cancel()
            self.isAutomaticTrainingEnabled = false
            return
        }
        self.trainingRestart.schedule(canContinue: {
            guard self.canContinueAutomaticTraining else {
                self.isAutomaticTrainingEnabled = false
                return false
            }
            return true
        }) {
            await self.startTrainingSample()
        }
    }

    private func resetTrainingVerificationAttempts() {
        self.trainingSampleCount = 0
        self.trainingAttempts = []
        self.trainingAttemptEnrollments = []
        self.lastTrainingOutput = ""
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.trainingStatusMessage = ""
        self.trainingHasError = false
    }

    private func addTrainingVariant(from transcript: String, enrollment: PronunciationEnrollmentCapture? = nil) {
        guard let detected = CustomDictionaryTrainingMerge.normalizedTrigger(transcript) else {
            self.lastTrainingOutput = ""
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
            self.trainingHasError = true
            self.trainingStatusMessage = String(localized: "Ничего не слышно. Попробуйте ещё раз.", locale: AppLanguage.current.locale)
            return
        }

        self.lastTrainingOutput = detected
        self.trainingSampleCount = min(self.trainingSampleCount + 1, CustomDictionaryTrainingMerge.maxSamples)
        self.trainingAttempts = Array((self.trainingAttempts + [detected]).suffix(CustomDictionaryTrainingMerge.maxSamples))
        self.trainingAttemptEnrollments = Array((self.trainingAttemptEnrollments + [enrollment]).suffix(CustomDictionaryTrainingMerge.maxSamples))

        if detected.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame {
            self.lastTrainingOutputIsCovered = true
            self.consecutiveCoveredCaptures += 1
            self.trainingHasError = false
            if self.consecutiveCoveredCaptures >= CustomDictionaryTrainingMerge.readyCoveredCount {
                self.trainingStatusMessage = self.trainingVariants.isEmpty
                    ? String(localized: "Уже распознаётся правильно. Замена не нужна.", locale: AppLanguage.current.locale)
                    : String(localized: "Готово. Добавьте замену, когда будете готовы.", locale: AppLanguage.current.locale)
            } else {
                self.trainingStatusMessage = String(localized: "Распознано. Ещё пару раз.", locale: AppLanguage.current.locale)
            }
            return
        }

        let wasAlreadyCaptured = self.trainingVariants.contains { $0.caseInsensitiveCompare(detected) == .orderedSame }
        let wasAlreadySaved = self.savedDictionaryCovers(detected)

        if wasAlreadyCaptured || wasAlreadySaved {
            self.lastTrainingOutputIsCovered = true
            self.consecutiveCoveredCaptures += 1
            self.trainingHasError = false
            if self.consecutiveCoveredCaptures >= CustomDictionaryTrainingMerge.readyCoveredCount {
                self.trainingStatusMessage = String(localized: "Готово. Добавьте замену, когда будете готовы.", locale: AppLanguage.current.locale)
            } else if wasAlreadySaved {
                self.trainingStatusMessage = String(localized: "Уже есть в вашем словаре.", locale: AppLanguage.current.locale)
            } else {
                self.trainingStatusMessage = String(localized: "Уже записано. Ещё пару раз.", locale: AppLanguage.current.locale)
            }
            return
        }

        guard self.trainingVariants.count < CustomDictionaryTrainingMerge.maxSamples else {
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
            self.trainingHasError = false
            self.trainingStatusMessage = String(localized: "Записей слишком много. Сохраните слово или удалите вариант.", locale: AppLanguage.current.locale)
            return
        }

        self.trainingVariants.append(detected)
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.trainingHasError = false
        if self.trainingSampleCount >= CustomDictionaryTrainingMerge.maxSamples || self.trainingVariants.count >= CustomDictionaryTrainingMerge.maxSamples {
            self.trainingStatusMessage = String(localized: "Записей слишком много. Сохраните слово или удалите вариант.", locale: AppLanguage.current.locale)
        } else {
            self.trainingStatusMessage = String(localized: "Записан новый вариант. Добавьте замену, чтобы его учесть.", locale: AppLanguage.current.locale)
        }
    }

    private func addTrainedReplacement() async {
        guard !Task.isCancelled, !self.isTrainingRecording, !self.isTrainingProcessing,
              self.canAddTrainedReplacement || self.trainingAlreadyCorrectWithoutReplacement else { return }
        if self.trainingAlreadyCorrectWithoutReplacement {
            self.trainingHasError = true
            self.trainingStatusMessage = String(localized: "mVoice уже распознаёт это слово. Ничего нового не сохранено.", locale: AppLanguage.current.locale)
            return
        }
        self.isTrainingProcessing = true
        let saveID = UUID()
        self.trainingSaveID = saveID
        defer {
            if self.trainingSaveID == saveID {
                self.trainingSaveID = nil
                self.isTrainingProcessing = false
            }
        }
        let replacementText = self.normalizedTrainingReplacement
        let enrollments = self.trainingPronunciationEnrollments
        let savePronunciation = self.trainingProgress.pronunciationReady
        let pronunciationGeneration = DictionaryMatcherExperiment.generation
        let filtered = await VoiceTrainingAliasFilter.filter(self.trainingVariants, manuallyConfirmed: self.manualTrainingSpellings)
        guard self.trainingSaveID == saveID, !Task.isCancelled else { return }
        DebugLogger.shared.info(
            "VOICE_TRAINING_ALIAS_FILTER accepted=\(filtered.accepted.count) rejected=\(filtered.rejected.count)",
            source: "CustomDictionary"
        )
        guard savePronunciation || !filtered.accepted.isEmpty else {
            self.trainingHasError = true
            self.trainingStatusMessage = filtered.rejectionMessage
            return
        }

        let originalEntries = SettingsStore.shared.customDictionaryEntries
        let updatedEntries = CustomDictionaryTrainingMerge.mergedEntries(
            current: originalEntries,
            replacement: replacementText,
            triggers: filtered.accepted,
            savePronunciation: savePronunciation
        )
        guard savePronunciation || updatedEntries != originalEntries else {
            self.trainingHasError = true
            self.trainingStatusMessage = String(localized: "Эти варианты уже учтены. Ничего нового не сохранено.", locale: AppLanguage.current.locale)
            return
        }
        let entry = updatedEntries.first {
            $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame
        }
        if savePronunciation, let entry, let modelKey = enrollments.first?.modelKey {
            do {
                try await PronunciationDictionaryStore.shared.upsert(
                    dictionaryEntryID: entry.id,
                    label: replacementText,
                    modelKey: modelKey,
                    enrollments: enrollments,
                    automaticMatchingEnabled: true,
                    canPersist: {
                        DictionaryMatcherExperiment.sharedFeaturesEnabled &&
                            DictionaryMatcherExperiment.generation == pronunciationGeneration &&
                            SettingsStore.shared.customDictionaryEntries == originalEntries
                    }
                )
            } catch {
                guard self.trainingSaveID == saveID, !Task.isCancelled else { return }
                self.trainingHasError = true
                self.trainingStatusMessage = SettingsStore.shared.customDictionaryEntries == originalEntries
                    ? String(localized: "Не удалось сохранить голосовой профиль. Попробуйте ещё раз.", locale: AppLanguage.current.locale)
                    : String(localized: "Словарь изменился во время сохранения. Попробуйте ещё раз.", locale: AppLanguage.current.locale)
                DebugLogger.shared.error(
                    "Failed to save pronunciation profile: \(error.localizedDescription)",
                    source: "PronunciationMatching"
                )
                return
            }
        }
        guard self.trainingSaveID == saveID, !Task.isCancelled else { return }
        // Profile persistence suspends this view. Never publish a snapshot over a newer
        // manual edit, import, or deletion; keep the recordings available for a retry.
        guard SettingsStore.shared.customDictionaryEntries == originalEntries else {
            self.trainingHasError = true
            self.trainingStatusMessage = String(localized: "Словарь изменился во время сохранения. Попробуйте ещё раз.", locale: AppLanguage.current.locale)
            return
        }
        self.entries = updatedEntries
        self.saveEntries()
        self.resetTraining()
        self.wizardStep = .saved
    }

    /// Drops one recorded attempt: its voice capture, and the variant it produced unless
    /// another attempt heard the same thing or the variant was typed by hand.
    private func removeTrainingAttempt(at index: Int) {
        guard !self.trainingIsBusy, self.trainingAttempts.indices.contains(index) else { return }
        let text = self.trainingAttempts.remove(at: index)
        if self.trainingAttemptEnrollments.indices.contains(index),
           let enrollment = self.trainingAttemptEnrollments.remove(at: index),
           let stored = self.trainingPronunciationEnrollments.firstIndex(of: enrollment)
        {
            self.trainingPronunciationEnrollments.remove(at: stored)
        }
        self.trainingSampleCount = max(0, self.trainingSampleCount - 1)
        let heardElsewhere = self.trainingAttempts.contains { $0.caseInsensitiveCompare(text) == .orderedSame }
        if !heardElsewhere, !self.manualTrainingSpellings.contains(text) {
            self.trainingVariants.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        }
        self.lastTrainingOutput = self.trainingAttempts.last ?? ""
        self.consecutiveCoveredCaptures = 0
        self.trainingHasError = false
        self.trainingStatusMessage = ""
        self.refreshLastTrainingCoverage()
    }

    private func removeTrainingVariant(_ variant: String) {
        guard !self.isManualEntryBlocked else { return }
        self.trainingVariants.removeAll { $0 == variant }
        self.manualTrainingSpellings.remove(variant)
        self.refreshLastTrainingCoverage()
    }

    private func addManualTrainingSpelling(_ spelling: String) -> String? {
        guard !self.isManualEntryBlocked else { return String(localized: "Поставьте обучение на паузу, чтобы менять варианты.", locale: AppLanguage.current.locale) }
        guard self.trainingVariants.count < CustomDictionaryTrainingMerge.maxSamples else { return String(localized: "Удалите один вариант, чтобы добавить новый.", locale: AppLanguage.current.locale) }
        guard let normalized = CustomDictionaryTrainingMerge.normalizedTrigger(spelling) else { return String(localized: "Введите вариант, который mVoice пишет неправильно.", locale: AppLanguage.current.locale) }
        guard normalized.count <= 160 else { return String(localized: "Не больше 160 символов.", locale: AppLanguage.current.locale) }
        guard normalized.caseInsensitiveCompare(self.normalizedTrainingReplacement) != .orderedSame else { return String(localized: "Это и есть правильное написание.", locale: AppLanguage.current.locale) }
        guard !self.trainingVariants.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) else { return String(localized: "Этот вариант уже есть в списке.", locale: AppLanguage.current.locale) }
        guard !self.allExistingTriggers().contains(normalized) else { return String(localized: "Этот вариант уже относится к другому слову.", locale: AppLanguage.current.locale) }
        self.trainingVariants.append(normalized)
        self.manualTrainingSpellings.insert(normalized)
        self.refreshLastTrainingCoverage()
        return nil
    }

    private func refreshLastTrainingCoverage() {
        guard !self.lastTrainingOutput.isEmpty else {
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
            return
        }

        let matchesReplacement = self.lastTrainingOutput.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame
        let isStillCaptured = self.trainingVariants.contains {
            $0.caseInsensitiveCompare(self.lastTrainingOutput) == .orderedSame
        }

        if matchesReplacement || isStillCaptured || self.savedDictionaryCovers(self.lastTrainingOutput) {
            self.lastTrainingOutputIsCovered = true
        } else {
            self.lastTrainingOutputIsCovered = false
            self.consecutiveCoveredCaptures = 0
        }
    }

    private func resetTraining(statusMessage: String = String(localized: "Введите правильное написание.", locale: AppLanguage.current.locale), keepingWord: Bool = false) {
        self.trainingRestart.cancel()
        self.trainingSaveID = nil
        self.isAutomaticTrainingEnabled = false
        DictionaryTrainingEndpointMonitor.shared.stop()
        if !keepingWord { self.trainingReplacement = "" }
        self.trainingVariants = []
        self.manualTrainingSpellings = []
        self.trainingPronunciationEnrollments = []
        self.trainingSampleCount = 0
        self.trainingAttempts = []
        self.trainingAttemptEnrollments = []
        self.lastTrainingOutput = ""
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.trainingStatusMessage = statusMessage
        self.trainingHasError = false
        self.isTrainingActive = false
        self.isTrainingStarting = false
        self.isTrainingRecording = false
        self.trainingStopRequestedDuringStart = false
        self.isTrainingProcessing = false
    }

    private func handleTrainingReplacementChange(oldValue: String, newValue: String) {
        let oldKey = CustomDictionaryTrainingMerge.normalizedReplacement(oldValue).lowercased()
        let newKey = CustomDictionaryTrainingMerge.normalizedReplacement(newValue).lowercased()
        guard oldKey != newKey else { return }
        self.trainingRestart.cancel()
        self.isAutomaticTrainingEnabled = false

        if self.trainingSaveID != nil {
            self.trainingSaveID = nil
            self.isTrainingProcessing = false
        }

        if self.editingEntryID == nil {
            self.trainingVariants = self.existingTrainingVariants(for: newValue)
            self.manualTrainingSpellings = []
        }
        self.trainingPronunciationEnrollments = []
        self.trainingSampleCount = 0
        self.trainingAttempts = []
        self.trainingAttemptEnrollments = []
        self.lastTrainingOutput = ""
        self.lastTrainingOutputIsCovered = false
        self.consecutiveCoveredCaptures = 0
        self.isTrainingActive = false
        if newKey.isEmpty {
            self.trainingStatusMessage = String(localized: "Введите правильное написание.", locale: AppLanguage.current.locale)
        } else if self.trainingVariants.isEmpty {
            self.trainingStatusMessage = ""
        } else {
            self.trainingStatusMessage = String(localized: "Загружено сохранённых вариантов: \(self.trainingVariants.count).", locale: AppLanguage.current.locale)
        }
        self.trainingHasError = false
    }

    private func existingTrainingVariants(for replacement: String) -> [String] {
        let replacementText = CustomDictionaryTrainingMerge.normalizedReplacement(replacement)
        guard !replacementText.isEmpty else { return [] }

        let triggers = self.entries
            .filter { $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame }
            .flatMap(\.triggers)

        return CustomDictionaryTrainingMerge.normalizedTriggers(
            from: triggers,
            intendedReplacement: replacementText
        )
    }

    private func savedDictionaryCovers(_ trigger: String) -> Bool {
        guard let triggerKey = CustomDictionaryTrainingMerge.normalizedTrigger(trigger),
              !self.normalizedTrainingReplacement.isEmpty
        else {
            return false
        }

        return self.entries.contains { entry in
            entry.replacement.caseInsensitiveCompare(self.normalizedTrainingReplacement) == .orderedSame &&
                entry.triggers.contains { savedTrigger in
                    guard let savedKey = CustomDictionaryTrainingMerge.normalizedTrigger(savedTrigger) else { return false }
                    return savedKey == triggerKey
                }
        }
    }

    private func showReplacementConfirmation(title: String, detail: String) {
        let confirmation = ReplacementConfirmation(title: title, detail: detail)
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)

        withAnimation(self.reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.78)) {
            self.replacementConfirmation = confirmation
        }

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_650_000_000)
            guard self.replacementConfirmation?.id == confirmation.id else { return }
            withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.16)) {
                self.replacementConfirmation = nil
            }
        }
    }

    private func loadBoostTerms() {
        do {
            self.boostTerms = try ParakeetVocabularyStore.shared.loadUserBoostTerms()
            self.boostStatusMessage = String(localized: "Загружено своих слов: \(self.boostTerms.count).", locale: AppLanguage.current.locale)
            self.boostHasError = false
        } catch {
            self.boostTerms = []
            self.boostStatusMessage = String(localized: "Не удалось загрузить свои слова: \(error.localizedDescription)", locale: AppLanguage.current.locale)
            self.boostHasError = true
        }
    }

    private func saveBoostTerms() {
        do {
            try ParakeetVocabularyStore.shared.saveUserBoostTerms(self.boostTerms)
            self.boostStatusMessage = String(localized: "Сохранено своих слов: \(self.boostTerms.count).", locale: AppLanguage.current.locale)
            self.boostHasError = false
        } catch {
            self.boostStatusMessage = String(localized: "Не удалось сохранить свои слова: \(error.localizedDescription)", locale: AppLanguage.current.locale)
            self.boostHasError = true
        }
    }

    private func exportDictionary() {
        do {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = DictionaryTransferService.shared.suggestedFilename()

            guard panel.runModal() == .OK, let url = panel.url else { return }

            let document = try DictionaryTransferService.shared.makeExportDocument()
            let data = try DictionaryTransferService.shared.encode(document)
            try data.write(to: url, options: .atomic)

            self.presentInfoAlert(
                title: String(localized: "Словарь экспортирован", locale: AppLanguage.current.locale),
                message: String(localized: "Сохранено замен: \(document.replacements.count), своих слов: \(document.customWords.count).", locale: AppLanguage.current.locale)
            )
        } catch {
            self.presentErrorAlert(title: String(localized: "Не удалось экспортировать словарь", locale: AppLanguage.current.locale), message: error.localizedDescription)
        }
    }

    private func importDictionary() {
        do {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [.json]

            guard panel.runModal() == .OK, let url = panel.url else { return }

            let data = try Data(contentsOf: url)
            let document = try DictionaryTransferService.shared.decode(data)
            guard let mode = self.confirmDictionaryImport(document) else { return }

            let summary = try DictionaryTransferService.shared.restore(document, mode: mode)
            self.entries = SettingsStore.shared.customDictionaryEntries
            self.loadBoostTerms()

            self.presentInfoAlert(
                title: String(localized: "Словарь импортирован", locale: AppLanguage.current.locale),
                message: String(localized: "Теперь в словаре замен: \(summary.replacementCount), своих слов: \(summary.customWordCount).", locale: AppLanguage.current.locale)
            )
        } catch {
            self.presentErrorAlert(title: String(localized: "Не удалось импортировать словарь", locale: AppLanguage.current.locale), message: error.localizedDescription)
        }
    }

    private func confirmDictionaryImport(_ document: DictionaryTransferDocument) -> DictionaryTransferImportMode? {
        let confirm = NSAlert()
        confirm.messageText = String(localized: "Импортировать этот словарь?", locale: AppLanguage.current.locale)
        confirm.informativeText = String(localized: """
        Найдено замен: \(document.replacements.count), своих слов: \(document.customWords.count).

        «Объединить» добавит их к текущему словарю. «Заменить» сначала очистит текущий словарь.
        """, locale: AppLanguage.current.locale)
        confirm.alertStyle = .warning
        confirm.addButton(withTitle: String(localized: "Объединить", locale: AppLanguage.current.locale))
        confirm.addButton(withTitle: String(localized: "Заменить", locale: AppLanguage.current.locale))
        confirm.addButton(withTitle: String(localized: "Отменить", locale: AppLanguage.current.locale))

        switch confirm.runModal() {
        case .alertFirstButtonReturn:
            return .merge
        case .alertSecondButtonReturn:
            return .replace
        default:
            return nil
        }
    }

    private func presentInfoAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.runModal()
    }

    private func presentErrorAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.runModal()
    }

    private func deleteBoostTerm(at index: Int) {
        guard self.boostTerms.indices.contains(index) else { return }
        self.boostTerms.remove(at: index)
        if self.editingBoostTermIndex == index {
            self.dismissBoostTermEditor()
        } else if let editingIndex = self.editingBoostTermIndex, index < editingIndex {
            self.editingBoostTermIndex = editingIndex - 1
        }
        self.saveBoostTerms()
    }

    private func deleteEntry(_ entry: SettingsStore.CustomDictionaryEntry) {
        self.entries.removeAll { $0.id == entry.id }
        self.saveEntries()
        Task {
            try? await PronunciationDictionaryStore.shared.delete(dictionaryEntryID: entry.id)
        }
    }

    /// Returns all existing trigger words for duplicate detection
    private func allExistingTriggers(excluding entryId: UUID? = nil) -> Set<String> {
        var triggers = Set<String>()
        for entry in self.entries where entry.id != entryId {
            for trigger in entry.triggers {
                triggers.insert(trigger.lowercased())
            }
        }
        return triggers
    }

    private func existingBoostTerms(excludingIndex: Int? = nil) -> Set<String> {
        var terms: Set<String> = []
        for (index, term) in self.boostTerms.enumerated() where index != excludingIndex {
            terms.insert(term.text.lowercased())
        }
        return terms
    }
}

private extension CustomDictionaryView {
    var asr: ASRService { self.appServices.asr }

    var trainedReplacementButtonTitle: String {
        self.activePronunciationMatching ? String(localized: "Сохранить слово", locale: AppLanguage.current.locale)
            : (self.trainingAlreadyCorrectWithoutReplacement ? String(localized: "Нечего сохранять", locale: AppLanguage.current.locale) : String(localized: "Добавить замену", locale: AppLanguage.current.locale))
    }

    var shouldEmphasizeTrainedReplacementButton: Bool {
        self.trainingFinalOutputIsReady && self.canAddTrainedReplacement
    }

    func trainingInstruction(number: Int, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.accent)
                .frame(width: 16, alignment: .center)

            Text(text)
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.secondaryText)
        }
    }

    func handlePronunciationMatchingChange(enabled: Bool) {
        self.trainingRestart.cancel()
        SettingsStore.shared.pronunciationMatchingEnabled = enabled
        self.isAutomaticTrainingEnabled = false
        DictionaryTrainingEndpointMonitor.shared.stop()
        self.trainingVariants = self.existingTrainingVariants(for: self.trainingReplacement)
        self.manualTrainingSpellings = []
        self.trainingPronunciationEnrollments = []
        self.resetTrainingVerificationAttempts()
        self.trainingStatusMessage = self.normalizedTrainingReplacement.isEmpty
            ? String(localized: "Введите правильное написание.", locale: AppLanguage.current.locale)
            : ""
    }
}

private struct DictionaryInputChrome: ViewModifier {
    let minHeight: CGFloat

    @Environment(\.theme) private var theme
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .focused(self.$isFocused)
            .dictionaryDictationInput(focused: self.isFocused)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: self.minHeight)
            .background(self.background)
            .contentShape(RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous))
    }

    @Environment(\.colorScheme) private var colorScheme

    /// Same look as MVTextFieldStyle: white field with a hairline, no focus ring.
    private var background: some View {
        let dark = self.colorScheme == .dark
        return RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
            .fill(dark ? Color.white.opacity(0.07) : Color.white)
            .overlay(
                RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                    .strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5)
            )
    }
}

private extension View {
    func dictionaryInputChrome(minHeight: CGFloat = 34) -> some View {
        self.modifier(DictionaryInputChrome(minHeight: minHeight))
    }

    func dismissTextFocusOnBackgroundTap() -> some View {
        self.background(DictionaryFocusDismissMonitor())
    }
}

private struct DictionaryFocusDismissMonitor: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        FocusDismissView()
    }

    func updateNSView(_: NSView, context _: Context) {}

    private final class FocusDismissView: NSView {
        private var eventMonitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            self.removeEventMonitor()
            guard self.window != nil else { return }

            self.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let contentView = self.window?.contentView
                let location = contentView?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                let hitView = contentView?.hitTest(location)
                if !self.isTextInput(hitView) {
                    self.window?.makeFirstResponder(nil)
                }
                return event
            }
        }

        deinit {
            self.removeEventMonitor()
        }

        private func isTextInput(_ view: NSView?) -> Bool {
            var candidate = view
            while let current = candidate {
                if current is NSTextField || current is NSTextView {
                    return true
                }
                candidate = current.superview
            }
            return false
        }

        private func removeEventMonitor() {
            guard let eventMonitor else { return }
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}

private enum DictionaryTrainingCopy {
    static func target(for normalizedTarget: String) -> String {
        normalizedTarget.isEmpty ? String(localized: "слово", locale: AppLanguage.current.locale) : "«\(normalizedTarget)»"
    }

    static func composerDetail(mode: DictionaryComposerMode, target: String) -> String {
        mode == .train && target != String(localized: "слово", locale: AppLanguage.current.locale) ? String(localized: "Произнесите \(target), чтобы научить mVoice.", locale: AppLanguage.current.locale) : mode.detail
    }

    static func readinessCaption(
        target: String,
        isAlreadyCorrect: Bool,
        isReady: Bool,
        usesVoiceMatching: Bool
    ) -> String {
        if isAlreadyCorrect {
            return String(localized: "Замена не нужна: mVoice уже знает \(target).", locale: AppLanguage.current.locale)
        }
        if isReady {
            return usesVoiceMatching
                ? String(localized: "Есть 3 записи. Сохраните и проверьте \(target) в предложении.", locale: AppLanguage.current.locale)
                : String(localized: "Готово: исправление срабатывает в последних 3 записях.", locale: AppLanguage.current.locale)
        }
        return usesVoiceMatching
            ? String(localized: "Произнесите \(target) 3 раза, чтобы записать произношение.", locale: AppLanguage.current.locale)
            : String(localized: "Повторяйте, пока 3 записи подряд не обойдутся без новых исправлений.", locale: AppLanguage.current.locale)
    }
}

private enum DictionaryComposerMode: CaseIterable, Identifiable {
    case train
    case manual

    var id: Self { self }

    var title: String {
        switch self {
        case .train:
            return String(localized: "Обучить голосом", locale: AppLanguage.current.locale)
        case .manual:
            return String(localized: "Добавить вручную", locale: AppLanguage.current.locale)
        }
    }

    var systemImage: String {
        switch self {
        case .train:
            return "mic.fill"
        case .manual:
            return "keyboard"
        }
    }

    var detail: String {
        switch self {
        case .train:
            return String(localized: "Произнесите слово, чтобы научить mVoice.", locale: AppLanguage.current.locale)
        case .manual:
            return String(localized: "Введите неверно распознанный текст и нужное написание.", locale: AppLanguage.current.locale)
        }
    }
}

private struct DictionaryComposerModeTab: View {
    let mode: DictionaryComposerMode
    let isSelected: Bool
    let isDisabled: Bool
    let action: () -> Void

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        Button(action: self.action) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Image(systemName: self.mode.systemImage)
                    .font(.mvSystem(size: 12, weight: .semibold))
                Text(self.mode.title)
                    .font(self.theme.typography.bodySmallStrong)
            }
            .foregroundStyle(self.foreground)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 30)
            .padding(.horizontal, self.theme.metrics.spacing.md)
            .background(self.background)
            .contentShape(RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(self.isDisabled)
        .opacity(self.isDisabled ? 0.55 : 1)
        .onHover { hovering in
            guard !self.reduceMotion else {
                self.isHovered = hovering
                return
            }
            withAnimation(.easeOut(duration: 0.14)) {
                self.isHovered = hovering
            }
        }
        .accessibilityAddTraits(self.isSelected ? .isSelected : [])
    }

    private var foreground: Color {
        self.isSelected ? Color.white : self.theme.palette.primaryText
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
            .fill(
                self.isSelected
                    ? self.theme.palette.accent
                    : (self.isHovered
                        ? self.theme.palette.accent.opacity(0.1)
                        : self.theme.palette.cardBackground.opacity(0.5))
            )
            .overlay(
                RoundedRectangle(cornerRadius: self.theme.metrics.corners.sm, style: .continuous)
                    .stroke(
                        self.isSelected || self.isHovered
                            ? self.theme.palette.accent
                            : self.theme.palette.primaryText.opacity(0.22),
                        lineWidth: self.isSelected || self.isHovered ? 1.25 : 1
                    )
            )
    }
}

enum CustomDictionaryManualEntry {
    static func normalizedTrigger(_ text: String) -> String? {
        let trigger = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trigger.isEmpty ? nil : trigger
    }

    static func normalizedTriggers(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        var triggers: [String] = []
        triggers.reserveCapacity(values.count)

        for value in values {
            guard let trigger = self.normalizedTrigger(value), !seen.contains(trigger) else { continue }
            seen.insert(trigger)
            triggers.append(trigger)
        }

        return triggers
    }

    static func normalizedDraftTriggers(_ text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.allSatisfy({ $0 == "," || $0.isWhitespace }) {
            return self.normalizedTriggers([trimmed])
        }

        return self.normalizedTriggers(trimmed.split(separator: ",").map(String.init))
    }

    /// A replacement that is entirely whitespace (e.g. a pasted newline or space)
    /// is a deliberate payload — keep it verbatim instead of trimming it to empty.
    static func sanitizedReplacement(_ text: String) -> String {
        SettingsStore.CustomDictionaryEntry.sanitizedReplacement(text)
    }

    /// Whitespace-only replacements render as invisible/blank text, so show
    /// them as symbols (⏎ ␣ ⇥) in previews and entry rows.
    static func replacementDisplayText(_ replacement: String) -> String {
        guard !replacement.isEmpty, replacement.allSatisfy(\.isWhitespace) else { return replacement }
        return replacement.map { character -> String in
            if character.isNewline {
                return "⏎"
            }
            if character == "\t" {
                return "⇥"
            }
            return "␣"
        }.joined()
    }
}

nonisolated enum DictionaryPronunciationRevisionPolicy {
    /// Pure UI snapshot: no file access, settings writes or background re-encoding.
    static func notice(
        profiles: [PronunciationDictionaryProfile],
        descriptor: ParakeetSpeechModelCatalog.Descriptor,
        entryIDs: Set<UUID>
    ) -> String? {
        guard descriptor.variant != .v2 && descriptor.variant != .v3 else { return nil }
        let current = Set(profiles.filter {
            ParakeetSpeechModelCatalog.sharesPronunciationFamily($0.modelKey, with: descriptor.pronunciationModelKey) && $0.isEligibleForMatching
        }.map(\.dictionaryEntryID))
        let outdated = profiles.filter {
            entryIDs.contains($0.dictionaryEntryID) && !current.contains($0.dictionaryEntryID)
                && ($0.modelKey == descriptor.modelID || $0.modelKey.hasPrefix(descriptor.modelID + ":sha256:"))
                && $0.modelKey != descriptor.pronunciationModelKey
        }
        let labels = Array(Set(outdated.map(\.label))).sorted()
        guard !labels.isEmpty else { return nil }
        let words = labels.prefix(3).joined(separator: ", ")
        let additional = labels.count > 3 ? String(localized: " и ещё \(labels.count - 3)", locale: AppLanguage.current.locale) : ""
        return String(localized: "Записи произношения для \(words)\(additional) нужно переписать для обновлённой модели \(descriptor.displayName). Ваши слова и исправления текста сохранены.", locale: AppLanguage.current.locale)
    }
}

enum PronunciationProfileEditPolicy {
    static func shouldDiscardProfile(previousReplacement: String, updatedReplacement: String) -> Bool {
        previousReplacement.caseInsensitiveCompare(updatedReplacement) != .orderedSame
    }
}

/// Spelling examples are useful even when voice enrollment is missing or incomplete.
struct DictionaryTrainingProgress {
    let spellingCount: Int
    let pronunciationCount: Int
    let pronunciationEnabled: Bool

    var spellingReady: Bool { self.spellingCount >= CustomDictionaryTrainingMerge.readyCoveredCount }
    var pronunciationReady: Bool {
        self.pronunciationEnabled && self.pronunciationCount >= CustomDictionaryTrainingMerge.readyCoveredCount
    }

    func spellingAlreadyCorrect(variants: [String], lastOutput: String, target: String) -> Bool {
        self.spellingReady && variants.isEmpty && !lastOutput.isEmpty
            && lastOutput.caseInsensitiveCompare(target) == .orderedSame
    }

    var pronunciationNotice: String? {
        guard self.pronunciationEnabled else { return nil }
        let count = min(self.pronunciationCount, CustomDictionaryTrainingMerge.readyCoveredCount)
        if self.spellingReady, !self.pronunciationReady {
            if self.spellingCount >= CustomDictionaryTrainingMerge.maxSamples {
                return String(localized: "Написание готово, а для произношения не хватило записей. Сохраните только исправления написания или перезапишите голос заново.", locale: AppLanguage.current.locale)
            }
            return String(localized: "Написание готово. Произношение: \(count) из 3 записей. Запишите ещё или сохраните только исправления написания.", locale: AppLanguage.current.locale)
        }
        return String(localized: "Произношение: \(count) из 3 голосовых записей", locale: AppLanguage.current.locale)
    }
}

enum CustomDictionaryTrainingMerge {
    static let recommendedSamples = 5
    static let maxSamples = 20
    static let readyCoveredCount = 3

    private static let edgePunctuation = CharacterSet(charactersIn: ".,!?;:\"'“”‘’")

    /// Conservative length guard, not a sentence classifier. ASR may split a single name into several words.
    static func isOversizedResponse(_ transcript: String, intendedReplacement: String) -> Bool {
        let targetCount = intendedReplacement.split(whereSeparator: { $0.isWhitespace }).count
        let heardCount = transcript.split(whereSeparator: { $0.isWhitespace }).count
        return heardCount > max(5, targetCount + 3)
    }

    static func normalizedReplacement(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizedTrigger(_ value: String) -> String? {
        let edgeCharacters = CharacterSet.whitespacesAndNewlines.union(self.edgePunctuation)
        let trimmed = value.trimmingCharacters(in: edgeCharacters).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedTriggers(from values: [String], intendedReplacement: String) -> [String] {
        let replacement = self.normalizedReplacement(intendedReplacement)
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(values.count)

        for value in values {
            let visibleTrigger = value.trimmingCharacters(
                in: CharacterSet.whitespacesAndNewlines.union(self.edgePunctuation)
            )
            guard visibleTrigger != replacement,
                  let trigger = self.normalizedTrigger(value),
                  !seen.contains(trigger)
            else {
                continue
            }
            seen.insert(trigger)
            result.append(trigger)
            if result.count >= self.maxSamples {
                break
            }
        }

        return result
    }

    static func mergedEntries(
        current entries: [SettingsStore.CustomDictionaryEntry],
        replacement: String,
        triggers: [String],
        savePronunciation: Bool = false
    ) -> [SettingsStore.CustomDictionaryEntry] {
        let replacementText = self.normalizedReplacement(replacement)
        var incomingTriggers = self.normalizedTriggers(from: triggers, intendedReplacement: replacementText)
        guard !replacementText.isEmpty else { return entries }
        // Retraining pronunciation must not change existing text correction rules.
        if incomingTriggers.isEmpty, savePronunciation,
           entries.contains(where: { $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame })
        {
            return entries
        }
        // A spelling-only rule anchors the pronunciation profile without inventing a misheard alias.
        if incomingTriggers.isEmpty, savePronunciation {
            incomingTriggers = [replacementText.lowercased()]
        }
        guard !incomingTriggers.isEmpty else { return entries }

        let matchingIndex = entries.firstIndex {
            $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame
        }
        let replacementID = matchingIndex.map { entries[$0].id }
        let matchingEntries = entries.filter {
            $0.replacement.caseInsensitiveCompare(replacementText) == .orderedSame
        }
        let existingTriggers = matchingEntries.flatMap(\.triggers)
        var combinedTriggers = self.normalizedTriggers(
            from: existingTriggers + incomingTriggers,
            intendedReplacement: replacementText
        )
        if combinedTriggers.isEmpty, savePronunciation {
            combinedTriggers = [replacementText.lowercased()]
        }
        let triggerKeys = Set(combinedTriggers)

        let mergedEntry = replacementID.map {
            SettingsStore.CustomDictionaryEntry(
                id: $0,
                triggers: combinedTriggers,
                replacement: replacementText
            )
        } ?? SettingsStore.CustomDictionaryEntry(
            triggers: combinedTriggers,
            replacement: replacementText
        )

        var didInsertMergedEntry = false
        var updatedEntries: [SettingsStore.CustomDictionaryEntry] = []
        updatedEntries.reserveCapacity(entries.count + (matchingIndex == nil ? 1 : 0))

        for entry in entries {
            if entry.replacement.caseInsensitiveCompare(replacementText) == .orderedSame {
                if !didInsertMergedEntry {
                    updatedEntries.append(mergedEntry)
                    didInsertMergedEntry = true
                }
                continue
            }

            let remainingTriggers = entry.triggers.filter { trigger in
                guard let key = self.normalizedTrigger(trigger) else { return false }
                return !triggerKeys.contains(key)
            }
            guard !remainingTriggers.isEmpty else { continue }
            updatedEntries.append(
                SettingsStore.CustomDictionaryEntry(
                    id: entry.id,
                    triggers: remainingTriggers,
                    replacement: entry.replacement
                )
            )
        }

        if !didInsertMergedEntry {
            updatedEntries.insert(mergedEntry, at: 0)
        }

        return updatedEntries
    }
}

private struct ReplacementConfirmation: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let detail: String
}

private struct ReplacementConfirmationToast: View {
    let confirmation: ReplacementConfirmation

    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: self.theme.metrics.spacing.sm) {
            ZStack {
                Circle()
                    .fill(self.theme.palette.accent.opacity(0.14))
                    .frame(width: 58, height: 58)

                Circle()
                    .stroke(self.theme.palette.accent.opacity(0.24), lineWidth: 1)
                    .frame(width: 58, height: 58)

                Image(systemName: "checkmark")
                    .font(.mvSystem(size: 25, weight: .bold))
                    .foregroundStyle(self.theme.palette.accent)
            }

            VStack(spacing: 3) {
                Text(self.confirmation.title)
                    .font(self.theme.typography.sectionTitle)
                    .foregroundStyle(self.theme.palette.primaryText)
                Text(self.confirmation.detail)
                    .font(self.theme.typography.caption)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(minWidth: 220)
        .padding(.horizontal, self.theme.metrics.spacing.xl)
        .padding(.vertical, self.theme.metrics.spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: self.theme.metrics.corners.lg, style: .continuous)
                .fill(self.theme.palette.cardBackground.opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: self.theme.metrics.corners.lg, style: .continuous)
                        .stroke(self.theme.palette.accent.opacity(0.3), lineWidth: 1)
                )
                .shadow(
                    color: self.theme.palette.accent.opacity(0.24),
                    radius: 24,
                    x: 0,
                    y: 10
                )
                .shadow(
                    color: Color.black.opacity(0.16),
                    radius: 18,
                    x: 0,
                    y: 8
                )
        )
        .accessibilityElement(children: .combine)
    }
}

private struct DictionaryTrainingReadinessRing: View {
    let progress: Int
    let total: Int
    let isReady: Bool
    let usesVoiceMatching: Bool

    @Environment(\.theme) private var theme

    private var fraction: Double {
        guard self.total > 0 else { return 0 }
        return min(max(Double(self.progress) / Double(self.total), 0), 1)
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(self.theme.palette.cardBorder.opacity(0.62), lineWidth: 8)

            Circle()
                .trim(from: 0, to: self.fraction)
                .stroke(
                    self.theme.palette.accent,
                    style: StrokeStyle(lineWidth: 8, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            VStack(spacing: 1) {
                Text("\(self.progress)/\(self.total)")
                    .font(self.theme.typography.sectionTitle)
                    .foregroundStyle(self.isReady ? self.theme.palette.accent : self.theme.palette.primaryText)
                    .monospacedDigit()

                Text(self.usesVoiceMatching ? String(localized: "записи", locale: AppLanguage.current.locale) : String(localized: "совпало", locale: AppLanguage.current.locale))
                    .font(self.theme.typography.captionSmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
            }
        }
        .frame(width: 92, height: 92)
        .shadow(color: self.isReady ? self.theme.palette.accent.opacity(0.2) : .clear, radius: 10)
        .animation(.easeOut(duration: 0.24), value: self.progress)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Ход обучения", locale: AppLanguage.current.locale))
        .accessibilityValue(String(localized: "\(self.progress) из \(self.total): \(self.usesVoiceMatching ? String(localized: "записано", locale: AppLanguage.current.locale) : String(localized: "совпало", locale: AppLanguage.current.locale))", locale: AppLanguage.current.locale))
    }
}

private struct TrainingVariantChip: View {
    let number: Int
    let variant: String
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            Text("\(self.number)")
                .font(self.theme.typography.captionSmall)
                .foregroundStyle(self.theme.palette.accent)
                .frame(minWidth: 11)

            Text(self.variant)
                .font(self.theme.typography.caption)
                .lineLimit(1)
                .truncationMode(.tail)

            Button(action: self.onDelete) {
                Image(systemName: "xmark.circle.fill")
                    .font(.mvSystem(size: 11, weight: .semibold))
                    .foregroundStyle(self.theme.palette.tertiaryText)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Удалить «\(self.variant)»", locale: AppLanguage.current.locale))
        }
        .frame(maxWidth: 165)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(self.theme.palette.cardBackground.opacity(0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.35), lineWidth: 1)
                )
        )
    }
}

private enum BoostStrengthPreset: String, CaseIterable, Identifiable {
    case mild = "Mild"
    case balanced = "Balanced"
    case strong = "Strong"

    var id: String { self.rawValue }

    var weight: Float {
        switch self {
        case .mild: return 5.0
        case .balanced: return 10.0
        case .strong: return 13.0
        }
    }

    var title: String {
        switch self {
        case .mild: return String(localized: "Слабый", locale: AppLanguage.current.locale)
        case .balanced: return String(localized: "Средний", locale: AppLanguage.current.locale)
        case .strong: return String(localized: "Сильный", locale: AppLanguage.current.locale)
        }
    }

    var hint: String {
        switch self {
        case .mild: return String(localized: "Лёгкая подсказка, почти без влияния.", locale: AppLanguage.current.locale)
        case .balanced: return String(localized: "Подходит для большинства имён и названий.", locale: AppLanguage.current.locale)
        case .strong: return String(localized: "Когда слово должно чаще побеждать в шумной записи.", locale: AppLanguage.current.locale)
        }
    }

    var badgeColor: Color {
        switch self {
        case .mild: return .blue
        case .balanced: return Color.mvGreen
        case .strong: return .orange
        }
    }

    static func nearest(for weight: Float) -> Self {
        if weight < 8.5 { return .mild }
        if weight > 11.5 { return .strong }
        return .balanced
    }
}

// MARK: - Boost Term Row

struct BoostTermRow: View {
    let term: ParakeetVocabularyStore.VocabularyConfig.Term
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: self.theme.metrics.spacing.sm) {
            Text(self.term.text)
                .font(self.theme.typography.bodySmallStrong)

            Spacer()

            if let weight = self.term.weight {
                let strength = BoostStrengthPreset.nearest(for: weight)
                Text(strength.title)
                    .font(self.theme.typography.bodySmallStrong)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(strength.badgeColor.opacity(0.25)))
                    .foregroundStyle(strength.badgeColor)
            }

            HStack(spacing: 2) {
                Button {
                    self.onEdit()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.mvSystem(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(SquareIconButtonStyle())
                .help(String(localized: "Настроить «\(self.term.text)»", locale: AppLanguage.current.locale))

                Button(role: .destructive) {
                    self.onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.mvSystem(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(SquareIconButtonStyle(foreground: .red, borderColor: .red))
                .help(String(localized: "Удалить «\(self.term.text)»", locale: AppLanguage.current.locale))
            }
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.52))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.28), lineWidth: 1)
                )
        )
    }
}

// MARK: - Dictionary Entry Row

struct DictionaryEntryRow: View {
    let entry: SettingsStore.CustomDictionaryEntry
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.sm) {
            FlowLayout(spacing: 4) {
                ForEach(self.entry.triggers, id: \.self) { trigger in
                    Text(trigger)
                        .font(self.theme.typography.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.tertiaryText)

            Text(CustomDictionaryManualEntry.replacementDisplayText(self.entry.replacement))
                .font(self.theme.typography.bodySmallStrong)
                .foregroundStyle(self.theme.palette.accent)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                Button {
                    self.onEdit()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.mvSystem(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(SquareIconButtonStyle())
                .help(String(localized: "Настроить замену", locale: AppLanguage.current.locale))

                Button(role: .destructive) {
                    self.onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.mvSystem(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(SquareIconButtonStyle(foreground: .red, borderColor: .red))
                .help(String(localized: "Удалить замену", locale: AppLanguage.current.locale))
            }
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.52))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.28), lineWidth: 1)
                )
        )
    }
}

private struct PunctuationDictionaryRuleRow: View {
    let rule: SettingsStore.PunctuationDictionaryRule
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.theme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: self.theme.metrics.spacing.sm) {
            Text(self.rule.aliases.joined(separator: ", "))
                .font(self.theme.typography.captionStrong)
                .foregroundStyle(self.theme.palette.primaryText)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.right")
                .font(self.theme.typography.caption)
                .foregroundStyle(self.theme.palette.tertiaryText)

            Text(self.rule.symbol)
                .font(self.theme.typography.bodySmallStrong)
                .foregroundStyle(self.theme.palette.accent)
                .frame(width: 60, alignment: .leading)
                .lineLimit(1)

            HStack(spacing: 2) {
                Button {
                    self.onEdit()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.mvSystem(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(SquareIconButtonStyle())
                .help(String(localized: "Изменить правило", locale: AppLanguage.current.locale))

                Button(role: .destructive) {
                    self.onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.mvSystem(size: 12, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(SquareIconButtonStyle(foreground: .red, borderColor: .red))
                .help(String(localized: "Удалить правило", locale: AppLanguage.current.locale))
            }
        }
        .padding(.horizontal, self.theme.metrics.spacing.md)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(self.theme.palette.contentBackground.opacity(0.52))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.28), lineWidth: 1)
                )
        )
    }
}

// MARK: - Dictionary cards

enum DictionaryEditorTarget: Hashable {
    case newWord
    case entry(UUID)

}

/// Unrolls the editor from its top edge in step with the cards sliding down,
/// so it never shows over them mid-animation.
/// Editor surface: a rounded card with a small notch on top that points at the open word.
private struct DictionaryEditorBubble: Shape {
    var notchX: CGFloat?
    var radius: CGFloat = 14

    func path(in rect: CGRect) -> Path {
        let body = Path(roundedRect: rect, cornerRadius: self.radius, style: .continuous)
        guard let notchX else { return body }
        let x = min(max(notchX, rect.minX + self.radius + 10), rect.maxX - self.radius - 10)
        let half: CGFloat = 9, height: CGFloat = 7
        var notch = Path()
        notch.move(to: CGPoint(x: x - half, y: rect.minY + 1))
        notch.addLine(to: CGPoint(x: x - 2, y: rect.minY - height + 1.2))
        notch.addQuadCurve(to: CGPoint(x: x + 2, y: rect.minY - height + 1.2), control: CGPoint(x: x, y: rect.minY - height - 0.4))
        notch.addLine(to: CGPoint(x: x + half, y: rect.minY + 1))
        notch.closeSubpath()
        // One filled outline, so the translucent dark fill doesn't double where they meet.
        return body.union(notch)
    }
}

private struct DictionaryEditorReveal: ViewModifier {
    let progress: CGFloat

    func body(content: Content) -> some View {
        content
            .mask(alignment: .top) {
                Rectangle().scaleEffect(x: 1, y: max(self.progress, 0.001), anchor: .top)
            }
            .opacity(Double(min(1, self.progress * 1.6)))
    }
}

private enum DictionaryEditorMetrics {
    /// Height shared by the word field and the attempt slots, so both columns align.
    static let rowHeight: CGFloat = 40
    static let gridSpacing: CGFloat = 10
    static let cardMinWidth: CGFloat = 210
    static let scrollID = "dictionary-editor"
}

private enum DictionaryWordFilter: CaseIterable {
    case all, voice, noVoice

    var title: String {
        switch self {
        case .all: String(localized: "Все", locale: AppLanguage.current.locale)
        case .voice: String(localized: "С голосом", locale: AppLanguage.current.locale)
        case .noVoice: String(localized: "Без голоса", locale: AppLanguage.current.locale)
        }
    }
}

enum DictionaryWordCount {
    static func words(_ count: Int) -> String {
        String(localized: "\(count) слово", locale: AppLanguage.current.locale)
    }

    static func variants(_ count: Int) -> String {
        String(localized: "\(count) вариант", locale: AppLanguage.current.locale)
    }
}

/// One saved word. Edit and delete fade in on hover in a fixed slot, so nothing moves.
enum DictionaryGridItem: Identifiable {
    case card(SettingsStore.CustomDictionaryEntry)
    case editor

    var id: String {
        switch self {
        case let .card(entry): entry.id.uuidString
        case .editor: "dictionary-editor"
        }
    }
}

/// Marks the inline editor: it spans the whole width under its row.
struct DictionaryGridFullWidth: LayoutValueKey {
    static let defaultValue = false
}

/// Cards in rows of `columns`, each `cardWidth` wide, every row as tall as its tallest card.
/// A full-width item (the editor) sits right under the row before it.
struct DictionaryGridLayout: Layout {
    let columns: Int
    let cardWidth: CGFloat
    let spacing: CGFloat

    /// Card heights for the current card width. While the sidebar animates only the page width
    /// changes, so no card is measured again; a new card width or new cards clear it.
    struct Cache {
        var cardWidth: CGFloat = -1
        var heights: [CGFloat?] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(cardWidth: -1, heights: Array(repeating: nil, count: subviews.count))
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache = self.makeCache(subviews: subviews)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? self.naturalWidth
        let height = self.arrange(width: width, subviews: subviews, cache: &cache).height
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let frames = self.arrange(width: bounds.width, subviews: subviews, cache: &cache).frames
        for (index, frame) in frames.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private var naturalWidth: CGFloat {
        CGFloat(self.columns) * self.cardWidth + CGFloat(max(0, self.columns - 1)) * self.spacing
    }

    private func arrange(width: CGFloat, subviews: Subviews, cache: inout Cache) -> (frames: [CGRect], height: CGFloat) {
        if cache.cardWidth != self.cardWidth || cache.heights.count != subviews.count {
            cache = Cache(cardWidth: self.cardWidth, heights: Array(repeating: nil, count: subviews.count))
        }
        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        var y: CGFloat = 0
        var placedAny = false
        var row: [Int] = []

        func cardHeight(_ index: Int) -> CGFloat {
            if let height = cache.heights[index] { return height }
            let height = subviews[index].sizeThatFits(ProposedViewSize(width: self.cardWidth, height: nil)).height
            cache.heights[index] = height
            return height
        }

        func flushRow() {
            guard !row.isEmpty else { return }
            if placedAny { y += self.spacing }
            let rowHeight = row.map(cardHeight).max() ?? 0
            for (column, index) in row.enumerated() {
                let x = CGFloat(column) * (self.cardWidth + self.spacing)
                frames[index] = CGRect(x: x, y: y, width: self.cardWidth, height: rowHeight)
            }
            y += rowHeight
            placedAny = true
            row.removeAll()
        }

        for index in subviews.indices {
            if subviews[index][DictionaryGridFullWidth.self] {
                flushRow()
                // The editor unrolls, so its height is measured every pass.
                let height = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                frames[index] = CGRect(x: 0, y: y, width: width, height: height)
                y += height
                placedAny = true
            } else {
                row.append(index)
                if row.count == self.columns { flushRow() }
            }
        }
        flushRow()
        return (frames, y)
    }
}

/// Debounce for the dictionary grid: a class, so rescheduling never touches view state.
final class DictionaryGridSettler {
    private var work: DispatchWorkItem?

    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) {
        self.work?.cancel()
        let item = DispatchWorkItem(block: action)
        self.work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }
}

private struct DictionaryWordCard: View {
    let entry: SettingsStore.CustomDictionaryEntry
    let hasVoice: Bool
    var isSelected = false
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    /// Dark theme: the card sits a step darker than the page, chips inside a step lighter,
    /// so each word reads as its own block on glass and on the solid page.
    private var cardFill: Color {
        // Selected: the card lifts (brighter + shadow), never darker and with no outline.
        if self.isSelected {
            return self.colorScheme == .dark ? Color.white.opacity(0.12) : Color.white
        }
        if self.colorScheme == .dark { return Color.black.opacity(self.isHovered ? 0.30 : 0.24) }
        return Color.white.opacity(self.isHovered ? 0.88 : 0.7)
    }

    var body: some View {
        let dark = self.colorScheme == .dark
        VStack(alignment: .leading, spacing: 7) {
            Text(self.entry.replacement)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            FlowLayout(spacing: 4) {
                ForEach(Array(self.entry.triggers.prefix(6)), id: \.self) { trigger in
                    Text(trigger)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Capsule().fill(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)))
                }
                if self.entry.triggers.count > 6 {
                    Text("+\(self.entry.triggers.count - 6)")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(height: 22)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if self.hasVoice {
                    DictionaryVoiceMark()
                    Text(String(localized: "голос", locale: AppLanguage.current.locale))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(nsColor: .mvViolet))
                } else {
                    Text(String(localized: "без голоса", locale: AppLanguage.current.locale))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 6)
                Text(DictionaryWordCount.variants(self.entry.triggers.count))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, minHeight: 118, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(self.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    (dark ? Color.white : Color.black).opacity(self.isSelected ? 0 : (dark ? 0.06 : 0.07)),
                    lineWidth: 0.5
                )
        )
        .shadow(color: .black.opacity(self.isSelected ? (dark ? 0.35 : 0.1) : 0), radius: 8, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { self.isHovered = $0 }
        .onTapGesture(perform: self.onEdit)
        .contextMenu {
            Button(String(localized: "Изменить", locale: AppLanguage.current.locale), action: self.onEdit)
            Button(String(localized: "Удалить", locale: AppLanguage.current.locale), role: .destructive, action: self.onDelete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(String(localized: "Изменить «\(self.entry.replacement)»", locale: AppLanguage.current.locale))
        .accessibilityAction(.default, self.onEdit)
        .accessibilityAction(named: String(localized: "Удалить", locale: AppLanguage.current.locale), self.onDelete)
    }
}

/// Static bars that mark a word trained by voice.
/// mVoice: the big violet mic on the left of the «Голос» panel (same look as in the correction prompt).
/// Pulses while listening; turns into a stop square while recording.
private struct DictionaryVoiceMicButton: View {
    let isStop: Bool
    let isListening: Bool
    let title: String
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var pulse = false

    var body: some View {
        let violet = Color(nsColor: .mvViolet)
        Button(action: self.action) {
            ZStack {
                Circle()
                    .fill(violet.opacity(0.25))
                    .scaleEffect(self.isListening && self.pulse ? 1.35 : 1)
                    .opacity(self.isListening ? (self.pulse ? 0 : 0.9) : 0)
                Circle()
                    .fill(violet)
                    .overlay(Circle().fill(Color.white.opacity(self.hovered && self.isEnabled ? 0.14 : 0)))
                Image(systemName: self.isStop ? "stop.fill" : "mic.fill")
                    .font(.system(size: self.isStop ? 14 : 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.15), value: self.hovered)
        }
        .buttonStyle(DictionaryVoiceMicPressStyle())
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.hovered = $0 }
        .disabled(!self.isEnabled)
        .opacity(self.isEnabled ? 1 : 0.45)
        .help(self.title)
        .accessibilityLabel(self.title)
        .onAppear { self.updatePulse(self.isListening) }
        .onChange(of: self.isListening) { _, listening in self.updatePulse(listening) }
    }

    private func updatePulse(_ listening: Bool) {
        self.pulse = false
        guard listening, !self.reduceMotion else { return }
        withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { self.pulse = true }
    }
}

private struct DictionaryVoiceMicPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

private struct DictionaryVoiceMark: View {
    var body: some View {
        HStack(spacing: 2) {
            ForEach([5.0, 10, 13, 8, 11, 6], id: \.self) { height in
                Capsule()
                    .fill(Color(nsColor: .mvViolet))
                    .frame(width: 2.5, height: height)
            }
        }
        .frame(height: 13)
        .accessibilityHidden(true)
    }
}


/// A rolling waveform of the microphone level: new bars enter on the right while listening,
/// a flat dotted line when idle.
private struct DictionaryLiveWave: View {
    let active: Bool
    let levels: AnyPublisher<CGFloat, Never>
    private static let barCount = 36
    @State private var samples = [CGFloat](repeating: 0, count: DictionaryLiveWave.barCount)

    var body: some View {
        GeometryReader { proxy in
            // As many 3 pt bars as fit the width; the newest samples sit on the right.
            let spacing: CGFloat = 3, bar: CGFloat = 3
            let fit = max(1, min(Self.barCount, Int((proxy.size.width + spacing) / (bar + spacing))))
            let shown = Array(self.samples.suffix(fit))
            HStack(alignment: .center, spacing: spacing) {
                ForEach(shown.indices, id: \.self) { index in
                    Capsule()
                        .fill(Color(nsColor: .mvViolet))
                        .frame(width: bar, height: max(3, proxy.size.height * shown[index]))
                        .opacity(self.active ? 0.9 : 0.25)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .trailing)
        }
        .clipped()
        .animation(.linear(duration: 0.06), value: self.samples)
        .animation(.easeOut(duration: 0.2), value: self.active)
        .accessibilityHidden(true)
        .onReceive(self.levels.throttle(for: .milliseconds(60), scheduler: RunLoop.main, latest: true)) { value in
            guard self.active else { return }
            let energy = CGFloat(DictionaryGlowResponse.energy(for: value))
            self.samples = Array((self.samples + [min(1, energy)]).suffix(Self.barCount))
        }
        .onChange(of: self.active) { _, active in
            if !active { self.samples = [CGFloat](repeating: 0, count: Self.barCount) }
        }
    }
}
