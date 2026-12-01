import AppKit
import Combine
import SwiftUI

// mVoice: a one-time, quiet «Поддержать автора» card for people who dictate a lot. It hangs from
// the mVoice icon in the menu bar, like «mVoice готов» and the update cards. It appears once, after
// 25 hours of dictation (MVSupportPromptSchedule); any answer ends it for good. It never opens while
// a dictation is recorded, processed or pasted: it waits until dictation has been quiet for a few
// seconds, and if a new dictation starts while it is open, it steps aside and comes back later.

@MainActor
final class MVSupportPrompt: NSObject, NSPopoverDelegate {
    static let shared = MVSupportPrompt()

    /// Dictation must be over for this long before the card opens.
    private static let quietSeconds: TimeInterval = 6

    private weak var menuBar: MenuBarManager?
    private var popover: NSPopover?
    private var panel: NSPanel?
    private var waitTimer: Timer?
    private var recordingObservation: AnyCancellable?
    private var closingOnPurpose = false
    private var shownThisLaunch = false

    var isShown: Bool { self.popover != nil || self.panel != nil }

    #if DEBUG
    var debugMenuBar: MenuBarManager? { self.menuBar }
    #endif

    func attach(_ menuBar: MenuBarManager) {
        self.menuBar = menuBar
        self.recordingObservation = menuBar.$isRecording
            .removeDuplicates()
            .sink { [weak self] recording in
                guard recording else { return }
                MainActor.assumeIsolated { self?.stepAsideForDictation() }
            }
        #if DEBUG
        MVSupportPromptDebug.listen()
        if MVSupportPromptDebug.isForced {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.show() }
        }
        #endif
    }

    /// Called once per finished dictation (normal route, not cancelled) with its recorded length.
    func dictationFinished(seconds: Double?, menuBar: MenuBarManager) {
        if self.menuBar == nil { self.attach(menuBar) }
        var totals = MVSupportPromptStore.totals()
        totals.add(seconds: seconds ?? 0)
        MVSupportPromptStore.save(totals)
        guard !self.shownThisLaunch, !self.isShown,
              MVSupportPromptStore.schedule().isDue(totalSeconds: totals.seconds) else { return }
        self.showWhenQuiet()
    }

    // MARK: Showing

    private var isBlocked: Bool {
        if self.menuBar?.isDictationBusy ?? true { return true }
        if SettingsStore.shared.shouldShowOnboarding { return true }
        // One card at a time: an update card has the icon now.
        if MVUpdatePresenter.shared.isShown || MVUpdater.shared.phase != .idle { return true }
        return false
    }

    private func showWhenQuiet() {
        guard self.waitTimer == nil else { return }
        var quietSince: Date?
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.isBlocked {
                    quietSince = nil
                } else if let since = quietSince {
                    if Date().timeIntervalSince(since) >= Self.quietSeconds {
                        self.stopWaiting()
                        self.show()
                    }
                } else {
                    quietSince = Date()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.waitTimer = timer
    }

    private func stopWaiting() {
        self.waitTimer?.invalidate()
        self.waitTimer = nil
    }

    fileprivate func show() {
        guard !self.isShown else { return }
        self.shownThisLaunch = true
        let content = MVSupportPromptView(
            hours: MVSupportPromptStore.totals().wholeHours,
            support: { [weak self] in self?.userChoseSupport() },
            later: { [weak self] in self?.userChoseLater() },
        )
        if let button = self.menuBar?.statusItemButton, Self.isOnScreen(button) {
            let popover = NSPopover()
            // Stays until one of its buttons: a stray click in another app must not end the only
            // showing. It never takes the keyboard.
            popover.behavior = .applicationDefined
            popover.animates = true
            popover.delegate = self
            popover.contentViewController = NSHostingController(rootView: content)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            self.popover = popover
        } else {
            self.showPanel(content)
        }
        DebugLogger.shared.info("Support card shown at \(MVSupportPromptStore.totals().wholeHours) h", source: "SupportPrompt")
    }

    private static func isOnScreen(_ button: NSStatusBarButton) -> Bool {
        guard let window = button.window, window.isVisible else { return false }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return frame.width > 0 && NSScreen.screens.contains { $0.frame.intersects(frame) }
    }

    /// The icon is hidden behind the notch or by a menu bar manager: a small window top right.
    private func showPanel(_ content: MVSupportPromptView) {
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

    private func close() {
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
            guard let current = self.popover, closed === current else { return }
            self.popover = nil
            guard !self.closingOnPurpose else { return }
            self.finish(reason: "closed")
        }
    }

    /// A new dictation began while the card is open: hide it, and let a later dictation bring it back.
    private func stepAsideForDictation() {
        self.stopWaiting()
        guard self.isShown else { return }
        self.close()
        self.shownThisLaunch = false
        DebugLogger.shared.info("Support card hidden: dictation started", source: "SupportPrompt")
    }

    // MARK: Choices

    fileprivate func userChoseSupport() {
        self.finish(reason: "support")
        NSWorkspace.shared.open(MVSupportLink.paypal)
    }

    fileprivate func userChoseLater() {
        self.finish(reason: "later")
    }

    private func finish(reason: String) {
        var schedule = MVSupportPromptStore.schedule()
        schedule.finish()
        MVSupportPromptStore.save(schedule)
        self.close()
        DebugLogger.shared.info("Support card: \(reason), never again", source: "SupportPrompt")
    }
}

// MARK: - Card

struct MVSupportPromptView: View {
    let hours: Int
    let support: () -> Void
    let later: () -> Void

    @Environment(\.theme) private var theme

    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                AuthorPhoto(size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Похоже, вам нравится mVoice")
                        .font(self.theme.typography.sectionTitle)
                        .foregroundStyle(self.theme.palette.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Вы надиктовали уже \(self.hours) часов")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .monospacedDigit()
                }
            }

            Text("Привет, я Макс. Делаю mVoice сам и отдаю бесплатно. Если хотите, можно поддержать автора через PayPal, сумму выбираете вы. Спрашиваю только один раз.")
                .font(self.theme.typography.body)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Не сейчас", action: self.later)
                    .mvGlassAction()
                    .focusEffectDisabled()
                Button("Поддержать", action: self.support)
                    .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                    .focusEffectDisabled()
                    .help("Откроется PayPal в браузере")
            }
        }
        .padding(18)
        .frame(width: 340)
    }
}

// MARK: - DEBUG

#if DEBUG
/// Reaching the threshold without 25 hours of talking, in a test slot:
/// - `defaults write <bundle id> MVSupportPromptForce -bool true`: the card on launch;
/// - `com.kegfire.mvoice.dev.support` (needs MVoiceDebugRemoteToggleEnabled), action in `object`
///   and `userInfo["target"]` = bundle id: show, hours:<n> (set the total; the next dictation then
///   follows the real rules), dictation:<seconds> (as if a dictation of that length just ended),
///   reset, later, support, snapshot:<png path>[:dark|light].
@MainActor
enum MVSupportPromptDebug {
    static var isForced: Bool {
        ProcessInfo.processInfo.environment["MVOICE_SUPPORT_PROMPT"] == "1"
            || UserDefaults.standard.bool(forKey: "MVSupportPromptForce")
    }

    private static var observer: NSObjectProtocol?

    static func listen() {
        guard self.observer == nil else { return }
        self.observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.support"), object: nil, queue: .main
        ) { note in
            MainActor.assumeIsolated {
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"),
                      AppSlot.acceptsDebugNotification(note),
                      let action = AppSlot.debugPayload(note) else { return }
                DebugLogger.shared.info("Support prompt debug action: \(action)", source: "SupportPrompt")
                self.perform(action)
            }
        }
    }

    private static func perform(_ action: String) {
        let prompt = MVSupportPrompt.shared
        switch action {
        case "show": prompt.show()
        case "reset": MVSupportPromptStore.reset()
        case "later": prompt.userChoseLater()
        case "support": prompt.userChoseSupport()
        default:
            if action.hasPrefix("hours:"), let hours = Double(action.dropFirst(6)) {
                var totals = MVSupportPromptStore.totals()
                totals.seconds = hours * 3600
                MVSupportPromptStore.save(totals)
            } else if action.hasPrefix("dictation:"), let seconds = Double(action.dropFirst(10)),
                      let menuBar = prompt.debugMenuBar {
                prompt.dictationFinished(seconds: seconds, menuBar: menuBar)
            } else if action.hasPrefix("snapshot:") {
                self.snapshot(String(action.dropFirst(9)))
            }
        }
    }

    /// The slot has no screen recording permission: draws the card off screen into a PNG.
    private static func snapshot(_ argument: String) {
        var path = argument
        var dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if path.hasSuffix(":dark") { dark = true; path = String(path.dropLast(5)) }
        if path.hasSuffix(":light") { dark = false; path = String(path.dropLast(6)) }
        let card = MVSupportPromptView(hours: MVSupportPromptStore.totals().wholeHours, support: {}, later: {})
            .background(dark ? Color(white: 0.17) : Color(white: 0.97))
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: card)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: URL(fileURLWithPath: path))
        DebugLogger.shared.info("Support snapshot saved: \(path)", source: "SupportPrompt")
    }
}
#endif
