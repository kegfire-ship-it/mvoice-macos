import SwiftUI

/// «Основные» → «Статистика»: the switch for anonymous usage statistics and the exact body sent.
struct UsageStatsSettingsCard: View {
    let titleText: Color
    let secondaryText: Color
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared
    @State private var showsPayload = false

    var body: some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Статистика", systemImage: "chart.bar")
                    .font(.mvSystem(.headline))
                    .foregroundStyle(.primary)

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Отправлять анонимную статистику")
                            .font(self.theme.typography.bodyStrong)
                            .foregroundStyle(self.titleText)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Только числа: сколько диктовок и минут, какими функциями пользуются. Без текста, звука, названий приложений и окон. Помогает понять, что улучшать.")
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("Отправлять анонимную статистику", isOn: Binding(
                        get: { self.settings.shareDetailedAnalytics },
                        set: { value in
                            self.settings.shareDetailedAnalytics = value
                            AnalyticsService.shared.setDetailedAnalyticsEnabled(value)
                            if value { AnalyticsService.shared.bootstrap() }
                        }
                    ))
                    .toggleStyle(.mvSwitch)
                    .tint(self.theme.palette.accent)
                    .labelsHidden()
                    .accessibilityLabel("Отправлять анонимную статистику")
                }

                Button("Что отправляется") { self.showsPayload = true }
                    .mvOutlinedButton()
                    .focusEffectDisabled()
            }
            .padding(16)
        }
        .sheet(isPresented: self.$showsPayload) {
            UsageStatsPayloadSheet(secondaryText: self.secondaryText)
        }
    }
}

/// The body mVoice sends, word for word: the last one that went out, or the next one.
private struct UsageStatsPayloadSheet: View {
    let secondaryText: Color
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @State private var payload = ""
    @State private var isLastSent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Что отправляется")
                .font(.mvSystem(size: 17, weight: .semibold))
            Text(self.explanation)
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(self.payload)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Готово") { self.dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .focusEffectDisabled()
            }
        }
        .padding(20)
        .frame(width: 520, height: 520)
        .onAppear {
            if let last = AnalyticsService.shared.lastPayloadForDisplay() {
                self.payload = last
                self.isLastSent = true
            } else {
                self.payload = AnalyticsService.shared.previewPayload()
            }
        }
    }

    private var explanation: String {
        let base = String(localized: "Раз в несколько часов mVoice отправляет на maxkegfire.com такую сводку. install_id — случайный номер этой установки, он ни с чем не связан и стирается, если выключить статистику. IP-адрес не сохраняется.")
        return self.isLastSent
            ? base + " " + String(localized: "Ниже последняя отправленная сводка.")
            : base + " " + String(localized: "Ниже сводка, которая уйдёт следующей.")
    }
}
