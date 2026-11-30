import AppKit
import Combine
import SwiftUI

/// Главная, variant «Сводка»: two cards on top of the history feed.
/// Left: how today went. Right: the settings changed most often.
struct HomeOverview: View {
    let entries: [TranscriptionHistoryEntry]
    /// Opens Настройки → Клавиши with that dictation shortcut already waiting for new keys.
    var onEditShortcut: ((Int) -> Void)?
    /// Opens «Модель» and blinks the row of a model that isn't downloaded yet.
    var onShowModel: ((SettingsStore.SpeechModel) -> Void)?

    /// Below this width the two cards no longer fit side by side and stack instead of squeezing.
    private static let sideBySideMinWidth: CGFloat = 800
    @State private var stacked = false
    /// The model list in the settings card is open.
    @State private var modelPickerOpen = false
    /// Height of «Сегодня» with the list closed: it stays put while the settings card grows.
    @State private var todayHeight: CGFloat = 0

    var body: some View {
        let layout = self.stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            HomeTodayCard(entries: self.entries)
                .frame(height: self.modelPickerOpen && !self.stacked && self.todayHeight > 0 ? self.todayHeight : nil)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if !self.modelPickerOpen { self.todayHeight = height }
                }
            HomeQuickSettingsCard(onEditShortcut: self.onEditShortcut, modelPickerOpen: self.$modelPickerOpen)
        }
        .fixedSize(horizontal: false, vertical: true)
        // minWidth 0: measure the width the page offers, not the cards' own width. Side by side
        // the cards are wider than 800, so measuring them would never switch to the stack and
        // the page would spill out of a narrow window.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.sideBySideMinWidth } action: { self.stacked = $0 }
    }
}

/// Shared look of the two cards: soft fill, hairline edge, 12 pt corners.
private struct HomeCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(MVCardSurface(cornerRadius: 12))
    }
}

// MARK: - Today

private struct HomeTodayCard: View {
    let entries: [TranscriptionHistoryEntry]

    private static var ru: Locale { AppLanguage.current.locale }

    var body: some View {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let today = self.entries.filter { $0.timestamp >= todayStart }
        let todayWords = today.reduce(0) { $0 + TranscriptionHistoryView.words($1.processedText) }
        let days: [Date] = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: todayStart) }
        let week: [Int] = days.map { start in
            let end = cal.date(byAdding: .day, value: 1, to: start) ?? start
            return self.entries
                .filter { $0.timestamp >= start && $0.timestamp < end }
                .reduce(0) { $0 + TranscriptionHistoryView.words($1.processedText) }
        }
        let weekWords = week.reduce(0, +)
        // Typing ~40 words/min vs speaking ~150 words/min.
        let savedMin = Int((Double(todayWords) / 40 - Double(todayWords) / 150).rounded())

        VStack(alignment: .leading, spacing: 0) {
            Text("Сегодня")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text(Self.todayWordCount(todayWords))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.top, 1)

            HStack(spacing: 22) {
                self.mini(String(localized: "Диктовок"), TranscriptionHistoryView.number(today.count))
                self.mini(String(localized: "Сэкономлено"), String(localized: "~\(savedMin) мин"))
                self.mini(String(localized: "За неделю"), String(localized: "\(weekWords) words"))
            }
            .padding(.top, 8)

            Spacer(minLength: 14)

            HomeWeekBars(values: week)
                .frame(height: 40)
            HStack(spacing: 4) {
                ForEach(days, id: \.self) { day in
                    Text(Self.weekday(day))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .modifier(HomeCard())
    }

    private func mini(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit().lineLimit(1)
        }
        .fixedSize()
    }

    private static func todayWordCount(_ count: Int) -> AttributedString {
        let formattedNumber = TranscriptionHistoryView.number(count)
        var label = AttributedString(String(localized: "\(count) слов", locale: AppLanguage.current.locale))
        label.font = .system(size: 15, weight: .medium)
        label.foregroundColor = .secondary
        if label.range(of: formattedNumber) == nil, let digits = label.range(of: String(count)) {
            label.replaceSubrange(digits, with: AttributedString(formattedNumber))
        }
        if let digits = label.range(of: formattedNumber) {
            label[digits].font = .system(size: 40, weight: .bold)
            label[digits].foregroundColor = .primary
        }
        return label
    }

    private static func weekday(_ day: Date) -> String {
        let f = DateFormatter()
        f.locale = ru
        f.dateFormat = "EEEEEE"
        let s = f.string(from: day)
        return AppLanguage.current == .russian ? s.lowercased() : s
    }
}

private struct HomeWeekBars: View {
    let values: [Int]

    var body: some View {
        let peak = max(1, self.values.max() ?? 1)
        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(Array(self.values.enumerated()), id: \.offset) { index, value in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(index == self.values.count - 1 ? Color(nsColor: .mvViolet) : Color.primary.opacity(0.14))
                        .frame(maxWidth: 22)
                        .frame(height: max(3, geo.size.height * CGFloat(value) / CGFloat(peak)))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }
}

// MARK: - Quick settings

private struct HomeQuickSettingsCard: View {
    var onEditShortcut: ((Int) -> Void)?
    @Binding var modelPickerOpen: Bool

    @EnvironmentObject private var appServices: AppServices
    @Environment(\.theme) private var theme
    @ObservedObject private var settings = SettingsStore.shared

    private static let lastSoundKey = "MVHomeLastStartSound"

    var body: some View {
        VStack(spacing: 0) {
            self.row(icon: "waveform", title: String(localized: "Модель"), caption: self.modelCaption) {
                MVModelPickerToggle(isOpen: self.$modelPickerOpen, title: String(localized: "Выбрать"))
            }
            if self.modelPickerOpen {
                MVModelPickerPanel(appServices: self.appServices, theme: self.theme)
                    .padding(.bottom, 2)
                    .transition(.modifier(active: MVRevealDown(collapsed: true), identity: MVRevealDown(collapsed: false)))
            }
            Divider().opacity(0.5)
            self.row(icon: "command", title: String(localized: "Диктовка"), caption: self.settings.hotkeyMode.displayName) {
                HStack(spacing: 5) {
                    ForEach(Array(self.settings.primaryDictationShortcuts.prefix(2).enumerated()), id: \.offset) { index, shortcut in
                        Button { self.onEditShortcut?(index) } label: {
                            HomeKeyChip(shortcut: shortcut)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Изменить это сочетание")
                        .accessibilityLabel("Изменить сочетание \(shortcut.displayString)")
                    }
                }
            }
            Divider().opacity(0.5)
            self.row(icon: "speaker.wave.2", title: String(localized: "Звук записи"), caption: nil) {
                HStack(spacing: 10) {
                    MVVolumeSlider(
                        value: Binding(
                            get: { Double(self.settings.transcriptionSoundVolume) },
                            set: { self.settings.transcriptionSoundVolume = Float($0) }
                        )
                    ) { editing in
                        if !editing {
                            TranscriptionSoundPlayer.shared.playPreviewAtVolume(self.settings.transcriptionSoundVolume)
                        }
                    }
                    .frame(width: 150)
                    .disabled(!self.soundOn)
                    .opacity(self.soundOn ? 1 : 0.4)
                    Toggle("Звук записи", isOn: Binding(get: { self.soundOn }, set: self.setSound))
                        .toggleStyle(.mvSwitch)
                        .labelsHidden()
                }
            }
            Divider().opacity(0.5)
            self.row(icon: "rectangle.and.text.magnifyingglass", title: String(localized: "Вид при записи"), caption: nil) {
                RecordingOverlayStylePicker()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .modifier(HomeCard())
    }

    private func row<Trailing: View>(
        icon: String, title: String, caption: String?, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
                if let caption {
                    Text(caption).font(.system(size: 11.5)).foregroundStyle(.tertiary).lineLimit(1)
                        // Смена модели: буквы перетекают, старая и новая подписи не накладываются.
                        .contentTransition(.interpolate)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .frame(minHeight: 46)
    }

    // MARK: Model

    private var modelCaption: String {
        let asr = self.appServices.asr
        if asr.downloadingModelId != nil {
            let percent = Int(((asr.downloadProgress ?? 0) * 100).rounded())
            return asr.isCancellingModelDownload ? String(localized: "Отмена…") : String(localized: "Скачивается · \(percent) %")
        }
        // Загрузку в память не пишем: при переключении скачанных моделей подпись мигала «Загрузка…».
        return self.settings.selectedSpeechModel.mvCaption
    }

    // MARK: Sound

    private var soundOn: Bool {
        self.settings.enableTranscriptionSounds && self.settings.transcriptionStartSound != .none
    }

    /// Off keeps the chosen sound aside, so turning it back on restores it.
    private func setSound(_ on: Bool) {
        let defaults = UserDefaults.standard
        if on {
            let saved = defaults.string(forKey: Self.lastSoundKey).flatMap(SettingsStore.TranscriptionStartSound.init(rawValue:))
            if self.settings.transcriptionStartSound == .none {
                self.settings.transcriptionStartSound = (saved == nil || saved == SettingsStore.TranscriptionStartSound.none) ? .petal : saved!
            }
            self.settings.enableTranscriptionSounds = true
            TranscriptionSoundPlayer.shared.playPreview(sound: self.settings.transcriptionStartSound)
        } else {
            if self.settings.transcriptionStartSound != .none {
                defaults.set(self.settings.transcriptionStartSound.rawValue, forKey: Self.lastSoundKey)
            }
            self.settings.transcriptionStartSound = .none
        }
    }
}

/// A dictation key as a small keycap: «Правый ⌘», «⌥⌃ 🖱».
/// A shortcut on Главная: the same keycaps as on «Клавиши», compact.
private struct HomeKeyChip: View {
    let shortcut: HotkeyShortcut

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(MVKeycap.keys(self.shortcut.displayString).enumerated()), id: \.offset) { _, key in
                MVKeycap(key: key, compact: true)
            }
        }
    }
}

/// Small segmented control: soft track, white pill under the chosen option.
struct MVSegment: View {
    let options: [String]
    let selection: Int?
    let select: (Int) -> Void
    /// Index of the option under the mouse, nil when the mouse leaves it.
    var hover: ((Int?) -> Void)? = nil

    @Namespace private var pill
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mvTintedGlass) private var tinted

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(self.options.enumerated()), id: \.offset) { index, title in
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.86)) { self.select(index) }
                } label: {
                    Text(title)
                        .font(.system(size: 12.5, weight: self.selection == index ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 11)
                        .frame(height: 24)
                        .background {
                            if self.selection == index {
                                // Light glass lens under the chosen option.
                                Capsule()
                                    .fill(MVControlColor.plate(dark: self.colorScheme == .dark, tinted: self.tinted))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(self.colorScheme == .dark ? 0.18 : 0.9), lineWidth: 0.5))
                                    .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.25 : 0.12), radius: 3, y: 1)
                                    .matchedGeometryEffect(id: "pill", in: self.pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityAddTraits(self.selection == index ? .isSelected : [])
                .onHover { inside in self.hover?(inside ? index : nil) }
            }
        }
        .padding(3)
        .background(Capsule().fill(MVControlColor.well(dark: self.colorScheme == .dark, tinted: self.tinted)))
        .overlay(Capsule().strokeBorder(self.tinted ? MVControlColor.hairline(dark: self.colorScheme == .dark, tinted: true) : Color.primary.opacity(0.06), lineWidth: 0.5))
        .fixedSize()
    }
}

// MARK: - Blink where a setting lives

/// A click on Главная that leads to another screen (a keycap → Клавиши, a model that isn't
/// downloaded → Модель) blinks the row it leads to twice, to show where it lives.
/// Nothing else happens: no recording, no download.
@MainActor
final class RowFlash: ObservableObject {
    static let shared = RowFlash()

    /// Key of the row to blink, with a fresh id per click.
    @Published private(set) var request: (key: String, id: UUID)?

    func flash(_ key: String) {
        self.request = (key, UUID())
    }

    static func shortcutKey(_ index: Int) -> String { "shortcut-\(index)" }
    static func modelKey(_ id: String) -> String { "model-\(id)" }
}

/// Soft violet fill behind a row: in, out, in, out over ~1.5 s. No outline.
struct RowFlashHighlight: ViewModifier {
    let key: String
    var horizontalBleed: CGFloat = 8
    var verticalBleed: CGFloat = 5

    @ObservedObject private var flash = RowFlash.shared
    @State private var level: Double = 0
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .mvViolet).opacity(0.18 * self.level))
                    .padding(.horizontal, -self.horizontalBleed)
                    .padding(.vertical, -self.verticalBleed)
                    .allowsHitTesting(false)
            )
            .onChange(of: self.flash.request?.id) { _, _ in
                guard let request = self.flash.request, request.key == self.key else { return }
                self.blink()
            }
            .onAppear {
                // The target screen may appear after the click (the page slides in).
                if let request = self.flash.request, request.key == self.key { self.blink() }
            }
            .onDisappear { self.task?.cancel(); self.level = 0 }
    }

    private func blink() {
        self.task?.cancel()
        self.task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000) // let the page settle first
            for target in [1.0, 0.25, 1.0, 0.0] {
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: target == 0 ? 0.5 : 0.3)) { self.level = target }
                try? await Task.sleep(nanoseconds: target == 0 ? 500_000_000 : 330_000_000)
            }
            // Only once: coming back to the screen later shouldn't blink again.
            if RowFlash.shared.request?.key == self.key { RowFlash.shared.clear() }
        }
    }
}

extension RowFlash {
    fileprivate func clear() { self.request = nil }
}
