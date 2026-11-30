import AppKit
import AVFoundation
import SwiftUI

/// mVoice: «Разрешения» settings page. One card with the three macOS rights mVoice uses,
/// each with its state and a button to fix or review it in System Settings. States refresh
/// when the app comes back to the front (after the user visits System Settings).
struct PermissionsSettingsCard: View {
    let micStatus: AVAuthorizationStatus
    let accessibilityEnabled: Bool
    let requestMicrophone: () -> Void
    let openMicrophoneSettings: () -> Void
    let openAccessibilitySettings: () -> Void

    @Environment(\.theme) private var theme
    @State private var screenAllowed = CGPreflightScreenCaptureAccess()

    private static let screenRecordingURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    private static let accessibilityURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ThemedCard(style: .standard) {
                VStack(alignment: .leading, spacing: 14) {
                    Label("Разрешения macOS", systemImage: "lock.shield")
                        .font(.mvSystem(.headline))
                        .foregroundStyle(.primary)

                    VStack(spacing: 16) {
                        self.row(
                            icon: "mic",
                            title: String(localized: "Микрофон"),
                            description: String(localized: "mVoice слышит вас, только пока вы держите клавишу диктовки."),
                            granted: self.micStatus == .authorized,
                            actionTitle: self.micStatus == .notDetermined ? String(localized: "Разрешить") : String(localized: "Открыть настройки")
                        ) {
                            if self.micStatus == .notDetermined {
                                self.requestMicrophone()
                            } else {
                                self.openMicrophoneSettings()
                            }
                        }
                        Divider().opacity(0.2)
                        self.row(
                            icon: "accessibility",
                            title: String(localized: "Универсальный доступ"),
                            description: String(localized: "Чтобы ловить клавишу диктовки и печатать текст в любом приложении."),
                            granted: self.accessibilityEnabled,
                            actionTitle: String(localized: "Открыть настройки")
                        ) {
                            if self.accessibilityEnabled {
                                Self.accessibilityURL.map { _ = NSWorkspace.shared.open($0) }
                            } else {
                                self.openAccessibilitySettings()
                            }
                        }
                        Divider().opacity(0.2)
                        self.row(
                            icon: "rectangle.dashed",
                            title: String(localized: "Запись экрана"),
                            description: String(localized: "Только для скриншота зоны. Диктовка работает и без неё."),
                            granted: self.screenAllowed,
                            actionTitle: String(localized: "Открыть настройки")
                        ) {
                            // First time macOS shows its own prompt; after that it only answers no.
                            if !self.screenAllowed, CGRequestScreenCaptureAccess() {
                                self.screenAllowed = true
                                return
                            }
                            Self.screenRecordingURL.map { _ = NSWorkspace.shared.open($0) }
                        }
                    }
                }
                .padding(16)
            }

            Text("Права выдаются в Системных настройках macOS. Статус здесь обновляется сам, когда вы возвращаетесь в mVoice.")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.screenAllowed = CGPreflightScreenCaptureAccess()
        }
    }

    private func row(
        icon: String,
        title: String,
        description: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            // Same as the shortcut rows: outline symbol, violet, 13 pt.
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(width: 20)
                .padding(.trailing, -2)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(self.theme.typography.bodyStrong)
                        .foregroundStyle(self.theme.palette.primaryText)
                    self.status(granted)
                }
                Text(description)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(actionTitle, action: action)
                .mvOutlinedButton()
                .controlSize(.regular)
                .focusEffectDisabled()
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(granted ? String(localized: "Разрешено") : String(localized: "Не разрешено"))
    }

    /// Small pill next to the title: green dot «Разрешено» or orange dot «Нет доступа».
    private func status(_ granted: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(granted ? self.theme.palette.success : self.theme.palette.warning)
                .frame(width: 6, height: 6)
            // Both words in one frame, so the pill keeps its width when the state flips.
            ZStack(alignment: .leading) {
                Text("Разрешено").opacity(granted ? 1 : 0)
                Text("Нет доступа").opacity(granted ? 0 : 1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(self.theme.palette.secondaryText)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}
