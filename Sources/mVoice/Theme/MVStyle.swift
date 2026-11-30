import AppKit
import SwiftUI

extension NSColor {
    /// mVoice violet: #5e5ce6 in light, #8c8aff in dark.
    static let mvViolet = NSColor(name: "mvViolet") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x8C / 255, green: 0x8A / 255, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0x5E / 255, green: 0x5C / 255, blue: 0xE6 / 255, alpha: 1)
    }
}

// MARK: - Controls on tinted glass

private struct MVTintedGlassKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True while the window glass is «Тонированное»: neutral control parts turn violet.
    var mvTintedGlass: Bool {
        get { self[MVTintedGlassKey.self] }
        set { self[MVTintedGlassKey.self] = newValue }
    }
}

/// Neutral parts of controls. On «Тонированное» grey becomes a violet veil and white
/// plates get a lavender cast, so the controls belong to the tinted window.
enum MVControlColor {
    /// Empty part of a switch or slider.
    static func track(dark: Bool, tinted: Bool) -> Color {
        tinted ? Color(nsColor: .mvViolet).opacity(dark ? 0.32 : 0.2) : Color.primary.opacity(0.14)
    }

    /// Background of a segmented control.
    static func well(dark: Bool, tinted: Bool) -> Color {
        tinted ? Color(nsColor: .mvViolet).opacity(dark ? 0.18 : 0.1) : Color.primary.opacity(dark ? 0.08 : 0.06)
    }

    /// Hairline around a well or a plate.
    static func hairline(dark: Bool, tinted: Bool) -> Color {
        tinted ? Color(nsColor: .mvViolet).opacity(dark ? 0.3 : 0.18) : Color.primary.opacity(0.12)
    }

    /// Raised plate: the chosen segment, a keycap.
    static func plate(dark: Bool, tinted: Bool) -> Color {
        if tinted {
            return dark ? Color(nsColor: .mvViolet).opacity(0.3) : Color(red: 0.975, green: 0.97, blue: 1)
        }
        return Color.white.opacity(dark ? 0.2 : 1)
    }
}

/// A switch that just flips: no press highlight, no fade while the mouse is held.
struct MVSwitchToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.mvTintedGlass) private var tinted
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        // One size everywhere (Главная, Настройки, Словарь): controlSize is ignored on purpose.
        let w: CGFloat = 38, h: CGFloat = 22
        HStack(spacing: 8) {
            if self.labelsVisibility != .hidden { configuration.label }
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Color(nsColor: .mvViolet) : MVControlColor.track(dark: self.colorScheme == .dark, tinted: self.tinted))
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                    .padding(2)
            }
            .frame(width: w, height: h)
            .animation(.easeOut(duration: 0.14), value: configuration.isOn)
            .opacity(self.isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
            .onTapGesture { if self.isEnabled { configuration.isOn.toggle() } }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(configuration.isOn ? String(localized: "Вкл") : String(localized: "Выкл"))
            .accessibilityAction { configuration.isOn.toggle() }
        }
    }
}

extension ToggleStyle where Self == MVSwitchToggleStyle {
    static var mvSwitch: MVSwitchToggleStyle { MVSwitchToggleStyle() }
}

/// A smooth slider without tick marks and without the system press highlight.
/// Volume slider: MVSlider between a quiet and a loud speaker. Used on Главная and in «Диктовка → Звуки».
struct MVVolumeSlider: View {
    @Binding var value: Double
    var onEditingChanged: (Bool) -> Void = { _ in }

    init(value: Binding<Double>, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self._value = value
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill")
            MVSlider(value: self.$value, onEditingChanged: self.onEditingChanged)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }
}

struct MVSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragging = false
    @Environment(\.mvTintedGlass) private var tinted
    @Environment(\.colorScheme) private var colorScheme
    private let knob: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - self.knob)
            let fraction = CGFloat((self.value - self.range.lowerBound) / (self.range.upperBound - self.range.lowerBound))
            let x = width * min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(MVControlColor.track(dark: self.colorScheme == .dark, tinted: self.tinted)).frame(height: 4)
                    .padding(.horizontal, self.knob / 2)
                Capsule().fill(Color(nsColor: .mvViolet)).frame(width: x, height: 4)
                    .padding(.leading, self.knob / 2)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .frame(width: self.knob, height: self.knob)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !self.dragging { self.dragging = true; self.onEditingChanged(true) }
                        let f = Double(min(1, max(0, (g.location.x - self.knob / 2) / width)))
                        self.value = self.range.lowerBound + f * (self.range.upperBound - self.range.lowerBound)
                    }
                    .onEnded { _ in
                        self.dragging = false
                        self.onEditingChanged(false)
                    }
            )
        }
        .frame(height: 20)
        .accessibilityElement()
        .accessibilityValue("\(Int((self.value * 100).rounded())) %")
        .accessibilityAdjustableAction { dir in
            let step = (self.range.upperBound - self.range.lowerBound) / 20
            self.value = min(self.range.upperBound, max(self.range.lowerBound, self.value + (dir == .increment ? step : -step)))
        }
    }
}

// MARK: - Text field

/// mVoice text field: rounded (7 pt) soft fill with a hairline border, no square system bezel
/// and no focus ring.
struct MVTextFieldStyle: TextFieldStyle {
    /// Settings rows use the compact 26 pt field; editors (Словарь) use a taller one.
    var height: CGFloat = 26
    var fontSize: CGFloat = 13
    @Environment(\.colorScheme) private var colorScheme

    func _body(configuration: TextField<Self._Label>) -> some View {
        let radius: CGFloat = self.height > 30 ? 9 : 7
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: self.fontSize))
            .padding(.horizontal, self.height > 30 ? 12 : 8)
            .frame(height: self.height)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(self.colorScheme == .dark ? Color.white.opacity(0.07) : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(self.colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5)
            )
            .focusEffectDisabled()
    }
}

extension TextFieldStyle where Self == MVTextFieldStyle {
    static var mvField: MVTextFieldStyle { MVTextFieldStyle() }
}

/// mVoice rule: no focus ring after a click. With macOS keyboard navigation on, every alert
/// (SwiftUI `.alert`, `NSAlert`) opens with a ring around its first button although nobody
/// pressed Tab. For any alert window: hide the rings and leave no button focused. Return and
/// Escape still work through the buttons' key equivalents.
enum MVAlertFocusRing {
    static func install() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, self.isAlert(window) else { return }
            self.strip(window)
            // AppKit picks the alert's first responder after it becomes key; clear it once more.
            DispatchQueue.main.async { self.strip(window) }
        }
    }

    private static func isAlert(_ window: NSWindow) -> Bool {
        String(describing: type(of: window)).contains("Alert")
    }

    private static func strip(_ window: NSWindow) {
        guard let root = window.contentView else { return }
        self.hideRings(in: root)
        if window.firstResponder is NSButton { window.makeFirstResponder(nil) }
    }

    private static func hideRings(in view: NSView) {
        view.focusRingType = .none
        view.subviews.forEach(self.hideRings(in:))
    }
}

// MARK: - Scroll top edge

extension View {
    /// Every page scrolls under a fixed top edge: content is cut there (never drawn under the
    /// window title) and, once the page is scrolled, a soft shadow lies under the edge.
    func mvScrollTopEdge(scrolled: Bool) -> some View {
        self
            // A VStack mask stays inside the safe area, so nothing shows under the toolbar.
            .mask { VStack(spacing: 0) { Rectangle() } }
            .overlay(alignment: .top) { MVScrollTopShadow(visible: scrolled) }
    }
}

private struct MVScrollTopShadow: View {
    let visible: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(
            colors: [.black.opacity(self.colorScheme == .dark ? 0.3 : 0.1), .clear],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 10)
        .opacity(self.visible ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: self.visible)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Add button

/// «+ Добавить …»: violet text with a plus, no plate. Same in Модель and Клавиши.
struct MVAddButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(nsColor: .mvViolet))
            .opacity(self.isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == MVAddButtonStyle {
    static var mvAdd: MVAddButtonStyle { MVAddButtonStyle() }
}

// MARK: - Keycap

/// One key of a shortcut, drawn as a keyboard key. «Клавиши» uses the regular size,
/// Главная the compact one; both split a shortcut with `MVKeycap.keys`.
struct MVKeycap: View {
    let key: String
    var compact = false
    /// Onboarding «Клавиши»: the keys are the point of the step, so they are bigger.
    var large = false
    var hovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mvTintedGlass) private var tinted

    var body: some View {
        let dark = self.colorScheme == .dark
        let height: CGFloat = self.large ? 38 : (self.compact ? 22 : 28)
        let shape = RoundedRectangle(cornerRadius: self.large ? 9 : (self.compact ? 6 : 8), style: .continuous)
        Text(self.key)
            .font(.system(size: self.large ? 16 : (self.compact ? 12 : 13)))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.primary)
            .padding(.horizontal, self.large ? 11 : (self.compact ? 6 : 9))
            .frame(minWidth: height, minHeight: height, maxHeight: height)
            .background(shape.fill(LinearGradient(colors: self.colors(dark: dark), startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(self.tinted
                ? MVControlColor.hairline(dark: dark, tinted: true)
                : (dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)), lineWidth: 0.5))
            // The key's lower edge, as on a real keyboard.
            .shadow(color: .black.opacity(dark ? 0.45 : 0.14), radius: 0, y: 1)
            .shadow(color: .black.opacity(dark ? 0.25 : 0.06), radius: self.compact ? 2 : 3, y: self.compact ? 1 : 2)
    }

    /// Top-to-bottom fill of a key. On «Тонированное» the keys take a lavender cast.
    private func colors(dark: Bool) -> [Color] {
        let violet = Color(nsColor: .mvViolet)
        switch (self.tinted, dark) {
        case (true, true):
            return [violet.opacity(self.hovered ? 0.4 : 0.34), violet.opacity(self.hovered ? 0.3 : 0.25)]
        case (true, false):
            return [Color(red: 0.98, green: 0.975, blue: 1), Color(red: 0.94, green: 0.93, blue: self.hovered ? 0.99 : 1)]
        case (false, true):
            return [Color.white.opacity(self.hovered ? 0.20 : 0.16), Color.white.opacity(self.hovered ? 0.13 : 0.10)]
        case (false, false):
            return [Color.white, Color(white: self.hovered ? 0.95 : 0.97)]
        }
    }

    /// «Right ⌘ + Space» → ["Правый ⌘", String(localized: "Пробел")].
    static func keys(_ text: String) -> [String] {
        text.components(separatedBy: " + ").map { part in
            switch part {
            case "Space": return String(localized: "Пробел")
            case "Left Click": return String(localized: "Левый клик")
            case "Right Click": return String(localized: "Правый клик")
            case "Middle Click": return String(localized: "Колесо мыши")
            case "Return": return "↩"
            case "Tab": return "⇥"
            case "Delete": return "⌫"
            case "Escape": return "esc"
            case "Left": return "←"
            case "Right": return "→"
            case "Up": return "↑"
            case "Down": return "↓"
            default:
                if part.hasPrefix("Mouse ") {
                    return String(localized: "Кнопка мыши \(String(part.dropFirst(6)))")
                }
                if part.hasPrefix("Left ") {
                    return String(localized: "Левый \(String(part.dropFirst(5)))")
                }
                if part.hasPrefix("Right ") {
                    return String(localized: "Правый \(String(part.dropFirst(6)))")
                }
                return part
            }
        }
    }
}
