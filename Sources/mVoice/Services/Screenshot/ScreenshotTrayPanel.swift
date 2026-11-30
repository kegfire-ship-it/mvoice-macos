import AppKit
import Combine
import SwiftUI

/// One screenshot in the current batch.
struct ScreenshotShot: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let png: Data
    let image: NSImage
    /// Clicked off: greyed in the tray and left out of the clipboard.
    var excluded = false
}

enum ScreenshotStackDirection { case forward, backward }

/// State the tray view draws.
@MainActor
final class ScreenshotTrayModel: ObservableObject {
    @Published var shots: [ScreenshotShot] = []
    @Published var shown = false
    /// The stack front to back, by shot id. Scrolling moves a card from one end to the other.
    @Published var ring: [UUID] = []
    /// Bumps each time a card wraps from one end of the stack to the other, so SwiftUI sees it as
    /// a new card: the old one leaves at one end while the new one arrives at the other.
    @Published var cycles: [UUID: Int] = [:]
    /// Which way the last move went; picks where cards arrive from and leave to.
    @Published var direction: ScreenshotStackDirection = .forward
    var topID: UUID? { self.ring.first }
    var includedCount: Int { self.shots.filter { !$0.excluded }.count }
    /// Bumps on every «Скопировать» press so the view can play the confirmation.
    @Published var copyTick = 0
    /// When the single-shot countdown started; nil when no countdown runs (the line is hidden).
    @Published var countdownStart: Date?
}

/// mVoice: «Пачка скриншотов». A glass tray in the screen corner that collects screenshots taken
/// while it is visible. The clipboard always holds the whole batch: one shot as file + PNG, several
/// as one file URL per pasteboard item (like Finder), so ⌘V pastes all of them.
/// Never takes focus from the app underneath.
@MainActor
final class ScreenshotTrayController {
    static let shared = ScreenshotTrayController()

    /// A lone shot closes by itself after this long, unless the tray was touched.
    static let singleShotLifetime: TimeInterval = 5
    private static let margin: CGFloat = 20
    /// Room around the tray for its own shadow (the panel has no system shadow).
    static let shadowInset: CGFloat = 26
    static let trayWidth: CGFloat = 236

    let model = ScreenshotTrayModel()
    private var panel: NSPanel?
    private var hostingView: NSHostingView<ScreenshotTrayView>?
    private var dismissTask: Task<Void, Never>?
    private var hideGeneration: UInt64 = 0
    private var hovered = false
    /// Hover, click, scroll or drag on the tray: from then on it stays until closed by hand.
    private var touched = false
    private var keyTap: CFMachPort?
    private var keySource: CFRunLoopSource?
    /// `changeCount` right after we last wrote the batch; tells whether the clipboard still holds it.
    private var ownedChangeCount: Int?
    /// Files from closed batches that the clipboard may still point to.
    private var leftoverFiles: [URL] = []
    private var userMovedOrigin: NSPoint?
    private var scrollMonitor: Any?
    /// Library "calm" spring (stiffness 420, damping 36): no bounce, keeps velocity when interrupted.
    static var stackSpring: Animation {
        Animation.interpolatingSpring(mass: 1, stiffness: 420, damping: 36).speed(Self.motionSpeed)
    }

    /// Debug: `defaults write com.kegfire.mvoice.debug MVScreenshotSlowMotion -bool true` plays the
    /// stack ten times slower, to check the motion frame by frame.
    static var motionSpeed: Double {
        UserDefaults.standard.bool(forKey: "MVScreenshotSlowMotion") ? 0.1 : 1
    }
    private var scrollAccumulator: CGFloat = 0
    private var lastTurnAt: TimeInterval = 0

    private init() {}

    // MARK: Shots

    func add(url: URL, png: Data, image cgImage: CGImage) {
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let isNewBatch = !self.model.shown
        if isNewBatch {
            self.dropLeftovers()
            self.model.shots = []
            self.model.ring = []
            self.model.cycles = [:]
            self.userMovedOrigin = nil
            self.touched = false
        }
        let shot = ScreenshotShot(url: url, png: png, image: image)
        if self.model.shots.isEmpty {
            // First shot of a batch: the tray itself appears, the card is just there.
            self.model.direction = .forward
            self.model.shots.append(shot)
            self.model.ring = [shot.id]
        } else {
            // The new card slides up from below the front and the pile steps back one level.
            self.moveStack(.forward) {
                self.model.shots.append(shot)
                self.model.ring.insert(shot.id, at: 0)
            }
        }
        self.writeBatchToPasteboard()
        self.present(isNewBatch: isNewBatch)
        self.scheduleDismissIfSingle()
    }

    /// «Скопировать все N»: put the batch back on the clipboard.
    func copyAgain() {
        self.touch()
        self.writeBatchToPasteboard()
        self.model.copyTick &+= 1
    }

    /// Click on the top shot: leave it out of the batch (grey) or bring it back.
    func toggleExcluded(_ id: UUID) {
        guard let i = self.model.shots.firstIndex(where: { $0.id == id }) else { return }
        self.touch()
        self.model.shots[i].excluded.toggle()
        self.writeBatchToPasteboard()
        DebugLogger.shared.info("Screenshot tray: shot \(i + 1) excluded=\(self.model.shots[i].excluded), in batch \(self.model.includedCount)", source: "Screenshot")
    }

    /// Scroll / two-finger swipe over the tray turns the stack one shot per step.
    /// Forward: the back card leaves the pile and comes again from below the front, pushing the
    /// rest back. Backward: the top card slides down and away and reappears at the back.
    func turnStack(by step: Int) {
        guard self.model.ring.count > 1 else { return }
        let direction: ScreenshotStackDirection = step > 0 ? .forward : .backward
        self.moveStack(direction) {
            var ring = self.model.ring
            let moved: UUID
            if direction == .forward {
                moved = ring.removeLast()
                ring.insert(moved, at: 0)
            } else {
                moved = ring.removeFirst()
                ring.append(moved)
            }
            self.model.cycles[moved, default: 0] += 1
            self.model.ring = ring
        }
        if let top = self.model.topID, let i = self.model.shots.firstIndex(where: { $0.id == top }) {
            DebugLogger.shared.info("Screenshot tray: top shot \(i + 1) of \(self.model.ring.count)", source: "Screenshot")
        }
    }

    /// Every stack move: the direction is set one frame earlier, so the card that leaves already
    /// carries the right exit. One spring (library "calm": 420 / 36), interruptible, no timers chain.
    private func moveStack(_ direction: ScreenshotStackDirection, _ change: @escaping () -> Void) {
        if self.model.direction != direction {
            self.model.direction = direction
            DispatchQueue.main.async {
                withAnimation(Self.stackSpring) { change() }
            }
        } else {
            withAnimation(Self.stackSpring) { change() }
        }
    }

    private func writeBatchToPasteboard() {
        let shots = self.model.shots.filter { !$0.excluded }
        guard !shots.isEmpty else {
            // Nothing left in the batch: take our files off the clipboard.
            if let owned = self.ownedChangeCount, owned == NSPasteboard.general.changeCount {
                NSPasteboard.general.clearContents()
                self.ownedChangeCount = NSPasteboard.general.changeCount
            }
            return
        }
        let items: [NSPasteboardItem] = shots.map { shot in
            let item = NSPasteboardItem()
            item.setString(shot.url.absoluteString, forType: .fileURL)
            if shots.count == 1 { item.setData(shot.png, forType: .png) }
            return item
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        if pb.writeObjects(items) {
            self.ownedChangeCount = pb.changeCount
        } else {
            DebugLogger.shared.error("Screenshot batch: pasteboard write failed", source: "Screenshot")
        }
    }

    /// Files are kept while the clipboard may still paste them; otherwise removed right away.
    private func retireBatchFiles() {
        let urls = self.model.shots.map(\.url)
        if let owned = self.ownedChangeCount, owned == NSPasteboard.general.changeCount {
            self.leftoverFiles.append(contentsOf: urls)
        } else {
            ScreenshotFiles.remove(urls)
        }
    }

    private func dropLeftovers() {
        ScreenshotFiles.remove(self.leftoverFiles)
        self.leftoverFiles.removeAll()
    }

    // MARK: Showing

    private func present(isNewBatch: Bool) {
        self.hideGeneration &+= 1
        let panel = self.panel ?? self.makePanel()
        if isNewBatch || !panel.isVisible {
            self.hovered = false
            panel.setFrameOrigin(self.defaultOrigin(for: panel.frame.size))
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            self.model.shown = false
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.15)) { self.model.shown = true }
            }
            self.installKeyMonitors()
            self.installScrollMonitor()
        }
    }

    /// Scroll events over our panel reach the app even though it never activates.
    private func installScrollMonitor() {
        guard self.scrollMonitor == nil else { return }
        self.scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, event.window === panel else { return event }
                self.handleScroll(event)
                return nil
            }
        }
    }

    private func handleScroll(_ event: NSEvent) {
        let dy = event.scrollingDeltaY
        if event.phase == .began || event.phase == .mayBegin { self.scrollAccumulator = 0 }
        guard dy != 0 else { return }
        self.touch()
        let now = ProcessInfo.processInfo.systemUptime
        if event.hasPreciseScrollingDeltas {
            // Trackpad / Magic Mouse: one shot per ~36 pt of travel, momentum ignored.
            guard event.momentumPhase == [] else { return }
            self.scrollAccumulator += dy
            guard abs(self.scrollAccumulator) >= 36, now - self.lastTurnAt > 0.14 else { return }
        } else {
            // Wheel: one notch, one shot; a fast spin is slowed down a little.
            guard now - self.lastTurnAt > 0.14 else { return }
            self.scrollAccumulator = dy
        }
        // Down (content moves up) brings older shots forward, like flipping through a pile.
        self.turnStack(by: self.scrollAccumulator > 0 ? 1 : -1)
        self.scrollAccumulator = 0
        self.lastTurnAt = now
    }

    func close() {
        DebugLogger.shared.info("Screenshot tray close requested shown=\(self.model.shown)", source: "Screenshot")
        guard self.model.shown else { return }
        self.dismissTask?.cancel()
        self.removeKeyMonitors()
        self.hideGeneration &+= 1
        let generation = self.hideGeneration
        withAnimation(.easeIn(duration: 0.1)) { self.model.shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.hideGeneration == generation else { return }
            self.panel?.orderOut(nil)
            self.retireBatchFiles()
            self.model.shots = []
            self.model.ring = []
            self.model.cycles = [:]
            self.model.countdownStart = nil
        }
    }

    /// A lone shot runs a 20 s countdown (thin violet line on the tray); a second shot or any
    /// touch stops it for good, and the tray then stays until × or Esc.
    private func scheduleDismissIfSingle() {
        self.dismissTask?.cancel()
        guard self.model.shots.count == 1, !self.touched, !self.hovered else {
            self.stopCountdown()
            return
        }
        self.model.countdownStart = Date()
        self.dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.singleShotLifetime * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.touched, self.model.shots.count == 1 else { return }
            self.close()
        }
    }

    private func stopCountdown() {
        self.dismissTask?.cancel()
        self.dismissTask = nil
        guard self.model.countdownStart != nil else { return }
        withAnimation(.easeOut(duration: 0.2)) { self.model.countdownStart = nil }
    }

    /// Any hand on the tray: the countdown stops and does not come back for this batch.
    private func touch() {
        guard !self.touched else { return }
        self.touched = true
        self.stopCountdown()
        DebugLogger.shared.info("Screenshot tray touched: stays until closed", source: "Screenshot")
    }

    func setHovered(_ hovering: Bool) {
        self.hovered = hovering
        if hovering { self.touch() }
    }

    /// Drag the tray by its background.
    private var dragStartOrigin: NSPoint?
    private var dragStartMouse: NSPoint?

    func dragChanged() {
        guard let panel = self.panel else { return }
        self.touch()
        if self.dragStartOrigin == nil {
            self.dragStartOrigin = panel.frame.origin
            self.dragStartMouse = NSEvent.mouseLocation
        }
        guard let origin = self.dragStartOrigin, let start = self.dragStartMouse else { return }
        let now = NSEvent.mouseLocation
        let next = NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y)
        panel.setFrameOrigin(next)
        self.userMovedOrigin = next
    }

    func dragEnded() {
        self.dragStartOrigin = nil
        self.dragStartMouse = nil
    }

    private func defaultOrigin(for size: NSSize) -> NSPoint {
        if let moved = self.userMovedOrigin { return moved }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let inset = Self.shadowInset
        return NSPoint(
            x: visible.maxX - size.width - Self.margin + inset,
            y: visible.minY + Self.margin - inset
        )
    }

    private func makePanel() -> NSPanel {
        let view = ScreenshotTrayView(model: self.model, controller: self)
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.intrinsicContentSize]
        let size = hosting.fittingSize
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.contentView = hosting
        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    // MARK: Esc

    /// Listen-only key tap while the tray is up: global NSEvent monitors miss some keys, a tap sees all.
    private func installKeyMonitors() {
        self.removeKeyMonitors()
        let mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
                    DispatchQueue.main.async {
                        guard !ScreenshotRegionService.shared.isSelecting else { return }
                        ScreenshotTrayController.shared.close()
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            DebugLogger.shared.error("Screenshot tray: Esc tap not created", source: "Screenshot")
            return
        }
        self.keyTap = tap
        self.keySource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeKeyMonitors() {
        if let tap = self.keyTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = self.keySource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        self.keyTap = nil
        self.keySource = nil
    }
}
