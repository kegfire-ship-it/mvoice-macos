import SwiftUI

/// Neutral action button, matching the shared dropdown surface.
/// Prominent primary actions retain their accent-filled styles.
struct MVOutlinedButtonStyle: ButtonStyle {
    var height: CGFloat? = nil
    var fillsWidth = false
    var foreground: Color? = nil
    var borderColor: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        Control(
            configuration: configuration,
            height: self.height,
            fillsWidth: self.fillsWidth,
            foreground: self.foreground,
            borderColor: self.borderColor
        )
    }

    private struct Control: View {
        let configuration: ButtonStyle.Configuration
        let height: CGFloat?
        let fillsWidth: Bool
        let foreground: Color?
        let borderColor: Color?
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.controlSize) private var controlSize
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var controlHeight: CGFloat {
            if let height { return height }
            switch self.controlSize {
            case .mini: return 26
            case .small: return 30
            case .large, .extraLarge: return 40
            default: return 34
            }
        }

        var body: some View {
            let pressed = self.isEnabled && self.configuration.isPressed
            let destructive = self.configuration.role == .destructive
            let tone = destructive ? Color(nsColor: .systemRed) : self.theme.palette.accent
            // Same glass capsule as the dropdown pills, so neutral buttons and
            // pickers in one row read as one family.
            self.configuration.label
                .font(self.theme.typography.bodySmall)
                .fontWeight(.medium)
                .foregroundStyle(self.foreground ?? (destructive ? tone : self.theme.palette.primaryText))
                .padding(.horizontal, 12)
                .frame(maxWidth: self.fillsWidth ? .infinity : nil)
                .frame(minHeight: self.controlHeight)
                .mvDropdownSurface()
                .overlay { Capsule().fill(tone.opacity(pressed ? 0.1 : 0)).allowsHitTesting(false) }
                .opacity(self.isEnabled ? 1 : 0.45)
                .animation(self.reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
        }
    }
}

extension View {
    func mvOutlinedButton() -> some View {
        self.buttonStyle(MVOutlinedButtonStyle())
    }
}
