import AppKit
import SwiftUI

/// Background of the main window content. «Обычное» keeps the solid system color;
/// the other styles blur the desktop behind the window and lay a tint over it.
/// Настройки → Основные → Оформление → Стекло.
struct WindowGlassBackground: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.theme) private var theme

    /// The blur view lives in the window under every style, «Обычное» included, where the opaque
    /// page colour hides it. A freshly added NSVisualEffectView shows the desktop unblurred for
    /// ~0.2 s before its blur starts, so adding it on the switch flashed the sharp desktop.
    /// Only the page colour fades between styles.
    @State private var windowTransparent = SettingsStore.shared.windowGlass != .solid
    @State private var opaqueWork: DispatchWorkItem?

    private static let fade = 0.25

    var body: some View {
        let glass = self.settings.windowGlass
        let t = self.settings.windowGlassTransparency
        let dark = self.colorScheme == .dark

        let pageOpacity: Double = switch glass {
        case .solid: 1
        case .clear: 0.85 - 0.6 * t
        case .tinted: 0.75 - 0.5 * t
        }
        let violetOpacity: Double = glass == .tinted ? (dark ? 0.16 : 0.10) + 0.14 * (1 - t) : 0

        ZStack {
            // Full blur at any setting: the desktop shows as soft colour, never as readable text.
            BehindWindowBlur()
            Color(nsColor: .mvPageBackground).opacity(pageOpacity)
            Color(nsColor: .mvViolet).opacity(violetOpacity)
        }
        .background(WindowOpacityBridge(transparent: self.windowTransparent || glass != .solid))
        .animation(.easeOut(duration: Self.fade), value: glass)
        .onChange(of: glass) { _, newValue in
            self.opaqueWork?.cancel()
            if newValue != .solid {
                self.windowTransparent = true
            } else {
                // The window turns opaque only once the page colour has faded fully in.
                let work = DispatchWorkItem {
                    if self.settings.windowGlass == .solid { self.windowTransparent = false }
                }
                self.opaqueWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.fade + 0.1, execute: work)
            }
        }
    }
}

extension NSColor {
    /// Page behind the cards: a step darker than the cards (Настройки, Главная, Словарь).
    static let mvPageBackground = NSColor(name: "mvPageBackground") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.105, alpha: 1) : NSColor(white: 0.93, alpha: 1)
    }

    /// Cards on that page: lighter, so each block reads as its own zone.
    static let mvCardBackground = NSColor(name: "mvCardBackground") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0.175, alpha: 1) : NSColor(white: 1, alpha: 1)
    }
}

extension NSColor {
    /// Fills of rows, buttons and dropdowns. In dark mode they are light veils over the page
    /// (never near-black), so on glass and on the dark page they read as raised and light.
    static let mvRaisedContent = mvRaised(darkAlpha: 0.05, light: .controlBackgroundColor)
    static let mvRaisedCard = mvRaised(darkAlpha: 0.07, light: .controlBackgroundColor)
    static let mvRaisedControl = mvRaised(darkAlpha: 0.11, light: .windowBackgroundColor)

    private static func mvRaised(darkAlpha: CGFloat, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: darkAlpha) : light
        }
    }
}

/// Card surface shared by screens that draw their own cards (Главная): lighter than the page,
/// thin light edge; over glass it turns into a white veil. Same look as `ThemedCard`.
struct MVCardSurface: ViewModifier {
    var cornerRadius: CGFloat = 12
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
        let dark = self.colorScheme == .dark
        let fill = self.settings.windowGlass == .solid
            ? Color(nsColor: .mvCardBackground)
            : Color.white.opacity(dark ? 0.08 : 0.6)
        return content
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(Color.white.opacity(dark ? 0.09 : 0.6), lineWidth: 0.5))
            .overlay(shape.strokeBorder(Color.black.opacity(dark ? 0 : 0.06), lineWidth: 0.5))
    }
}

/// The desktop only shows through a non-opaque window; restore it when glass is off.
private struct WindowOpacityBridge: NSViewRepresentable {
    let transparent: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        let transparent = self.transparent
        // Apply in the same pass as the blur appears, so no frame shows one without the other.
        if let window = nsView.window {
            Self.apply(transparent, to: window)
        } else {
            DispatchQueue.main.async {
                guard let window = nsView.window else { return }
                Self.apply(transparent, to: window)
            }
        }
    }

    private static func apply(_ transparent: Bool, to window: NSWindow) {
        guard window.isOpaque == transparent else { return }
        window.isOpaque = !transparent
        window.backgroundColor = transparent ? .clear : .windowBackgroundColor
    }
}

/// Live blur of whatever is behind the window (desktop, other apps).
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .fullScreenUI
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
