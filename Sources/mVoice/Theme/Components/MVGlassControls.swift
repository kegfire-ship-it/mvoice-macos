import SwiftUI

/// Opt-in native controls. Existing app-wide button styles are deliberately unchanged.
struct MVGlassControlGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(macOS 26, *), !self.reduceTransparency {
            GlassEffectContainer(spacing: 8) { self.content() }
        } else {
            self.content()
        }
    }
}

private struct MVGlassActionModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let prominent: Bool
    let circular: Bool
    let tone: Color?
    let spacious: Bool
    let quiet: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if self.quiet, !self.prominent {
            content.buttonStyle(MVQuietActionStyle(circular: self.circular, tone: self.tone, spacious: self.spacious))
        } else if #available(macOS 26, *), !self.reduceTransparency {
            if self.prominent {
                content.buttonStyle(.glassProminent).tint(self.tone ?? MVBrandColors.blue)
                    .controlSize(self.spacious ? .extraLarge : .large).buttonBorderShape(self.circular ? .circle : .capsule)
            } else {
                content.buttonStyle(.glass).controlSize(self.spacious ? .extraLarge : .large).buttonBorderShape(self.circular ? .circle : .capsule)
            }
        } else {
            if self.prominent {
                content.buttonStyle(AccentButtonStyle(tone: self.tone ?? MVBrandColors.blue))
            } else {
                content.buttonStyle(MVOutlinedButtonStyle(height: MVButtonSize.large.controlHeight))
            }
        }
    }
}

/// Native button behavior with an unboxed label and a stable, usable hit target.
private struct MVQuietActionStyle: ButtonStyle {
    let circular: Bool
    let tone: Color?
    let spacious: Bool
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = self.isHovered && self.isEnabled
        let height = self.spacious ? MVButtonSize.large.controlHeight : MVButtonSize.small.controlHeight
        configuration.label
            .font(self.theme.typography.bodySmall)
            .foregroundStyle(self.tone ?? (highlighted ? self.theme.palette.primaryText : self.theme.palette.secondaryText))
            .padding(.horizontal, self.circular ? 0 : 8)
            .frame(minWidth: height, minHeight: height)
            .contentShape(Rectangle())
            .opacity(self.isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .onHover { self.isHovered = $0 && self.isEnabled }
            .onChange(of: self.isEnabled) { _, enabled in
                if !enabled { self.isHovered = false }
            }
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.12), value: highlighted)
    }
}

/// Glass stays outside the menu label; macOS flattens anything drawn inside it.
private struct MVGlassMenuActionModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.theme) private var theme

    @ViewBuilder func body(content: Content) -> some View {
        let menu = content
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(MVGlassMenuActionStyle())
            .fixedSize(horizontal: true, vertical: false)
        // Stationary glass: native menu tracking swallows the release that interactive glass waits for.
        if #available(macOS 26, *), !self.reduceTransparency {
            menu.glassEffect(.regular, in: .capsule)
        } else {
            menu
                .background(self.theme.palette.cardBackground, in: Capsule())
                .overlay { Capsule().strokeBorder(self.theme.palette.cardBorder, lineWidth: 1).allowsHitTesting(false) }
        }
    }
}

/// Padding lives in the label so the whole pill opens the menu.
private struct MVGlassMenuActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 14)
            .frame(height: 32)
            .contentShape(Capsule())
    }
}

extension View {
    func mvGlassMenuAction() -> some View {
        self.modifier(MVGlassMenuActionModifier())
    }

    func mvGlassAction(prominent: Bool = false, circular: Bool = false, tone: Color? = nil, spacious: Bool = false, quiet: Bool = false) -> some View {
        self.modifier(MVGlassActionModifier(prominent: prominent, circular: circular, tone: tone, spacious: spacious, quiet: quiet))
            .fixedSize(horizontal: true, vertical: false)
    }
}
