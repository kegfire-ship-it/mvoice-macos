import AppKit
import SwiftUI

// mVoice: update cards. One glass card hangs from the mVoice icon in the menu bar (same place and
// look as «mVoice готов»): «Доступна версия X», download progress, «Версия X готова», «Перезапущу
// после записи», «Что нового», and the error / «последняя версия» answers. The card follows
// MVUpdater.phase, so it changes in place from one step to the next.

@MainActor
final class MVUpdatePresenter: NSObject, NSPopoverDelegate {
    static let shared = MVUpdatePresenter()

    private var popover: NSPopover?
    private var panel: NSPanel?
    private var closingOnPurpose = false

    var isShown: Bool { self.popover != nil || self.panel != nil }

    func show(_ menuBar: MenuBarManager?) {
        guard !self.isShown else { return }
        let content = MVUpdateCardView()
        if let button = menuBar?.statusItemButton, Self.isOnScreen(button) {
            let popover = NSPopover()
            // A click anywhere else means «позже»; the card never takes over the keyboard.
            popover.behavior = .transient
            popover.animates = true
            popover.delegate = self
            popover.contentViewController = NSHostingController(rootView: content)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            self.popover = popover
        } else {
            self.showPanel(content)
        }
        DebugLogger.shared.info("Update card shown: \(MVUpdater.shared.phase)", source: "MVUpdater")
    }

    func close() {
        self.closingOnPurpose = true
        self.popover?.performClose(nil)
        self.popover = nil
        self.panel?.close()
        self.panel = nil
        self.closingOnPurpose = false
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        let closed = notification.object as AnyObject?
        MainActor.assumeIsolated {
            // Only the card on screen now: an older one closed on purpose finishes its animation later.
            guard let current = self.popover, closed === current else { return }
            self.popover = nil
            guard !self.closingOnPurpose else { return }
            MVUpdater.shared.userDismissedCard()
        }
    }

    #if DEBUG
    /// Saves the card as it is drawn now (the slot has no screen recording permission to lean on).
    func debugSnapshot(to path: String) {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let card = MVUpdateCardView()
            .background(dark ? Color(white: 0.17) : Color(white: 0.97))
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            DebugLogger.shared.info("Update snapshot failed", source: "MVUpdater")
            return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        DebugLogger.shared.info("Update snapshot saved: \(path)", source: "MVUpdater")
    }
    #endif

    private static func isOnScreen(_ button: NSStatusBarButton) -> Bool {
        guard let window = button.window, window.isVisible else { return false }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return frame.width > 0 && NSScreen.screens.contains { $0.frame.intersects(frame) }
    }

    /// The icon is hidden behind the notch or by a menu bar manager: a small window top right.
    private func showPanel(_ content: MVUpdateCardView) {
        let host = NSHostingController(rootView: content)
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled, .closable, .fullSizeContentView, .nonactivatingPanel]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        if let screen = NSScreen.main {
            let size = host.view.fittingSize
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - size.width - 20, y: screen.visibleFrame.maxY - size.height - 12))
        }
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

// MARK: - Card

struct MVUpdateCardView: View {
    @ObservedObject private var updater = MVUpdater.shared
    @Environment(\.theme) private var theme

    private var violet: Color { Color(nsColor: .mvViolet) }

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            self.content
        }
        .padding(18)
        .frame(width: 340)
        .animation(.easeOut(duration: 0.18), value: self.updater.phase)
    }

    @ViewBuilder
    private var content: some View {
        switch self.updater.phase {
        case .idle:
            EmptyView()

        case .checking:
            self.header(symbol: "arrow.triangle.2.circlepath", title: String(localized: "Проверяю обновления…"), subtitle: nil)
            MVUpdateBar(value: nil)
            self.buttons { Button("Отменить") { self.updater.userCancelledDownload() }.mvGlassAction() }

        case let .available(info):
            self.header(
                symbol: "arrow.down",
                title: String(localized: "Доступна версия \(info.version)"),
                subtitle: self.versionLine(info)
            )
            self.notes(info.notes)
            HStack(spacing: 8) {
                Button(String(localized: "update.skip", defaultValue: "Пропустить")) { self.updater.userChoseSkip() }
                    .buttonStyle(.plain)
                    .lineLimit(1)
                    .fixedSize()
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .focusEffectDisabled()
                Spacer(minLength: 8)
                Button("Позже") { self.updater.userChoseLater() }
                    .mvGlassAction()
                    .focusEffectDisabled()
                Button(String(localized: "update.install", defaultValue: "Обновить")) { self.updater.userChoseInstall() }
                    .mvGlassAction(prominent: true, tone: self.violet)
                    .focusEffectDisabled()
            }

        case let .downloading(received, expected):
            let version = self.updater.pendingUpdate?.version ?? ""
            self.header(symbol: "arrow.down", title: String(localized: "Загружаю mVoice \(version)"), subtitle: self.progressLine(received, expected))
            MVUpdateBar(value: expected > 0 ? min(1, Double(received) / Double(expected)) : 0)
            self.paragraph(String(localized: "Можно скрыть эту карточку и работать дальше. Диктовка работает, пока идёт загрузка."))
            HStack(spacing: 8) {
                Button("Отменить") { self.updater.userCancelledDownload() }
                    .buttonStyle(.plain)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .focusEffectDisabled()
                Spacer()
                Button("Скрыть") { MVUpdatePresenter.shared.close() }
                    .mvGlassAction()
                    .focusEffectDisabled()
            }

        case .extracting:
            let version = self.updater.pendingUpdate?.version ?? ""
            self.header(symbol: "arrow.down", title: String(localized: "Загружаю mVoice \(version)"), subtitle: String(localized: "Проверяю подпись…"))
            MVUpdateBar(value: nil)

        case let .readyToInstall(info):
            self.header(symbol: "checkmark", title: String(localized: "Версия \(info.version) готова"), subtitle: String(localized: "Перезапуск займёт пару секунд"))
            self.paragraph(String(localized: "mVoice закроется и сразу откроется снова. Настройки, словарь и история останутся на месте."))
            self.buttons {
                Button("При выходе") { self.updater.userChoseLater() }
                    .mvGlassAction()
                    .focusEffectDisabled()
                Button("Перезапустить") { self.updater.userChoseRestart() }
                    .mvGlassAction(prominent: true, tone: self.violet)
                    .focusEffectDisabled()
            }

        case .waitingForDictation:
            self.header(symbol: "checkmark", title: String(localized: "Перезапущу после записи"), subtitle: String(localized: "Сейчас идёт диктовка"))
            MVUpdateDictationDemo(keys: MVKeycap.keys(SettingsStore.shared.primaryDictationShortcuts.first?.displayString ?? "⇧"))
            self.paragraph(String(localized: "Договорите спокойно: текст вставится, а через пару секунд mVoice обновится."))
            self.buttons {
                Button("Не перезапускать") { self.updater.userCancelledRestart() }
                    .mvGlassAction()
                    .focusEffectDisabled()
            }

        case .installing:
            self.header(symbol: "arrow.triangle.2.circlepath", title: String(localized: "Устанавливаю обновление…"), subtitle: String(localized: "mVoice сейчас перезапустится"))
            MVUpdateBar(value: nil)

        case let .upToDate(version):
            HStack(spacing: 12) {
                self.icon("checkmark")
                VStack(alignment: .leading, spacing: 2) {
                    Text("У вас последняя версия")
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.theme.palette.primaryText)
                    Text("mVoice \(version), проверено только что")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                }
                Spacer(minLength: 8)
                Button("Ок") { self.updater.userDismissedCard() }
                    .mvGlassAction()
                    .focusEffectDisabled()
            }

        case let .failed(failure):
            self.failureCard(failure)

        case let .whatsNew(info):
            Text("Что нового в mVoice \(info.version)")
                .font(self.theme.typography.sectionTitle)
                .foregroundStyle(self.theme.palette.primaryText)
            self.notes(info.notes)
            self.paragraph(String(localized: "Если что-то работает не так, напишите мне: «Отправить отзыв» в настройках."))
            self.buttons {
                Button("Готово") { self.updater.userDismissedCard() }
                    .mvGlassAction(prominent: true, tone: self.violet)
                    .focusEffectDisabled()
            }
        }
    }

    @ViewBuilder
    private func failureCard(_ failure: MVUpdateFailure) -> some View {
        switch failure {
        case .offline:
            self.header(symbol: "wifi.slash", title: String(localized: "Нет связи с сервером"), subtitle: nil, warning: true)
            self.paragraph(String(localized: "Не получилось проверить обновления. mVoice работает как раньше, я попробую ещё раз позже."))
            self.retryButtons
        case .download:
            self.header(symbol: "exclamationmark", title: String(localized: "Загрузка прервалась"), subtitle: nil, warning: true)
            self.paragraph(String(localized: "Ничего не установлено, mVoice работает как раньше. Можно повторить сейчас или я попробую сам при следующей проверке."))
            self.retryButtons
        case .signature:
            self.header(symbol: "exclamationmark", title: String(localized: "Обновление не прошло проверку"), subtitle: nil, warning: true)
            self.paragraph(String(localized: "Подпись файла не совпала, поэтому я ничего не установил. Свежую версию можно скачать с сайта."))
            self.buttons {
                Button("Закрыть") { self.updater.userDismissedCard() }.mvGlassAction().focusEffectDisabled()
                Button("Скачать с сайта") { self.updater.openDownloadPage() }
                    .mvGlassAction(prominent: true, tone: self.violet)
                    .focusEffectDisabled()
            }
        case .permission:
            self.header(symbol: "folder", title: String(localized: "Перенесите mVoice в «Программы»"), subtitle: nil, warning: true)
            self.paragraph(String(localized: "Обновить mVoice можно, только когда он лежит в папке «Программы». Перетащите его туда и откройте снова."))
            self.buttons {
                Button("Понятно") { self.updater.userDismissedCard() }
                    .mvGlassAction(prominent: true, tone: self.violet)
                    .focusEffectDisabled()
            }
        case let .other(message):
            self.header(symbol: "exclamationmark", title: String(localized: "Не получилось обновить"), subtitle: nil, warning: true)
            self.paragraph(message)
            self.retryButtons
        }
    }

    private var retryButtons: some View {
        self.buttons {
            Button("Позже") { self.updater.userDismissedCard() }.mvGlassAction().focusEffectDisabled()
            Button("Повторить") { self.updater.userRetried() }
                .mvGlassAction(prominent: true, tone: self.violet)
                .focusEffectDisabled()
        }
    }

    // MARK: Parts

    private func header(symbol: String, title: String, subtitle: String?, warning: Bool = false) -> some View {
        HStack(spacing: 12) {
            self.icon(symbol, warning: warning)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(self.theme.typography.sectionTitle)
                    .foregroundStyle(self.theme.palette.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .monospacedDigit()
                }
            }
        }
    }

    private func icon(_ symbol: String, warning: Bool = false) -> some View {
        let tint = warning ? Color(nsColor: .systemOrange) : self.violet
        return Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.13)))
    }

    @ViewBuilder
    private func notes(_ lines: [String]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle().fill(self.violet).frame(width: 5, height: 5).offset(y: -2)
                        Text(line)
                            .font(self.theme.typography.body)
                            .foregroundStyle(self.theme.palette.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(self.theme.typography.body)
            .foregroundStyle(self.theme.palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Spacer()
            content()
        }
    }

    private func versionLine(_ info: MVUpdateInfo) -> String {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard info.sizeBytes > 0 else { return String(localized: "У вас \(current)") }
        return String(localized: "У вас \(current) · \(Self.megabytes(info.sizeBytes))")
    }

    private func progressLine(_ received: UInt64, _ expected: UInt64) -> String {
        guard expected > 0 else { return Self.megabytes(received) }
        return String(localized: "\(Self.megabytes(received, unit: false)) из \(Self.megabytes(expected))")
    }

    private static func megabytes(_ bytes: UInt64, unit: Bool = true) -> String {
        let mb = Int((Double(bytes) / 1_000_000).rounded())
        return unit ? String(localized: "\(mb) МБ") : "\(mb)"
    }
}

/// Thin violet bar. `nil` value: a short segment slides back and forth (checking, installing).
private struct MVUpdateBar: View {
    let value: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if let value {
                    Capsule().fill(Color(nsColor: .mvViolet))
                        .frame(width: max(6, geo.size.width * value))
                        .animation(.easeOut(duration: 0.2), value: value)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: self.reduceMotion)) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        let x = self.reduceMotion ? 0.35 : (sin(t * 2.2) + 1) / 2 * 0.7
                        Capsule().fill(Color(nsColor: .mvViolet))
                            .frame(width: geo.size.width * 0.3)
                            .offset(x: geo.size.width * x)
                    }
                }
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityElement()
        .accessibilityValue(self.value.map { "\(Int($0 * 100))%" } ?? "")
    }
}

/// The dictation key held and a voice wave: «you are dictating, I am waiting».
private struct MVUpdateDictationDemo: View {
    let keys: [String]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: self.reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    ForEach(Array(self.keys.enumerated()), id: \.offset) { _, key in MVKeycap(key: key) }
                }
                HStack(spacing: 3) {
                    ForEach(0..<12, id: \.self) { i in
                        let phase = t * 9 + Double(i) * 0.7
                        let level = self.reduceMotion ? 0.5 : 0.25 + 0.75 * abs(sin(phase) * cos(phase * 0.37 + Double(i)))
                        Capsule().fill(Color(nsColor: .mvViolet)).frame(width: 3, height: 4 + 18 * level)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .accessibilityElement()
        .accessibilityLabel("Идёт запись голоса")
    }
}

// MARK: - DEBUG preview

#if DEBUG
/// Cards without a server, for checking the look in a test slot:
/// `defaults write <bundle id> MVUpdatePreview available` (or env `MVOICE_UPDATE_PREVIEW`).
/// Values: available, ready, auto, whatsnew, uptodate, offline, download, signature, permission.
/// `defaults write <bundle id> MVUpdatePreviewBusy -bool true` pretends dictation is running.
@MainActor
enum MVUpdatePreview {
    private static let sample = MVUpdateInfo(
        version: "1.1",
        build: "2",
        notes: [
            String(localized: "Диктовка начинается быстрее, без задержки на первом слове"),
            String(localized: "Словарь понимает имена с заглавной буквы"),
            String(localized: "Исправлена вставка в Telegram"),
        ],
        sizeBytes: 46_000_000
    )
    private static var mode = ""
    private static var timer: Timer?

    static func start(_ updater: MVUpdater) -> Bool {
        let value = ProcessInfo.processInfo.environment["MVOICE_UPDATE_PREVIEW"]
            ?? UserDefaults.standard.string(forKey: "MVUpdatePreview")
        guard let value, !value.isEmpty else { return false }
        self.mode = value
        DebugLogger.shared.info("Update preview: \(value)", source: "MVUpdater")
        self.listenForRemoteActions(updater)
        self.restart(updater)
        return true
    }

    /// `com.kegfire.mvoice.dev.update` with the action as `object` and `userInfo["target"]` = bundle id
    /// (needs MVoiceDebugRemoteToggleEnabled). Works in preview mode and with the real Sparkle engine.
    /// Actions: check (the Settings button), auto:on|off (the Settings toggle), install, later, skip,
    /// restart, cancelRestart, dismiss, retry, busy, free, mode:<preview value>, snapshot:<png path>.
    private static var observer: NSObjectProtocol?
    static func listenForRemoteActions(_ updater: MVUpdater) {
        guard self.observer == nil else { return }
        self.observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.update"), object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"),
                      AppSlot.acceptsDebugNotification(note),
                      let action = AppSlot.debugPayload(note) else { return }
                DebugLogger.shared.info("Update preview action: \(action)", source: "MVUpdater")
                switch action {
                case "check": updater.checkForUpdates()
                case "auto:on": updater.automaticallyInstallsUpdates = true
                case "auto:off": updater.automaticallyInstallsUpdates = false
                case "install": updater.userChoseInstall()
                case "later": updater.userChoseLater()
                case "skip": updater.userChoseSkip()
                case "restart":
                    if case .readyToInstall = updater.phase { updater.userChoseRestart() } else { updater.performPendingAction() }
                case "cancelRestart": updater.userCancelledRestart()
                case "dismiss": updater.userDismissedCard()
                case "retry": updater.userRetried()
                case "busy": UserDefaults.standard.set(true, forKey: "MVUpdatePreviewBusy")
                case "free": UserDefaults.standard.removeObject(forKey: "MVUpdatePreviewBusy")
                default:
                    if action.hasPrefix("mode:") {
                        self.mode = String(action.dropFirst(5))
                        MVUpdatePresenter.shared.close()
                        self.restart(updater)
                    } else if action.hasPrefix("snapshot:") {
                        MVUpdatePresenter.shared.debugSnapshot(to: String(action.dropFirst(9)))
                    }
                }
            }
        }
    }

    static func restart(_ updater: MVUpdater) {
        switch self.mode {
        case "ready":
            updater.previewReadyChoice { _ in }
            updater.previewSet(.readyToInstall(self.sample), pending: self.sample, present: true)
        case "auto":
            updater.previewSet(.idle, pending: self.sample, present: false)
        case "whatsnew":
            updater.previewSet(.whatsNew(self.sample), pending: nil, present: true)
        case "uptodate":
            updater.previewSet(.upToDate("1.0"), pending: nil, present: true)
        case "offline":
            updater.previewSet(.failed(.offline), pending: nil, present: true)
        case "download":
            updater.previewSet(.failed(.download), pending: self.sample, present: true)
        case "signature":
            updater.previewSet(.failed(.signature), pending: self.sample, present: true)
        case "permission":
            updater.previewSet(.failed(.permission), pending: self.sample, present: true)
        default:
            updater.previewInstallChoice { choice in
                if choice == .install { self.simulateDownload(updater) }
            }
            updater.previewSet(.available(self.sample), pending: self.sample, present: true)
        }
    }

    private static func simulateDownload(_ updater: MVUpdater) {
        var received: UInt64 = 0
        updater.previewCancel { self.timer?.invalidate() }
        updater.previewSet(.downloading(received: 0, expected: self.sample.sizeBytes), pending: self.sample, present: false)
        self.timer?.invalidate()
        let t = Timer(timeInterval: 0.1, repeats: true) { timer in
            MainActor.assumeIsolated {
                received += 700_000
                if received >= self.sample.sizeBytes {
                    timer.invalidate()
                    updater.previewReadyChoice { _ in }
                    updater.previewSet(.readyToInstall(self.sample), pending: self.sample, present: true)
                } else {
                    updater.previewSet(.downloading(received: received, expected: self.sample.sizeBytes), pending: self.sample, present: false)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    static func finishRestart(_ updater: MVUpdater) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            MVUpdatePresenter.shared.close()
            updater.previewSet(.whatsNew(self.sample), pending: nil, present: true)
        }
    }
}
#endif
