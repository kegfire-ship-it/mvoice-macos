import SwiftUI

/// mVoice: look of the screenshot tray (sketch `design/ui/screenshot-stack.html`).
/// Glass card, a stack of the last three shots (top one whole, second peeking, third pale),
/// × on hover (the count lives in the button label) and one violet «Скопировать» pill.
struct ScreenshotTrayView: View {
    @ObservedObject var model: ScreenshotTrayModel
    let controller: ScreenshotTrayController

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var closeHovered = false
    @State private var ack = false

    private static let cardHeight: CGFloat = 132
    private static let depthStep: CGFloat = 13
    private static let maxDepthRoom: CGFloat = depthStep * 2

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            self.tray
        }
        .frame(width: ScreenshotTrayController.trayWidth, height: self.fullHeight)
        .padding(ScreenshotTrayController.shadowInset)
    }

    /// Height when three shots are stacked; the panel keeps this size, the glass grows inside it.
    private var fullHeight: CGFloat {
        14 + Self.maxDepthRoom + 6 + Self.cardHeight + 12 + 26 + 12
    }

    private var visibleDepth: CGFloat {
        CGFloat(max(0, min(self.model.ring.count, 3) - 1)) * Self.depthStep
    }

    private var tray: some View {
        VStack(spacing: 12) {
            self.stack
                .padding(.top, self.visibleDepth + 6)
                .padding(.horizontal, 4)
            HStack {
                Spacer(minLength: 0)
                CopyAllButton(count: self.model.includedCount, total: self.model.shots.count, tick: self.model.copyTick) {
                    self.controller.copyAgain()
                }
            }
        }
        .padding(.top, 14)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .frame(width: ScreenshotTrayController.trayWidth)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(self.colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.1), lineWidth: 0.5)
        )
        .overlay {
            if let start = self.model.countdownStart {
                CountdownLine(start: start, duration: ScreenshotTrayController.singleShotLifetime)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) { self.closeButton }
        .compositingGroup()
        .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.55 : 0.18), radius: 17, y: 10)
        .shadow(color: .black.opacity(self.colorScheme == .dark ? 0.3 : 0.08), radius: 3, y: 2)
        .scaleEffect(self.model.shown ? 1 : 0.95, anchor: .bottomTrailing)
        .opacity(self.model.shown ? 1 : 0)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: self.model.shots.count)
        .onHover { hovering in
            self.hovered = hovering
            self.controller.setHovered(hovering)
        }
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { _ in self.controller.dragChanged() }
                .onEnded { _ in self.controller.dragEnded() }
        )
    }

    // MARK: Stack

    /// Front three cards of the ring; each keyed by shot and wrap count, so a card that wraps
    /// leaves at one end and arrives at the other as two separate views.
    private var visibleCards: [(key: String, shot: ScreenshotShot, depth: Int)] {
        let byID = Dictionary(uniqueKeysWithValues: self.model.shots.map { ($0.id, $0) })
        return self.model.ring.prefix(3).enumerated().compactMap { depth, id in
            guard let shot = byID[id] else { return nil }
            return ("\(id.uuidString)#\(self.model.cycles[id] ?? 0)", shot, depth)
        }
    }

    private var stack: some View {
        ZStack(alignment: .top) {
            ForEach(self.visibleCards, id: \.key) { item in
                let lifted = item.depth == 0 && self.ack
                self.card(item.shot)
                    .modifier(StackSlot(depth: CGFloat(item.depth), lift: lifted ? 1 : 0))
                    .zIndex(Double(100 - item.depth))
                    .allowsHitTesting(item.depth == 0)
                    .onTapGesture { self.controller.toggleExcluded(item.shot.id) }
                    .transition(self.transition)
            }
        }
        .frame(height: Self.cardHeight, alignment: .top)
        // Cards travel inside the tray only: the stack area is the window they move in.
        .padding(.top, self.visibleDepth + 6)
        .padding(.bottom, 10)
        .padding(.horizontal, 4)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.top, -(self.visibleDepth + 6))
        .padding(.bottom, -10)
        .padding(.horizontal, -4)
        .onChange(of: self.model.copyTick) { _, _ in
            withAnimation(.spring(response: 0.22, dampingFraction: 0.7)) { self.ack = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { self.ack = false }
            }
        }
    }

    /// Library toast pattern: arrive from 24 pt below at 0.96, leave faster (0.17 s ease-in).
    /// Forward: arrive below the front, leave past the back. Backward: the mirror of that.
    private var transition: AnyTransition {
        // Transitions only shift a card relative to its own slot; at rest they change nothing
        // (an identity that re-applied a slot made every card pale and blurred).
        let front = AnyTransition.modifier(active: StackShift(dy: 24, scale: 0.96, opacity: 0), identity: StackShift())
        let back = AnyTransition.modifier(active: StackShift(dy: -13, scale: 0.92, opacity: 0), identity: StackShift())
        let exitAnimation = Animation.easeIn(duration: 0.17).speed(ScreenshotTrayController.motionSpeed)
        if self.reduceMotion { return .opacity }
        switch self.model.direction {
        case .forward:
            return .asymmetric(insertion: front, removal: back.animation(exitAnimation))
        case .backward:
            return .asymmetric(insertion: back, removal: front.animation(exitAnimation))
        }
    }

    /// An excluded shot turns grey and pale; it stays in the stack but leaves the clipboard.
    private func card(_ shot: ScreenshotShot) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: Self.cardHeight)
            .overlay(alignment: .top) {
                Image(nsImage: shot.image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .saturation(shot.excluded ? 0 : 1)
                    .opacity(shot.excluded ? 0.4 : 1)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(shot.excluded ? 0.08 : 0.18), radius: 8, y: 6)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(.easeOut(duration: 0.2), value: shot.excluded)
    }

    private var closeButton: some View {
        Button(action: { self.controller.close() }) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(self.closeHovered ? Color.black.opacity(0.75) : Color.secondary)
                .frame(width: 22, height: 22)
                .background {
                    // Frosted glass: blur under the circle, a white wash on top that thickens on hover.
                    ZStack {
                        Circle().fill(.ultraThinMaterial)
                        Circle().fill(self.closeHovered ? Color.white.opacity(0.7) : Color.gray.opacity(0.18))
                    }
                    .shadow(color: .black.opacity(self.closeHovered ? 0.18 : 0), radius: 4, y: 1)
                }
                .scaleEffect(self.closeHovered ? 1.08 : 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { self.closeHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: self.closeHovered)
        .padding(8)
        .opacity(self.hovered ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: self.hovered)
        .accessibilityLabel("Закрыть")
    }
}

/// Where a card sits in the stack. Depth 0 is the front, 1 peeks, 2 is pale, 3 is gone behind.
private struct StackSlot: ViewModifier {
    var depth: CGFloat
    var lift: CGFloat = 0

    func body(content: Content) -> some View {
        let d = min(self.depth, 3)
        let opacity: Double = d < 1.5 ? 1 : d < 2.5 ? 0.4 : 0
        content
            .offset(y: -d * 13 - self.lift * 4)
            .scaleEffect((1 - d * 0.07) * (1 + self.lift * 0.015), anchor: .top)
            .opacity(opacity)
            .blur(radius: d >= 2 ? 1 : 0)
    }
}

/// Arrive/leave offset on top of a card's slot. Default values do nothing, so it is safe at rest.
/// Front: 24 pt below at 0.96, clear (library toast). Back: one more step behind, clear.
private struct StackShift: ViewModifier {
    var dy: CGFloat = 0
    var scale: CGFloat = 1
    var opacity: Double = 1

    func body(content: Content) -> some View {
        content
            .offset(y: self.dy)
            .scaleEffect(self.scale, anchor: .top)
            .opacity(self.opacity)
    }
}

/// Thin violet line on the top edge of the glass; it shrinks to the left as the lone shot's
/// 20 s run out (same look as the «не вставилось» window). Gone once the tray is touched.
private struct CountdownLine: View {
    let start: Date
    let duration: TimeInterval

    var body: some View {
        // Variant B: a violet frame that runs off from the top middle down both sides
        // and goes out last at the bottom middle.
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { ctx in
            let gone = self.elapsed(at: ctx.date)
            ZStack {
                HalfFrame(right: true).trim(from: gone, to: 1)
                    .stroke(Color(nsColor: .mvViolet), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                HalfFrame(right: false).trim(from: gone, to: 1)
                    .stroke(Color(nsColor: .mvViolet), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
            .opacity(gone >= 1 ? 0 : 1)
        }
        .allowsHitTesting(false)
    }

    private func elapsed(at date: Date) -> CGFloat {
        CGFloat(min(1, max(0, date.timeIntervalSince(self.start) / self.duration)))
    }
}

/// One half of the tray outline (20 pt corners), from the top middle around to the bottom middle.
private struct HalfFrame: Shape {
    let right: Bool
    private let radius: CGFloat = 20
    private let inset: CGFloat = 1.25

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: self.inset, dy: self.inset)
        let cr = self.radius - self.inset
        var p = Path()
        if self.right {
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - cr, y: r.minY))
            p.addArc(center: CGPoint(x: r.maxX - cr, y: r.minY + cr), radius: cr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cr))
            p.addArc(center: CGPoint(x: r.maxX - cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        } else {
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.minX + cr, y: r.minY))
            p.addArc(center: CGPoint(x: r.minX + cr, y: r.minY + cr), radius: cr, startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: true)
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - cr))
            p.addArc(center: CGPoint(x: r.minX + cr, y: r.maxY - cr), radius: cr, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        }
        return p
    }
}

// MARK: - Copy button

/// «Скопировать (все N)» pill. Press sinks; the copy icon spins out while a check draws in;
/// the label cross-fades to «Скопировано» with no empty frame; violet → green; width stays.
/// Goes back the same way after 1.6 s. Interruptible.
private struct CopyAllButton: View {
    let count: Int
    let total: Int
    let tick: Int
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var done = false
    @State private var resetTask: Task<Void, Never>?

    private var green: Color {
        self.colorScheme == .dark ? Color(red: 0.196, green: 0.843, blue: 0.294) : Color(red: 0.157, green: 0.804, blue: 0.255)
    }

    private var idleLabel: String {
        if self.count == self.total { return self.count > 1 ? String(localized: "Скопировать все \(self.count)") : String(localized: "Скопировать") }
        return String(localized: "Скопировать \(self.count)")
    }

    var body: some View {
        Button(action: self.action) {
            HStack(spacing: 6) {
                ZStack {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .opacity(self.done ? 0 : 1)
                        .scaleEffect(self.done ? 0.5 : 1)
                        .rotationEffect(.degrees(self.done ? 45 : 0))
                    CheckShape()
                        .trim(from: 0, to: self.done ? 1 : 0)
                        .stroke(style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                        .frame(width: 12, height: 12)
                        .opacity(self.done ? 1 : 0)
                        .scaleEffect(self.done ? 1 : 0.5)
                        .rotationEffect(.degrees(self.done ? 0 : -45))
                }
                .frame(width: 14, height: 14)
                ZStack {
                    Text(self.idleLabel)
                        .opacity(self.done ? 0 : 1)
                        .offset(y: self.done ? -5 : 0)
                    Text("Скопировано")
                        .opacity(self.done ? 1 : 0)
                        .offset(y: self.done ? 0 : 5)
                }
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
            }
            .foregroundStyle(self.done && self.colorScheme == .dark ? Color(red: 0.02, green: 0.17, blue: 0.05) : .white)
            .padding(.vertical, 5)
            .padding(.horizontal, 12)
            .background(Capsule().fill(self.done ? self.green : Color(nsColor: .mvViolet)))
            .contentShape(Capsule())
        }
        .buttonStyle(SinkButtonStyle())
        .focusable(false)
        .disabled(self.count == 0)
        .opacity(self.count == 0 ? 0.5 : 1)
        .animation(.easeOut(duration: 0.2), value: self.count == 0)
        .onChange(of: self.tick) { _, _ in self.playDone() }
    }

    private func playDone() {
        self.resetTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { self.done = false }
        withAnimation(.easeOut(duration: 0.45)) { self.done = true }
        self.resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { self.done = false }
        }
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        p.move(to: CGPoint(x: w * 0.12, y: h * 0.53))
        p.addLine(to: CGPoint(x: w * 0.4, y: h * 0.8))
        p.addLine(to: CGPoint(x: w * 0.9, y: h * 0.2))
        return p
    }
}

private struct SinkButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.18, dampingFraction: 0.6), value: configuration.isPressed)
    }
}
