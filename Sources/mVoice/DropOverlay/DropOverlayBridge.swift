import Combine
import Foundation

/// Connects one dictation to the drop at the caret:
/// recording starts → `begin`, voice level → `setDecibels`, key released → `thinking`,
/// result known → `end` (inserted or not). Cancelled or failed recordings fade on their own.
@MainActor
enum DropOverlayBridge {
    private enum Phase { case idle, listening, thinking }

    private static var phase: Phase = .idle
    private static var inserted = false
    private static var levelSubscription: AnyCancellable?
    private static var runningSubscription: AnyCancellable?
    /// Streaming preview → live words of the expanded card (kept while thinking).
    private static var textSubscription: AnyCancellable?
    private static var safetyTask: Task<Void, Never>?
    /// This dictation draws the drop or the card. Off with «Вид при записи: Без индикатора»
    /// and while setup asks for it; the menu bar blob still follows the voice.
    private static var showsOverlay = true
    /// The look this dictation is drawn with; a new choice in «Вид при записи» swaps it live.
    private static var style: RecordingOverlayStyle = .compact
    /// Words recognised so far in this dictation, so a card opened mid-recording starts with them.
    private static var liveText = ""
    private static var styleSubscription: AnyCancellable?
    /// Setup's «Клавиши» step: the first tries only fill the field there, the look is chosen next.
    static var hiddenBySetup = false
    /// Where the drop was last seen (AppKit screen coordinates): the "not inserted" window opens there.
    private(set) static var lastDropFrame: CGRect?

    /// Recording overlay requested: show the drop and follow the voice level.
    static func begin(asr: ASRService) {
        self.reset()
        self.phase = .listening
        self.inserted = false
        self.liveText = ""
        self.showOverlay(style: RecordingOverlayStyle.current)
        MenuBarBlob.setPhase(.listening)
        self.levelSubscription = asr.audioDecibelsPublisher.sink { decibels in
            MainActor.assumeIsolated {
                if self.showsOverlay { DropOverlay.setDecibels(decibels) }
                MenuBarBlob.setDecibels(decibels)
            }
        }
        self.textSubscription = asr.partialTranscriptionPublisher
            .dropFirst() // the current value may still be the previous dictation
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { text in
                MainActor.assumeIsolated {
                    self.liveText = text
                    if self.showsOverlay, self.style == .expanded { DropOverlay.setLiveText(text) }
                }
            }
        // Another look picked while speaking (setup's style step, Settings): swap the overlay now.
        // The recording itself is not touched.
        self.styleSubscription = UserDefaults.standard
            .publisher(for: \.MVRecordingOverlayStyle, options: [.new])
            .receive(on: DispatchQueue.main)
            .sink { _ in
                MainActor.assumeIsolated {
                    let next = RecordingOverlayStyle.current
                    guard self.phase == .listening, next != self.style else { return }
                    DebugLogger.shared.info("Overlay look changed while recording: \(self.style.rawValue) → \(next.rawValue)", source: "DropOverlay")
                    self.showOverlay(style: next)
                }
            }
        // Recording stopped without a key release (Esc, ⌘+letter, failure): fade quietly.
        self.runningSubscription = asr.$isRunning
            .dropFirst()
            .removeDuplicates()
            .sink { running in
                MainActor.assumeIsolated {
                    if !running, self.phase == .listening { self.cancel(reason: "stopped_without_release") }
                }
            }
    }

    /// Draw this dictation with `style`: whatever was on screen goes, the new look appears
    /// at the caret in the listening state (the card with the words said so far).
    private static func showOverlay(style: RecordingOverlayStyle) {
        self.style = style
        let shows = style != .hidden && !self.hiddenBySetup
        self.showsOverlay = shows
        if shows {
            DropOverlay.show()
            if style == .expanded, !self.liveText.isEmpty { DropOverlay.setLiveText(self.liveText) }
            self.lastDropFrame = DropOverlay.panelFrame
            DebugLogger.shared.info("Drop shown at \(DropOverlay.lastSource.map { "\($0)" } ?? "?") (style=\(style.rawValue))", source: "DropOverlay")
        } else {
            DropOverlay.hide()
            self.lastDropFrame = nil
            DebugLogger.shared.info("Drop not shown (style=\(style.rawValue), setup=\(self.hiddenBySetup))", source: "DropOverlay")
        }
    }

    /// Key released: the model is transcribing.
    static func thinking() {
        guard self.phase == .listening else { return }
        self.phase = .thinking
        self.levelSubscription = nil
        if self.showsOverlay {
            self.lastDropFrame = DropOverlay.panelFrame ?? self.lastDropFrame
            DropOverlay.thinking()
        }
        MenuBarBlob.setPhase(.thinking)
        self.safetyTask?.cancel()
        self.safetyTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            self.end()
        }
    }

    /// Text reached the target field.
    static func markInserted() {
        self.inserted = true
    }

    /// Dictation finished: dissolve if text was inserted, otherwise fade.
    static func end() {
        guard self.phase != .idle else { return }
        let inserted = self.inserted
        self.reset()
        if self.showsOverlay { DropOverlay.finish(inserted: inserted) }
    }

    /// Recording failed or was discarded before release.
    static func cancel(reason: String) {
        guard self.phase == .listening else { return }
        DebugLogger.shared.debug("Drop fade: \(reason)", source: "DropOverlay")
        self.reset()
        if self.showsOverlay { DropOverlay.finish(inserted: false) }
    }

    private static func reset() {
        self.phase = .idle
        MenuBarBlob.setPhase(.idle)
        self.levelSubscription = nil
        self.runningSubscription = nil
        self.textSubscription = nil
        self.styleSubscription = nil
        self.safetyTask?.cancel()
        self.safetyTask = nil
    }
}

extension UserDefaults {
    /// KVO handle for `RecordingOverlayStyle.defaultsKey`: the name must match the key.
    @objc dynamic var MVRecordingOverlayStyle: String? {
        self.string(forKey: RecordingOverlayStyle.defaultsKey)
    }
}
