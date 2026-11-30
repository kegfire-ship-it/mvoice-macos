import SwiftUI

struct MVHoverIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverContent(configuration: configuration)
    }

    private struct HoverContent: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.theme) private var theme
        @State private var isHovered = false

        var body: some View {
            self.configuration.label
                .foregroundStyle(self.isHovered && self.isEnabled ? self.theme.palette.accent : self.theme.palette.secondaryText)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 7).fill(self.theme.palette.accent.opacity(self.isEnabled && (self.isHovered || self.configuration.isPressed) ? 0.14 : 0)))
                .contentShape(Rectangle())
                .opacity(self.isEnabled ? 1 : 0.4)
                .onHover { self.isHovered = $0 }
        }
    }
}
