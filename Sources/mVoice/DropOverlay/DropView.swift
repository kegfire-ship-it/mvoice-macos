import Combine
import SwiftUI

/// State + physics of the drop ("B · Капля" from design/cursor-animation/index.html, block V.B).
/// Stepped once per frame from the Canvas below; times are in milliseconds like the sketch.
nonisolated final class DropModel: @unchecked Sendable {
    enum Phase { case listening, thinking, inserting, silent }

    private struct Vis { var r = 6.0, a = 0.0, s = 0.0, amp = 0.05, glow = 0.0 }

    private(set) var phase: Phase = .listening
    /// Main level 0…1 (speech). Smoothed here: attack 35 ms, release 130 ms.
    var rawLevel = 0.0
    /// Sensitive level 0…1 (room noise, breathing) — keeps the drop alive in silence.
    var rawDisplay = 0.0
    /// Called once on the main thread when the leave animation (insert / silent) is over.
    var onFinished: (() -> Void)?

    private var vis = Vis(), from = Vis()
    private var hue = 0.0, lvl = 0.0, disp = 0.0
    /// Animation time, not wall time: it starts at the first drawn frame and advances at most
    /// `maxStepMs` per frame. A late first frame or a stalled frame then slows the motion a
    /// little instead of jumping past the start of the appear animation.
    private var clock = 0.0, phaseClock = 0.0, last: Double?
    private static let maxStepMs = 34.0
    private var finished = false

    static func nowMs() -> Double { Date().timeIntervalSinceReferenceDate * 1000 }

    func setPhase(_ p: Phase) {
        guard p != phase, !finished else { return }
        from = vis
        phase = p
        phaseClock = clock
    }

    // MARK: step

    func step(nowMs now: Double) {
        let dt = min(Self.maxStepMs, max(0, now - (last ?? now)))
        last = now
        clock += dt
        let e = max(0, clock - phaseClock)

        let listening = phase == .listening
        let raw = listening ? rawLevel : 0
        let dispRaw = listening ? rawDisplay : 0
        disp = follow(disp, dispRaw, dt, dispRaw > disp ? 20 : 70)
        lvl = follow(lvl, raw, dt, raw > lvl ? 35 : 130)

        var done = false
        switch phase {
        case .listening:
            let p = clamp(e / 340)
            vis.s = lerp(from.s, 1, easeOutBack(p))
            vis.a = lerp(from.a, 1, clamp(e / 150))
            // silence: the drop breathes and shows the real (sensitive) level; voice overrides it
            let quiet = 1 - clamp(lvl * 4), tt = clock / 1000
            let breath = sin(tt * .tau * 0.9), lv = max(lvl, disp * 0.8)
            vis.r = follow(vis.r, 6 + 7 * lv + quiet * 0.7 * breath, dt, 50)
            vis.amp = follow(vis.amp, 0.05 + 0.22 * lv + quiet * (0.06 + 0.03 * sin(tt * .tau * 0.37)), dt, 70)
            vis.glow = follow(vis.glow, max(lv, quiet * (0.22 + 0.1 * breath)), dt, 70)
            hue += dt * (1.4 + 2 * lvl) / 1000
        case .thinking:
            let w = sin(e / 1000 * .tau * 1.6)
            vis.r = follow(vis.r, 5.5 + 0.9 * w, dt, 70)
            vis.amp = follow(vis.amp, 0.04, dt, 80)
            vis.glow = follow(vis.glow, 0.35 + 0.25 * w, dt, 70)
            vis.s = follow(vis.s, 1, dt, 60)
            vis.a = follow(vis.a, 1, dt, 60)
            hue += dt * 3 / 1000
        case .inserting, .silent:
            // leaving: the drop shrinks into a point and is gone (Max: no growing, no dissolving).
            // A tiny swell first, then an ease-in shrink; it stays opaque until it is almost a dot.
            let p = clamp(e / 300)
            vis.s = from.s * shrinkCurve(p)
            vis.a = from.a * (1 - clamp((p - 0.75) / 0.25))
            vis.glow = lerp(from.glow, 0, p)
            hue += dt * 3 / 1000
            done = p >= 1
        }

        if done, !finished {
            finished = true
            let callback = onFinished
            DispatchQueue.main.async { callback?() }
        }
    }

    // MARK: draw

    func draw(in ctx: inout GraphicsContext, center c: CGPoint, nowMs now: Double) {
        let R = vis.r * vis.s
        guard R > 0.1, vis.a > 0.001 else { return }
        let t = clock / 1000
        ctx.opacity = clamp(vis.a)

        // wobbly body: a circle bent by two slow, low harmonics, sampled densely.
        // Low harmonics + capped amplitude keep the outline convex, so it never gets a sharp corner
        // (the old 8 independent points could form pointy lobes when the voice was loud).
        // Convex while amp * (3·0.6 + 8·0.4) < 1, i.e. amp < 0.2; we stop at 0.16.
        let amp = min(vis.amp, 0.16)
        let n = 72
        // the shape slowly turns back and forth; the speeds are not multiples of each other,
        // so the motion never repeats (looks chaotic, stays smooth)
        let rot = 0.5 * sin(t * 0.23) + 0.3 * sin(t * 0.61 + 1.0)
        let ph2 = t * 2.1 + 0.6 * sin(t * 0.43), ph3 = t * 3.3 + 0.8 * sin(t * 0.29 + 2.0)
        var pts: [CGPoint] = []
        pts.reserveCapacity(n)
        for i in 0..<n {
            let th = Double(i) / Double(n) * .tau
            let f = 0.6 * sin(2 * (th + rot) + ph2) + 0.4 * sin(3 * (th + rot) - ph3 + 1.3)
            let rad = R * (1 + amp * f)
            pts.append(CGPoint(x: c.x + cos(th) * rad, y: c.y + sin(th) * rad))
        }
        var body = Path()
        for i in 0...n {
            let p0 = pts[i % n], p1 = pts[(i + 1) % n]
            let mid = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
            if i == 0 { body.move(to: mid) } else { body.addQuadCurve(to: mid, control: p0) }
        }
        body.closeSubpath()

        // A glossy 3D drop like the app icon, from a few cheap gradients (no shader):
        // light from the top left, pink bounce light at the bottom right, an iridescent rim,
        // a white glint. No halo or glow around the drop — only the body itself (Max's request).
        let box = CGRect(x: c.x - R * 1.4, y: c.y - R * 1.4, width: R * 2.8, height: R * 2.8)
        // the light wanders a little, so the colours keep shifting
        let wob = CGPoint(x: cos(hue) * R * 0.1, y: sin(hue * 1.3) * R * 0.08)
        let lightC = CGPoint(x: c.x - R * 0.38 + wob.x, y: c.y - R * 0.42 + wob.y)
        ctx.drawLayer { layer in
            layer.clip(to: body)
            // 1. body: lavender where the light hits, deep indigo away from it
            layer.fill(Path(box), with: .radialGradient(
                Gradient(stops: [
                    .init(color: Color(red: 0.70, green: 0.73, blue: 1.00), location: 0),
                    .init(color: Color(red: 0.47, green: 0.45, blue: 1.00), location: 0.38),
                    .init(color: Color(red: 0.26, green: 0.18, blue: 0.82), location: 1),
                ]),
                center: lightC, startRadius: 0, endRadius: R * 1.75
            ))
            // 2. pink-magenta bounce light from below right
            let bounceC = CGPoint(x: c.x + R * 0.5 - wob.x, y: c.y + R * 0.62 - wob.y)
            layer.fill(Path(box), with: .radialGradient(
                Gradient(colors: [Color(red: 0.93, green: 0.40, blue: 0.95).opacity(0.85), .clear]),
                center: bounceC, startRadius: 0, endRadius: R * 1.05
            ))
            // 3. iridescent rim: a soft coloured edge whose hue runs around the drop
            layer.drawLayer { rim in
                rim.addFilter(.blur(radius: max(0.5, R * 0.12)))
                rim.opacity = 0.55
                rim.stroke(body, with: .conicGradient(
                    Gradient(colors: [
                        Color(red: 0.55, green: 0.88, blue: 1.00),
                        Color(red: 0.62, green: 0.50, blue: 1.00),
                        Color(red: 1.00, green: 0.45, blue: 0.90),
                        Color(red: 0.62, green: 0.50, blue: 1.00),
                        Color(red: 0.55, green: 0.88, blue: 1.00),
                    ]),
                    center: c, angle: .radians(hue * 0.6)
                ), lineWidth: R * 0.32)
            }
            // 4. glint: soft white spot plus a small bright core
            let gw = R * 0.62, gh = R * 0.46
            let glint = CGRect(x: lightC.x - gw / 2, y: lightC.y - gh / 2, width: gw, height: gh)
            layer.fill(Path(ellipseIn: glint), with: .radialGradient(
                Gradient(colors: [.white.opacity(0.95), .white.opacity(0)]),
                center: lightC, startRadius: 0, endRadius: gw * 0.55
            ))
            let core = glint.insetBy(dx: gw * 0.3, dy: gh * 0.3)
            layer.fill(Path(ellipseIn: core), with: .color(.white.opacity(0.9)))
        }
    }

    // MARK: helpers (same as the sketch)

    private func clamp(_ x: Double, _ a: Double = 0, _ b: Double = 1) -> Double { min(b, max(a, x)) }
    private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    private func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }
    private func easeInOut(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    /// 1 → 1.06 (short swell) → 0 (ease-in), so the drop seems to pull itself in.
    private func shrinkCurve(_ t: Double) -> Double {
        if t < 0.18 { return 1 + 0.06 * sin(t / 0.18 * .pi / 2) }
        let k = (t - 0.18) / 0.82
        return 1.06 * (1 - k * k * (3 - 2 * k)) * (1 - 0.15 * k)
    }
    private func easeOutBack(_ t: Double) -> Double { let c1 = 1.2, c3 = c1 + 1; return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2) }
    private func follow(_ v: Double, _ target: Double, _ dt: Double, _ tau: Double) -> Double { v + (target - v) * (1 - exp(-dt / tau)) }
}

nonisolated private extension Double {
    static let tau = Double.pi * 2
}

/// Holds the current drop for the warm panel. nil = nothing drawn and no frames scheduled.
@MainActor
final class DropSlot: ObservableObject {
    @Published var model: DropModel?
}

/// Root of the drop panel's hosting view, created once. A new model gets a fresh `DropView`.
struct DropSlotView: View {
    @ObservedObject var slot: DropSlot

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        ZStack {
            if let model = slot.model {
                DropView(model: model).id(ObjectIdentifier(model))
            }
        }
        .frame(width: DropOverlayPanel.side, height: DropOverlayPanel.side)
    }
}

/// The drop, drawn every display frame. The drop's centre is the centre of the view.
struct DropView: View {
    let model: DropModel

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { ctx, size in
                let now = timeline.date.timeIntervalSinceReferenceDate * 1000
                model.step(nowMs: now)
                model.draw(in: &ctx, center: CGPoint(x: size.width / 2, y: size.height / 2), nowMs: now)
            }
        }
        .allowsHitTesting(false)
    }
}
