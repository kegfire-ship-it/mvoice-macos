import AppKit
import Combine
import QuartzCore
import SwiftUI

@MainActor
final class DictionaryCorrectionOverlayController {
    static let shared = DictionaryCorrectionOverlayController()

    /// The choice card lives 5 s (the pointer over it pauses the clock).
    private static let lifetime: TimeInterval = 5
    /// After adding, the done card stays 1.2 s, or until the pointer leaves it.
    private static let doneHold: TimeInterval = 1.2
    private static let doneHoldAfterLeave: TimeInterval = 0.3
    private static let warningHold: TimeInterval = 6

    private var panel: NSPanel?
    private var hostingView: NSHostingView<AutomaticDictionaryCorrectionOverlayView>?
    private var session: AutomaticDictionaryTrainingSession?
    private let model = CorrectionPromptModel()
    private var sessionCancellable: AnyCancellable?
    private var hoverCancellable: AnyCancellable?
    private var dismissTask: Task<Void, Never>?
    private var outcomeHandler: ((AutomaticDictionarySuggestionOutcome) -> Void)?
    private var generation: UInt64 = 0
    /// Dictionary as it was right before «Добавить», so «Отменить» can put it back.
    private var entriesBeforeAdd: [SettingsStore.CustomDictionaryEntry]?
    private var entriesAfterAdd: [SettingsStore.CustomDictionaryEntry]?

    private init() {
        self.hoverCancellable = self.model.$hovered
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] hovered in
                self?.hoverChanged(hovered)
            }
    }

    var isPresented: Bool {
        self.panel?.isVisible == true
    }

    func show(
        candidate: AutomaticDictionaryCorrectionCandidate,
        onOutcome: @escaping (AutomaticDictionarySuggestionOutcome) -> Void
    ) {
        self.generation &+= 1
        self.dismissTask?.cancel()
        self.session?.cancel()
        self.outcomeHandler = onOutcome
        AnalyticsService.shared.recordDictionarySuggestionShown()
        self.entriesBeforeAdd = nil
        self.entriesAfterAdd = nil

        let session = AutomaticDictionaryTrainingSession(
            candidate: candidate,
            asr: AppServices.shared.asr
        )
        session.onInteraction = { [weak self] in
            self?.keepVisible()
        }
        session.onSuccess = { [weak self] in
            guard let self else { return }
            self.entriesAfterAdd = SettingsStore.shared.customDictionaryEntries
            self.reportOutcome(.accepted)
            self.scheduleDoneDismissal()
        }
        self.session = session

        let rootView = AutomaticDictionaryCorrectionOverlayView(
            session: session,
            model: self.model,
            lifetime: Self.lifetime,
            onDismiss: { [weak self] in
                self?.dismiss()
            },
            onIgnore: { [weak self] in
                self?.reportOutcome(.ignored)
                self?.hide(.close)
            },
            onAdd: { [weak self] in
                self?.addCorrection()
            },
            onTrainAdd: { [weak self] in
                guard let self, let session = self.session else { return }
                self.entriesBeforeAdd = SettingsStore.shared.customDictionaryEntries
                session.addTrainedReplacement()
            },
            onUndo: { [weak self] in
                self?.undoAdd()
            },
            onFrequencyChange: { [weak self] frequency in
                SettingsStore.shared.automaticDictionarySuggestionFrequency = frequency
                self?.scheduleChoiceDismissal()
            },
            onDisableSuggestions: { [weak self] in
                SettingsStore.shared.automaticDictionaryLearningEnabled = false
                self?.hide(.close)
            }
        )

        if let hostingView = self.hostingView {
            hostingView.rootView = rootView
        } else {
            self.createPanel(rootView: rootView)
        }

        var lastScreen = session.screen
        self.sessionCancellable = session.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.resizeAndPositionPanel()
                    // Back from voice training: the choice card gets a fresh 5 s.
                    if let screen = self.session?.screen, screen != lastScreen {
                        if screen == .choice { self.scheduleChoiceDismissal() }
                        lastScreen = screen
                    }
                }
            }

        guard let panel = self.panel else { return }
        self.model.exit = .none
        self.model.visible = false
        self.model.hovered = false
        self.resizeAndPositionPanel(reset: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            withAnimation(self.motion(.spring(response: 0.45, dampingFraction: 0.82))) {
                self.model.visible = true
            }
        }

        self.scheduleChoiceDismissal()
    }

    #if DEBUG
    /// Local diagnostics only: show the prompt for a test word and jump to a screen.
    func debugShow(screen: String) {
        if !self.isPresented || self.session == nil {
            self.show(candidate: .init(heardText: screen == "test" ? "мвойстест" : "клот", correctedText: screen == "test" ? "mVoiceTest" : "Claude"), onOutcome: { _ in })
        }
        switch screen {
        case "success":
            self.keepVisible()
            self.session?.debugShowScreen(.success)
            self.scheduleDoneDismissal()
        case "hold":
            self.keepVisible()
        case "training":
            self.keepVisible()
            self.session?.debugShowScreen(.training)
        case "add":
            self.keepVisible()
            self.addCorrection()
        case "undo":
            self.undoAdd()
        case "hide": self.hide(.time)
        default: self.session?.debugShowScreen(.choice)
        }
    }
    #endif

    // MARK: Lifetime

    private func scheduleChoiceDismissal() {
        self.keepVisible()
        self.model.spent = 0
        self.model.runningSince = self.model.hovered ? nil : Date()
        if !self.model.hovered { self.scheduleChoiceTimeout() }
    }

    private func scheduleChoiceTimeout() {
        self.dismissTask?.cancel()
        let currentGeneration = self.generation
        let left = max(0, Self.lifetime - self.model.spent)
        self.dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
            guard !Task.isCancelled,
                  let self,
                  self.generation == currentGeneration,
                  self.session?.screen == .choice
            else {
                return
            }
            self.reportOutcome(.timedOut)
            self.hide(.time)
        }
    }

    private func hoverChanged(_ hovered: Bool) {
        guard self.isPresented, self.session != nil else { return }
        if self.session?.screen == .success {
            self.dismissTask?.cancel()
            if !hovered { self.scheduleHide(after: Self.doneHoldAfterLeave) }
            return
        }
        guard self.session?.screen == .choice, self.session?.capturePhase == .idle else { return }
        if hovered {
            if let since = self.model.runningSince {
                self.model.spent += Date().timeIntervalSince(since)
                self.model.runningSince = nil
            }
            self.dismissTask?.cancel()
        } else if self.model.runningSince == nil, self.dismissTask != nil || self.model.spent > 0 {
            self.model.runningSince = Date()
            self.scheduleChoiceTimeout()
        }
    }

    private func scheduleDoneDismissal() {
        self.keepVisible()
        self.model.runningSince = nil
        let hold = self.session?.archiveWarning == nil ? Self.doneHold : Self.warningHold
        self.scheduleHide(after: hold, unlessHovered: true)
    }

    private func scheduleHide(after delay: TimeInterval, unlessHovered: Bool = false) {
        self.dismissTask?.cancel()
        let currentGeneration = self.generation
        self.dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
            // Still under the pointer: wait for it to leave (hoverChanged schedules the close).
            if unlessHovered, self.model.hovered { return }
            self.hide(.done)
        }
    }

    private func keepVisible() {
        self.dismissTask?.cancel()
        self.dismissTask = nil
        if let since = self.model.runningSince {
            self.model.spent += Date().timeIntervalSince(since)
            self.model.runningSince = nil
        }
    }

    // MARK: Add / undo

    private func addCorrection() {
        guard let session = self.session else { return }
        self.entriesBeforeAdd = SettingsStore.shared.customDictionaryEntries
        session.addOnlyCorrection()
    }

    /// «Отменить»: puts the dictionary back as it was before «Добавить», if nothing else changed it since.
    private func undoAdd() {
        guard let session = self.session, session.screen == .success else { return }
        if let before = self.entriesBeforeAdd,
           let after = self.entriesAfterAdd,
           SettingsStore.shared.customDictionaryEntries == after
        {
            SettingsStore.shared.customDictionaryEntries = before
            ASRService.invalidateDictionaryCache()
            NotificationCenter.default.post(name: .parakeetVocabularyDidChange, object: nil)
        }
        if let exampleID = session.archivedExampleID {
            Task(priority: .utility) {
                do {
                    try await DictionaryCorrectionArchive.shared.remove(id: exampleID)
                } catch {
                    DebugLogger.shared.warning("Could not remove the undone audio example", source: "DictionaryCorrectionArchive")
                }
            }
        }
        self.entriesBeforeAdd = nil
        self.entriesAfterAdd = nil
        self.hide(.close)
    }

    // MARK: Hide

    func hide() {
        self.hide(.time)
    }

    private func hide(_ exit: CorrectionPromptModel.Exit) {
        self.generation &+= 1
        let hideGeneration = self.generation
        self.dismissTask?.cancel()
        self.dismissTask = nil
        self.model.runningSince = nil
        self.session?.cancel()
        guard let panel, panel.isVisible else {
            self.clearSession()
            return
        }

        let duration: TimeInterval
        let animation: Animation
        switch exit {
        case .close:
            duration = 0.18
            animation = .easeIn(duration: duration)
        case .done:
            duration = 0.25
            animation = .easeIn(duration: duration)
        default:
            duration = 0.35
            animation = .easeIn(duration: duration)
        }
        withAnimation(self.motion(animation)) {
            self.model.exit = exit
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((self?.reduceMotion == true ? 0.05 : duration + 0.03) * 1_000_000_000))
            guard let self, self.generation == hideGeneration else { return }
            self.panel?.orderOut(nil)
            self.model.visible = false
            self.model.exit = .none
            self.clearSession()
        }
    }

    func dismiss() {
        self.reportOutcome(.dismissed)
        self.hide(.close)
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func motion(_ animation: Animation) -> Animation? {
        self.reduceMotion ? nil : animation
    }

    private func clearSession() {
        self.sessionCancellable?.cancel()
        self.sessionCancellable = nil
        self.session = nil
        self.outcomeHandler = nil
    }

    private func reportOutcome(_ outcome: AutomaticDictionarySuggestionOutcome) {
        guard let outcomeHandler = self.outcomeHandler else { return }
        AnalyticsService.shared.recordDictionarySuggestionOutcome(outcome)
        self.outcomeHandler = nil
        outcomeHandler(outcome)
    }

    private func createPanel(rootView: AutomaticDictionaryCorrectionOverlayView) {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card draws its own shadow, so it can animate with the card.
        panel.hasShadow = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        panel.contentView = hostingView

        self.panel = panel
        self.hostingView = hostingView
    }

    /// The panel only grows: the card sits at its bottom, so folding the actions after «Добавить»
    /// animates inside SwiftUI instead of resizing the window.
    private func resizeAndPositionPanel(reset: Bool = false) {
        guard let panel, let hostingView,
              let screen = OverlayScreenResolver.screenForCurrentPointer() ?? NSScreen.main
        else {
            return
        }

        // The hosting view has no sizing options (so it never resizes the panel itself); measure the view directly.
        var measured = hostingView.rootView
        measured.fillsPanel = false
        let fittingSize = NSHostingController(rootView: measured)
            .sizeThatFits(in: CGSize(width: 2000, height: 2000))
        var size = NSSize(width: ceil(fittingSize.width), height: ceil(fittingSize.height))
        guard size.width > 0, size.height > 0 else { return }
        if !reset, panel.isVisible {
            size.width = max(size.width, panel.frame.width)
            size.height = max(size.height, panel.frame.height)
        }

        let inset = AutomaticDictionaryCorrectionOverlayView.shadowInset
        let visibleFrame = screen.visibleFrame
        let requestedY = visibleFrame.minY + CGFloat(SettingsStore.shared.overlayBottomOffset)
        let y = max(visibleFrame.minY + 10 - inset, min(requestedY - inset, visibleFrame.maxY - size.height - 40))
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: y,
            width: size.width,
            height: size.height
        )
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }
}

/// mVoice: shared state of the correction prompt that the controller drives and the view draws:
/// whether the card is on screen, how it leaves, and its lifetime clock (paused while hovered).
@MainActor
final class CorrectionPromptModel: ObservableObject {
    enum Exit: Equatable { case none, time, close, done }

    @Published var visible = false
    @Published var exit: Exit = .none
    /// Lifetime clock of the choice card: time already spent, and when the current stretch began (nil = paused).
    @Published var spent: TimeInterval = 0
    @Published var runningSince: Date?
    @Published var hovered = false

    func remaining(at date: Date, lifetime: TimeInterval) -> CGFloat {
        let running = self.runningSince.map { date.timeIntervalSince($0) } ?? 0
        return CGFloat(max(0, 1 - (self.spent + running) / max(lifetime, 0.01)))
    }
}

/// mVoice: «Добавить в словарь?» — variant A from design/ui/correction-prompt.html.
/// Glass card 300 pt: caption, «клот → Claude», «…» menu and a violet «Добавить» pill.
/// After adding: the actions fold away, «клот →» folds, a violet check grows in,
/// the caption turns into «В словаре», a subtitle and a quiet «Отменить» appear.
private struct AutomaticDictionaryCorrectionOverlayView: View {
    @AppStorage("DictionarySharedFeatureMatcherEnabled") private var pronunciationEnabled = DictionaryMatcherExperiment.defaultEnabled
    @ObservedObject var session: AutomaticDictionaryTrainingSession
    @ObservedObject var model: CorrectionPromptModel
    @ObservedObject private var settings = SettingsStore.shared

    let lifetime: TimeInterval
    let onDismiss: () -> Void
    let onIgnore: () -> Void
    let onAdd: () -> Void
    let onTrainAdd: () -> Void
    let onUndo: () -> Void
    let onFrequencyChange: (SettingsStore.AutomaticDictionarySuggestionFrequency) -> Void
    let onDisableSuggestions: () -> Void

    static let shadowInset: CGFloat = 24
    /// In the panel the card sits at the bottom of a possibly taller panel; off for measuring.
    var fillsPanel = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var closeHovered = false
    @State private var addHovered = false
    @State private var undoHovered = false
    @State private var moreHovered = false
    @State private var checkDrawn = false
    @State private var voiceHovered = false
    @State private var backHovered = false
    @State private var micHovered = false
    @State private var micPulse = false

    private var violet: Color { Color(nsColor: .mvViolet) }
    private var isDone: Bool { self.session.screen == .success }
    private var isTraining: Bool { self.session.screen == .training }
    private var isNegative: Bool { self.session.candidate.negativeCorrection != nil }

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        self.card
            .frame(maxWidth: self.fillsPanel ? .infinity : nil, maxHeight: self.fillsPanel ? .infinity : nil, alignment: .bottom)
            .onChange(of: self.pronunciationEnabled) { _, enabled in
                if !enabled { self.session.disablePronunciationTraining() }
            }
            .onChange(of: self.isDone) { _, done in
                guard done else { self.checkDrawn = false; return }
                if self.reduceMotion {
                    self.checkDrawn = true
                } else {
                    withAnimation(.easeOut(duration: 0.35).delay(0.32)) { self.checkDrawn = true }
                }
            }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            self.caption
            self.wordRow
                .padding(.top, 1)
            if self.isTraining {
                self.trainingPanel
                    .padding(.top, 9)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
            if self.isDone, let sub = self.subtitle {
                Text(sub)
                    .font(.system(size: 12.5))
                    .foregroundStyle(self.session.archiveWarning == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 28)
                    .padding(.top, 2)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -4)).animation(.easeOut(duration: 0.28).delay(0.22)),
                        removal: .opacity
                    ))
            }
            if let error = self.errorText {
                Text(error)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
            if !self.isDone {
                self.actions
                    .padding(.top, 9)
                    .transition(.opacity.animation(.easeOut(duration: 0.18)))
            }
        }
        .padding(.top, 11)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .frame(width: 300, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(self.colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.1), lineWidth: 0.5)
        )
        .overlay(alignment: .topLeading) { self.timerLine }
        .overlay(alignment: .topTrailing) { self.closeButton.padding(.top, 7).padding(.trailing, 7) }
        .compositingGroup()
        .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.5 : 0.18), radius: 16, y: 8)
        .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.3 : 0.08), radius: 3, y: 1)
        .animation(self.reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.35), value: self.isDone)
        .animation(self.reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.3), value: self.isTraining)
        .contentShape(Rectangle())
        .onHover { self.model.hovered = $0 }
        // Enter: rise 14 pt out of a blur. Leave: by time — drop and fade; by the cross — shrink;
        // after adding — drop, shrink a little and blur.
        .opacity(self.model.visible && self.model.exit == .none ? 1 : 0)
        .offset(y: self.offsetY)
        .scaleEffect(self.scale)
        .blur(radius: self.blur)
        .padding(Self.shadowInset)
    }

    private var offsetY: CGFloat {
        switch self.model.exit {
        case .time: 10
        case .done: 6
        case .close: 0
        case .none: self.model.visible ? 0 : 14
        }
    }

    private var scale: CGFloat {
        switch self.model.exit {
        case .time: 0.98
        case .done: 0.97
        case .close: 0.92
        case .none: self.model.visible ? 1 : 0.97
        }
    }

    private var blur: CGFloat {
        switch self.model.exit {
        case .done: 3
        case .none: self.model.visible ? 0 : 6
        default: 0
        }
    }

    // MARK: Caption

    private var caption: some View {
        ZStack(alignment: .leading) {
            Text(self.questionText)
                .foregroundStyle(.secondary)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.2), value: self.questionText)
                .opacity(self.isDone ? 0 : 1)
                .offset(y: self.isDone ? -5 : 0)
                .animation(.easeOut(duration: 0.22), value: self.isDone)
            Text(self.isNegative ? String(localized: "Учтено") : String(localized: "В словаре"))
                .fontWeight(.semibold)
                .foregroundStyle(self.violet)
                .opacity(self.isDone ? 1 : 0)
                .offset(y: self.isDone ? 0 : 5)
                .animation(.easeOut(duration: 0.22).delay(self.isDone ? 0.12 : 0), value: self.isDone)
        }
        .font(.system(size: 12.5))
        .frame(height: 18)
    }

    private var questionText: String {
        if self.isNegative { return String(localized: "Это было другое слово?") }
        guard self.isTraining else { return String(localized: "Добавить в словарь?") }
        return self.session.isReady
            ? String(localized: "Готово, можно добавить")
            : String(localized: "Скажите «\(self.session.candidate.correctedText)» три раза")
    }

    // MARK: Word

    private var wordRow: some View {
        HStack(spacing: 0) {
            if self.isDone {
                ZStack {
                    Circle().fill(self.violet)
                    CorrectionCheckShape()
                        .trim(from: 0, to: self.checkDrawn ? 1 : 0)
                        .stroke(.white, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                        .frame(width: 10, height: 10)
                }
                .frame(width: 20, height: 20)
                .padding(.trailing, 8)
                .transition(.scale(scale: 0).combined(with: .opacity).animation(.spring(response: 0.4, dampingFraction: 0.6).delay(0.12)))
            } else {
                Text(self.session.candidate.heardText)
                    .fontWeight(.medium)
                    .strikethrough(true, color: Color.secondary.opacity(0.6))
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 8)
                    .transition(.opacity)
                Text("→")
                    .fontWeight(.regular)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 8)
                    .transition(.opacity)
            }
            Text(self.session.candidate.correctedText)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if self.isDone, !self.isNegative {
                self.undoButton
                    .transition(.opacity.combined(with: .offset(x: 6)).animation(.easeOut(duration: 0.25).delay(0.3)))
            }
        }
        .font(.system(size: 17, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(height: 24)
    }

    private var subtitle: String? {
        if let warning = self.session.archiveWarning { return Self.localizedStatus(warning) }
        guard !self.isNegative else { return nil }
        var heard = [self.session.candidate.heardText]
        for v in self.session.variants where !heard.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
            heard.append(v)
        }
        let examples = heard.prefix(3).map { String(localized: "«\($0)»") }.joined(separator: ", ")
        return String(localized: "вместо \(examples) · всегда")
    }

    private var errorText: String? {
        guard !self.isTraining, self.session.hasError, !self.session.statusMessage.isEmpty else { return nil }
        return Self.localizedStatus(self.session.statusMessage)
    }

    /// Present short messages for the training session's status strings.
    private static func localizedStatus(_ message: String) -> String {
        if message.contains("already covered") { return String(localized: "Такое исправление уже есть в словаре.") }
        if message.contains("archive is full") { return String(localized: "Аудио не сохранено: архив заполнен.") }
        if message.contains("audio example could not be stored") { return String(localized: "Слово добавлено, аудио сохранить не вышло.") }
        if message.hasPrefix("Starting") { return String(localized: "Включаю микрофон…") }
        if message.hasPrefix("Listening") { return String(localized: "Слушаю…") }
        if message.hasPrefix("Stopping") || message.hasPrefix("Checking") { return String(localized: "Проверяю…") }
        if message.hasPrefix("Nothing heard") { return String(localized: "Не расслышал, ещё раз") }
        if message.hasPrefix("Understood") { return String(localized: "Понял. Ещё раз") }
        if message.hasPrefix("Ready to add") { return String(localized: "Готово") }
        if message.hasPrefix("New pronunciation") { return String(localized: "Новый вариант. Ещё раз") }
        if message.hasPrefix("Maximum samples") { return String(localized: "Вариантов достаточно") }
        if message.hasPrefix("Couldn't start recording") { return String(localized: "Микрофон не включился. Проверьте доступ.") }
        return message
    }

    // MARK: Actions

    private var actions: some View {
        HStack(spacing: 8) {
            if self.isTraining {
                self.backButton
            } else {
                self.moreMenu
            }
            Spacer(minLength: 8)
            if self.isTraining {
                self.pill(title: String(localized: "Добавить"), action: self.onTrainAdd)
                    .disabled(!self.session.canSave)
                    .opacity(self.session.canSave ? 1 : 0.4)
                    .animation(.easeOut(duration: 0.2), value: self.session.canSave)
            } else if self.isNegative {
                self.pill(title: String(localized: "Да, другое"), action: self.session.confirmWrongMatch)
                    .disabled(!self.pronunciationEnabled || self.session.capturePhase != .idle)
            } else {
                if self.pronunciationEnabled {
                    self.voiceButton
                        .disabled(self.session.capturePhase != .idle)
                }
                self.pill(title: String(localized: "Добавить"), action: self.onAdd)
                    .disabled(self.session.capturePhase != .idle)
            }
        }
    }

    /// Soft violet pill: opens voice training (say the word three times).
    private var voiceButton: some View {
        Button(action: self.session.beginTraining) {
            HStack(spacing: 5) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 11, weight: .semibold))
                Text("Голосом")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(self.violet)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(Capsule().fill(self.violet.opacity(self.voiceHovered ? 0.2 : 0.12)))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.18), value: self.voiceHovered)
        }
        .buttonStyle(CorrectionPressStyle())
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.voiceHovered = $0 }
    }

    private var backButton: some View {
        Button(action: self.session.returnToChoice) {
            Image(systemName: "chevron.left")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(self.backHovered ? 0.08 : 0)))
                .contentShape(Circle())
                .animation(.easeOut(duration: 0.15), value: self.backHovered)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.backHovered = $0 }
        .disabled(self.session.capturePhase != .idle || self.session.isAutomaticCaptureEnabled)
        .opacity(self.session.capturePhase == .idle && !self.session.isAutomaticCaptureEnabled ? 1 : 0.35)
        .accessibilityLabel("Назад")
    }

    // MARK: Voice training

    /// Mic button, three attempt dots and the variants mVoice heard so far.
    private var trainingPanel: some View {
        HStack(spacing: 12) {
            self.micButton
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    ForEach(0 ..< CustomDictionaryTrainingMerge.readyCoveredCount, id: \.self) { i in
                        Capsule()
                            .fill(i < self.session.readinessProgress ? self.violet : Color.primary.opacity(0.12))
                            .frame(width: 18, height: 4)
                    }
                    Text(self.trainingStatus)
                        .font(.system(size: 11.5))
                        .foregroundStyle(self.session.hasError ? Color.orange : Color.secondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                }
                .animation(.easeOut(duration: 0.25), value: self.session.readinessProgress)
                ZStack(alignment: .leading) {
                    Text("Нажмите и говорите")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .opacity(self.session.variants.isEmpty ? 1 : 0)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(self.session.variants, id: \.self) { variant in
                                CorrectionVariantChip(text: variant, violet: self.violet) {
                                    self.session.removeVariant(variant)
                                }
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                            }
                        }
                        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: self.session.variants)
                    }
                    .mask(LinearGradient(
                        stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                        startPoint: .leading, endPoint: .trailing
                    ))
                    .opacity(self.session.variants.isEmpty ? 0 : 1)
                }
                .frame(height: 22)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
    }

    private var trainingStatus: String {
        let message = self.session.statusMessage
        guard !message.isEmpty else { return self.session.isAutomaticCaptureEnabled ? String(localized: "Слушаю…") : "" }
        return Self.localizedStatus(message)
    }

    private var isListening: Bool {
        self.session.isAutomaticCaptureEnabled || self.session.capturePhase == .recording || self.session.capturePhase == .starting
    }

    private var micButton: some View {
        Button(action: self.session.toggleCapture) {
            ZStack {
                Circle()
                    .fill(self.violet.opacity(0.25))
                    .scaleEffect(self.isListening && self.micPulse ? 1.35 : 1)
                    .opacity(self.isListening ? (self.micPulse ? 0 : 0.9) : 0)
                Circle()
                    .fill(self.violet)
                    .overlay(Circle().fill(Color.white.opacity(self.micHovered ? 0.14 : 0)))
                Image(systemName: self.isListening ? "stop.fill" : "mic.fill")
                    .font(.system(size: self.isListening ? 12 : 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 40, height: 40)
            .contentShape(Circle())
            .animation(.easeOut(duration: 0.15), value: self.micHovered)
        }
        .buttonStyle(CorrectionPressStyle())
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.micHovered = $0 }
        .disabled(!self.session.canUseRecordButton)
        .opacity(self.session.canUseRecordButton ? 1 : 0.4)
        .accessibilityLabel(self.isListening ? String(localized: "Остановить") : String(localized: "Говорить"))
        .onChange(of: self.isListening) { _, listening in
            self.micPulse = false
            guard listening, !self.reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) { self.micPulse = true }
        }
    }

    private func pill(title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(
                Capsule().fill(self.violet)
                    .overlay(Capsule().fill(Color.white.opacity(self.addHovered ? 0.14 : 0)))
            )
            .shadow(color: self.violet.opacity(self.addHovered ? 0.35 : 0), radius: 5, y: 3)
            .offset(y: self.addHovered ? -1 : 0)
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.18), value: self.addHovered)
        }
        .buttonStyle(CorrectionPressStyle())
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.addHovered = $0 }
    }

    private var moreMenu: some View {
        Menu {
            Button(self.isNegative ? String(localized: "Нет, то же слово") : String(localized: "Не предлагать это слово"), action: self.onIgnore)
            Menu("Спрашивать после") {
                ForEach(SettingsStore.AutomaticDictionarySuggestionFrequency.allCases) { frequency in
                    Button {
                        self.onFrequencyChange(frequency)
                    } label: {
                        if self.settings.automaticDictionarySuggestionFrequency == frequency {
                            Label(frequency.displayName, systemImage: "checkmark")
                        } else {
                            Text(frequency.displayName)
                        }
                    }
                }
            }
            Divider()
            Button("Больше не спрашивать", role: .destructive, action: self.onDisableSuggestions)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(self.moreHovered ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focusEffectDisabled()
        .onHover { self.moreHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: self.moreHovered)
    }

    private var undoButton: some View {
        Button(action: self.onUndo) {
            Text("Отменить")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(self.undoHovered ? Color.primary : Color.secondary)
                .padding(.vertical, 3)
                .padding(.horizontal, 8)
                .background(Capsule().fill(Color.primary.opacity(self.undoHovered ? 0.08 : 0)))
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.15), value: self.undoHovered)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.undoHovered = $0 }
    }

    // MARK: Timer and cross

    /// Thin violet line on the top edge, inside the rounded corners; it runs out over the card's life.
    private var timerLine: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: self.model.runningSince == nil)) { ctx in
            GeometryReader { g in
                Rectangle()
                    .fill(self.violet.opacity(0.55))
                    .frame(width: g.size.width * self.model.remaining(at: ctx.date, lifetime: self.lifetime), height: 2)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(self.session.screen == .choice ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: self.session.screen)
        .allowsHitTesting(false)
    }

    /// Quiet cross in the top-right corner, shown only while the pointer is over the card.
    private var closeButton: some View {
        let visible = (self.model.hovered || self.closeHovered) && !self.isDone
        return Button(action: self.onDismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(self.closeHovered ? 0.75 : 0.4))
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.primary.opacity(self.closeHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.closeHovered = $0 }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .animation(.easeOut(duration: 0.15), value: visible)
        .accessibilityLabel("Закрыть")
    }
}

/// A heard variant in voice training; hover shows a small cross that removes it.
private struct CorrectionVariantChip: View {
    let text: String
    let violet: Color
    let onRemove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 3) {
            Text(self.text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Button(action: self.onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .frame(width: 12, height: 12)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .frame(width: self.hovered ? 12 : 0)
            .opacity(self.hovered ? 1 : 0)
            .clipped()
            .accessibilityLabel("Убрать")
        }
        .foregroundStyle(self.violet)
        .padding(.vertical, 3)
        .padding(.horizontal, 8)
        .background(Capsule().fill(self.violet.opacity(0.12)))
        .onHover { self.hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: self.hovered)
    }
}

private struct CorrectionPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

/// The check mark inside the violet circle (drawn with `trim` so it can draw itself in).
private struct CorrectionCheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY + rect.height * 0.05))
        p.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY - rect.height * 0.1))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.12))
        return p
    }
}
