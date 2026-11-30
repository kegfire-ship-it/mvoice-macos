import AppKit
import SwiftUI

// mVoice: «Скриншоты пачкой» — a one-time tip on Главная on the second day.
// Onboarding says nothing about screenshots; once the person has dictated on an earlier day,
// this card shows what the feature does (animation), lets them pick a key (the same recorder as
// Настройки → Скриншот зоны, second shortcut slot) and only then asks for Screen Recording.
// «Не сейчас» closes it for good; the same animation stays in the screenshot settings.

/// When the tip is due and what it remembers.
@MainActor
enum ScreenshotTipPolicy {
    /// Day the card first appeared. It shows during that day only, never on a later one.
    static let firstShownKey = "MVScreenshotTipFirstShownAt"
    /// «Не сейчас», «Позже» or finished: never again.
    static let closedKey = "MVScreenshotTipClosed"
    /// A key was chosen in the card; a reopened card continues with the permission step.
    static let keyAssignedKey = "MVScreenshotTipKeyAssigned"
    /// Dictations on earlier days needed before the tip: the person already uses mVoice.
    static let minimumEarlierDictations = 3

    private static var defaults: UserDefaults { .standard }

    /// DEBUG: `MVOICE_SCREENSHOT_TIP=1` in the environment, or
    /// `defaults write <bundle id> MVScreenshotTipForce -bool true`, shows the card right away,
    /// ignoring the day, the history and an earlier «Не сейчас».
    static var isForced: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["MVOICE_SCREENSHOT_TIP"] == "1"
            || Self.defaults.bool(forKey: "MVScreenshotTipForce")
        #else
        false
        #endif
    }

    static func isDue(entries: [TranscriptionHistoryEntry], now: Date = Date()) -> Bool {
        if Self.isForced { return true }
        guard !Self.defaults.bool(forKey: Self.closedKey),
              !ScreenshotRegionService.isEnabled,
              SettingsStore.shared.onboardingCompleted else { return false }
        let today = Calendar.current.startOfDay(for: now)
        guard let firstOpen = AnalyticsIdentityStore.shared.firstOpenAt, firstOpen < today else { return false }
        if let shown = Self.firstShownAt, shown < today { return false }
        let earlier = entries.lazy.filter { $0.timestamp < today }.prefix(Self.minimumEarlierDictations).count
        return earlier >= Self.minimumEarlierDictations
    }

    static var firstShownAt: Date? {
        let value = Self.defaults.double(forKey: Self.firstShownKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    static func markShown() {
        guard Self.firstShownAt == nil else { return }
        Self.defaults.set(Date().timeIntervalSince1970, forKey: Self.firstShownKey)
    }

    static func close() {
        Self.defaults.set(true, forKey: Self.closedKey)
    }

    static var keyAssigned: Bool {
        get { Self.defaults.bool(forKey: Self.keyAssignedKey) }
        set { Self.defaults.set(newValue, forKey: Self.keyAssignedKey) }
    }
}

// MARK: - Card on Главная

struct ScreenshotTipCard: View {
    let entries: [TranscriptionHistoryEntry]
    @Binding var activeShortcutRecordingTarget: ShortcutRecordingTarget?
    @Binding var shortcutRecordingMessage: String?

    private enum Step { case intro, permission, done }

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step: Step?
    /// The card started recording and waits for the new shortcut.
    @State private var awaitingKey = false
    /// «Разрешить» was pressed and macOS has not granted it yet.
    @State private var askedScreen = false
    /// Text and animation side by side; below this width the animation goes on top.
    @State private var wide = true
    private static let sideBySideMinWidth: CGFloat = 640

    private static let target = ShortcutRecordingTarget.screenshotSecond
    private static let screenRecordingURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")

    private var isRecording: Bool { self.activeShortcutRecordingTarget == Self.target }

    private var keyText: String {
        ScreenshotRegionService.secondShortcut?.displayString ?? ScreenshotRegionService.shortcut.displayString
    }

    var body: some View {
        Group {
            if let step = self.step {
                self.card(step)
                    .transition(.opacity)
            }
        }
        .onAppear { self.evaluate() }
        .onChange(of: self.entries.count) { _, _ in self.evaluate() }
        .onReceive(NotificationCenter.default.publisher(for: ScreenshotRegionService.enabledChanged)) { _ in
            self.keyRecorded()
        }
        .onChange(of: self.activeShortcutRecordingTarget) { _, newValue in
            // Esc or a click elsewhere ends recording without a key: back to the button.
            if newValue != Self.target, self.awaitingKey {
                // A recorded key posts `enabledChanged` asynchronously; give it a moment to arrive first.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if self.step == .intro, self.activeShortcutRecordingTarget != Self.target { self.awaitingKey = false }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.checkScreenAccess()
        }
    }

    private func evaluate() {
        guard self.step == nil, ScreenshotTipPolicy.isDue(entries: self.entries) else { return }
        ScreenshotTipPolicy.markShown()
        self.step = ScreenshotTipPolicy.keyAssigned && !ScreenshotTipPolicy.isForced ? .permission : .intro
        DebugLogger.shared.info("Screenshot tip shown (step \(String(describing: self.step!)))", source: "ScreenshotTip")
    }

    // MARK: Layout

    private func card(_ step: Step) -> some View {
        let layout = self.wide
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 24))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        return layout {
            if !self.wide { ScreenshotTipAnimation() }
            self.text(step).frame(maxWidth: .infinity, alignment: .leading)
            if self.wide { ScreenshotTipAnimation() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.sideBySideMinWidth } action: { self.wide = $0 }
        .modifier(MVCardSurface(cornerRadius: 12))
    }

    @ViewBuilder
    private func text(_ step: Step) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(step == .done ? "Готово" : "Скриншоты пачкой")
                .font(self.theme.typography.sectionTitle)
                .foregroundStyle(self.theme.palette.primaryText)
            switch step {
            case .intro: self.intro
            case .permission: self.permission
            case .done: self.done
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            self.paragraph(String(localized: "Делайте несколько скриншотов подряд: они собираются в буфер обмена. Потом один ⌘V — и все снимки уходят разом, например в чат или письмо."))
            if self.awaitingKey || self.isRecording {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Button {
                            self.awaitingKey = false
                            self.shortcutRecordingMessage = nil
                            self.activeShortcutRecordingTarget = nil
                        } label: {
                            ShortcutChip(text: self.keyText, isRecording: self.isRecording, isEmpty: false, accent: self.theme.palette.accent)
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .help("Отменить")
                        Text("Например, ⌘⇧2. Esc — отмена")
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.theme.palette.secondaryText)
                            .fixedSize()
                    }
                    if self.isRecording, let message = self.shortcutRecordingMessage, !message.isEmpty {
                        Text(message)
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.theme.palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Button("Назначить клавишу") {
                        self.shortcutRecordingMessage = nil
                        self.awaitingKey = true
                        self.activeShortcutRecordingTarget = Self.target
                    }
                    .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                    .focusEffectDisabled()
                    Button("Не сейчас") { self.close() }
                        .mvGlassAction(quiet: true)
                        .focusEffectDisabled()
                }
            }
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Клавиша:")
                    .font(self.theme.typography.body)
                    .foregroundStyle(self.theme.palette.secondaryText)
                ShortcutChip(text: self.keyText, isRecording: false, isEmpty: false, accent: self.theme.palette.accent)
                    .fixedSize()
                    .allowsHitTesting(false)
            }
            self.paragraph(self.askedScreen
                ? String(localized: "Включите mVoice в Системных настройках: Конфиденциальность → Запись экрана. Потом вернитесь сюда.")
                : String(localized: "Последний шаг. Чтобы снять зону экрана, macOS просит разрешение «Запись экрана». mVoice снимает только то, что вы выделили, и только в момент снимка."))
            HStack(spacing: 10) {
                if self.askedScreen {
                    Button("Открыть настройки") {
                        if let url = Self.screenRecordingURL { NSWorkspace.shared.open(url) }
                    }
                    .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                    .focusEffectDisabled()
                } else {
                    Button("Разрешить запись экрана") { self.allowScreen() }
                        .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                        .focusEffectDisabled()
                }
                Button("Позже") { self.close() }
                    .mvGlassAction(quiet: true)
                    .focusEffectDisabled()
            }
        }
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 14) {
            self.paragraph(String(localized: "Нажмите \(self.keyText) и выделите зону — снимок уже в буфере. Сделайте ещё пару и вставьте все одним ⌘V. Настроить можно в «Настройки → Скриншот зоны»."))
            Button("Понятно") { withAnimation(.easeOut(duration: 0.2)) { self.step = nil } }
                .mvGlassAction(prominent: true, tone: Color(nsColor: .mvViolet))
                .focusEffectDisabled()
        }
    }

    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(self.theme.typography.body)
            .foregroundStyle(self.theme.palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Actions

    private func keyRecorded() {
        guard self.awaitingKey, self.step == .intro else { return }
        self.awaitingKey = false
        ScreenshotTipPolicy.keyAssigned = true
        DebugLogger.shared.info("Screenshot tip: key set to \(self.keyText)", source: "ScreenshotTip")
        withAnimation(.easeOut(duration: 0.2)) {
            if CGPreflightScreenCaptureAccess() {
                self.finish()
            } else {
                self.step = .permission
            }
        }
    }

    private func allowScreen() {
        if ScreenshotRegionService.requestScreenRecordingIfNeeded() {
            withAnimation(.easeOut(duration: 0.2)) { self.finish() }
        } else {
            // The system prompt appears once; from then on only System Settings can grant it.
            withAnimation(.easeOut(duration: 0.2)) { self.askedScreen = true }
        }
    }

    private func checkScreenAccess() {
        guard self.step == .permission, CGPreflightScreenCaptureAccess() else { return }
        withAnimation(.easeOut(duration: 0.2)) { self.finish() }
    }

    private func finish() {
        ScreenshotRegionService.isEnabled = true
        ScreenshotTipPolicy.close()
        self.step = .done
        DebugLogger.shared.info("Screenshot tip: screenshots on", source: "ScreenshotTip")
    }

    private func close() {
        if self.isRecording {
            self.shortcutRecordingMessage = nil
            self.activeShortcutRecordingTarget = nil
        }
        ScreenshotTipPolicy.close()
        DebugLogger.shared.info("Screenshot tip closed at \(String(describing: self.step))", source: "ScreenshotTip")
        withAnimation(.easeOut(duration: 0.2)) { self.step = nil }
    }
}

// MARK: - «Как это работает» in settings

struct ScreenshotTipExplainer: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScreenshotTipAnimation()
            Text("Делайте несколько скриншотов подряд: они собираются в буфер обмена. Потом один ⌘V — и все снимки уходят разом.")
                .font(self.theme.typography.body)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: ScreenshotTipAnimation.size.width, alignment: .leading)
        }
        .padding(16)
    }
}

// MARK: - Animation

/// Three regions are selected one after another and stack up in the corner tray; then the
/// screen turns into a chat, ⌘V is pressed and all three land in one message. Loops.
struct ScreenshotTipAnimation: View {
    static let size = CGSize(width: 300, height: 170)
    static let period: Double = 8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: self.reduceMotion)) { context in
            let t = self.reduceMotion
                ? 6.4
                : context.date.timeIntervalSince(self.start).truncatingRemainder(dividingBy: Self.period)
            let dark = self.colorScheme == .dark
            Canvas { ctx, _ in
                ScreenshotTipScene(t: max(0, t), dark: dark).draw(&ctx)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Три скриншота подряд собираются в стопку, потом одним ⌘V вставляются в сообщение")
    }
}

/// One frame of the loop, drawn from the time alone.
private struct ScreenshotTipScene {
    let t: Double
    let dark: Bool

    private static let blocks = [
        CGRect(x: 14, y: 14, width: 120, height: 66),
        CGRect(x: 146, y: 14, width: 140, height: 84),
        CGRect(x: 14, y: 92, width: 120, height: 62),
    ]
    private static let colors = [
        Color(red: 0.33, green: 0.56, blue: 0.98),
        Color(red: 0.98, green: 0.62, blue: 0.29),
        Color(red: 0.30, green: 0.75, blue: 0.52),
    ]
    private static let tray = CGRect(x: 222, y: 114, width: 62, height: 42)
    private static let bubble = CGRect(x: 92, y: 26, width: 194, height: 62)
    private static let input = CGRect(x: 14, y: 124, width: 192, height: 32)
    private static let violet = Color(nsColor: .mvViolet)

    /// Each shot: selecting 0…0.7, flash 0.7…0.85, flying to the tray 0.85…1.25.
    private static func shotStart(_ i: Int) -> Double { 0.4 + Double(i) * 1.3 }
    private static let landAfter = 1.25
    private static let pasteStart = 4.6
    private static let flyToBubble = 5.6

    private func progress(_ from: Double, _ duration: Double) -> Double {
        min(max((self.t - from) / duration, 0), 1)
    }

    private func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }

    private func lerp(_ a: CGRect, _ b: CGRect, _ p: Double) -> CGRect {
        let p = CGFloat(p)
        return CGRect(
            x: a.minX + (b.minX - a.minX) * p, y: a.minY + (b.minY - a.minY) * p,
            width: a.width + (b.width - a.width) * p, height: a.height + (b.height - a.height) * p
        )
    }

    private func slot(_ i: Int) -> CGRect {
        CGRect(x: Self.bubble.minX + 8 + CGFloat(i) * 62, y: Self.bubble.minY + 10, width: 56, height: 42)
    }

    func draw(_ ctx: inout GraphicsContext) {
        let fade = self.ease(self.progress(0, 0.25)) * (1 - self.ease(self.progress(7.5, 0.5)))
        ctx.opacity = fade
        let bounds = CGRect(origin: .zero, size: ScreenshotTipAnimation.size)
        ctx.fill(Path(bounds), with: .color(self.dark ? Color(white: 0.17) : Color(white: 0.95)))

        let toChat = self.ease(self.progress(Self.pasteStart, 0.4))
        if toChat < 1 { self.drawDesk(ctx, alpha: 1 - toChat) }
        if toChat > 0 { self.drawChat(ctx, alpha: toChat) }
        self.drawTray(ctx)
        self.drawFlying(ctx)
    }

    // Screen with three things worth a screenshot, and the selection over them.
    private func drawDesk(_ ctx: GraphicsContext, alpha: Double) {
        var c = ctx
        c.opacity *= alpha
        for i in 0..<3 { self.drawShot(c, kind: i, rect: Self.blocks[i], alpha: 1) }
        for i in 0..<3 {
            let s = Self.shotStart(i)
            guard self.t >= s, self.t < s + 0.95 else { continue }
            let block = Self.blocks[i]
            let grow = self.ease(self.progress(s, 0.7))
            let sel = CGRect(x: block.minX - 3, y: block.minY - 3,
                             width: (block.width + 6) * grow, height: (block.height + 6) * grow)
            if sel.width > 1 {
                let shape = Path(roundedRect: sel, cornerRadius: min(8, min(sel.width, sel.height) / 2))
                c.fill(shape, with: .color(Self.violet.opacity(0.14)))
                c.stroke(shape, with: .color(Self.violet), lineWidth: 2)
            }
            if self.t < s + 0.7 {
                let dot = CGRect(x: sel.maxX - 6, y: sel.maxY - 6, width: 12, height: 12)
                c.fill(Path(ellipseIn: dot.insetBy(dx: -2, dy: -2)), with: .color(.white))
                c.fill(Path(ellipseIn: dot), with: .color(Self.violet))
            }
            let flash = self.progress(s + 0.7, 0.15)
            if flash > 0, flash < 1 {
                c.fill(Path(roundedRect: block, cornerRadius: 8), with: .color(.white.opacity(0.7 * (1 - flash))))
            }
        }
    }

    private func drawChat(_ ctx: GraphicsContext, alpha: Double) {
        var c = ctx
        c.opacity *= alpha
        let field = Path(roundedRect: Self.input, cornerRadius: 16)
        c.fill(field, with: .color(self.dark ? Color(white: 0.24) : .white))
        c.stroke(field, with: .color(.primary.opacity(0.08)), lineWidth: 1)
        c.draw(
            Text("Сообщение").font(.system(size: 12)).foregroundColor(.secondary),
            at: CGPoint(x: Self.input.minX + 14, y: Self.input.midY), anchor: .leading
        )

        // ⌘ V: appears, is pressed, then gives way to the message.
        let keysIn = self.ease(self.progress(5.0, 0.2))
        let keysOut = self.ease(self.progress(5.45, 0.15))
        let keysAlpha = keysIn * (1 - keysOut)
        if keysAlpha > 0 {
            let press = self.progress(5.3, 0.1) - self.progress(5.45, 0.1)
            let scale = 1 - 0.08 * press
            for (n, key) in ["⌘", "V"].enumerated() {
                let side: CGFloat = 34 * scale
                let center = CGPoint(x: 110 + (CGFloat(n) - 0.5) * 42, y: 62 + 2 * press)
                let rect = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
                var k = c
                k.opacity *= keysAlpha
                let cap = Path(roundedRect: rect, cornerRadius: 7)
                k.fill(Path(roundedRect: rect.offsetBy(dx: 0, dy: 2), cornerRadius: 7), with: .color(.black.opacity(0.12)))
                k.fill(cap, with: .color(self.dark ? Color(white: 0.3) : .white))
                k.draw(Text(key).font(.system(size: 16, weight: .medium)).foregroundColor(.primary), at: center)
            }
        }

        let bubbleIn = self.ease(self.progress(Self.flyToBubble, 0.25))
        if bubbleIn > 0 {
            var b = c
            b.opacity *= bubbleIn
            b.fill(Path(roundedRect: Self.bubble, cornerRadius: 14), with: .color(Self.violet.opacity(0.16)))
        }
    }

    /// Landed shots stack in the corner; the badge counts them.
    private func drawTray(_ ctx: GraphicsContext) {
        let landed = (0..<3).filter { self.t >= Self.shotStart($0) + Self.landAfter }.count
        guard landed > 0, self.t < Self.flyToBubble + 0.1 else { return }
        for k in 0..<landed {
            let depth = CGFloat(landed - 1 - k)
            let scale = 1 - 0.08 * depth
            let w = Self.tray.width * scale, h = Self.tray.height * scale
            let rect = CGRect(x: Self.tray.midX - w / 2, y: Self.tray.minY - 6 * depth, width: w, height: h)
            var c = ctx
            c.addFilter(.shadow(color: .black.opacity(0.18), radius: 3, y: 1))
            self.drawShot(c, kind: k, rect: rect, alpha: 1)
        }
        let badge = CGRect(x: Self.tray.maxX - 10, y: Self.tray.minY - 8 - 6 * CGFloat(landed - 1), width: 18, height: 18)
        ctx.fill(Path(ellipseIn: badge), with: .color(Self.violet))
        ctx.draw(Text("\(landed)").font(.system(size: 11, weight: .bold)).foregroundColor(.white),
                 at: CGPoint(x: badge.midX, y: badge.midY))
    }

    /// A copy flies from the screen to the tray after each shot, and from the tray into the message after ⌘V.
    private func drawFlying(_ ctx: GraphicsContext) {
        for i in 0..<3 {
            let s = Self.shotStart(i)
            if self.t >= s + 0.85, self.t < s + Self.landAfter {
                let p = self.ease(self.progress(s + 0.85, 0.4))
                var c = ctx
                c.addFilter(.shadow(color: .black.opacity(0.2), radius: 4, y: 2))
                self.drawShot(c, kind: i, rect: self.lerp(Self.blocks[i], Self.tray, p), alpha: 1)
            }
            let from = Self.flyToBubble + Double(i) * 0.1
            if self.t >= from {
                let p = self.ease(self.progress(from, 0.35))
                self.drawShot(ctx, kind: i, rect: self.lerp(Self.tray, self.slot(i), p), alpha: 1)
            }
        }
    }

    private func drawShot(_ ctx: GraphicsContext, kind: Int, rect: CGRect, alpha: Double) {
        var c = ctx
        c.opacity *= alpha
        let shape = Path(roundedRect: rect, cornerRadius: min(8, rect.height * 0.18))
        c.fill(shape, with: .color(Self.colors[kind]))
        c.clip(to: shape)
        let w = rect.width, h = rect.height
        let white = Color.white.opacity(0.85)
        switch kind {
        case 0: // chart
            let heights: [CGFloat] = [0.35, 0.6, 0.45, 0.75]
            let barW = w * 0.12
            for (n, value) in heights.enumerated() {
                let bh = h * 0.7 * value
                let x = rect.minX + w * 0.16 + CGFloat(n) * barW * 1.7
                c.fill(Path(roundedRect: CGRect(x: x, y: rect.maxY - h * 0.15 - bh, width: barW, height: bh), cornerRadius: barW * 0.25),
                       with: .color(white))
            }
        case 1: // photo
            let r = h * 0.13
            c.fill(Path(ellipseIn: CGRect(x: rect.minX + w * 0.68, y: rect.minY + h * 0.16, width: r * 2, height: r * 2)), with: .color(white))
            c.fill(Path(ellipseIn: CGRect(x: rect.minX - w * 0.15, y: rect.minY + h * 0.58, width: w * 0.85, height: h * 0.9)),
                   with: .color(.white.opacity(0.55)))
            c.fill(Path(ellipseIn: CGRect(x: rect.minX + w * 0.4, y: rect.minY + h * 0.68, width: w * 0.8, height: h * 0.8)),
                   with: .color(.white.opacity(0.4)))
        default: // text
            let widths: [CGFloat] = [0.8, 0.68, 0.84, 0.5]
            for (n, value) in widths.enumerated() {
                let line = CGRect(x: rect.minX + w * 0.1, y: rect.minY + h * (0.18 + CGFloat(n) * 0.18), width: w * value * 0.85, height: max(2, h * 0.08))
                c.fill(Path(roundedRect: line, cornerRadius: line.height / 2), with: .color(white))
            }
        }
    }
}
