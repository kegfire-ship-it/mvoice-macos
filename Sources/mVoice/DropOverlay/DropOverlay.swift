import AppKit
import SwiftUI

/// The glowing drop next to the text caret while dictation runs.
///
///     DropOverlay.show()                 // key pressed: drop appears at the caret
///     DropOverlay.setDecibels(db)        // ~30–60 times a second while recording
///     DropOverlay.thinking()             // key released, model is transcribing
///     DropOverlay.finish(inserted: true) // text pasted -> drop dissolves
///     DropOverlay.finish(inserted: false)// nothing was said -> drop quietly fades
@MainActor
enum DropOverlay {
    /// Where the drop appeared last time (`caret`, `mouse`, `screenTop`) — handy for logs.
    private(set) static var lastSource: CaretLocator.Source?

    /// Both panels are created once and stay ordered in at alpha 0 between dictations,
    /// so a new dictation does not pay for a fresh window surface and SwiftUI tree:
    /// that cold first frame was what made the appear animation stutter.
    private static var panel: DropOverlayPanel?
    private static let dropSlot = DropSlot()
    private static var model: DropModel? {
        get { dropSlot.model }
        set { dropSlot.model = newValue }
    }
    private static var trackTimer: Timer?

    /// Expanded look (card C): its own panel, model and the frame it was shown at.
    private static var cardPanel: DropOverlayPanel?
    private static let cardSlot = RecordingCardSlot()
    private static var card: RecordingCardModel? {
        get { cardSlot.card }
        set { cardSlot.card = newValue }
    }
    private static var cardHideWork: DispatchWorkItem?
    private static var cardHideAt: Date?
    private static var lastCardFrame: (frame: CGRect, at: Date)?

    /// Create both panels ahead of the first dictation (called once after launch).
    static func prepare() {
        _ = dropPanel()
        _ = recordingCardPanel()
    }

    private static func dropPanel() -> DropOverlayPanel {
        if let panel { return panel }
        let p = DropOverlayPanel()
        let host = NSHostingView(rootView: DropSlotView(slot: dropSlot))
        host.frame = CGRect(x: 0, y: 0, width: DropOverlayPanel.side, height: DropOverlayPanel.side)
        p.contentView = host
        p.warmUp()
        panel = p
        return p
    }

    private static func recordingCardPanel() -> DropOverlayPanel {
        if let cardPanel { return cardPanel }
        let p = DropOverlayPanel()
        let inset = RecordingCardView.inset
        let size = CGSize(width: RecordingCardView.width + inset * 2, height: RecordingCardView.height + inset * 2)
        let host = NSHostingView(rootView: RecordingCardSlotView(slot: cardSlot))
        host.frame = CGRect(origin: .zero, size: size)
        p.contentView = host
        p.setContentSize(size)
        p.warmUp()
        cardPanel = p
        return p
    }

    /// Show the drop at the caret (or the fallback place) in the "listening" state.
    /// With «Вид при записи: Раскрытый» shows card C there instead.
    static func show() {
        let location = CaretLocator.locate()
        lastSource = location.source
        hide()
        if RecordingOverlayStyle.current == .expanded {
            showCard(at: location)
            return
        }

        let newModel = DropModel()
        newModel.onFinished = { [weak newModel] in
            MainActor.assumeIsolated {
                if let newModel, newModel === model { hide() }
            }
        }
        model = newModel

        let p = dropPanel()
        p.place(center: dropCenter(for: location))
        p.reveal()

        // The caret can move (scroll, window drag); re-check it ~10 times a second.
        // Mouse / top fallbacks stay where they appeared so the drop does not chase the pointer.
        trackTimer?.invalidate()
        trackTimer = nil
        if location.source == .caret {
            let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated { followCaret() }
            }
            RunLoop.main.add(timer, forMode: .common)
            trackTimer = timer
        }
    }

    /// Voice level 0…1 (already normalised). Use `setDecibels` if you have raw dB.
    static func setLevel(_ level: Double) {
        let v = min(1, max(0, level))
        model?.rawLevel = v
        model?.rawDisplay = v
        card?.wave.rawDisplay = v
    }

    /// Input RMS in dBFS. Same two scales as the sketch: speech `(dB+56)/34`, sensitive `(dB+78)/50`.
    static func setDecibels(_ db: Double) {
        model?.rawLevel = min(1, max(0, (db + 56) / 34))
        model?.rawDisplay = min(1, max(0, (db + 78) / 50))
        card?.wave.rawDisplay = min(1, max(0, (db + 78) / 50))
    }

    /// Text recognised so far (streaming preview). Only the expanded card shows it;
    /// empty text keeps «Слушаю…» and the grey wave.
    static func setLiveText(_ text: String) {
        card?.setText(text)
    }

    /// Key released, text is being recognised: the drop shrinks and breathes.
    static func thinking() {
        model?.setPhase(.thinking)
        card?.setPhase(.thinking)
    }

    /// `inserted: true` — text pasted, the drop dissolves outward.
    /// `inserted: false` — nothing was said, the drop quietly fades away.
    static func finish(inserted: Bool) {
        stopTracking()
        model?.setPhase(inserted ? .inserting : .silent)
        if let card {
            card.setPhase(.leaving(inserted: inserted))
            scheduleCardHide(after: 0.4)
        }
    }

    /// For the «не вставилось» window: where the expanded card is (visible card rect, AppKit
    /// coordinates), so the window can open out of it. The card itself goes away right after
    /// the window is on screen. nil when the card was not shown in the last few seconds.
    static func takeCardFrameForTextWindow() -> CGRect? {
        guard let last = lastCardFrame, Date().timeIntervalSince(last.at) < 5 else { return nil }
        lastCardFrame = nil
        if card != nil { scheduleCardHide(after: 0.06) }
        return last.frame
    }

    /// Remove immediately, without animation.
    static func hide() {
        stopTracking()
        model = nil
        panel?.conceal()
        hideCard()
    }

    // MARK: - checks (used by tools/DropOverlayDemo)

    /// Screen frame of the overlay panel while it is visible.
    static var panelFrame: CGRect? {
        if model != nil, panel?.isShown == true { return panel?.frame }
        return card != nil && cardPanel?.isShown == true ? cardPanel?.frame : nil
    }

    /// Current frame of the drop as an image (2× scale), for automated checks.
    static func snapshot() -> CGImage? {
        if let card {
            let renderer = ImageRenderer(content: RecordingCardView(model: card))
            renderer.scale = 2
            return renderer.cgImage
        }
        guard let model else { return nil }
        let renderer = ImageRenderer(content: DropView(model: model)
            .frame(width: DropOverlayPanel.side, height: DropOverlayPanel.side))
        renderer.scale = 2
        return renderer.cgImage
    }

    // MARK: - expanded card

    private static func showCard(at location: CaretLocator.Location) {
        let newCard = RecordingCardModel()
        card = newCard
        let p = recordingCardPanel()
        let inset = RecordingCardView.inset
        let visible = cardFrame(for: location)
        p.setFrame(visible.insetBy(dx: -inset, dy: -inset).integral, display: false)
        p.reveal()
        lastCardFrame = (visible, Date())
    }

    /// Visible card rect: centred under the caret (8 pt below its line) or below-right of the
    /// pointer, kept on screen; opens above the line when there is no room below.
    private static func cardFrame(for location: CaretLocator.Location) -> CGRect {
        let w = RecordingCardView.width, h = RecordingCardView.height
        var x: CGFloat, top: CGFloat, aboveTop: CGFloat
        switch location.source {
        case .caret:
            let r = location.caretRect ?? CGRect(origin: location.anchor, size: .zero)
            x = r.maxX - w / 2
            top = r.minY - 8
            aboveTop = r.maxY + 8 + h
        case .mouse:
            x = location.anchor.x + 6 - w / 2
            top = location.anchor.y - 30
            aboveTop = location.anchor.y + 12 + h
        case .screenTop:
            x = location.anchor.x - w / 2
            top = location.anchor.y + 20
            aboveTop = top
        }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(location.anchor) }) ?? NSScreen.main
        if let vf = screen?.visibleFrame {
            if top - h < vf.minY + 8 { top = aboveTop }
            top = min(top, vf.maxY - 8)
            x = min(max(x, vf.minX + 8), vf.maxX - 8 - w)
        }
        return CGRect(x: x, y: top - h, width: w, height: h)
    }

    private static func scheduleCardHide(after delay: TimeInterval) {
        // An earlier hide wins: the «не вставилось» window has already replaced the card.
        let at = Date().addingTimeInterval(delay)
        if cardHideWork != nil, let pending = cardHideAt, pending <= at { return }
        cardHideAt = at
        cardHideWork?.cancel()
        let target = card
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                if let target, target === card { hideCard() }
            }
        }
        cardHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private static func hideCard() {
        cardHideWork?.cancel()
        cardHideWork = nil
        cardHideAt = nil
        #if DEBUG
        card?.wave.flushFrameStats(next: "hidden")
        #endif
        card = nil
        cardPanel?.conceal()
    }

    // MARK: - private

    private static func stopTracking() {
        trackTimer?.invalidate()
        trackTimer = nil
    }

    private static func followCaret() {
        guard let panel, model != nil, let rect = CaretLocator.caretRect() else { return }
        panel.place(center: dropCenter(for: .init(caretRect: rect, anchor: CGPoint(x: rect.maxX, y: rect.midY), source: .caret)))
    }

    private static func dropCenter(for location: CaretLocator.Location) -> CGPoint {
        let a = location.anchor
        switch location.source {
        case .caret: return CGPoint(x: a.x + 15, y: a.y)          // just right of the caret, like the sketch
        case .mouse: return CGPoint(x: a.x + 22, y: a.y - 22)     // below-right of the pointer tip
        case .screenTop: return a
        }
    }
}
