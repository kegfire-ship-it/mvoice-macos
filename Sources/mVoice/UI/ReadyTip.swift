import AppKit
import SwiftUI

// mVoice: «mVoice готов» — shown once, right after onboarding ends. A popover hangs from the
// mVoice icon in the menu bar (its arrow points at the real icon), reminds which key to hold,
// and offers the existing «Показывать в Dock» setting as a switch. «Готово» closes it.
// When the icon can't be found on screen (hidden by the notch or a menu bar manager), the same
// card opens as a small window at the top of the screen instead.

@MainActor
enum ReadyTipPolicy {
    static let shownKey = "MVReadyTipShown"

    /// DEBUG: `MVOICE_READY_TIP=1` in the environment, or
    /// `defaults write <bundle id> MVReadyTipForce -bool true`, shows it on launch without onboarding.
    static var isForced: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MVOICE_READY_TIP"] == "1"
            || UserDefaults.standard.bool(forKey: "MVReadyTipForce")
        #else
        false
        #endif
    }

    static var wasShown: Bool {
        get { UserDefaults.standard.bool(forKey: Self.shownKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.shownKey) }
    }
}

@MainActor
final class ReadyTipPresenter: NSObject, NSPopoverDelegate {
    static let shared = ReadyTipPresenter()

    private var popover: NSPopover?
    private var panel: NSPanel?
    private var debugShown = false

    /// Called when onboarding finishes. The window is switching to Главная, so wait a moment.
    func showAfterOnboarding(_ menuBar: MenuBarManager) {
        guard !ReadyTipPolicy.wasShown else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.show(menuBar) }
    }

    /// DEBUG flag: once per launch, after the menu bar icon exists.
    func showIfForced(_ menuBar: MenuBarManager) {
        guard ReadyTipPolicy.isForced, !self.debugShown else { return }
        self.debugShown = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.show(menuBar) }
    }

    private func show(_ menuBar: MenuBarManager) {
        guard self.popover == nil, self.panel == nil else { return }
        ReadyTipPolicy.wasShown = true
        let content = ReadyTipView(close: { [weak self] in self?.close() })
        if let button = menuBar.statusItemButton, Self.isOnScreen(button) {
            let popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.animates = true
            popover.delegate = self
            popover.contentViewController = NSHostingController(rootView: content)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            self.popover = popover
            DebugLogger.shared.info("Ready tip shown under the menu bar icon", source: "ReadyTip")
        } else {
            self.showPanel(content)
            DebugLogger.shared.info("Ready tip shown as a window: menu bar icon not on screen", source: "ReadyTip")
        }
    }

    /// The icon can sit behind the notch or be hidden by a menu bar manager: then its window is
    /// missing or lies outside every screen.
    private static func isOnScreen(_ button: NSStatusBarButton) -> Bool {
        guard let window = button.window, window.isVisible else { return false }
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return frame.width > 0 && NSScreen.screens.contains { $0.frame.intersects(frame) }
    }

    private func showPanel(_ content: ReadyTipView) {
        let host = NSHostingController(rootView: content)
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled, .closable, .fullSizeContentView]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        if let screen = NSScreen.main {
            let size = host.view.fittingSize
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - size.width - 20, y: screen.visibleFrame.maxY - size.height - 12))
        }
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    private func close() {
        self.popover?.performClose(nil)
        self.popover = nil
        self.panel?.close()
        self.panel = nil
        DebugLogger.shared.info("Ready tip closed", source: "ReadyTip")
    }

    nonisolated func popoverDidClose(_ notification: Notification) {
        MainActor.assumeIsolated { self.popover = nil }
    }
}

// MARK: - Card

struct ReadyTipView: View {
    let close: () -> Void

    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @State private var inDock = SettingsStore.shared.showInDock

    private var shortcut: HotkeyShortcut? { self.settings.primaryDictationShortcuts.first }

    private var howTo: String {
        // Same words as on the keycaps («Правый ⇧»), not the English display string.
        let key = self.shortcut.map { MVKeycap.keys($0.displayString).joined(separator: " ") } ?? String(localized: "клавишу диктовки")
        switch self.settings.hotkeyMode {
        case .toggle:
            return String(localized: "Теперь в любой программе можно печатать голосом: нажмите \(key), говорите и нажмите ещё раз. Текст появится там, где стоит курсор.")
        case .hold, .automatic:
            return String(localized: "Теперь в любой программе можно печатать голосом: держите \(key) и говорите, потом отпустите. Текст появится там, где стоит курсор.")
        }
    }

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("mVoice готов")
                .font(self.theme.typography.sectionTitle)
                .foregroundStyle(self.theme.palette.primaryText)

            ReadyTipDemo(keys: MVKeycap.keys(self.shortcut?.displayString ?? "⇧"))

            self.paragraph(self.howTo)
            self.paragraph(String(localized: "mVoice живёт здесь, в строке меню вверху: отсюда открываются настройки и история."))

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Показывать и в Dock")
                        .font(self.theme.typography.body)
                        .foregroundStyle(self.theme.palette.primaryText)
                    Text(self.inDock ? "Значок будет и внизу, в Dock" : "Сейчас mVoice только в строке меню")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Показывать и в Dock", isOn: self.$inDock)
                    .toggleStyle(.mvSwitch)
                    .tint(self.theme.palette.accent)
                    .labelsHidden()
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))

            HStack {
                Spacer()
                Button("Готово", action: self.close)
                    .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                    .focusEffectDisabled()
            }
        }
        .padding(18)
        .frame(width: 340)
        .onChange(of: self.inDock) { _, value in
            guard SettingsStore.shared.showInDock != value else { return }
            SettingsStore.shared.showInDock = value
            DockIconCleanup.showInDockChanged(to: value)
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(self.theme.typography.body)
            .foregroundStyle(self.theme.palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The dictation key pressed down, a voice wave while it is held, then the words appear. Loops.
private struct ReadyTipDemo: View {
    let keys: [String]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    private static let period: Double = 5
    private static var phrase: String { String(localized: "Привет! Это мой голос.") }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: self.reduceMotion)) { context in
            let t = self.reduceMotion ? 4.0 : context.date.timeIntervalSince(self.start).truncatingRemainder(dividingBy: Self.period)
            let held = t > 0.5 && t < 2.6
            HStack(spacing: 14) {
                HStack(spacing: 5) {
                    ForEach(Array(self.keys.enumerated()), id: \.offset) { _, key in
                        MVKeycap(key: key)
                    }
                }
                .scaleEffect(held ? 0.93 : 1)
                .offset(y: held ? 1.5 : 0)
                .animation(.easeOut(duration: 0.12), value: held)

                ZStack(alignment: .leading) {
                    self.wave(t: t)
                        .opacity(held ? 1 : 0)
                    Text(self.typed(t))
                        .font(.mvSystem(size: 13))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .opacity(t >= 2.6 ? 1 - max(0, (t - 4.5) / 0.5) : 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeOut(duration: 0.15), value: held)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        .accessibilityElement()
        .accessibilityLabel("Клавиша диктовки нажата, идёт запись голоса, затем появляется текст")
    }

    private func wave(t: Double) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<14, id: \.self) { i in
                let phase = t * 9 + Double(i) * 0.7
                let level = 0.25 + 0.75 * abs(sin(phase) * cos(phase * 0.37 + Double(i)))
                Capsule()
                    .fill(Color(nsColor: .mvViolet))
                    .frame(width: 3, height: 4 + 18 * level)
            }
        }
    }

    private func typed(_ t: Double) -> String {
        let count = Int(max(0, (t - 2.6) / 1.2) * Double(Self.phrase.count))
        return String(Self.phrase.prefix(count))
    }
}
