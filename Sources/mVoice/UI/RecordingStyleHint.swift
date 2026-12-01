import Combine
import SwiftUI

// Hover hint for «Вид при записи: Компактный / Раскрытый» on Главная.
// Hover «Компактный» → the real drop appears above the switch; hover «Раскрытый» → the real
// card C with live words and the voice wave. Nothing else: no frame, no labels.
// Both are fed a fake voice, so they move like during a dictation.

/// Which preview is shown above the switch: 0 = drop, 1 = card, 2 = «nothing on screen» note, nil = none.
/// Shows after a short hover; moving to the other half swaps at once; leaving hides it.
@MainActor
final class RecordingStyleHintState: ObservableObject {
    @Published private(set) var shown: Int?
    #if DEBUG
    static let debugHover = Notification.Name("MVRecordingStyleHintDebugHover")
    #endif
    private var pending: DispatchWorkItem?

    func hover(_ index: Int?) {
        self.pending?.cancel()
        if let index {
            if self.shown != nil {
                self.set(index)
            } else {
                // Small delay, so passing the mouse over the switch does not flash the hint.
                self.schedule(after: 0.4) { self.set(index) }
            }
        } else {
            // Short grace: crossing the gap between the two halves must not blink.
            self.schedule(after: 0.08) { self.set(nil) }
        }
    }

    private func set(_ index: Int?) {
        guard self.shown != index else { return }
        withAnimation(.easeOut(duration: 0.18)) { self.shown = index }
    }

    private func schedule(after delay: Double, _ action: @escaping @MainActor () -> Void) {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        self.pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// The preview drawn above the switch. Placed by the switch's own size (overlay geometry).
struct RecordingStyleHintOverlay: View {
    @ObservedObject var state: RecordingStyleHintState

    /// Gap between the switch and the preview.
    private static let gap: CGFloat = 8

    var body: some View {
        GeometryReader { g in
            ZStack {
                if self.state.shown == 0 {
                    HintDropPreview()
                        .frame(width: 60, height: 60)
                        // in the same row, just left of the switch (like the real drop right of the caret);
                        // above it would sit on the volume slider's knob
                        .position(x: -22, y: g.size.height / 2)
                        .transition(.opacity)
                }
                if self.state.shown == 2 {
                    HintHiddenNote()
                        .fixedSize()
                        .position(x: g.size.width - 90, y: -Self.gap - 16)
                        .transition(.opacity)
                }
                if self.state.shown == 1 {
                    let w = RecordingCardView.width, h = RecordingCardView.height
                    HintCardPreview()
                        // right edge in line with the switch, so it stays inside the window
                        .position(x: g.size.width - w / 2, y: -Self.gap - h / 2)
                        .transition(.opacity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// «Без индикатора» has nothing to show: a small note says where the recording is seen instead.
private struct HintHiddenNote: View {
    var body: some View {
        HStack(spacing: 6) {
            MVBlobMark()
                .fill(Color(nsColor: .mvViolet), style: FillStyle(eoFill: true))
                .frame(width: 14, height: 14)
            Text("На экране ничего, только значок в строке меню")
                .font(.system(size: 12))
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Capsule().fill(.regularMaterial))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }
}

// MARK: - Fake voice

/// Syllables at ~4 Hz with short pauses between phrases, 0…1.
private func hintVoiceLevel(_ t: Double) -> Double {
    let phrase = t.truncatingRemainder(dividingBy: 3.2)
    guard phrase > 0.25, phrase < 2.7 else { return 0.05 }
    let syl = 0.5 + 0.5 * sin(2 * .pi * 4.3 * t)
    return 0.22 + 0.6 * syl * (0.8 + 0.2 * sin(t * 1.7))
}

/// Drives a preview at 60 Hz while it is on screen.
@MainActor
private final class HintTicker: ObservableObject {
    private var timer: Timer?
    private let start = Date()

    func run(_ tick: @escaping @MainActor (Double) -> Void) {
        self.timer?.invalidate()
        let start = self.start
        let t = Timer(timeInterval: 1 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { tick(Date().timeIntervalSince(start)) }
        }
        RunLoop.main.add(t, forMode: .common)
        self.timer = t
    }

    func stop() {
        self.timer?.invalidate()
        self.timer = nil
    }
}

// MARK: - Drop

struct HintDropPreview: View {
    @State private var model = DropModel()
    @StateObject private var ticker = HintTicker()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DropView(model: self.model)
            .onAppear {
                let model = self.model, calm = self.reduceMotion
                self.ticker.run { t in
                    // «Уменьшить движение»: no fake voice, the drop only breathes quietly
                    let lv = calm ? 0.05 : hintVoiceLevel(t)
                    model.rawLevel = lv * 0.8
                    model.rawDisplay = lv
                }
            }
            .onDisappear { self.ticker.stop() }
    }
}

// MARK: - Card

struct HintCardPreview: View {
    @StateObject private var model = RecordingCardModel()
    @StateObject private var ticker = HintTicker()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var words: [String] { String(localized: "Привет, это раскрытый вид: слова появляются, пока вы говорите").split(separator: " ").map(String.init) }

    var body: some View {
        RecordingCardView(model: self.model)
            .onAppear {
                let model = self.model
                if self.reduceMotion {
                    // «Уменьшить движение»: the whole phrase at once, a quiet wave, no loop
                    model.setText(Self.words.suffix(4).joined(separator: " "))
                    model.wave.rawDisplay = 0.15
                    return
                }
                self.ticker.run { t in
                    // one phrase every 6.4 s: «Слушаю…», words one by one, a pause, again
                    let cycle = 6.4, c = t.truncatingRemainder(dividingBy: cycle)
                    let n = c < 0.7 ? 0 : min(Self.words.count, Int((c - 0.7) / 0.42) + 1)
                    model.setText(Self.words.prefix(n).joined(separator: " "))
                    let speaking = c > 0.5 && c < 0.7 + Double(Self.words.count) * 0.42
                    model.wave.rawDisplay = speaking ? hintVoiceLevel(t + 0.3) : 0.04
                }
            }
            .onDisappear { self.ticker.stop() }
    }
}
