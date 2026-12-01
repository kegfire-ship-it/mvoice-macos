import AppKit
import CoreGraphics
import ScreenCaptureKit

/// mVoice: «Скриншот кнопкой мыши». Hold the MX Master button behind the wheel (Logi sends it as
/// middle click + ⌃⌥⇧⌘), move the mouse, release: the region lands on the clipboard and in the
/// screenshot tray. Esc while selecting cancels. The selection stays on the screen where it began.
///
/// `GlobalHotkeyManager` feeds the button down/up from its filtering mouse tap; this service draws
/// the frame, takes the picture and hands it to `ScreenshotTrayController`.
@MainActor
final class ScreenshotRegionService {
    static let shared = ScreenshotRegionService()

    static let enabledKey = "MVScreenshotMouseButtonEnabled"
    static let enabledChanged = Notification.Name("MVScreenshotMouseButtonChanged")
    static let shortcutKey = "MVScreenshotShortcut"
    /// Second trigger, so one can be a mouse button and the other keys. Empty data = removed.
    static let secondShortcutKey = "MVScreenshotShortcut2"
    static let soundKey = "MVScreenshotSound"
    static let trayKey = "MVScreenshotTray"
    /// Logi Options+ "Middle click + Shift, Cmd, Opt, Ctrl" — the MX Master button behind the wheel.
    nonisolated static let defaultShortcut = HotkeyShortcut(mouseButton: 2, modifierFlags: [.control, .option, .shift, .command])
    /// ⌘⇧2: next to the system ⌘⇧3/4/5 and free in macOS. Arms the frame without the mouse button.
    nonisolated static let defaultSecondShortcut = HotkeyShortcut(keyCode: 19, modifierFlags: [.command, .shift])
    private static let minimumSide: CGFloat = 5

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
            NotificationCenter.default.post(name: Self.enabledChanged, object: nil)
        }
    }

    /// What starts a screenshot. A mouse button (with modifiers) is held while dragging;
    /// a key combination arms the frame, then the region is dragged with the left button.
    nonisolated static var shortcut: HotkeyShortcut {
        get {
            if let cached = Self.cachedShortcut { return cached }
            let decoded = UserDefaults.standard.data(forKey: Self.shortcutKey)
                .flatMap { try? JSONDecoder().decode(HotkeyShortcut.self, from: $0) } ?? Self.defaultShortcut
            Self.cachedShortcut = decoded
            return decoded
        }
        set {
            Self.cachedShortcut = newValue
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: Self.shortcutKey) }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.enabledChanged, object: nil) }
        }
    }

    /// Optional second trigger; nil once removed in Settings.
    nonisolated static var secondShortcut: HotkeyShortcut? {
        get {
            if let cached = Self.cachedSecondShortcut { return cached }
            let decoded = Self.decodeSecondShortcut(UserDefaults.standard.data(forKey: Self.secondShortcutKey))
            Self.cachedSecondShortcut = .some(decoded)
            return decoded
        }
        set {
            Self.cachedSecondShortcut = .some(newValue)
            let data = newValue.flatMap { try? JSONEncoder().encode($0) } ?? Data()
            UserDefaults.standard.set(data, forKey: Self.secondShortcutKey)
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.enabledChanged, object: nil) }
        }
    }

    /// Missing data means never touched (the default applies), empty data means removed.
    nonisolated static func decodeSecondShortcut(_ data: Data?) -> HotkeyShortcut? {
        guard let data else { return Self.defaultSecondShortcut }
        return try? JSONDecoder().decode(HotkeyShortcut.self, from: data)
    }

    /// Both triggers.
    nonisolated static var shortcuts: [HotkeyShortcut] {
        [Self.shortcut] + (Self.secondShortcut.map { [$0] } ?? [])
    }

    /// Read on every key and mouse event by the taps, so decoded once.
    private nonisolated(unsafe) static var cachedShortcut: HotkeyShortcut?
    private nonisolated(unsafe) static var cachedSecondShortcut: HotkeyShortcut??

    /// Mouse buttons of the triggers; empty when both are key combinations.
    nonisolated static var mouseButtons: Set<Int> {
        Set(Self.shortcuts.filter(\.isMouseShortcut).compactMap(\.mouseButton))
    }

    /// Shutter sound after the picture is taken.
    static var playsSound: Bool {
        get { UserDefaults.standard.object(forKey: Self.soundKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.soundKey) }
    }

    /// Off: each picture just replaces the clipboard, no tray with a stack.
    static var usesTray: Bool {
        get { UserDefaults.standard.object(forKey: Self.trayKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.trayKey) }
    }

    /// Asks macOS for Screen Recording once; returns whether it is already granted.
    @discardableResult
    static func requestScreenRecordingIfNeeded() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        return CGRequestScreenCaptureAccess()
    }

    nonisolated static func matchesTrigger(button: Int, flags: CGEventFlags) -> Bool {
        let modifiers = GlobalHotkeyManager.modifierFlags(from: flags)
        return Self.shortcuts.contains { $0.matchesMouse(button: button, modifiers: modifiers) }
    }

    nonisolated static func matchesKey(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        Self.shortcuts.contains {
            !$0.isMouseShortcut && !$0.isModifierOnlyShortcut && $0.matches(keyCode: keyCode, modifiers: modifiers)
        }
    }

    private(set) var isSelecting = false
    /// True from the trigger's mouse-down until its mouse-up, even after Esc, so the up is swallowed too.
    private var holdsButton = false
    private var startPoint: NSPoint = .zero // AppKit global coordinates (bottom-left origin)
    private var screen: NSScreen?
    private var overlay: ScreenshotSelectionWindow?
    private var moveMonitors: [Any] = []
    /// Keyboard trigger: the dot follows the cursor and the next left-button drag selects.
    private(set) var isArmed = false
    private var escapeTap: CFMachPort?
    private var escapeSource: CFRunLoopSource?

    private init() {}

    // MARK: Button from the mouse tap

    /// Mouse-down of the trigger. `cgLocation` is the event location (top-left origin).
    func begin(cgLocation: CGPoint) {
        if self.isSelecting { self.cancel() }
        let point = Self.appKitPoint(fromCG: cgLocation)
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main else { return }
        self.isSelecting = true
        self.holdsButton = true
        self.startPoint = point
        self.screen = screen

        let overlay = self.overlay ?? ScreenshotSelectionWindow()
        self.overlay = overlay
        overlay.present(on: screen)
        overlay.update(selection: .zero, cursor: point)
        ScreenshotCursorHider.hide() // only the violet dot is shown while dragging

        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.track(to: NSEvent.mouseLocation) }
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .otherMouseDragged, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: handler) { self.moveMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { handler($0); return $0 }) { self.moveMonitors.append(m) }
        self.installEscapeTap()
        DebugLogger.shared.info("Screenshot selection began at \(point)", source: "Screenshot")
    }

    // MARK: Key combination

    /// The key combination was pressed: show the dot at the cursor and wait for a left-button
    /// drag. Pressing the combination again, Esc or a click without dragging cancels.
    func arm() {
        if self.isArmed || self.isSelecting { self.cancel(); return }
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) ?? NSScreen.main else { return }
        self.isArmed = true
        self.screen = screen
        let overlay = self.overlay ?? ScreenshotSelectionWindow()
        self.overlay = overlay
        overlay.present(on: screen)
        overlay.update(selection: .zero, cursor: point)
        ScreenshotCursorHider.hide()
        let handler: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.followCursor() }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved], handler: handler) { self.moveMonitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved], handler: { handler($0); return $0 }) { self.moveMonitors.append(m) }
        self.installEscapeTap()
        DebugLogger.shared.info("Screenshot armed by key combination", source: "Screenshot")
    }

    /// Before the press the dot moves with the cursor, also across screens.
    private func followCursor() {
        guard self.isArmed, !self.isSelecting else { return }
        let point = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }), screen != self.screen {
            self.screen = screen
            self.overlay?.present(on: screen)
        }
        self.overlay?.update(selection: .zero, cursor: point)
    }

    /// Left-button events while armed come from the Esc tap and are swallowed there.
    fileprivate func armedMouse(_ type: CGEventType, cgLocation: CGPoint) {
        switch type {
        case .leftMouseDown:
            guard self.isArmed, !self.isSelecting else { return }
            let point = Self.appKitPoint(fromCG: cgLocation)
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }), screen != self.screen {
                self.screen = screen
                self.overlay?.present(on: screen)
            }
            self.isSelecting = true
            self.startPoint = point
            self.track(to: point)
        case .leftMouseDragged:
            self.track(to: Self.appKitPoint(fromCG: cgLocation))
        case .leftMouseUp:
            guard self.isSelecting else { return }
            self.finish(cgLocation: cgLocation)
        default:
            break
        }
    }

    /// Mouse-up of the middle button. Returns whether it belonged to our press (then it is swallowed).
    func releaseButton(cgLocation: CGPoint) -> Bool {
        guard self.holdsButton else { return false }
        self.holdsButton = false
        self.finish(cgLocation: cgLocation)
        return true
    }

    /// Takes the picture of the region ending at `cgLocation`.
    private func finish(cgLocation: CGPoint) {
        guard self.isSelecting, let screen = self.screen else { return }
        let rect = self.selectionRect(to: Self.appKitPoint(fromCG: cgLocation), on: screen)
        self.endSelection()
        guard rect.width >= Self.minimumSide, rect.height >= Self.minimumSide else {
            self.overlay?.dismiss()
            DebugLogger.shared.info("Screenshot skipped: region too small \(rect.size)", source: "Screenshot")
            return
        }
        self.overlay?.dismiss()
        Task { await self.capture(appKitRect: rect) }
    }

    /// Drops a press whose mouse-up never reached us (tap rebuilt, setting switched off).
    func forgetButton() {
        self.holdsButton = false
        self.cancel()
    }

    func cancel() {
        guard self.isSelecting || self.isArmed else { return }
        self.endSelection()
        self.overlay?.dismiss()
        DebugLogger.shared.info("Screenshot selection cancelled", source: "Screenshot")
    }

    // MARK: Selection

    private func track(to point: NSPoint) {
        guard self.isSelecting, let screen = self.screen, let overlay = self.overlay else { return }
        let rect = self.selectionRect(to: point, on: screen)
        let frame = screen.frame
        let cursor = NSPoint(x: min(max(point.x, frame.minX), frame.maxX), y: min(max(point.y, frame.minY), frame.maxY))
        overlay.update(selection: rect, cursor: cursor)
    }

    private func selectionRect(to point: NSPoint, on screen: NSScreen) -> CGRect {
        let frame = screen.frame
        let x = min(max(point.x, frame.minX), frame.maxX)
        let y = min(max(point.y, frame.minY), frame.maxY)
        return CGRect(
            x: min(x, self.startPoint.x), y: min(y, self.startPoint.y),
            width: abs(x - self.startPoint.x), height: abs(y - self.startPoint.y)
        ).integral
    }

    private func endSelection() {
        ScreenshotCursorHider.show()
        self.isSelecting = false
        self.isArmed = false
        self.moveMonitors.forEach { NSEvent.removeMonitor($0) }
        self.moveMonitors.removeAll()
        self.removeEscapeTap()
    }

    /// Esc is swallowed only while a selection is on screen; the tap exists only then.
    private func installEscapeTap() {
        self.removeEscapeTap()
        var mask = CGEventMask(1) << CGEventType.keyDown.rawValue
        if self.isArmed {
            // Keyboard trigger: the region is dragged with the left button, which must not reach apps.
            for type in [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] { mask |= CGEventMask(1) << type.rawValue }
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == 53 {
                    DispatchQueue.main.async { ScreenshotRegionService.shared.cancel() }
                    return nil
                }
                if type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp {
                    let location = event.location
                    // Async: finishing removes this very tap, which must not happen inside its callback.
                    DispatchQueue.main.async { ScreenshotRegionService.shared.armedMouse(type, cgLocation: location) }
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else { return }
        self.escapeTap = tap
        self.escapeSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeEscapeTap() {
        if let tap = self.escapeTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = self.escapeSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(tap)
        }
        self.escapeTap = nil
        self.escapeSource = nil
    }

    // MARK: Capture

    private func capture(appKitRect rect: CGRect) async {
        // Let the window server drop the frame before the picture is taken.
        try? await Task.sleep(nanoseconds: 60_000_000)
        let cgRect = Self.cgRect(fromAppKit: rect)
        do {
            let image = try await Self.captureImage(cgRect: cgRect)
            guard let png = Self.pngData(image) else { throw ScreenshotError.encodingFailed }
            let url = try ScreenshotFiles.write(png)
            if Self.playsSound { Self.playShutter() }
            AnalyticsService.shared.recordScreenshot()
            if Self.usesTray {
                ScreenshotTrayController.shared.add(url: url, png: png, image: image)
            } else {
                let pb = NSPasteboard.general
                pb.clearContents()
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                item.setData(png, forType: .png)
                pb.writeObjects([item])
            }
            DebugLogger.shared.info("Screenshot captured \(image.width)x\(image.height) → \(url.lastPathComponent)", source: "Screenshot")
        } catch {
            DebugLogger.shared.error("Screenshot failed: \(error)", source: "Screenshot")
            NSSound.beep()
            if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        }
    }

    enum ScreenshotError: Error { case unsupportedOS, encodingFailed, noDisplay }

    private static func captureImage(cgRect: CGRect) async throws -> CGImage {
        if #available(macOS 15.2, *) {
            return try await SCScreenshotManager.captureImage(in: cgRect)
        }
        // macOS 15.0–15.1: capture the display that holds the region, cropped to it.
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.frame.intersects(cgRect) }) else { throw ScreenshotError.noDisplay }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.sourceRect = cgRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int(cgRect.width * scale)
        config.height = Int(cgRect.height * scale)
        config.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    nonisolated static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static let shutter: NSSound? = {
        let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        return NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Tink")
    }()

    private static func playShutter() {
        guard let sound = Self.shutter else { return }
        sound.stop()
        sound.play()
    }

    // MARK: Coordinates

    /// CG global space has its origin at the top-left of the main screen; AppKit at the bottom-left.
    private static var mainScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    static func appKitPoint(fromCG p: CGPoint) -> NSPoint {
        NSPoint(x: p.x, y: Self.mainScreenHeight - p.y)
    }

    static func cgRect(fromAppKit r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: Self.mainScreenHeight - r.maxY, width: r.width, height: r.height)
    }
}

// MARK: - Files

/// Screenshot files live in Application Support so the clipboard can hand them out as files
/// (that is how several pictures paste at once). Old ones are removed at launch.
enum ScreenshotFiles {
    static var directory: URL {
        let base = AppSlot.applicationSupport
        return base.appendingPathComponent("mVoice/Screenshots", isDirectory: true)
    }

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.current.locale
        f.dateFormat = AppLanguage.current == .russian ? "yyyy-MM-dd 'в' HH.mm.ss" : "yyyy-MM-dd 'at' HH.mm.ss"
        return f
    }()

    static func write(_ png: Data) throws -> URL {
        let dir = Self.directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = "Скриншот \(Self.nameFormatter.string(from: Date()))"
        var url = dir.appendingPathComponent("\(base).png")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) (\(n)).png")
            n += 1
        }
        try png.write(to: url, options: .atomic)
        return url
    }

    static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    /// Called at launch: drop screenshots older than a day.
    nonisolated static func removeStale(olderThan age: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        let dir = AppSlot.applicationSupport
            .appendingPathComponent("mVoice/Screenshots", isDirectory: true)
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if date < cutoff { try? fm.removeItem(at: file) }
        }
    }
}

// MARK: - Selection frame

/// Hides the system arrow while a region is being dragged out, so only the selection's dot is visible.
/// mVoice is usually not the active app then, and macOS ignores hide requests from background apps
/// unless the connection is allowed to set the cursor in the background (same private switch that
/// cursor-hiding utilities use). Hide/show calls are counted by the system, so they are kept balanced.
@MainActor
enum ScreenshotCursorHider {
    private static var hidden = false
    private static var backgroundAllowed = false

    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias SetConnectionProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    static func hide() {
        guard !self.hidden else { return }
        self.allowBackgroundCursorChanges()
        CGDisplayHideCursor(CGMainDisplayID())
        self.hidden = true
    }

    static func show() {
        guard self.hidden else { return }
        CGDisplayShowCursor(CGMainDisplayID())
        self.hidden = false
    }

    private static func allowBackgroundCursorChanges() {
        guard !self.backgroundAllowed else { return }
        guard let handle = dlopen(nil, RTLD_NOW),
              let connSym = dlsym(handle, "_CGSDefaultConnection"),
              let setSym = dlsym(handle, "CGSSetConnectionProperty")
        else {
            DebugLogger.shared.error("Cursor hiding in background unavailable", source: "Screenshot")
            return
        }
        let connection = unsafeBitCast(connSym, to: DefaultConnection.self)()
        _ = unsafeBitCast(setSym, to: SetConnectionProperty.self)(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        self.backgroundAllowed = true
    }
}

/// Transparent, click-through window over one screen that draws the selection like the system
/// region screenshot does. No flash when the picture is taken.
@MainActor
final class ScreenshotSelectionWindow {
    private let window: NSPanel
    private let view = SelectionView()

    init() {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        panel.contentView = self.view
        self.window = panel
    }

    func present(on screen: NSScreen) {
        self.window.setFrame(screen.frame, display: false)
        self.view.frame = CGRect(origin: .zero, size: screen.frame.size)
        self.window.alphaValue = 1
        self.window.orderFrontRegardless()
    }

    /// `selection` and `cursor` are in AppKit global coordinates.
    func update(selection: CGRect, cursor: NSPoint? = nil) {
        let origin = self.window.frame.origin
        self.view.selection = selection.offsetBy(dx: -origin.x, dy: -origin.y)
        self.view.cursor = cursor.map { NSPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
    }

    func dismiss() {
        self.window.orderOut(nil)
        self.view.selection = .zero
        self.view.cursor = nil
    }

    /// mVoice style: rounded violet frame with a light violet wash, and a violet dot that
    /// follows the pointer while the button is held.
    private final class SelectionView: NSView {
        var selection: CGRect = .zero { didSet { self.needsDisplay = true } }
        var cursor: NSPoint? { didSet { self.needsDisplay = true } }

        override var isFlipped: Bool { false }

        private static let cornerRadius: CGFloat = 10
        private static let dotRadius: CGFloat = 6

        override func draw(_ dirtyRect: NSRect) {
            let violet = NSColor.mvViolet
            let r = self.selection
            if r.width > 0, r.height > 0 {
                let radius = min(Self.cornerRadius, min(r.width, r.height) / 2)
                let shape = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
                violet.withAlphaComponent(0.14).setFill()
                shape.fill()
                // A white hairline outside keeps the edge visible on violet or dark content.
                let halo = NSBezierPath(roundedRect: r.insetBy(dx: -1.5, dy: -1.5), xRadius: radius + 1.5, yRadius: radius + 1.5)
                halo.lineWidth = 1
                NSColor.white.withAlphaComponent(0.55).setStroke()
                halo.stroke()
                shape.lineWidth = 2
                violet.setStroke()
                shape.stroke()
            }
            if let c = self.cursor {
                let d = Self.dotRadius
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
                shadow.shadowBlurRadius = 3
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.set()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: CGRect(x: c.x - d - 2, y: c.y - d - 2, width: (d + 2) * 2, height: (d + 2) * 2)).fill()
                NSGraphicsContext.restoreGraphicsState()
                violet.setFill()
                NSBezierPath(ovalIn: CGRect(x: c.x - d, y: c.y - d, width: d * 2, height: d * 2)).fill()
            }
        }
    }
}
