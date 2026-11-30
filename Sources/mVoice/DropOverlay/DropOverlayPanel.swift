import AppKit

/// Transparent always-on-top panel for the drop. Never becomes key, never takes clicks,
/// so typing and the later paste stay in the app the user is working in.
@MainActor
final class DropOverlayPanel: NSPanel {
    static let side: CGFloat = 160

    init() {
        super.init(
            contentRect: CGRect(x: 0, y: 0, width: Self.side, height: Self.side),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Whether the panel is meant to be seen (it stays ordered in at alpha 0 when hidden).
    private(set) var isShown = false

    /// Order the panel in once, invisible and outside every screen, so its window surface
    /// exists before the first dictation.
    func warmUp() {
        alphaValue = 0
        let union = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        if !union.isNull { setFrameOrigin(CGPoint(x: union.maxX + 400, y: union.maxY + 400)) }
        orderFrontRegardless()
        isShown = false
    }

    /// Make the warm panel visible. Content starts transparent and fades in from its first frame.
    func reveal() {
        isShown = true
        if !isVisible { orderFrontRegardless() }
        alphaValue = 1
    }

    /// Hide without dropping the window surface: alpha 0, still ordered in.
    func conceal() {
        isShown = false
        alphaValue = 0
    }

    /// Centre the panel on a screen point (AppKit coordinates).
    func place(center: CGPoint) {
        let origin = CGPoint(x: (center.x - Self.side / 2).rounded(), y: (center.y - Self.side / 2).rounded())
        if frame.origin != origin {
            setFrameOrigin(origin)
        }
    }
}
