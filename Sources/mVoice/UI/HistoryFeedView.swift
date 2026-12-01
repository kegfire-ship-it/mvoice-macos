import AppKit
import SwiftUI

/// Главная, variant «Сводка»: today and quick settings on top (`HomeOverview`), then
/// dictations grouped by day. Hovering a row shows «Скопировать». History is kept for 30 days.
struct TranscriptionHistoryView: View {
    /// Opens Настройки → Клавиши with the clicked dictation shortcut ready to record.
    var onEditShortcut: ((Int) -> Void)?
    /// Opens «Модель» with the row of a model that isn't downloaded yet blinking.
    var onShowModel: ((SettingsStore.SpeechModel) -> Void)?
    /// Shared with the window's shortcut recorder: the screenshot tip records its key here.
    var activeShortcutRecordingTarget: Binding<ShortcutRecordingTarget?> = .constant(nil)
    var shortcutRecordingMessage: Binding<String?> = .constant(nil)

    @ObservedObject private var historyStore = TranscriptionHistoryStore.shared

    @State private var query = ""
    @State private var isScrolled = false
    @State private var copiedID: UUID?
    @State private var flashID: UUID?
    @State private var feedbackTask: Task<Void, Never>?
    /// How many dictations the feed draws; «Показать ещё» adds another page.
    @State private var shownLimit = Self.pageSize

    private static let pageSize = 50

    private static var locale: Locale { AppLanguage.current.locale }

    private var entries: [TranscriptionHistoryEntry] {
        self.historyStore.search(query: self.query)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 20)
                    if self.query.isEmpty {
                        ScreenshotTipCard(
                            entries: self.historyStore.entries,
                            activeShortcutRecordingTarget: self.activeShortcutRecordingTarget,
                            shortcutRecordingMessage: self.shortcutRecordingMessage
                        )
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                        HomeOverview(entries: self.historyStore.entries, onEditShortcut: self.onEditShortcut, onShowModel: self.onShowModel)
                            .padding(.horizontal, 24)
                            .padding(.bottom, 10)
                    }
                    if let error = self.historyStore.persistenceError {
                        HStack(spacing: 10) {
                            Text(error).font(.callout).foregroundStyle(.secondary)
                            Button("Повторить") { self.historyStore.retryPersistence() }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 12)
                    }
                    if self.historyStore.isLoading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(40)
                    } else if self.entries.isEmpty {
                        self.emptyState
                    } else {
                        let entries = self.entries
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(self.dayGroups(entries), id: \.day) { group in
                                self.dayHeader(group)
                                ForEach(group.items) { entry in
                                    HistoryFeedRow(
                                        entry: entry,
                                        query: self.query,
                                        isCopied: self.copiedID == entry.id,
                                        isFlashing: self.flashID == entry.id,
                                        copy: { self.copy(entry) },
                                        delete: { self.historyStore.deleteEntry(id: entry.id) }
                                    )
                                    .id(entry.id)
                                }
                            }
                        }
                        .padding(.horizontal, 12)
                        if entries.count > self.shownLimit {
                            self.showMoreButton(remaining: entries.count - self.shownLimit)
                        }
                        self.footer
                    }
                }
                .padding(.bottom, 16)
                .frame(maxWidth: MVPageLayout.Width.standard.maximum, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { _, scrolled in
                self.isScrolled = scrolled
            }
            .mvScrollTopEdge(scrolled: self.isScrolled)
            .onChange(of: self.historyStore.searchSelectionRequest) { _, request in
                guard let id = request?.entryID else { return }
                self.query = ""
                // The found dictation may sit past the shown pages: open enough of them.
                if let index = self.historyStore.entries.firstIndex(where: { $0.id == id }), index >= self.shownLimit {
                    self.shownLimit = (index / Self.pageSize + 1) * Self.pageSize
                }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
                    self.flash(id)
                }
            }
            .onChange(of: self.query) { _, _ in self.shownLimit = Self.pageSize }
        }
        // No own fill: the window background (with its glass setting) shows through.
        .onDisappear { self.feedbackTask?.cancel() }
    }

    // MARK: Header and tiles

    private var header: some View {
        HStack(spacing: 12) {
            Text("История")
                .font(.system(size: 22, weight: .bold))
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Поиск", text: self.$query)
                    .textFieldStyle(.plain)
                if !self.query.isEmpty {
                    Button { self.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Очистить поиск")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(width: 240, height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    // MARK: Days

    /// `words` counts the whole day, also the dictations not shown yet.
    private struct DayGroup { let day: Date; var items: [TranscriptionHistoryEntry]; var words: Int }

    /// Only the first `shownLimit` dictations get rows; the day totals still cover every one.
    private func dayGroups(_ entries: [TranscriptionHistoryEntry]) -> [DayGroup] {
        let cal = Calendar.current
        var groups: [DayGroup] = []
        for (index, entry) in entries.enumerated() {
            let day = cal.startOfDay(for: entry.timestamp)
            if groups.last?.day != day {
                if index >= self.shownLimit { break }
                groups.append(DayGroup(day: day, items: [], words: 0))
            }
            if index < self.shownLimit { groups[groups.count - 1].items.append(entry) }
            groups[groups.count - 1].words += Self.words(entry.processedText)
        }
        return groups
    }

    private func showMoreButton(remaining: Int) -> some View {
        Button {
            self.shownLimit += Self.pageSize
        } label: {
            Text("Показать ещё \(Self.number(min(remaining, Self.pageSize)))")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(maxWidth: .infinity, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }

    private func dayHeader(_ group: DayGroup) -> some View {
        let words = group.words
        return HStack(alignment: .firstTextBaseline) {
            Text(Self.dayTitle(group.day))
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Text(String(localized: "\(words) words"))
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: self.query.isEmpty ? "waveform" : "magnifyingglass")
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(self.query.isEmpty ? String(localized: "Здесь появятся ваши диктовки") : String(localized: "Ничего не нашлось"))
                .font(.system(size: 14, weight: .medium))
            if self.query.isEmpty {
                Text("Держите правый ⌘ и говорите")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 80)
    }

    private var footer: some View {
        HStack {
            Text("История хранится \(TranscriptionHistoryStore.retentionDays) дней только на этом Mac")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Очистить историю…") { self.confirmClear() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.mvGreen)
                .focusable(false)
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
    }

    // MARK: Actions

    private func copy(_ entry: TranscriptionHistoryEntry) {
        AnalyticsService.shared.recordHistoryCopy()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.text(of: entry), forType: .string)
        self.copiedID = entry.id
        self.feedbackTask?.cancel()
        self.feedbackTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { self.copiedID = nil }
        }
    }

    private func flash(_ id: UUID) {
        self.flashID = id
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            withAnimation(.easeOut(duration: 0.4)) { if self.flashID == id { self.flashID = nil } }
        }
    }

    // MARK: Formatting

    /// System alert, but with no focus ring on its buttons.
    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = String(localized: "Очистить историю?")
        alert.informativeText = String(localized: "Все записи (\(self.historyStore.entries.count)) удалятся без возможности вернуть.")
        alert.alertStyle = .warning
        let cancel = alert.addButton(withTitle: String(localized: "Отмена"))
        let clear = alert.addButton(withTitle: String(localized: "Очистить"))
        clear.hasDestructiveAction = true
        // Return cancels (safe default); clearing needs a deliberate click.
        cancel.keyEquivalent = "\r"
        clear.keyEquivalent = ""
        for button in [cancel, clear] { button.focusRingType = .none; button.refusesFirstResponder = true }
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertSecondButtonReturn { self.historyStore.clearAllHistory() }
        }
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: handle)
            alert.window.initialFirstResponder = nil
            alert.window.makeFirstResponder(nil)
        } else {
            handle(alert.runModal())
        }
    }

    static func text(of entry: TranscriptionHistoryEntry) -> String {
        let processed = entry.processedText.trimmingCharacters(in: .whitespacesAndNewlines)
        return processed.isEmpty ? entry.rawText.trimmingCharacters(in: .whitespacesAndNewlines) : processed
    }

    static func words(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
    }

    static func number(_ n: Int) -> String {
        let f = NumberFormatter()
        f.locale = Self.locale
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    static func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return String(localized: "Сегодня") }
        if cal.isDateInYesterday(day) { return String(localized: "Вчера") }
        let f = DateFormatter()
        f.locale = Self.locale
        f.setLocalizedDateFormatFromTemplate(cal.isDate(day, equalTo: Date(), toGranularity: .year) ? "EEEEdMMMM" : "dMMMMy")
        let s = f.string(from: day)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    static func time(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Self.locale
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }
}

// MARK: - Pieces

private struct HistoryFeedRow: View {
    let entry: TranscriptionHistoryEntry
    let query: String
    let isCopied: Bool
    let isFlashing: Bool
    let copy: () -> Void
    let delete: () -> Void

    @State private var hovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if self.entry.appName.isEmpty {
                    Color.clear
                } else {
                    HistoryAppIcon(appName: self.entry.appName)
                        .scaleEffect(18.0 / 22.0)
                        .help(self.entry.appName)
                }
            }
            .frame(width: 18, height: 18)
            .accessibilityLabel(self.entry.appName)

            Text(TranscriptionHistoryView.time(self.entry.timestamp))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 40, alignment: .leading)
                .padding(.top, 2)

            self.highlighted(TranscriptionHistoryView.text(of: self.entry))
                .font(.system(size: 13.5))
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Own column, so the button never covers the text.
            HistoryCopyButton(isCopied: self.isCopied, action: self.copy)
                .opacity(self.hovered || self.isCopied ? 1 : 0)
                .allowsHitTesting(self.hovered || self.isCopied)
                .padding(.top, -3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(self.isFlashing ? Color.mvGreen.opacity(0.14)
                    : self.hovered ? Color.primary.opacity(0.045) : .clear)
        )
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { self.hovered = h } }
        .contextMenu {
            Button("Скопировать", action: self.copy)
            Divider()
            Button("Удалить", role: .destructive, action: self.delete)
        }
    }

    private func highlighted(_ text: String) -> Text {
        let q = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Text(text) }
        var attributed = AttributedString(text)
        var searchStart = attributed.startIndex
        while let range = attributed[searchStart...].range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range].backgroundColor = Color.yellow.opacity(0.35)
            searchStart = range.upperBound
        }
        return Text(attributed)
    }
}

/// Icon-only copy button: no border, a soft fill under the pointer.
private struct HistoryCopyButton: View {
    let isCopied: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: self.action) {
            Image(systemName: self.isCopied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(self.isCopied ? Color.mvGreen : Color.secondary)
                .frame(width: 26, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(self.hovered ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { self.hovered = $0 }
        .help(self.isCopied ? String(localized: "Скопировано") : String(localized: "Скопировать"))
        .accessibilityLabel(self.isCopied ? String(localized: "Скопировано") : String(localized: "Скопировать"))
    }
}
