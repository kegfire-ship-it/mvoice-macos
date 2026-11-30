import AppKit

/// The mVoice icon in the menu bar: a round, slightly uneven blob like the app icon and the drop.
///
/// - idle: a solid one-colour blob with a small glint cut out, drawn in the menu bar text colour
///   (behaves like a template image in light / dark menu bars);
/// - listening: the blob takes the drop colours and wobbles with the voice;
/// - thinking: the coloured blob gently pulses.
///
/// Drawn by a small view inside the status item button, so animating it does not swap
/// `NSImage`s on the button (that costs a WindowServer round trip per change).
@MainActor
enum MenuBarBlob {
    enum Phase { case idle, listening, thinking }

    fileprivate static weak var view: MenuBarBlobView?
    fileprivate static var phase: Phase = .idle
    fileprivate static var targetLevel: Double = 0

    /// Put the blob into a status item button (once).
    static func install(in button: NSStatusBarButton) {
        if let existing = view, existing.superview === button { return }
        let v = MenuBarBlobView(frame: button.bounds)
        v.autoresizingMask = [.width, .height]
        button.addSubview(v)
        view = v
        v.needsDisplay = true
    }

    static func setHidden(_ hidden: Bool) {
        view?.isHidden = hidden
    }

    /// Small violet dot top right: a new mVoice version is waiting.
    fileprivate static var badge = false
    static func setBadge(_ shown: Bool) {
        guard shown != badge else { return }
        badge = shown
        view?.needsDisplay = true
    }

    static func setPhase(_ p: Phase) {
        guard p != phase else { return }
        phase = p
        if p != .listening { targetLevel = 0 }
        view?.phaseChanged()
    }

    /// Input RMS in dBFS — same speech scale as the drop: `(dB+56)/34`.
    static func setDecibels(_ db: Double) {
        targetLevel = min(1, max(0, (db + 56) / 34))
    }
}

final class MenuBarBlobView: NSView {
    private var timer: Timer?
    private var level: Double = 0
    private var lastTick: CFTimeInterval = CACurrentMediaTime()
    private let t0 = CACurrentMediaTime()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks go to the button

    @MainActor func phaseChanged() {
        if MenuBarBlob.phase == .idle {
            self.timer?.invalidate()
            self.timer = nil
            self.level = 0
        } else if self.timer == nil {
            self.lastTick = CACurrentMediaTime()
            let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            self.timer = t
        }
        self.needsDisplay = true
    }

    @MainActor private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(0.1, now - self.lastTick) * 1000
        self.lastTick = now
        let target = MenuBarBlob.targetLevel
        let tau = target > self.level ? 35.0 : 130.0
        self.level += (target - self.level) * (1 - exp(-dt / tau))
        self.needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        self.needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 16×16 design box centred in the button.
        let box: CGFloat = 16
        let origin = CGPoint(x: (bounds.width - box) / 2, y: (bounds.height - box) / 2)
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        let t = CACurrentMediaTime() - self.t0

        switch MenuBarBlob.phase {
        case .idle:
            // Solid blob with a glint cut out, in the menu bar text colour.
            let blob = Self.blobPath(cx: 8, cy: 8, r: 5.6, amp: 0.07, t: 1.3)
            ctx.addPath(blob)
            var glint = CGAffineTransform(translationX: 6.1, y: 5.6).rotated(by: -35 * .pi / 180)
            ctx.addPath(CGPath(ellipseIn: CGRect(x: -1.7, y: -1.1, width: 3.4, height: 2.2), transform: &glint))
            ctx.setFillColor(NSColor.labelColor.cgColor)
            ctx.fillPath(using: .evenOdd)

        case .listening, .thinking:
            let listening = MenuBarBlob.phase == .listening
            let lv = listening ? self.level : 0
            let pulse = listening ? 0 : 0.5 + 0.5 * sin(t * 2 * .pi * 1.6)
            let r = listening ? 5 + 1.8 * lv : 5.2 + 0.6 * pulse
            let amp = listening ? 0.05 + 0.2 * lv : 0.04
            let blob = Self.blobPath(cx: 8, cy: 8, r: r, amp: amp, t: t)
            // Glow like the drop.
            let glowR = CGFloat(2 + 3 * lv + 2 * pulse)
            ctx.setShadow(offset: .zero, blur: glowR * 1.6,
                          color: NSColor(srgbRed: 110 / 255, green: 100 / 255, blue: 1, alpha: 0.55 + 0.3 * lv).cgColor)
            ctx.addPath(blob)
            ctx.setFillColor(NSColor(srgbRed: 0.43, green: 0.55, blue: 1, alpha: 1).cgColor)
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            // Drop gradient: #d6ecff → #6f8cff → #a35cff, light from the upper left.
            ctx.addPath(blob)
            ctx.clip()
            let colors = [
                NSColor(srgbRed: 0xD6 / 255.0, green: 0xEC / 255.0, blue: 1, alpha: 1).cgColor,
                NSColor(srgbRed: 0x6F / 255.0, green: 0x8C / 255.0, blue: 1, alpha: 1).cgColor,
                NSColor(srgbRed: 0xA3 / 255.0, green: 0x5C / 255.0, blue: 1, alpha: 1).cgColor,
            ] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 0.45, 1]) {
                let c = CGPoint(x: 8 - r * 0.24, y: 8 - r * 0.32)
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r * 1.5, options: [.drawsAfterEndLocation])
            }
        }
        if MenuBarBlob.badge {
            ctx.setFillColor(NSColor.mvViolet.cgColor)
            ctx.fillEllipse(in: CGRect(x: 11.6, y: 1.2, width: 4.6, height: 4.6))
        }
        ctx.restoreGState()
    }

    /// The same wobbly blob as the drop: a circle bent by two low harmonics, sampled densely.
    /// Amplitude is capped so the outline stays convex and never gets a sharp corner.
    static func blobPath(cx: Double, cy: Double, r: Double, amp: Double, t: Double) -> CGPath {
        let a = min(amp, 0.16)
        let n = 72
        var pts: [CGPoint] = []
        for i in 0..<n {
            let th = Double(i) / Double(n) * 2 * .pi - .pi / 2
            let f = 0.6 * sin(2 * th + t * 2.1) + 0.4 * sin(3 * th - t * 3.3 + 1.3)
            let rad = r * (1 + a * f)
            pts.append(CGPoint(x: cx + cos(th) * rad, y: cy + sin(th) * rad))
        }
        let path = CGMutablePath()
        for i in 0...n {
            let p0 = pts[i % n], p1 = pts[(i + 1) % n]
            let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
            if i == 0 { path.move(to: mid) } else { path.addQuadCurve(to: mid, control: p0) }
        }
        path.closeSubpath()
        return path
    }
}
