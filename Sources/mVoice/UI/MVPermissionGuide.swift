import AppKit
import Observation
import SwiftUI

// mVoice: the small card that sits next to System Settings while a privacy list is open
// («Универсальный доступ», «Запись экрана»). The person drags the mVoice icon from the card into
// the list. The card follows the Settings window (also onto another display), hides while that
// window is minimized, and goes away when access is granted, when Settings is closed or on ×.

/// Which privacy list the card helps with.
enum MVPermissionPane {
    case accessibility
    case screenRecording

    var settingsURL: URL? {
        switch self {
        case .accessibility:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        case .screenRecording:
            URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
    }

    /// The list's name as System Settings shows it.
    var listName: String {
        switch self {
        case .accessibility: String(localized: "Универсальный доступ")
        case .screenRecording: String(localized: "Запись экрана и системного звука")
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        }
    }

    private var grantedOnceKey: String {
        switch self {
        case .accessibility: "MVoiceAccessibilityWasGrantedOnce"
        case .screenRecording: "MVoiceScreenRecordingWasGrantedOnce"
        }
    }

    /// This Mac gave the app this access at some point. If the card shows up anyway, access was
    /// lost, usually after an update with a new signature: then the «remove and add again» hint
    /// helps. A new user never sees it.
    var wasGrantedBefore: Bool {
        UserDefaults.standard.bool(forKey: self.grantedOnceKey)
    }

    /// Call whenever the app checks access; cheap, writes once.
    func rememberIfGranted(_ granted: Bool? = nil) {
        guard granted ?? self.isGranted, !self.wasGrantedBefore else { return }
        UserDefaults.standard.set(true, forKey: self.grantedOnceKey)
    }
}

/// Where the card stands relative to the Settings window; the arrow points at the list.
enum MVPermissionGuideSide: Equatable {
    case below, right, left, unknown

    var arrowSymbol: String {
        switch self {
        case .below, .unknown: "arrow.up"
        case .right: "arrow.left"
        case .left: "arrow.right"
        }
    }
}

@MainActor
@Observable
final class MVPermissionGuideModel {
    var side: MVPermissionGuideSide = .unknown
}

@MainActor
final class MVPermissionGuide {
    static let shared = MVPermissionGuide()

    private static let cardWidth: CGFloat = 500
    private static let gap: CGFloat = 12
    private static let margin: CGFloat = 12
    private static let tick: Duration = .milliseconds(400)
    /// How long to wait for Settings to show a window before giving up (first launch is slow).
    private static let firstWindowWait: Duration = .seconds(10)
    /// Ticks in a row without a Settings window, after it was seen, before the card closes.
    private static let goneTicksToClose = 3

    private var panel: NSPanel?
    private var watcher: Task<Void, Never>?
    private var session: UUID?
    private var pane: MVPermissionPane?
    private var lastSettingsFrame: NSRect?
    /// A new Settings frame seen once; the card moves only when the next tick confirms it, so it
    /// does not chase the window through the minimize animation.
    private var pendingSettingsFrame: NSRect?
    private let model = MVPermissionGuideModel()
    /// Test hook only: keep the card up even when access is already there.
    private var ignoresGrant = false
    /// Test hook only: show the card as after a lost grant (with the re-add hint).
    private var previewLostAccess = false

    private init() {}

    #if DEBUG
    /// `MVOICE_GUIDE_PREVIEW=accessibility` (or `screen`) shows the card on launch, even when the
    /// app already has access, so the card can be checked in a test slot.
    func showPreviewIfRequested() {
        guard let value = ProcessInfo.processInfo.environment["MVOICE_GUIDE_PREVIEW"] else { return }
        self.ignoresGrant = true
        self.previewLostAccess = ProcessInfo.processInfo.environment["MVOICE_GUIDE_PREVIEW_LOST"] == "1"
        self.start(value == "screen" ? .screenRecording : .accessibility, onGranted: {})
    }
    #endif

    private func granted(_ pane: MVPermissionPane) -> Bool {
        let granted = pane.isGranted
        pane.rememberIfGranted(granted)
        return !self.ignoresGrant && granted
    }

    /// Opens the list in System Settings and shows the card next to it.
    /// `onGranted` runs once macOS reports access; `onDismissed` when the person closes the card
    /// or System Settings. Neither runs after `close()`.
    func start(
        _ pane: MVPermissionPane,
        onGranted: @escaping @MainActor () -> Void,
        onDismissed: @escaping @MainActor () -> Void = {}
    ) {
        self.close()
        let session = UUID()
        self.session = session
        self.pane = pane
        if let url = pane.settingsURL { NSWorkspace.shared.open(url) }

        self.watcher = Task { [weak self] in
            // Let Settings open the pane before measuring its window.
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.session == session else { return }
            if self.granted(pane) {
                self.end(session) { onGranted() }
                return
            }
            self.showCard(pane: pane, session: session, onDismissed: onDismissed)
            Self.bringSettingsForward()
            await self.watch(pane: pane, session: session, onGranted: onGranted, onDismissed: onDismissed)
        }
    }

    /// Removes the card without calling back (the caller already knows the outcome).
    /// When a pane is specified, close only the card for that permission.
    func close(_ pane: MVPermissionPane? = nil) {
        if let pane, pane != self.pane { return }
        self.session = nil
        self.pane = nil
        self.watcher?.cancel()
        self.watcher = nil
        self.panel?.orderOut(nil)
        self.panel = nil
        self.lastSettingsFrame = nil
        self.pendingSettingsFrame = nil
        self.model.side = .unknown
    }

    // MARK: Watching Settings

    private func watch(
        pane: MVPermissionPane,
        session: UUID,
        onGranted: @escaping @MainActor () -> Void,
        onDismissed: @escaping @MainActor () -> Void
    ) async {
        let startedAt = ContinuousClock.now
        var everSeen = false
        var goneTicks = 0

        while !Task.isCancelled, self.session == session {
            if self.granted(pane) {
                self.end(session) { onGranted() }
                return
            }

            switch Self.settingsWindow() {
            case let .visible(frame):
                everSeen = true
                goneTicks = 0
                self.place(besides: frame)
                if self.panel?.isVisible == false { self.panel?.orderFrontRegardless() }
            case .hidden:
                // Minimized or on another Space: wait for it to come back.
                everSeen = true
                goneTicks = 0
                self.panel?.orderOut(nil)
            case .gone:
                goneTicks += 1
                let waitedTooLong = ContinuousClock.now - startedAt > Self.firstWindowWait
                if (everSeen && goneTicks >= Self.goneTicksToClose) || (!everSeen && waitedTooLong) {
                    self.end(session) { onDismissed() }
                    return
                }
            }

            try? await Task.sleep(for: Self.tick)
        }
    }

    private func end(_ session: UUID, then callback: () -> Void) {
        guard self.session == session else { return }
        self.close()
        callback()
        Self.bringMVoiceForward()
    }

    // MARK: Card window

    private func showCard(pane: MVPermissionPane, session: UUID, onDismissed: @escaping @MainActor () -> Void) {
        let card = MVPermissionGuideCard(
            pane: pane,
            showsReAddHint: self.ignoresGrant ? self.previewLostAccess : pane.wasGrantedBefore,
            appURL: Self.appURL,
            appName: Bundle.main.mvAppDisplayName,
            model: self.model,
            onClose: { [weak self] in
                self?.end(session) { onDismissed() }
            }
        )
        let hosting = NSHostingView(rootView: card)
        hosting.frame.size.width = Self.cardWidth
        let height = ceil(hosting.fittingSize.height)
        let size = NSSize(width: Self.cardWidth, height: height)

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
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        hosting.frame.size = size
        panel.contentView = hosting
        self.panel = panel

        if case let .visible(frame) = Self.settingsWindow() {
            self.place(besides: frame)
        } else {
            self.placeAtBottomOfCurrentScreen()
        }
        panel.orderFrontRegardless()
    }

    /// Under the Settings window when there is room, otherwise beside it, on the display it is on.
    private func place(besides settings: NSRect) {
        guard let panel = self.panel else { return }
        if let last = self.lastSettingsFrame {
            if last.equalTo(settings) { return }
            guard self.pendingSettingsFrame?.equalTo(settings) == true else {
                self.pendingSettingsFrame = settings
                return
            }
        }
        self.pendingSettingsFrame = nil
        self.lastSettingsFrame = settings

        let screen = NSScreen.screens.max {
            $0.frame.intersection(settings).area < $1.frame.intersection(settings).area
        } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size

        let below = NSPoint(x: settings.midX - size.width / 2, y: settings.minY - Self.gap - size.height)
        let right = NSPoint(x: settings.maxX + Self.gap, y: settings.maxY - size.height - 52)
        let left = NSPoint(x: settings.minX - Self.gap - size.width, y: settings.maxY - size.height - 52)

        let candidates: [(MVPermissionGuideSide, NSPoint)] = [(.below, below), (.right, right), (.left, left)]
        let fit = candidates.first { visible.contains(NSRect(origin: $0.1, size: size)) }
        let (side, origin) = fit ?? (.below, below)

        let clamped = NSPoint(
            x: min(max(origin.x, visible.minX + Self.margin), visible.maxX - size.width - Self.margin),
            y: min(max(origin.y, visible.minY + Self.margin), visible.maxY - size.height - Self.margin)
        )
        self.model.side = side
        panel.setFrameOrigin(clamped)
    }

    private func placeAtBottomOfCurrentScreen() {
        guard let panel = self.panel,
              let visible = (NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame else { return }
        let size = panel.frame.size
        self.model.side = .unknown
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 96))
    }

    // MARK: System Settings window

    enum SettingsWindow {
        case visible(NSRect)
        case hidden
        case gone
    }

    private static let settingsBundleIDs = ["com.apple.systempreferences", "com.apple.SystemSettings"]

    /// The System Settings window in AppKit coordinates. Found by process, not by window owner
    /// name: the name is localized («Системные настройки»).
    static func settingsWindow() -> SettingsWindow {
        let pids = Set(
            NSWorkspace.shared.runningApplications
                .filter { Self.settingsBundleIDs.contains($0.bundleIdentifier ?? "") }
                .map(\.processIdentifier)
        )
        guard !pids.isEmpty,
              let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
              as? [[String: Any]]
        else { return .gone }

        var hiddenFound = false
        var best: NSRect?
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 200, bounds.height > 200
            else { continue }

            if (info[kCGWindowIsOnscreen as String] as? Bool) == true {
                let frame = Self.appKitRect(fromScreenRect: bounds)
                if best.map({ frame.area > $0.area }) ?? true { best = frame }
            } else {
                hiddenFound = true
            }
        }
        if let best { return .visible(best) }
        return hiddenFound ? .hidden : .gone
    }

    /// Visible Settings window frame, for callers that line up their own windows with it.
    static func settingsWindowFrame() -> NSRect? {
        if case let .visible(frame) = self.settingsWindow() { return frame }
        return nil
    }

    /// Window-server rects start at the top-left of the main display; AppKit's at its bottom-left.
    private static func appKitRect(fromScreenRect rect: CGRect) -> NSRect {
        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func bringSettingsForward() {
        for delay in [0.2, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                NSWorkspace.shared.runningApplications
                    .first { Self.settingsBundleIDs.contains($0.bundleIdentifier ?? "") }?
                    .activate(options: [])
            }
        }
    }

    private static func bringMVoiceForward() {
        NSApp.activate(ignoringOtherApps: true)
        let window = NSApp.windows.first {
            $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain
        } ?? NSApp.keyWindow
        window?.makeKeyAndOrderFront(nil)
    }

    /// The bundle the person drags: this running copy, so the list gets the exact app that asks.
    private static var appURL: URL {
        let running = Bundle.main.bundleURL
        if running.pathExtension == "app" { return running }
        let installed = URL(fileURLWithPath: "/Applications/mVoice.app")
        return FileManager.default.fileExists(atPath: installed.path) ? installed : running
    }
}

// MARK: - Card

private struct MVPermissionGuideCard: View {
    let pane: MVPermissionPane
    /// Only after a lost grant; decided once when the card opens, so its height never changes.
    let showsReAddHint: Bool
    let appURL: URL
    let appName: String
    let model: MVPermissionGuideModel
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var nudged = false
    @State private var hoveringIcon = false

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            self.header
            self.dragTile
            if self.showsReAddHint { self.reAddHint }
        }
        .padding(16)
        .frame(width: 500, alignment: .leading)
        .background(MVPermissionGuideSurface())
        .onAppear { self.nudged = !self.reduceMotion }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: self.model.side.arrowSymbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(nsColor: .mvViolet))
                .frame(width: 20, height: 20)
                .offset(self.arrowNudge)
                .animation(
                    self.reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true),
                    value: self.nudged
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("Перетащите \(self.appName) в список «\(self.pane.listName)»")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text("Отпустите значок над списком приложений. Если переключатель выключен, включите его.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: self.onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(Color.primary.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Закрыть подсказку")
            .accessibilityLabel("Закрыть подсказку")
        }
    }

    private var dragTile: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: self.appURL.path))
                .resizable()
                .interpolation(.high)
                .frame(width: 30, height: 30)
            Text(self.appName)
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            Text("Тяните отсюда")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(self.hoveringIcon ? 0.10 : 0.06))
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { inside in
            self.hoveringIcon = inside
            if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
        }
        .animation(.easeOut(duration: 0.12), value: self.hoveringIcon)
        .onDrag { NSItemProvider(object: self.appURL as NSURL) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Значок \(self.appName), перетащите его в список «\(self.pane.listName)»")
    }

    /// After a rebuild with a new signature macOS keeps the old entry switched on but no longer
    /// trusts the app; only removing it and adding it again helps.
    private var reAddHint: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text("Уже включено, а доступа нет? Удалите \(self.appName) кнопкой −, затем добавьте снова.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var arrowNudge: CGSize {
        guard self.nudged else { return .zero }
        switch self.model.side {
        case .below, .unknown: return CGSize(width: 0, height: -3)
        case .right: return CGSize(width: -3, height: 0)
        case .left: return CGSize(width: 3, height: 0)
        }
    }
}

private extension NSRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

/// Solid card like the ones in the app window: the panel floats over any content, so no glass.
private struct MVPermissionGuideSurface: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        shape
            .fill(Color(nsColor: .mvCardBackground))
            .overlay(shape.strokeBorder(Color.primary.opacity(self.colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.5))
    }
}
