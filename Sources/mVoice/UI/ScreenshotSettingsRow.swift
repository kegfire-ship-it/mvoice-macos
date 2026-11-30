import SwiftUI

/// mVoice: «Скриншот зоны» block on the shortcuts screen. The switch turns it on (and asks macOS
/// for Screen Recording; while that is missing a short line links to System Settings). When on:
/// the trigger (a mouse button or keys, recorded like the other shortcuts), the shutter sound and
/// whether pictures stack up in the tray.
struct ScreenshotSettingsRow<Controls: View>: View {
    var recordingMessage: String?
    var secondRecordingMessage: String?
    /// The shortcut chip, built by `SettingsView` so recording works like for every other row.
    /// First argument: whether it is the second shortcut (nil when removed).
    @ViewBuilder var controls: (Bool, HotkeyShortcut?) -> Controls

    @Environment(\.theme) private var theme
    @State private var enabled = ScreenshotRegionService.isEnabled
    @State private var allowed = CGPreflightScreenCaptureAccess()
    @AppStorage(ScreenshotRegionService.shortcutKey) private var shortcutData: Data?
    @AppStorage(ScreenshotRegionService.secondShortcutKey) private var secondShortcutData: Data?
    @AppStorage(ScreenshotRegionService.soundKey) private var sound = true
    @AppStorage(ScreenshotRegionService.trayKey) private var tray = true
    /// «Как это работает»: the same animation as the one-time tip on Главная.
    @State private var showsExplainer = false

    private static var screenRecordingURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private var shortcut: HotkeyShortcut {
        self.shortcutData.flatMap { try? JSONDecoder().decode(HotkeyShortcut.self, from: $0) }
            ?? ScreenshotRegionService.defaultShortcut
    }

    private var secondShortcut: HotkeyShortcut? {
        ScreenshotRegionService.decodeSecondShortcut(self.secondShortcutData)
    }

    private func hint(for shortcut: HotkeyShortcut?) -> String {
        guard let shortcut else { return String(localized: "Shortcut not set") }
        return shortcut.isMouseShortcut
            ? String(localized: "Держите кнопку и ведите мышь, отпустите — снимок готов")
            : String(localized: "Нажмите сочетание, затем выделите зону мышью или трекпадом")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            self.line(
                title: String(localized: "Скриншот зоны"),
                description: String(localized: "Выделенная зона сразу попадает в буфер. Esc отменяет."),
                strong: true,
                icon: "viewfinder"
            ) {
                Toggle("Скриншот зоны", isOn: Binding(
                    get: { self.enabled },
                    set: { on in
                        self.enabled = on
                        ScreenshotRegionService.isEnabled = on
                        if on { self.allowed = ScreenshotRegionService.requestScreenRecordingIfNeeded() }
                    }
                ))
                .toggleStyle(.mvSwitch)
                .tint(self.theme.palette.accent)
                .labelsHidden()
            }

            Button("Как это работает") { self.showsExplainer.toggle() }
                .buttonStyle(.link)
                .font(self.theme.typography.bodySmall)
                .focusEffectDisabled()
                .padding(.leading, 30)
                .padding(.top, -6)
                .popover(isPresented: self.$showsExplainer, arrowEdge: .bottom) {
                    ScreenshotTipExplainer()
                }

            if self.enabled && !self.allowed {
                HStack(spacing: 6) {
                    Text("Нужно право «Запись экрана».")
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.secondaryText)
                    Button("Открыть настройки") {
                        if let url = Self.screenRecordingURL { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(.link)
                    .font(self.theme.typography.bodySmall)
                }
            }

            if self.enabled {
                VStack(alignment: .leading, spacing: 12) {
                    self.shortcutLine(title: String(localized: "Сочетание"), shortcut: self.shortcut, isSecond: false, message: self.recordingMessage)
                    self.shortcutLine(title: String(localized: "Второе сочетание"), shortcut: self.secondShortcut, isSecond: true, message: self.secondRecordingMessage)
                    self.line(title: String(localized: "Звук затвора"), description: String(localized: "Щелчок, когда снимок готов")) {
                        Toggle("Звук затвора", isOn: self.$sound)
                            .toggleStyle(.mvSwitch)
                            .tint(self.theme.palette.accent)
                            .labelsHidden()
                    }
                    self.line(
                        title: String(localized: "Копить снимки в окошке"),
                        description: String(localized: "Снимки подряд собираются и вставляются разом. Выключено — в буфере только последний")
                    ) {
                        Toggle("Копить снимки в окошке", isOn: self.$tray)
                            .toggleStyle(.mvSwitch)
                            .tint(self.theme.palette.accent)
                            .labelsHidden()
                    }
                }
                // Under the title text, as the sub-rows of «Диктовка».
                .padding(.leading, 30)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.allowed = CGPreflightScreenCaptureAccess()
        }
    }

    private func shortcutLine(title: String, shortcut: HotkeyShortcut?, isSecond: Bool, message: String?) -> some View {
        self.line(title: title, description: self.hint(for: shortcut)) {
            VStack(alignment: .trailing, spacing: 4) {
                self.controls(isSecond, shortcut)
                if let message, !message.isEmpty {
                    Text(message)
                        .font(self.theme.typography.bodySmall)
                        .foregroundStyle(self.theme.palette.warning)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 260, alignment: .trailing)
                }
            }
        }
    }

    private func line<Trailing: View>(
        title: String, description: String, strong: Bool = false, icon: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if let icon {
                // Same as every shortcut row: outline symbol, violet, 13 pt.
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Color(nsColor: .mvViolet))
                    .frame(width: 20)
                    .padding(.trailing, -2)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 2)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(strong ? self.theme.typography.bodyStrong : self.theme.typography.body)
                    .foregroundStyle(self.theme.palette.primaryText)
                Text(description)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
    }
}
