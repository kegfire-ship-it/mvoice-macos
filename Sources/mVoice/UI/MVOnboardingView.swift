import AppKit
import AVFoundation
import Combine
import SwiftUI

/// mVoice: first-launch setup in the app's own style (glass window, light cards, violet accent,
/// system light/dark). Six steps: Привет → Микрофон → Универсальный доступ → Модель → Клавиши → Вид при записи.
/// The speech model starts downloading on the first step, so by its own step (after the
/// permissions) it is often done; that step shows the progress either way. «Клавиши» waits for
/// the model and then lets the user dictate right there; «Вид при записи» picks drop or card.
/// Only the dictation key is set here; the region screenshot and its Screen Recording access
/// are left out of setup (a hint on the second day introduces them).
struct MVOnboardingView: View {
    @EnvironmentObject var appServices: AppServices
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var settings = SettingsStore.shared
    /// A language switch redraws the current page in place, without a transition; the step and
    /// the model download stay.
    @ObservedObject private var language = AppLanguageObserver.shared

    @Binding var currentStep: Int
    let accessibilityEnabled: Bool
    let openAccessibilitySettings: () -> Void
    /// Shared with Settings: ContentView's key monitor records into whichever target is active.
    @Binding var activeShortcutRecordingTarget: ShortcutRecordingTarget?
    @Binding var shortcutRecordingMessage: String?
    let finish: () -> Void

    @State private var inputDevices: [AudioDevice.Device] = []
    /// The device list was read at least once, so an empty list means no microphone at all
    /// (Mac mini, Mac Studio without a headset), not "not loaded yet".
    @State private var inputDevicesLoaded = false
    @State private var selectedInputUID = ""
    @State private var micLevel: CGFloat = 0
    /// Microphone check: voice heard since the preview started, or 5 s of silence.
    @State private var micHeard = false
    @State private var micSilentTooLong = false
    @State private var micSilenceTask: Task<Void, Never>?
    @State private var previewTask: Task<Void, Never>?
    @State private var modelTask: Task<Void, Never>?
    @State private var modelError: String?
    /// Free bytes on the models' volume when there is too little room for the model; the
    /// download does not start until «Проверить снова» (or coming back to the app) finds enough.
    @State private var diskShortFreeBytes: Int64?
    /// Bumped by every microphone list read; only the newest read is shown.
    @State private var micListGeneration = 0
    @State private var tryText = ""
    @FocusState private var tryFieldFocused: Bool
    /// The dictation key was pressed on «Клавиши» before the model was ready.
    @State private var earlyKeyPress = false
    @State private var earlyKeyTask: Task<Void, Never>?
    @State private var keyMonitor: Any?
    @AppStorage(RecordingOverlayStyle.defaultsKey) private var overlayStyleRaw = RecordingOverlayStyle.compact.rawValue
    @State private var globeAction = SystemShortcuts.globeKeyAction

    private var asr: ASRService { self.appServices.asr }

    /// Stored as `OnboardingCurrentStep`. Builds before the style step had «Попробуйте» at 5;
    /// it now opens «Вид при записи», which has the same try field, so nobody loses their place.
    private enum Step: Int, CaseIterable {
        case welcome, microphone, accessibility, model, keys, style
    }

    private var step: Step {
        Step(rawValue: min(max(self.currentStep, 0), Step.allCases.count - 1)) ?? .welcome
    }

    // DEBUG walkthrough of a first launch on a Mac with nothing granted or downloaded:
    // `open mVoice.app --args -OnboardingCompleted NO -MVOnboardingSimulateFresh YES`.
    // Buttons flip the pretend state; real permissions and the real model are not touched.
    #if DEBUG
    private static let simulateFresh = UserDefaults.standard.bool(forKey: "MVOnboardingSimulateFresh")
    #else
    private static let simulateFresh = false
    #endif
    // DEBUG: `-MVOnboardingSimulateFreeMB 300` pretends the models' disk has 300 MB free;
    // `-MVOnboardingSimulateNoMic YES` pretends the Mac has no microphone at all.
    // The free space is read on every check: set it with `defaults write … MVOnboardingSimulateFreeMB 300`
    // (a launch argument would win over later writes), then write 2000 and press «Проверить снова».
    #if DEBUG
    private static var simulatedFreeBytes: Int64? {
        UserDefaults.standard.object(forKey: "MVOnboardingSimulateFreeMB")
            .map { _ in Int64(UserDefaults.standard.integer(forKey: "MVOnboardingSimulateFreeMB")) * 1_000_000 }
    }
    private static let simulateNoMic = UserDefaults.standard.bool(forKey: "MVOnboardingSimulateNoMic")
    #else
    private static var simulatedFreeBytes: Int64? { nil }
    private static let simulateNoMic = false
    #endif
    @State private var simMic: AVAuthorizationStatus = .notDetermined
    @State private var simAccessibility = false
    @State private var simProgress: Double = 0
    @State private var simTimer: Timer?

    private var micStatus: AVAuthorizationStatus { Self.simulateFresh ? self.simMic : self.asr.micStatus }
    private var axEnabled: Bool { Self.simulateFresh ? self.simAccessibility : self.accessibilityEnabled }
    private var micReady: Bool { self.micStatus == .authorized }
    /// A download started some other way (the dictation key on «Клавиши») shows its progress.
    private var diskShort: Bool { self.diskShortFreeBytes != nil && !self.modelReady && !self.modelDownloading }
    private var noMicrophone: Bool { self.inputDevicesLoaded && self.inputDevices.isEmpty }
    private var isCheckingMicrophone: Bool { self.step == .microphone && self.micReady && !self.noMicrophone }
    private var modelReady: Bool { Self.simulateFresh ? self.simProgress >= 1 : self.asr.isAsrReady }
    private var modelDownloading: Bool { Self.simulateFresh ? self.simTimer != nil && self.simProgress < 1 : self.asr.isDownloadingModel }
    private var rawModelProgress: Double? { Self.simulateFresh ? self.simProgress : self.asr.downloadProgress }

    private static func bringOnboardingForward() {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain && $0.level == .normal })
        else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        DebugLogger.shared.info("Onboarding window brought forward after mic access (active: \(NSApp.isActive))", source: "Onboarding")
    }

    private func requestMicrophone() {
        guard Self.simulateFresh else { return self.asr.requestMicAccess() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.simMic = .authorized }
    }

    private func openAccessibility() {
        guard Self.simulateFresh else { return self.openAccessibilitySettings() }
        // Pretend the user switched mVoice on in System Settings.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.simAccessibility = true }
    }

    private func startSimulatedDownload() {
        self.simTimer?.invalidate()
        self.simProgress = 0
        // About 40 s for the whole model.
        self.simTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { timer in
            Task { @MainActor in
                self.simProgress = min(1, self.simProgress + 0.005)
                if self.simProgress >= 1 { timer.invalidate() }
            }
        }
    }

    private var shortcutKeys: [String] {
        let shortcut = (self.settings.primaryDictationShortcuts.first ?? SettingsStore.defaultPrimaryDictationShortcut).displayString
        return MVKeycap.keys(shortcut)
    }

    private var shortcutPhrase: String {
        self.shortcutKeys.joined(separator: " + ")
    }

    // MARK: - Body

    var body: some View {
        HStack(spacing: 0) {
            self.heroPanel
                .frame(width: 400)
                .frame(maxHeight: .infinity)
                .clipped()

            ZStack {
                WindowGlassBackground()
                    .ignoresSafeArea()

                VStack(spacing: 0) {
                    // One living drop for the whole onboarding, outside the page transition.
                    // On the microphone check it grows so its reaction to the voice is easy to see.
                    MVOnboardingBlob(
                        size: self.isCheckingMicrophone ? 144 : 96,
                        level: self.isCheckingMicrophone ? self.micLevel : 0
                    )
                    .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.5), value: self.isCheckingMicrophone)
                    .padding(.top, 28)
                    .padding(.bottom, 22)
                    ZStack(alignment: .top) {
                        self.page
                            // Only a step change swaps the page (with its transition). A language
                            // switch redraws it in place: `body` observes `language`, so its
                            // strings are made again and `Text` follows the window's locale.
                            .id(self.step)
                            .transition(self.pageTransition)
                    }
                    .frame(maxWidth: 420, minHeight: 0, maxHeight: .infinity, alignment: .top)
                    self.footer
                }
                .padding(.horizontal, 40)
                .padding(.top, 40)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .background(MVOnboardingTitlebar())
        .onAppear {
            if self.currentStep != self.step.rawValue { self.currentStep = self.step.rawValue }
            // Dictation starts in the interface language (the system's, or the one picked here).
            if self.step == .welcome { AppLanguage.applyDictationLanguage(AppLanguage.current, to: self.settings) }
            self.startModelIfNeeded()
            self.stepDidAppear()
            self.installKeyMonitor()
        }
        .onDisappear {
            DropOverlayBridge.hiddenBySetup = false
            self.removeKeyMonitor()
            self.earlyKeyTask?.cancel()
            self.stopMicPreview()
            self.modelTask?.cancel()
            self.simTimer?.invalidate()
        }
        .onChange(of: self.currentStep) { _, _ in
            // Leaving the step mid-recording drops the recording; whatever was assigned stays.
            self.activeShortcutRecordingTarget = nil
            self.shortcutRecordingMessage = nil
            self.stepDidAppear()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from System Settings: what 🌐 does may have changed there.
            self.globeAction = SystemShortcuts.globeKeyAction
            // Back from Finder after freeing space: try the download again without a click.
            if self.diskShortFreeBytes != nil { self.startModelIfNeeded() }
        }
        .onReceive(self.appServices.audioObserver.$changeTick.dropFirst()) { _ in
            // A microphone plugged in or removed: the list (and the check) follow by themselves.
            self.refreshMicrophonesAfterHardwareChange()
        }
        .onReceive(self.appServices.audioObserver.$inputAvailabilityTick.dropFirst()) { _ in
            self.refreshMicrophonesAfterHardwareChange()
        }
        .onChange(of: self.micReady) { _, ready in
            guard ready, self.step == .microphone else { return }
            // The macOS access prompt hands focus back to whatever app was in front before,
            // so the mic check would start behind other windows: bring onboarding forward.
            // macOS may refuse the activation itself (the user's last click went to the prompt),
            // so the window is also ordered front regardless; a short delay lets the prompt go first.
            self.startMicPreview()
            for delay in [0.25, 0.8] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.bringOnboardingForward() }
            }
        }
        .onChange(of: self.modelReady) { _, ready in
            guard ready, self.step == .keys else { return }
            // The try field appears on «Клавиши»: put the caret there for the first dictation.
            self.earlyKeyTask?.cancel()
            self.earlyKeyPress = false
            self.focusTryField()
        }
        .onChange(of: self.axEnabled) { _, enabled in
            // Granted in System Settings: move on without an extra click.
            guard enabled, self.step == .accessibility else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                if self.step == .accessibility { self.go(to: .model) }
            }
        }
        .onReceive(self.asr.audioLevelPublisher) { level in
            guard self.step == .microphone, self.asr.isMicrophonePreviewActive, !self.asr.isRunning else { return }
            self.micLevel = level
            if level > 0.12, !self.micHeard {
                self.micHeard = true
                self.micSilentTooLong = false
                self.micSilenceTask?.cancel()
            }
        }
    }

    private var pageTransition: AnyTransition {
        // The old page is gone before the new one fades in, so the two never overlap.
        // With Reduce Motion the drop changes size at once, so the old page goes at once too.
        self.reduceMotion
            ? .asymmetric(
                insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.1)),
                removal: .identity
            )
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 8))
                    .animation(.easeOut(duration: 0.28).delay(0.12)),
                removal: .opacity.animation(.easeOut(duration: 0.12))
            )
    }

    @ViewBuilder
    private var page: some View {
        switch self.step {
        case .welcome: self.welcomePage
        case .model: self.modelPage
        case .microphone: self.microphonePage
        case .accessibility: self.accessibilityPage
        case .keys: self.keysPage
        case .style: self.stylePage
        }
    }

    // MARK: - Hero

    /// Left side on every step: a blurred lilac photo with the mVoice logo over it.
    private var heroPanel: some View {
        ZStack(alignment: .topLeading) {
            Image("OnboardingHero")
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                .clipped()
            // Soft shade at the top, so the logo reads on the light sky.
            LinearGradient(colors: [Color.black.opacity(0.28), .clear], startPoint: .top, endPoint: .center)
            HStack(spacing: 10) {
                // The minimal mark from the menu bar: a solid blob with a glint cut out.
                MVBlobMark()
                    .fill(.white, style: FillStyle(eoFill: true))
                    .frame(width: 26, height: 26)
                Text("mVoice")
                    // Avenir Next Demi Bold: on every Mac, chosen by Max for the wordmark.
                    .font(.custom("AvenirNext-DemiBold", size: 22))
                    .foregroundStyle(.white)
            }
            .shadow(color: .black.opacity(0.25), radius: 6, y: 1)
            .padding(.top, 44)
            .padding(.leading, 28)
        }
    }

    // MARK: - Pages

    private var welcomePage: some View {
        VStack(spacing: 0) {

            self.title("Говорите, а не печатайте")
            self.subtitle("mVoice — диктовка для Mac. Держите клавишу, говорите и отпустите: текст появится там, где стоит курсор.")
                .padding(.bottom, 22)

            VStack(alignment: .leading, spacing: 14) {
                self.benefit("text.cursor", "В любом приложении", "Почта, мессенджеры, заметки, браузер, терминал.")
                self.benefit("lock", "Прямо на этом Mac", "Голос никуда не отправляется. Без интернета и подписки.")
                self.benefit("character.book.closed", "Русский и английский", "Свои слова и термины добавляются в словарь.")
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MVCardSurface(cornerRadius: 14))

            // Statistics are on by default, so the first screen says so plainly.
            Text("mVoice отправляет анонимную статистику: сколько диктуют и какими функциями пользуются. Без текста и звука. Выключается в Настройках.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)

            self.languageRow
                .padding(.top, 14)
        }
    }

    /// Interface and dictation language, from the system by default. A new choice switches
    /// the whole interface right away, without a restart.
    private var languageRow: some View {
        HStack(spacing: 12) {
            // Both words, so either reader finds it.
            Text(verbatim: "Язык · Language")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Picker(selection: Binding(
                get: { self.language.language },
                set: { self.chooseLanguage($0) }
            )) {
                Text(verbatim: "Русский").tag(AppLanguage.russian)
                Text(verbatim: "English").tag(AppLanguage.english)
            } label: {
                Text(verbatim: "Язык · Language")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .focusEffectDisabled()
        }
        .padding(.horizontal, 4)
    }

    private func chooseLanguage(_ language: AppLanguage) {
        guard language != AppLanguage.current else { return }
        AppLanguage.switchTo(language == .russian ? .russian : .english)
        AppLanguage.applyDictationLanguage(language, to: self.settings)
        DebugLogger.shared.info("Onboarding language changed to \(language.code)", source: "Onboarding")
    }

    private func benefit(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var speechModel: SettingsStore.SpeechModel { self.settings.selectedSpeechModel }

    private var modelSizeText: String {
        let bytes = self.speechModel.expectedDownloadBytes
        guard bytes > 0 else { return self.speechModel.downloadSize }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var modelProgress: Double {
        if self.modelReady { return 1 }
        return min(max(self.rawModelProgress ?? 0, 0), 1)
    }

    private var modelPage: some View {
        VStack(spacing: 0) {
            self.title("Модель распознавания")
            self.subtitle("Скачиваем самую быструю и точную модель — \(self.speechModel.displayName). Она работает прямо на Mac, после загрузки интернет не нужен.")
                .padding(.bottom, 24)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(self.speechModel.displayName)
                        .font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    Text(self.modelSizeText)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if self.diskShort {
                    self.diskShortRow
                } else {
                    self.modelProgressCard
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MVCardSurface(cornerRadius: 14))

            Text("Можно идти дальше: модель докачается сама, мы скажем, когда она будет готова.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
                .opacity(self.modelReady || self.diskShort ? 0 : 1)
        }
    }

    /// Progress bar and the status line under it, on «Модель».
    @ViewBuilder
    private var modelProgressCard: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(Color(nsColor: .mvViolet))
                    .frame(width: max(8, proxy.size.width * self.modelProgress))
                    .opacity(self.modelProgress > 0 ? 1 : 0)
            }
        }
        .frame(height: 8)
        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.3), value: self.modelProgress)

        // One line, fixed height: downloading → ready → failed.
        ZStack(alignment: .leading) {
            HStack(spacing: 8) {
                Text(self.modelDownloading ? "Скачивается" : "Готовится")
                Spacer(minLength: 8)
                Text("\(Int(self.modelProgress * 100))%")
                    .monospacedDigit()
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .opacity(!self.modelReady && self.modelError == nil ? 1 : 0)

            self.grantedRow("Модель на этом Mac")
                .opacity(self.modelReady ? 1 : 0)

            HStack(spacing: 8) {
                Text("Не удалось скачать. Проверьте интернет.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .help(self.modelError ?? "")
                Spacer(minLength: 8)
                Button("Повторить") { self.startModelIfNeeded() }
                    .buttonStyle(MVQuietButtonStyle())
                    .focusEffectDisabled()
            }
            .opacity(!self.modelReady && self.modelError != nil ? 1 : 0)
            .allowsHitTesting(!self.modelReady && self.modelError != nil)
        }
        .frame(height: 22)
    }

    /// Not enough free space for the model: how much is needed and free, and a recheck.
    /// Shown instead of the progress on «Модель» and «Клавиши».
    private var diskShortRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "internaldrive")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
            Text("Для модели нужно около \(self.requiredGigabytes) ГБ свободного места, сейчас свободно \(self.freeMegabytes) МБ.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Проверить снова") { self.startModelIfNeeded() }
                .buttonStyle(MVQuietButtonStyle())
                .focusEffectDisabled()
                .fixedSize()
        }
    }

    private var microphonePage: some View {
        // Access → check swaps the whole content like a page change, so old and new texts never overlap.
        ZStack(alignment: .top) {
            self.microphoneContent
                .id(self.micReady)
                .transition(self.pageTransition)
        }
    }

    private var microphoneContent: some View {
        VStack(spacing: 0) {
            self.title(self.micReady ? self.noMicrophone ? "Микрофон не найден" : "Проверьте микрофон" : "Доступ к микрофону")
            self.subtitle(self.micReady
                ? self.noMicrophone
                    ? "mVoice слушает через микрофон, а на этом Mac его пока нет."
                    : "Выберите микрофон и скажите что-нибудь. Если полоска двигается, mVoice вас слышит."
                : "mVoice превращает вашу речь в текст, для этого нужен микрофон. Он слушает, только пока вы держите клавишу диктовки.")
                .padding(.bottom, self.micReady ? 16 : 24)

            ZStack(alignment: .leading) {
                if self.micReady, self.noMicrophone {
                    HStack(spacing: 12) {
                        Image(systemName: "mic.slash")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Color(nsColor: .mvViolet))
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Подключите микрофон или наушники с микрофоном")
                                .font(.system(size: 13, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Как только он появится, начнём проверку.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                } else if self.micReady {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            Text("Микрофон")
                                .font(.system(size: 13, weight: .medium))
                            Spacer(minLength: 8)
                            MVDropdownPicker(
                                String(localized: "Микрофон"),
                                selectedTitle: (self.inputDevices.first { $0.uid == self.selectedInputUID } ?? self.inputDevices.first)?.name ?? "",
                                selection: Binding(
                                    get: { self.selectedInputUID },
                                    set: { self.selectInput(uid: $0) }
                                )
                            ) {
                                ForEach(self.inputDevices, id: \.uid) { device in
                                    Text(device.name).tag(device.uid)
                                }
                            }
                            .mvDropdownStyle()
                            .fixedSize()
                            .focusEffectDisabled()
                        }
                        self.levelMeter
                        Text(self.micHeard
                            ? "Отлично, mVoice вас слышит."
                            : self.micSilentTooLong
                                ? "Не слышно? Выберите другой микрофон в списке."
                                : "Скажите что-нибудь…")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    self.permissionRow(
                        text: self.micStatus == .denied
                            ? "Доступ к микрофону выключен. Включите mVoice в Системных настройках."
                            : "Нажмите «Разрешить» и подтвердите доступ в окне macOS.",
                        buttonTitle: self.micStatus == .denied ? "Открыть настройки" : "Разрешить"
                    ) {
                        if self.micStatus == .denied {
                            self.asr.openSystemSettingsForMic()
                        } else {
                            self.requestMicrophone()
                        }
                    }
                }
            }
            .padding(self.micReady ? 12 : 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MVCardSurface(cornerRadius: 14))
        }
    }

    private var accessibilityPage: some View {
        VStack(spacing: 0) {
            self.title("Универсальный доступ")
            self.subtitle("Чтобы mVoice замечал клавишу диктовки и печатал текст в любом приложении.")
                .padding(.bottom, 24)

            VStack(alignment: .leading, spacing: 14) {
                if self.axEnabled {
                    self.grantedRow("Разрешено")
                } else {
                    self.permissionRow(
                        text: "Откроются Системные настройки. Включите mVoice в списке, и окно само перейдёт дальше.",
                        buttonTitle: "Открыть настройки",
                        action: self.openAccessibility
                    )
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MVCardSurface(cornerRadius: 14))
        }
    }

    /// Where the first dictations land, on «Клавиши» and «Вид при записи».
    private var tryField: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: self.$tryText)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                // Our own window is in front during the try: without this mark the dictated text
                // goes to the «Нет активного поля» card instead of this field.
                .background(DictationTextTarget())
                .focused(self.$tryFieldFocused)
                .focusEffectDisabled()
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            if self.tryText.isEmpty {
                Text("Держите \(self.shortcutPhrase) и говорите")
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .frame(height: 64)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .mvRaisedContent))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private func focusTryField() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            guard self.step == .keys || self.step == .style, self.modelReady,
                  self.activeShortcutRecordingTarget == nil else { return }
            self.tryFieldFocused = true
        }
    }

    // MARK: - Recording style

    private var overlayStyle: RecordingOverlayStyle {
        RecordingOverlayStyle(rawValue: self.overlayStyleRaw) ?? .compact
    }

    private var stylePage: some View {
        VStack(spacing: 0) {
            self.title("Вид при записи")
            self.subtitle("Так mVoice покажет, что слушает. Выберите и попробуйте ещё раз.")
                .padding(.bottom, 20)

            HStack(spacing: 8) {
                self.styleOption(.compact, title: String(localized: "Компактный"), text: String(localized: "Капля у курсора")) {
                    // The real drop is small next to the caret; shown larger so its motion reads.
                    HintDropPreview().frame(width: 60, height: 60).scaleEffect(1.5)
                }
                self.styleOption(.expanded, title: String(localized: "Раскрытый"), text: String(localized: "Карточка со словами и волной")) {
                    // The real card is 330 pt wide; a third of the page holds it at 34 %.
                    HintCardPreview()
                        .frame(width: RecordingCardView.width, height: RecordingCardView.height)
                        .scaleEffect(0.34)
                        .frame(width: RecordingCardView.width * 0.34, height: RecordingCardView.height * 0.34)
                }
                self.styleOption(.hidden, title: String(localized: "Без индикатора"), text: String(localized: "Только значок в строке меню")) {
                    StyleMenuBarPreview()
                }
            }
            // One height for all three, whatever their texts.
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                self.tryField
                self.grantedRow("Получилось")
                    .opacity(self.tryText.isEmpty ? 0 : 1)
                    .frame(height: 20)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MVCardSurface(cornerRadius: 14))
            .padding(.top, 14)
        }
    }

    /// One choice: a live preview on top, the name and one line under it. The chosen one is
    /// filled with a light violet and lifted by a shadow; no outline.
    private func styleOption<Preview: View>(
        _ style: RecordingOverlayStyle, title: String, text: String,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let selected = self.overlayStyle == style
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button {
            self.overlayStyleRaw = style.rawValue
            self.focusTryField()
        } label: {
            VStack(spacing: 10) {
                preview()
                    .frame(height: 76)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 2) {
                    HStack(spacing: 6) {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13))
                            .foregroundStyle(selected ? Color(nsColor: .mvViolet) : Color.secondary.opacity(0.6))
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                    }
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 6)
            .frame(maxHeight: .infinity, alignment: .top)
            // All choices the same width, whatever their texts.
            .frame(width: 135)
            .modifier(MVCardSurface(cornerRadius: 14))
            .background(
                shape.fill(Color(nsColor: .mvViolet).opacity(selected ? 0.14 : 0))
                    .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 10, y: 4)
            )
            .overlay(shape.fill(Color(nsColor: .mvViolet).opacity(selected ? 0.07 : 0)).allowsHitTesting(false))
            .contentShape(shape)
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.18), value: selected)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel("\(title): \(text)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Keys

    private var dictationShortcut: HotkeyShortcut? { self.settings.primaryDictationShortcuts.first }

    /// Replaces the first dictation key; adds one if the list is empty.
    private var dictationTarget: ShortcutRecordingTarget {
        self.settings.primaryDictationShortcuts.isEmpty ? .primaryDictation(.add) : .primaryDictation(.replace(0))
    }

    private var keysPage: some View {
        VStack(spacing: 0) {
            self.title("Клавиши")
            self.subtitle(self.modelReady
                ? "Модель готова. Держите \(self.shortcutPhrase), скажите что-нибудь и отпустите."
                : "Так вы будете запускать mVoice. Чтобы сменить, нажмите на клавишу и затем новое сочетание.")
                .padding(.bottom, 20)

            VStack(spacing: 0) {
                self.keyRow(
                    icon: "mic",
                    title: String(localized: "Диктовка"),
                    text: String(localized: "Держите, говорите, отпустите"),
                    shortcut: self.dictationShortcut,
                    target: self.dictationTarget
                ) { EmptyView() }
                Divider().opacity(0.5)
                self.keysTryArea
                    .padding(.vertical, 14)
            }
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(MVCardSurface(cornerRadius: 14))
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.25), value: self.modelReady)
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.2), value: self.dictationShortcut?.displayString)

            self.keysNote
                .padding(.top, 14)
        }
    }

    /// Bottom of the «Клавиши» card: the model download until it is ready, then the try field.
    @ViewBuilder
    private var keysTryArea: some View {
        if self.modelReady {
            VStack(alignment: .leading, spacing: 10) {
                self.tryField
                ZStack(alignment: .leading) {
                    self.grantedRow("Модель готова").opacity(self.tryText.isEmpty ? 1 : 0)
                    self.grantedRow("Получилось").opacity(self.tryText.isEmpty ? 0 : 1)
                }
                .frame(height: 20)
            }
            .transition(.opacity)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if self.diskShort {
                    self.diskShortRow
                } else if self.modelError != nil {
                    HStack(spacing: 8) {
                        self.noteLine("Модель не скачалась. Проверьте интернет.")
                            .help(self.modelError ?? "")
                        Spacer(minLength: 8)
                        Button("Повторить") { self.startModelIfNeeded() }
                            .buttonStyle(MVQuietButtonStyle())
                            .focusEffectDisabled()
                    }
                    .frame(height: 20)
                } else {
                    self.modelStatusLine
                }
                if !self.diskShort {
                    Text(self.earlyKeyPress
                        ? "Модель ещё скачивается, подождите пару секунд"
                        : "Прежде чем идти дальше, дождёмся модели — и сразу попробуем здесь")
                        .font(.system(size: 12, weight: self.earlyKeyPress ? .medium : .regular))
                        .foregroundStyle(self.earlyKeyPress ? Color(nsColor: .mvViolet) : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .animation(self.reduceMotion ? nil : .easeOut(duration: 0.15), value: self.earlyKeyPress)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity)
        }
    }

    private func noteLine(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    /// The dictation key pressed while the model is still downloading: say so instead of silence.
    /// A local monitor sees it while this window is in front, whether or not the global
    /// shortcuts are on (they are off in test slots).
    private func installKeyMonitor() {
        guard self.keyMonitor == nil else { return }
        self.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                if self.step == .keys, !self.modelReady, self.activeShortcutRecordingTarget == nil,
                   self.isDictationPress(event) {
                    self.showEarlyKeyPress()
                }
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let monitor = self.keyMonitor { NSEvent.removeMonitor(monitor) }
        self.keyMonitor = nil
    }

    private func isDictationPress(_ event: NSEvent) -> Bool {
        guard let shortcut = self.dictationShortcut ?? Optional(SettingsStore.defaultPrimaryDictationShortcut),
              !shortcut.isMouseShortcut else { return false }
        if shortcut.isModifierOnlyShortcut {
            guard event.type == .flagsChanged, let expected = shortcut.expectedModifierFlags else { return false }
            let flags = event.modifierFlags.intersection([.function, .command, .option, .control, .shift])
            return !expected.isEmpty && flags.isSuperset(of: expected)
        }
        return event.type == .keyDown && !event.isARepeat
            && shortcut.matches(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    private func showEarlyKeyPress() {
        self.earlyKeyPress = true
        self.earlyKeyTask?.cancel()
        self.earlyKeyTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self.earlyKeyPress = false
        }
    }

    /// Title and text on the left, keys (and the switch) on the right. A combination too long for
    /// the right side moves to its own line under the title, still right-aligned.
    private func keyRow<Accessory: View>(
        icon: String, title: String, text: String,
        shortcut: HotkeyShortcut?, target: ShortcutRecordingTarget,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        let label = HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(width: 20)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let keys = self.keyButton(shortcut: shortcut, target: target, title: title)
        let accessoryView = accessory()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label.layoutPriority(1)
                Spacer(minLength: 8)
                keys
                accessoryView
            }
            VStack(alignment: .trailing, spacing: 10) {
                HStack(spacing: 12) {
                    label
                    Spacer(minLength: 8)
                    accessoryView
                }
                keys
            }
        }
        .padding(.vertical, 14)
    }

    private func keyButton(shortcut: HotkeyShortcut?, target: ShortcutRecordingTarget, title: String) -> some View {
        let recording = self.activeShortcutRecordingTarget == target
        return Button {
            if recording {
                self.activeShortcutRecordingTarget = nil
                self.shortcutRecordingMessage = nil
            } else {
                self.shortcutRecordingMessage = nil
                self.activeShortcutRecordingTarget = target
            }
        } label: {
            // The pill lies over the keys and takes no width of its own: a lone «fn» stays on the
            // label's line instead of reserving room for the wider «Нажмите сочетание».
            Group {
                if let shortcut {
                    HStack(spacing: 6) {
                        ForEach(Array(MVKeycap.keys(shortcut.displayString).enumerated()), id: \.offset) { _, key in
                            MVKeycap(key: key, large: true)
                        }
                    }
                } else {
                    Text("Не задано")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
            }
            .opacity(recording ? 0 : 1)
            .overlay(alignment: .trailing) {
                Text("Нажмите сочетание")
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(Capsule().fill(Color(nsColor: .mvViolet)))
                    .fixedSize()
                    .opacity(recording ? 1 : 0)
            }
            .contentShape(Rectangle())
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.16), value: recording)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(recording ? "Отменить" : "Задать сочетание")
        .accessibilityLabel(recording ? "Нажмите сочетание: \(title)" : "\(title): \(shortcut?.displayString ?? "не задано")")
    }

    /// One line under the card, always the same height: a clash while recording, then what still
    /// needs macOS (🌐), otherwise where to change the key later.
    private var keysNote: some View {
        ZStack {
            if let message = self.shortcutRecordingMessage, !message.isEmpty, self.activeShortcutRecordingTarget != nil {
                self.noteText(Text(verbatim: message), warning: true)
            } else if let action = self.globeAction,
                      let shortcut = self.dictationShortcut, SystemShortcuts.usesGlobeKey(shortcut) {
                self.noteWithButton("Сейчас fn ещё \(action). В Настройках → Клавиатура выберите «Ничего не делать».") {
                    if let url = SystemShortcuts.keyboardSettingsURL { NSWorkspace.shared.open(url) }
                }
            } else {
                self.noteText(Text("Позже клавишу можно сменить в Настройках → Сочетания"), warning: false)
            }
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
    }

    private func noteText(_ text: Text, warning: Bool) -> some View {
        text
            .font(.system(size: 12))
            .foregroundStyle(warning ? Color(nsColor: .systemOrange) : Color.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func noteWithButton(_ text: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Открыть настройки", action: action)
                .buttonStyle(MVQuietButtonStyle())
                .focusEffectDisabled()
        }
    }

    // MARK: - Footer

    private var footer: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.rawValue) { item in
                    Capsule()
                        .fill(item == self.step ? Color(nsColor: .mvViolet) : Color.primary.opacity(0.16))
                        .frame(width: item == self.step ? 18 : 6, height: 6)
                }
            }
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.25), value: self.step)

            HStack {
                Button("Назад") { self.go(to: Step(rawValue: self.step.rawValue - 1) ?? .welcome) }
                    .buttonStyle(MVQuietButtonStyle())
                    .focusEffectDisabled()
                    .opacity(self.step == .welcome ? 0 : 1)
                    .disabled(self.step == .welcome)
                Spacer()
                Button(self.primaryTitle, action: self.primaryAction)
                    .buttonStyle(MVPrimaryButtonStyle())
                    .focusEffectDisabled()
                    .disabled(!self.canContinue)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var primaryTitle: LocalizedStringKey {
        switch self.step {
        case .welcome: "Начать"
        case .model, .microphone, .accessibility, .keys: "Дальше"
        case .style: "Готово"
        }
    }

    private var canContinue: Bool {
        switch self.step {
        case .welcome, .model: true
        case .microphone: self.micReady
        case .accessibility: self.axEnabled
        // Wait for the model here, so the first dictation happens on this step.
        case .keys: self.modelReady && !self.asr.isRunning
        case .style: self.modelReady && self.micReady && self.axEnabled && !self.asr.isRunning
        }
    }

    private func primaryAction() {
        switch self.step {
        case .welcome: self.go(to: .microphone)
        case .microphone: self.go(to: .accessibility)
        case .accessibility: self.go(to: .model)
        case .model: self.go(to: .keys)
        case .keys: self.go(to: .style)
        case .style:
            self.stopMicPreview()
            self.finish()
        }
    }

    private func go(to step: Step) {
        withAnimation(self.reduceMotion ? nil : .easeOut(duration: 0.3)) {
            self.currentStep = step.rawValue
        }
    }

    private func stepDidAppear() {
        // «Клавиши» only checks that the key types into the field; the look is chosen on the next step.
        DropOverlayBridge.hiddenBySetup = self.step == .keys
        if self.step == .model || self.step == .keys { self.startModelIfNeeded() }
        if self.step == .microphone, self.micReady {
            self.startMicPreview()
        } else {
            self.stopMicPreview()
        }
        if self.step == .keys || self.step == .style {
            // A fresh field on «Вид при записи», so «Получилось» answers the new try.
            if self.step == .style { self.tryText = "" }
            self.focusTryField()
        }
    }

    // MARK: - Model

    /// DEBUG walkthrough switch: hold the download until the model step, so a fast connection
    /// does not finish it before anyone sees the progress (`-MVOnboardingDeferModelDownload YES`).
    private var deferModelDownload: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "MVOnboardingDeferModelDownload") && self.step.rawValue < Step.model.rawValue
        #else
        false
        #endif
    }

    private func startModelIfNeeded() {
        guard !self.deferModelDownload else { return }
        if Self.simulateFresh {
            guard self.simTimer == nil else { return }
            guard self.hasRoomForModel() else { return }
            self.startSimulatedDownload()
            return
        }
        guard !self.asr.isAsrReady, !self.asr.isDownloadingModel, !self.asr.hasActiveModelPreparation,
              self.modelTask == nil else { return }
        guard self.hasRoomForModel() else { return }
        self.modelTask = Task { @MainActor in
            defer { self.modelTask = nil }
            self.modelError = nil
            do {
                try await self.asr.ensureAsrReady(source: .onboarding)
            } catch is CancellationError {
                return
            } catch {
                DebugLogger.shared.error("Onboarding model setup failed: \(error)", source: "MVOnboardingView")
                self.modelError = error.localizedDescription
            }
            await self.asr.checkIfModelsExistAsync()
        }
    }

    /// About twice the model (it is unpacked next to the download), at least 1 GB.
    private var requiredFreeBytes: Int64 {
        max(1_000_000_000, self.speechModel.expectedDownloadBytes * 2)
    }

    private var requiredGigabytes: Int {
        Int((Double(self.requiredFreeBytes) / 1_000_000_000).rounded(.up))
    }

    private var freeMegabytes: Int {
        Int((self.diskShortFreeBytes ?? 0) / 1_000_000)
    }

    /// Checks free space where the models go before a download starts; when short, remembers
    /// the free bytes for the message and keeps the download from starting.
    private func hasRoomForModel() -> Bool {
        if !Self.simulateFresh, Self.simulatedFreeBytes == nil {
            // Downloaded earlier, only not loaded yet: nothing to download, so no room needed.
            self.asr.checkIfModelsExist()
            if self.asr.modelsExistOnDisk {
                self.diskShortFreeBytes = nil
                return true
            }
        }
        let free = Self.simulatedFreeBytes ?? Self.freeBytesForModels(whisper: self.speechModel.rawValue.hasPrefix("whisper-"))
        if let free, free < self.requiredFreeBytes {
            if self.diskShortFreeBytes == nil {
                DebugLogger.shared.warning("Onboarding: \(free / 1_000_000) MB free, model needs \(self.requiredFreeBytes / 1_000_000) MB", source: "Onboarding")
            }
            self.diskShortFreeBytes = free
            return false
        }
        self.diskShortFreeBytes = nil
        return true
    }

    /// Space available for important data on the volume the model goes to (purgeable space
    /// counts: macOS frees it for a download): `Application Support/mVoiceAudio`, or
    /// `Caches/WhisperModels` for Whisper. The folder may not exist yet, so the nearest
    /// existing parent answers for it. Nil when macOS cannot say: no check then.
    private static func freeBytesForModels(whisper: Bool) -> Int64? {
        let fileManager = FileManager.default
        let directory: FileManager.SearchPathDirectory = whisper ? .cachesDirectory : .applicationSupportDirectory
        guard let base = fileManager.urls(for: directory, in: .userDomainMask).first else { return nil }
        var url = base.appendingPathComponent(whisper ? "WhisperModels" : AppSlot.modelFolderName, isDirectory: true)
        while !fileManager.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
        }
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    private var modelStatusLine: some View {
        HStack(spacing: 10) {
            Text(self.modelDownloading
                ? "Скачивается модель · \(Int(self.modelProgress * 100))%"
                : "Модель готовится")
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .fixedSize()
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(Color(nsColor: .mvViolet))
                        .frame(width: max(6, proxy.size.width * self.modelProgress))
                        .opacity(self.modelProgress > 0 ? 1 : 0)
                }
            }
            .frame(height: 6)
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.3), value: self.modelProgress)
        }
        .frame(height: 20)
    }

    // MARK: - Microphone preview

    private func startMicPreview() {
        self.micHeard = false
        self.micSilentTooLong = false
        self.micSilenceTask?.cancel()
        self.micSilenceTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, !self.micHeard else { return }
            self.micSilentTooLong = true
        }
        self.previewTask?.cancel()
        self.previewTask = Task { @MainActor in
            await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
            await AudioStartupGate.shared.waitUntilOpen()
            guard !Task.isCancelled, self.step == .microphone, self.micReady else { return }
            guard await self.loadInputDevices() else { return }
            // No microphone: nothing to listen to; a hardware change runs this again.
            guard !Task.isCancelled, self.step == .microphone, !self.inputDevices.isEmpty else { return }
            await self.asr.stopMicrophonePreview(retainPreparedCapture: false)
            await self.asr.startMicrophonePreview()
        }
    }

    /// Reads the microphones and shows them. False when a newer read started meanwhile
    /// (a hardware change); that read shows its own result.
    @discardableResult
    private func loadInputDevices() async -> Bool {
        self.micListGeneration &+= 1
        let generation = self.micListGeneration
        let inputs = Self.simulateNoMic
            ? []
            : await Task.detached { AudioDevice.listInputDevicesRefreshingLiveness() }.value
        let defaultUID = AudioDevice.getDefaultInputDevice()?.uid
        let suppressed = self.settings.suppressedMicrophoneUIDs
        let usable = inputs.filter { !suppressed.contains($0.uid) && AudioDevice.isInputDeviceUsable($0) }
        guard generation == self.micListGeneration else { return false }
        let selected = inputs.isEmpty ? nil : self.appServices.microphonePreferenceCoordinator
            .reconcileMicrophoneSelection(availableInputs: inputs, defaultInputUID: defaultUID)
        self.inputDevices = usable
        self.inputDevicesLoaded = true
        self.selectedInputUID = selected?.uid ?? usable.first?.uid ?? ""
        return true
    }

    /// CoreAudio reported a device change while the microphone check is open. A first
    /// microphone (or a lost selected one) restarts the check; otherwise only the list changes.
    /// Several events in a row (device list, default input) end in one read: the newest.
    /// A change during the first read is picked up too: the first read then yields to this one.
    private func refreshMicrophonesAfterHardwareChange() {
        guard self.step == .microphone, self.micReady else { return }
        Task { @MainActor in
            let before = Set(self.inputDevices.map(\.uid))
            let wasLoaded = self.inputDevicesLoaded
            let selectedBefore = self.selectedInputUID
            guard await self.loadInputDevices(), self.step == .microphone else { return }
            let after = Set(self.inputDevices.map(\.uid))
            // The first read gave way to this one: start the check it would have started.
            if !wasLoaded {
                if !self.inputDevices.isEmpty { self.startMicPreview() }
                return
            }
            guard after != before else { return }
            DebugLogger.shared.info("Onboarding microphones changed: \(before.count) → \(after.count)", source: "Onboarding")
            if self.inputDevices.isEmpty {
                self.stopMicPreview()
            } else if before.isEmpty || !after.contains(selectedBefore) || self.selectedInputUID != selectedBefore {
                self.startMicPreview()
            }
        }
    }

    private func stopMicPreview() {
        self.micSilenceTask?.cancel()
        self.previewTask?.cancel()
        self.previewTask = nil
        self.micLevel = 0
        guard self.asr.isMicrophonePreviewActive else { return }
        Task { @MainActor in await self.asr.stopMicrophonePreview() }
    }

    private func selectInput(uid: String) {
        guard let device = self.inputDevices.first(where: { $0.uid == uid }) else { return }
        self.settings.recordInputDeviceSelection(device.uid, name: device.name)
        self.selectedInputUID = uid
        self.micLevel = 0
        self.startMicPreview()
    }

    private var levelMeter: some View {
        GeometryReader { proxy in
            let level = min(max(self.micLevel, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(Color(nsColor: .mvViolet))
                    .frame(width: max(6, proxy.size.width * level))
                    .animation(self.reduceMotion ? nil : .easeOut(duration: 0.08), value: level)
            }
        }
        .frame(height: 6)
    }

    // MARK: - Pieces

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 26, weight: .semibold))
            .multilineTextAlignment(.center)
            .padding(.bottom, 10)
    }

    private func subtitle(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func permissionRow(text: LocalizedStringKey, buttonTitle: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(buttonTitle, action: action)
                .buttonStyle(MVPrimaryButtonStyle(compact: true))
                .focusEffectDisabled()
        }
    }

    private func grantedRow(_ text: LocalizedStringKey) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(Color(nsColor: .systemGreen))
            Text(text)
                .font(.system(size: 13, weight: .medium))
        }
    }
}

private struct MVOnboardingBlob: View, Animatable {
    var size: CGFloat
    let level: CGFloat

    // Update the Metal view's frame and tile styling at each interpolated size.
    var animatableData: CGFloat {
        get { self.size }
        set { self.size = newValue }
    }

    var body: some View {
        MVLiveBlobTile(size: self.size, level: self.level)
    }
}

// MARK: - Buttons

/// Violet pill: the one main action on a screen.
private struct MVPrimaryButtonStyle: ButtonStyle {
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, self.compact ? 14 : 22)
            .frame(height: self.compact ? 30 : 34)
            .background(Capsule().fill(Color(nsColor: .mvViolet)))
            .opacity(self.isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .scaleEffect(configuration.isPressed && !self.reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Capsule())
    }
}

/// Text-only secondary action («Назад»).
private struct MVQuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

// MARK: - Window title bar

/// While setup is on screen the photo runs under a hidden, transparent title bar
/// (only the traffic lights stay). The window gets its previous look back afterwards.
private struct MVOnboardingTitlebar: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitlebarView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class TitlebarView: NSView {
        private weak var window_: NSWindow?
        private var saved: (NSWindow.TitleVisibility, Bool, Bool, NSTitlebarSeparatorStyle, Bool?)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if self.window !== self.window_ { self.restore() }
            guard let window = self.window, self.saved == nil else { return }
            self.window_ = window
            self.saved = (window.titleVisibility, window.titlebarAppearsTransparent,
                          window.styleMask.contains(.fullSizeContentView),
                          window.titlebarSeparatorStyle, window.toolbar?.isVisible)
            self.apply()
            // SwiftUI adds the toolbar and resets the separator after the first pass.
            DispatchQueue.main.async { [weak self] in
                self?.apply()
                Self.fitOversizedFrame(window)
            }
        }

        /// Size the setup is designed for (the scene's defaultSize).
        private static let targetSize = NSSize(width: 1000, height: 700)

        /// Builds before 69ee0f98 opened setup taller than the screen, and macOS saved that
        /// frame (window restoration + "NSWindow Frame main-AppWindow-1"). It comes back on
        /// every launch, so a frame taller than the setup needs goes back to 1000×700, centred.
        private static func fitOversizedFrame(_ window: NSWindow) {
            guard !window.styleMask.contains(.fullScreen),
                  window.frame.height > Self.targetSize.height + 1 else { return }
            let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? window.frame
            let size = NSSize(width: min(Self.targetSize.width, visible.width),
                              height: min(Self.targetSize.height, visible.height))
            let origin = NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            window.setFrame(NSRect(origin: origin, size: size), display: true)
        }

        override func layout() {
            super.layout()
            self.apply()
        }

        private func apply() {
            guard let window = self.window_, self.saved != nil else { return }
            if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
            if window.toolbar?.isVisible == true { window.toolbar?.isVisible = false }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
        }

        private func restore() {
            guard let window = self.window_, let saved = self.saved else { return }
            window.titleVisibility = saved.0
            window.titlebarAppearsTransparent = saved.1
            // Never take full-size content away: SwiftUI turns it on for the main window only
            // after this snapshot, and without it the toolbar strip shows the bare desktop
            // through the glass window (window background is clear).
            window.titlebarSeparatorStyle = saved.3
            if let visible = saved.4 { window.toolbar?.isVisible = visible }
            self.saved = nil
            self.window_ = nil
        }
    }
}

// MARK: - Minimal mark

/// The menu bar blob (MenuBarBlobView, idle state) as a SwiftUI shape: the outline plus the
/// glint ellipse, filled even-odd so the glint is a hole.
/// «Без индикатора»: nothing on screen, so the preview is a strip of menu bar whose mVoice
/// icon breathes the way the real one follows the voice.
private struct StyleMenuBarPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: self.reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let pulse = self.reduceMotion ? 1 : 1 + 0.12 * sin(t * 5) * (0.6 + 0.4 * sin(t * 1.3))
            HStack(spacing: 9) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.35)).frame(width: 9, height: 9)
                }
                MVBlobMark()
                    .fill(Color(nsColor: .mvViolet), style: FillStyle(eoFill: true))
                    .frame(width: 15, height: 15)
                    .scaleEffect(pulse)
            }
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
        .accessibilityHidden(true)
    }
}

struct MVBlobMark: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 16
        // The menu bar view is flipped (y down), like SwiftUI, so the same numbers apply.
        let transform = CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale)
        let path = CGMutablePath()
        path.addPath(MenuBarBlobView.blobPath(cx: 8, cy: 8, r: 5.6, amp: 0.07, t: 1.3), transform: transform)
        var glint = CGAffineTransform(translationX: 6.1, y: 5.6).rotated(by: -35 * .pi / 180).concatenating(transform)
        path.addPath(CGPath(ellipseIn: CGRect(x: -1.7, y: -1.1, width: 3.4, height: 2.2), transform: &glint))
        return Path(path)
    }
}
