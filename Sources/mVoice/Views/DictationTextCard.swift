import SwiftUI

/// mVoice: the small window left near the caret when dictated text could not be inserted.
/// Look only — showing, placement and dragging live in `DeliveryFailureOverlayController`.
/// It closes by the hover cross (inside, top-right), after a copy, or after
/// `lifetime` seconds — a thin line along the top edge runs out meanwhile; hovering pauses it.
///
/// Card C from the design sketch: glass, 15 pt text (up to 6 lines, then it scrolls with a thin
/// violet thumb and a bottom fade while more text is below), one violet «Скопировать» pill.
/// It grows out of the drop (top-left corner) when it appears.
/// With a `reason`, one quiet line above the text says why it was not inserted (with no text,
/// e.g. a failed edit, the card is that line alone); with
/// `onOpenSettings`, a quiet «Открыть настройки» pill sits left of «Скопировать».
struct DictationTextCard: View {
    let text: String
    let didCopy: Bool
    let onCopy: () -> Void
    let onClose: () -> Void
    /// Height of the expanded recording card it replaces: the window then grows down out of it
    /// instead of growing out of the drop.
    var growFromHeight: CGFloat? = nil
    /// One line above the text: why it was not inserted.
    var reason: String? = nil
    /// Shows «Открыть настройки» next to «Скопировать».
    var onOpenSettings: (() -> Void)? = nil

    /// Room around the card for its own shadow (the panel has no system shadow, so it can animate).
    static let shadowInset: CGFloat = 24

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    @State private var hovered = false
    @State private var closeHovered = false
    @State private var settingsHovered = false
    /// Lifetime timer: time already spent, and when the current running stretch began (nil = paused).
    @State private var spent: TimeInterval = 0
    @State private var runningSince: Date? = Date()
    @State private var closeTask: Task<Void, Never>?

    static let lifetime: TimeInterval = 30
    @State private var textHeight: CGFloat = 0
    @State private var scroll = ScrollState()

    private static let fontSize: CGFloat = 15
    private static let lineHeight: CGFloat = 15 * 1.45
    private static let maxTextHeight: CGFloat = lineHeight * 6

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let reason = self.reason {
                Text(reason)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.leading, 2)
                    .padding(.trailing, 18)
                    .padding(.top, 1)
                    .padding(.bottom, -3)
            }
            if !self.text.isEmpty {
                self.textArea
            }
            if !self.text.isEmpty || self.onOpenSettings != nil {
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if let onOpenSettings = self.onOpenSettings {
                        self.settingsButton(onOpenSettings)
                    }
                    if !self.text.isEmpty {
                        self.copyButton
                    }
                }
                .padding(.bottom, 2)
            }
        }
        .padding(.top, 9)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(width: 330)
        .dictationCardGlass()
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(self.colorScheme == .dark ? Color.white.opacity(0.13) : Color.black.opacity(0.1), lineWidth: 0.5)
        )
        .compositingGroup()
        .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.5 : 0.18), radius: 16, y: 8)
        .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.3 : 0.08), radius: 3, y: 1)
        .overlay(alignment: .topLeading) { self.timerLine }
        .overlay(alignment: .topTrailing) { self.closeButton.padding(.top, 6).padding(.trailing, 6) }
        .scaleEffect(self.appeared || self.growFromHeight != nil ? 1 : 0.15, anchor: .topLeading)
        .opacity(self.appeared || self.growFromHeight != nil ? 1 : 0)
        .blur(radius: self.appeared || self.growFromHeight != nil ? 0 : 6)
        .onHover { self.hovered = $0 }
        .padding(Self.shadowInset)
        .mask { self.growMask }
        .onChange(of: self.hovered || self.closeHovered) { _, over in self.setTimerPaused(over) }
        .onDisappear { self.closeTask?.cancel() }
        .onAppear {
            self.scheduleClose()
            if self.reduceMotion {
                self.appeared = true
            } else {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) { self.appeared = true }
            }
        }
    }

    /// Grow-down from the recording card: a card-shaped window whose height runs from the card's
    /// height to the full one; the shadow comes back once it is open.
    @ViewBuilder
    private var growMask: some View {
        if let from = self.growFromHeight {
            GeometryReader { g in
                let full = g.size.height - Self.shadowInset * 2
                ZStack(alignment: .top) {
                    Rectangle().opacity(self.appeared ? 1 : 0)
                        .animation(.easeOut(duration: 0.2).delay(0.22), value: self.appeared)
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .frame(width: g.size.width - Self.shadowInset * 2, height: self.appeared ? full : min(from, full))
                        .padding(.top, Self.shadowInset)
                }
                .frame(width: g.size.width, height: g.size.height, alignment: .top)
            }
        } else {
            Rectangle()
        }
    }

    // MARK: Text

    private var textView: some View {
        Text(self.text)
            .font(.system(size: Self.fontSize))
            .lineSpacing(Self.lineHeight - Self.fontSize * 1.2)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 2)
            .padding(.trailing, 18)
            .padding(.top, 1)
            .background(GeometryReader { g in
                Color.clear.preference(key: TextHeightKey.self, value: g.size.height)
            })
    }

    @ViewBuilder
    private var textArea: some View {
        let scrolls = self.textHeight > Self.maxTextHeight + 1
        ScrollView(.vertical) {
            self.textView
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(!scrolls)
        .frame(height: min(max(self.textHeight, Self.lineHeight), Self.maxTextHeight))
        .onPreferenceChange(TextHeightKey.self) { self.textHeight = $0 }
        .onScrollGeometryChange(for: ScrollState.self) { geo in
            ScrollState(offset: geo.contentOffset.y, content: geo.contentSize.height, visible: geo.containerSize.height)
        } action: { _, new in
            self.scroll = new
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: self.scroll.moreBelow ? 0.7 : 1),
                    .init(color: self.scroll.moreBelow ? .clear : .black, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
        )
        .overlay(alignment: .topTrailing) {
            if scrolls { self.thumb }
        }
    }

    /// Thin violet scroll thumb, no track. Its track starts below the close cross
    /// (cross: 6…24 pt from the card top, text area starts at 9 pt) so the two never line up.
    private static let thumbTopInset: CGFloat = 22
    private static let thumbBottomInset: CGFloat = 2

    private var thumb: some View {
        let s = self.scroll
        let visible = max(s.visible, 1)
        let track = max(1, visible - Self.thumbTopInset - Self.thumbBottomInset)
        let h = max(16, track * visible / max(s.content, visible))
        let travel = max(0, track - h)
        let maxOffset = max(1, s.content - visible)
        let y = Self.thumbTopInset + travel * min(1, max(0, s.offset / maxOffset))
        return Capsule()
            .fill(Color(nsColor: .mvViolet).opacity(self.hovered ? 0.55 : 0.3))
            .frame(width: 3, height: h)
            .offset(x: 6, y: y)
            .allowsHitTesting(false)
    }

    // MARK: Timer

    /// Thin violet line on the top edge; it shrinks to the left as the card's time runs out.
    private var timerLine: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: self.runningSince == nil)) { ctx in
            GeometryReader { g in
                Rectangle()
                    .fill(Color(nsColor: .mvViolet).opacity(0.5))
                    .frame(width: g.size.width * self.remaining(at: ctx.date), height: 2)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .allowsHitTesting(false)
    }

    private func remaining(at date: Date) -> CGFloat {
        let running = self.runningSince.map { date.timeIntervalSince($0) } ?? 0
        return CGFloat(max(0, 1 - (self.spent + running) / Self.lifetime))
    }

    private func setTimerPaused(_ paused: Bool) {
        if paused {
            guard let since = self.runningSince else { return }
            self.spent += Date().timeIntervalSince(since)
            self.runningSince = nil
            self.closeTask?.cancel()
        } else {
            guard self.runningSince == nil else { return }
            self.runningSince = Date()
            self.scheduleClose()
        }
    }

    private func scheduleClose() {
        self.closeTask?.cancel()
        let left = max(0, Self.lifetime - self.spent)
        let close = self.onClose
        self.closeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
            guard !Task.isCancelled else { return }
            close()
        }
    }

    // MARK: Close

    /// Quiet cross inside the top-right corner, shown only while the pointer is over the card.
    private var closeButton: some View {
        let visible = self.hovered || self.closeHovered
        return Button(action: self.onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(self.closeHovered ? 0.75 : 0.4))
                .frame(width: 18, height: 18)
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

    // MARK: Copy

    private var copyButton: some View {
        Button(action: self.onCopy) {
            HStack(spacing: 6) {
                Image(systemName: self.didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .semibold))
                Text(self.didCopy ? String(localized: "Скопировано") : String(localized: "Скопировать"))
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(self.didCopy && self.colorScheme == .dark ? Color(red: 0.02, green: 0.17, blue: 0.05) : .white)
            .padding(.vertical, 4)
            .padding(.horizontal, 11)
            .background(Capsule().fill(self.didCopy ? self.green : Color(nsColor: .mvViolet)))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.2), value: self.didCopy)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
    }

    private func settingsButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("Открыть настройки")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.85))
                .padding(.vertical, 4)
                .padding(.horizontal, 11)
                .background(Capsule().fill(Color.primary.opacity(self.settingsHovered ? 0.13 : 0.08)))
                .contentShape(Capsule())
                .animation(.easeOut(duration: 0.15), value: self.settingsHovered)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.settingsHovered = $0 }
    }

    private var green: Color {
        self.colorScheme == .dark
            ? Color(red: 0x32 / 255, green: 0xD7 / 255, blue: 0x4B / 255)
            : Color(red: 0x28 / 255, green: 0xCD / 255, blue: 0x41 / 255)
    }
}

private struct ScrollState: Equatable {
    var offset: CGFloat = 0
    var content: CGFloat = 0
    var visible: CGFloat = 0
    var moreBelow: Bool { self.content - self.visible - self.offset > 1 }
}

private struct TextHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
