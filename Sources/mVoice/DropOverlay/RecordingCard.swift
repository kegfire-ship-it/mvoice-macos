import Combine
import AppKit
import SwiftUI

/// Look of the recording overlay — Настройки → Диктовка → «Вид при записи».
/// compact: the drop at the caret (`DropView`); expanded: card C with live words and the voice wave;
/// hidden: nothing on screen, only the menu bar blob shows the recording.
nonisolated enum RecordingOverlayStyle: String {
    case compact, expanded, hidden

    static let defaultsKey = "MVRecordingOverlayStyle"

    static var current: RecordingOverlayStyle {
        RecordingOverlayStyle(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .compact
    }
}

/// «Компактный / Раскрытый / Без индикатора» switch for the settings screen.
/// Hovering an option shows what it looks like above the switch (`RecordingStyleHint.swift`).
struct RecordingOverlayStylePicker: View {
    private static let styles: [RecordingOverlayStyle] = [.compact, .expanded, .hidden]
    @AppStorage(RecordingOverlayStyle.defaultsKey) private var raw = RecordingOverlayStyle.compact.rawValue
    @StateObject private var hint = RecordingStyleHintState()

    var body: some View {
        MVSegment(
            options: [String(localized: "Компактный"), String(localized: "Раскрытый"), String(localized: "Без индикатора")],
            selection: Self.styles.firstIndex(of: RecordingOverlayStyle(rawValue: self.raw) ?? .compact) ?? 0,
            select: { index in self.raw = Self.styles[index].rawValue },
            hover: { self.hint.hover($0) }
        )
        .overlay(RecordingStyleHintOverlay(state: self.hint))
        .accessibilityHint("Компактный: капля у курсора. Раскрытый: карточка со словами и волной голоса. Без индикатора: на экране ничего, запись видно только по значку в строке меню.")
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: RecordingStyleHintState.debugHover)) { note in
            self.hint.hover(note.object as? Int)
        }
        #endif
    }
}

// MARK: - Model

/// State of one expanded card. Words come from the streaming preview of the recogniser;
/// the wave reads the sensitive voice level (same scale as the drop).
@MainActor
final class RecordingCardModel: ObservableObject {
    enum Phase: Equatable {
        case listening, thinking
        case leaving(inserted: Bool)
    }

    @Published var phase: Phase = .listening
    @Published private(set) var words: [String] = []
    let wave = RecordingWaveModel()

    func setText(_ text: String) {
        guard self.phase == .listening || self.phase == .thinking else { return }
        let newWords = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard newWords != self.words else { return }
        self.words = newWords
        self.wave.colored = !newWords.isEmpty
    }

    func setPhase(_ phase: Phase) {
        guard self.phase != phase else { return }
        #if DEBUG
        self.wave.flushFrameStats(next: "\(phase)")
        #endif
        self.phase = phase
        self.wave.listening = phase == .listening
        if phase == .thinking { self.wave.thinkingSince = RecordingWaveModel.nowMs() }
    }
}

/// The scrolling voice wave of card C: one bar every 4 pt, a new sample every 30 ms,
/// grey until the first words arrive, then mVoice violet; while thinking a light runs along it.
nonisolated final class RecordingWaveModel: @unchecked Sendable {
    var rawDisplay = 0.0
    var colored = false
    var listening = true
    var thinkingSince: Double?

    private struct Sample { var v: Double; var c: Bool }
    private var samples: [Sample] = []
    private var disp = 0.0
    private var lastPush: Double?
    private var last: Double?

    static func nowMs() -> Double { Date().timeIntervalSinceReferenceDate * 1000 }

    #if DEBUG
    /// Frame gaps of the wave, per phase — logged as CARD_FRAMES when the phase changes.
    private var statsPhase = "listening"
    private var statsFrames = 0, statsGaps34 = 0, statsGaps50 = 0
    private var statsMaxGap = 0.0

    func noteFrame(gapMs gap: Double) {
        self.statsFrames += 1
        if gap > 34 { self.statsGaps34 += 1 }
        if gap > 50 {
            self.statsGaps50 += 1
            let line = "CARD_GAP \(Int(gap))ms phase=\(self.statsPhase)"
            DispatchQueue.main.async { DebugLogger.shared.info(line, source: "RecordingCard") }
        }
        self.statsMaxGap = max(self.statsMaxGap, gap)
    }

    func flushFrameStats(next phase: String) {
        let line = "CARD_FRAMES phase=\(self.statsPhase) frames=\(self.statsFrames) gaps>34ms=\(self.statsGaps34) gaps>50ms=\(self.statsGaps50) maxGapMs=\(Int(self.statsMaxGap))"
        DispatchQueue.main.async { DebugLogger.shared.info(line, source: "RecordingCard") }
        self.statsPhase = phase
        self.statsFrames = 0; self.statsGaps34 = 0; self.statsGaps50 = 0; self.statsMaxGap = 0
    }
    #endif

    func draw(in ctx: inout GraphicsContext, size: CGSize, nowMs now: Double, accent: Color, grey: Color) {
        #if DEBUG
        if let last = self.last { self.noteFrame(gapMs: now - last) }
        #endif
        let dt = min(50, max(0, now - (self.last ?? now)))
        self.last = now
        let target = self.listening ? self.rawDisplay : 0
        self.disp += (target - self.disp) * (1 - exp(-dt / (target > self.disp ? 20 : 70)))

        let interval = 30.0, step = 4.0, w = Double(size.width), h = Double(size.height)
        if self.lastPush == nil { self.lastPush = now }
        while now - (self.lastPush ?? now) >= interval {
            self.lastPush! += interval
            let v = self.listening ? min(1, max(0, self.disp * (0.75 + 0.5 * Double.random(in: 0...1)))) : 0
            self.samples.append(Sample(v: v, c: self.listening && self.colored))
            if Double(self.samples.count) > w / step + 3 { self.samples.removeFirst() }
        }
        let frac = (now - (self.lastPush ?? now)) / interval
        let sx = self.thinkingSince.map { ((now - $0) / 650).truncatingRemainder(dividingBy: 1) * (w + 80) - 40 } ?? -999

        for k in 0..<self.samples.count {
            let s = self.samples[self.samples.count - 1 - k]
            let x = w - 3 - (Double(k) + frac) * step
            if x < 1 { break }
            let shim = exp(-pow((x - sx) / 26, 2))
            let bar = max(2, s.v * (h - 4)) + shim * 3
            var line = Path()
            line.move(to: CGPoint(x: x, y: h / 2 - bar / 2 + 1))
            line.addLine(to: CGPoint(x: x, y: h / 2 + bar / 2 - 1))
            var c = ctx
            c.opacity = min(1, max(0, x / 50)) * (0.55 + 0.45 * shim)
            c.stroke(line, with: .color(s.c || shim > 0.3 ? accent : grey), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }
}

// MARK: - View

/// Holds the current card for the warm card panel. nil = empty panel, no frames scheduled.
@MainActor
final class RecordingCardSlot: ObservableObject {
    @Published var card: RecordingCardModel?
}

/// Root of the card panel's hosting view, created once. A new card gets a fresh view.
struct RecordingCardSlotView: View {
    @ObservedObject var slot: RecordingCardSlot

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        ZStack {
            if let card = slot.card {
                RecordingCardView(model: card).id(ObjectIdentifier(card))
            }
        }
    }
}

/// Card C: 330 pt glass card under the caret, live words on top (the last one highlighted
/// and kept in the centre), the voice wave below. Same glass, corners and shadow as the
/// «не вставилось» window (`DictationTextCard`), so it can open into it.
struct RecordingCardView: View {
    @ObservedObject var model: RecordingCardModel

    static let width: CGFloat = 330
    static let height: CGFloat = 70
    static var inset: CGFloat { DictationTextCard.shadowInset }

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false

    private var dark: Bool { self.colorScheme == .dark }
    private var accent: Color { self.dark ? Color(red: 0x8c / 255, green: 0x8a / 255, blue: 1) : Color(red: 0x5e / 255, green: 0x5c / 255, blue: 0xe6 / 255) }
    private var accentText: Color { self.dark ? Color(red: 0xa9 / 255, green: 0xa7 / 255, blue: 1) : Color(red: 0x4b / 255, green: 0x49 / 255, blue: 0xd6 / 255) }
    private var accentSoft: Color { self.dark ? Color(red: 140 / 255, green: 138 / 255, blue: 1, opacity: 0.2) : Color(red: 94 / 255, green: 92 / 255, blue: 230 / 255, opacity: 0.12) }
    private var grey: Color { self.dark ? Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255, opacity: 0.5) : Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255, opacity: 0.5) }

    private var leaving: Bool { if case .leaving = self.model.phase { return true } else { return false } }
    private var leftInserted: Bool { self.model.phase == .leaving(inserted: true) }

    var body: some View {
        let accent = self.accent, grey = self.grey, wave = self.model.wave
        VStack(spacing: 3) {
            LiveWordsRow(words: self.model.words, accentText: self.accentText, accentSoft: self.accentSoft)
                .frame(height: 26)
            TimelineView(.animation) { timeline in
                Canvas { ctx, size in
                    wave.draw(in: &ctx, size: size, nowMs: timeline.date.timeIntervalSinceReferenceDate * 1000, accent: accent, grey: grey)
                }
            }
            .frame(height: 24)
        }
        .padding(.top, 9)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(width: Self.width, height: Self.height)
        .dictationCardGlass()
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(self.dark ? Color.white.opacity(0.13) : Color.black.opacity(0.1), lineWidth: 0.5)
        )
        .compositingGroup()
        .shadow(color: .black.opacity(self.dark ? 0.5 : 0.18), radius: 16, y: 8)
        .shadow(color: .black.opacity(self.dark ? 0.3 : 0.08), radius: 3, y: 1)
        .scaleEffect(!self.appeared ? 0.94 : self.leftInserted ? 0.97 : self.leaving ? 0.985 : 1, anchor: .top)
        .offset(y: !self.appeared ? -4 : self.leftInserted ? 5 : 0)
        .opacity(!self.appeared || self.leaving ? 0 : 1)
        .animation(.easeOut(duration: self.leftInserted ? 0.23 : 0.34), value: self.model.phase)
        .padding(Self.inset)
        .allowsHitTesting(false)
        .onAppear {
            // Start the spring on the next pass, after the hidden first frame is on screen,
            // so the whole appear motion is seen instead of starting mid-way.
            DispatchQueue.main.async {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) { self.appeared = true }
            }
        }
    }
}

/// One line of live words, drawn frame by frame (like the wave) so the shift and the new word
/// never cross-fade. The newest word is highlighted and slides to the centre; older words drift
/// left and fade at the edge. «Слушаю…» until the first word.
private struct LiveWordsRow: View {
    let words: [String]
    let accentText: Color
    let accentSoft: Color

    @State private var row = LiveWordsModel()

    var body: some View {
        let row = self.row, words = self.words, accentText = self.accentText, accentSoft = self.accentSoft
        ZStack {
            TimelineView(.animation) { timeline in
                Canvas { ctx, size in
                    row.draw(in: &ctx, size: size, words: words, nowMs: timeline.date.timeIntervalSinceReferenceDate * 1000,
                             accentText: accentText, accentSoft: accentSoft)
                }
            }
            .mask(
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.3),
                    .init(color: .black, location: 0.84),
                    .init(color: .clear, location: 1),
                ], startPoint: .leading, endPoint: .trailing)
            )

            Text("Слушаю…")
                .font(.system(size: 15))
                .foregroundStyle(.tertiary)
                .opacity(words.isEmpty ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: words.isEmpty)
        }
        .frame(height: 26)
    }
}

/// Positions and timing of the live words: when each word appeared (0.2 s fade + rise of 7 pt)
/// and a smoothed shift that keeps the newest word centred.
nonisolated private final class LiveWordsModel: @unchecked Sendable {
    private var appearedAt: [Double] = []
    private var measured: [(word: String, width: CGFloat)] = []
    private var shift: Double?
    private var last: Double?

    func draw(in ctx: inout GraphicsContext, size: CGSize, words: [String], nowMs now: Double,
              accentText: Color, accentSoft: Color) {
        let dt = min(50, max(0, now - (self.last ?? now)))
        self.last = now
        if words.count < self.appearedAt.count { self.appearedAt.removeLast(self.appearedAt.count - words.count) }
        while self.appearedAt.count < words.count { self.appearedAt.append(now) }
        guard !words.isEmpty else { self.shift = nil; return }

        // Each word is measured once (cached by position + text); only the words that are
        // on screen are resolved and drawn. Measuring every word of a long dictation on every
        // frame made the card slower the longer you spoke.
        let pad: CGFloat = 5
        if self.measured.count > words.count { self.measured.removeLast(self.measured.count - words.count) }
        for i in 0..<words.count where i >= self.measured.count || self.measured[i].word != words[i] {
            let r = ctx.resolve(Text(words[i]).font(.system(size: 15, weight: .medium)))
            let w = r.measure(in: CGSize(width: 1000, height: 26)).width + pad * 2
            if i < self.measured.count { self.measured[i] = (words[i], w) } else { self.measured.append((words[i], w)) }
        }
        let lastWidth = self.measured[words.count - 1].width
        let before = self.measured.dropLast().reduce(0) { $0 + $1.width }
        let target = Double(size.width / 2 - (before + lastWidth / 2))
        // Smooth follow (~0.15 s); the first word lands in place.
        if let shift = self.shift {
            self.shift = shift + (target - shift) * (1 - exp(-dt / 70))
        } else {
            self.shift = target
        }
        var x = CGFloat(self.shift ?? target)
        let midY = size.height / 2
        for i in 0..<words.count {
            let w = self.measured[i].width
            defer { x += w }
            guard x + w > 0, x < size.width else { continue }
            let isLast = i == words.count - 1
            let t = min(1, max(0, (now - self.appearedAt[i]) / 200))
            let ease = 1 - pow(1 - t, 3)
            var c = ctx
            c.opacity = ease
            c.translateBy(x: 0, y: 7 * (1 - ease))
            if isLast {
                let box = Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: 7, style: .continuous)
                c.fill(box, with: .color(accentSoft))
            }
            let r = ctx.resolve(Text(words[i]).font(.system(size: 15, weight: .medium))
                .foregroundStyle(isLast ? AnyShapeStyle(accentText) : AnyShapeStyle(.secondary)))
            c.draw(r, at: CGPoint(x: x + pad, y: midY), anchor: .leading)
        }
    }
}

#if DEBUG
// MARK: - Debug demo

/// `com.kegfire.mvoice.dev.showRecordingCard` (object: compact / expanded / fail / insert):
/// plays one dictation on the overlay with a simulated voice and words, without the microphone.
enum RecordingCardDebugDemo {
    private static var timer: Timer?

    static func run(_ mode: String) {
        timer?.invalidate()
        let words = "Привет это проверка большой карточки со словами которые появляются по ходу речи".split(separator: " ").map(String.init)
        let start = Date()
        let listen = 4.0
        DropOverlay.show()
        let t = Timer(timeInterval: 1 / 60, repeats: true) { timer in
            MainActor.assumeIsolated {
                let e = Date().timeIntervalSince(start)
                if e < listen {
                    let syl = 0.5 + 0.5 * sin(2 * .pi * 4.3 * e)
                    DropOverlay.setDecibels(e > 0.6 ? -40 + 22 * syl + Double.random(in: -3...3) : -70)
                    let n = e < 0.9 ? 0 : min(words.count, Int((e - 0.9) / 0.28) + 1)
                    DropOverlay.setLiveText(words.prefix(n).joined(separator: " "))
                } else {
                    timer.invalidate()
                    DropOverlay.thinking()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                        MainActor.assumeIsolated {
                            if mode == "fail" {
                                DeliveryFailureOverlayController.shared.show(kind: .noEditableTarget, transcript: words.joined(separator: " ") + ".")
                            }
                            DropOverlay.finish(inserted: mode != "fail")
                        }
                    }
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
#endif
