import SwiftUI

/// Glass of the cards next to the caret: the expanded recording card and the «не вставилось»
/// card it opens into. The system material plus a solid layer whose density follows the
/// overlay «Transparency» knob, so both cards are as see-through as the bottom overlay.
private struct DictationCardGlassModifier: ViewModifier {
    let cornerRadius: CGFloat

    @AppStorage("OverlayGlassOpacity") private var glassOpacity = SettingsStore.defaultOverlayGlassOpacity
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    /// 0 at the airiest setting (bare material), up to 0.92 at the smokiest.
    private var fillOpacity: Double {
        let range = SettingsStore.overlayGlassOpacityRange
        let value = self.glassOpacity.isFinite ? min(max(self.glassOpacity, range.lowerBound), range.upperBound) : SettingsStore.defaultOverlayGlassOpacity
        return (value - range.lowerBound) / (range.upperBound - range.lowerBound) * 0.92
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
        content.background {
            ZStack {
                shape.fill(.regularMaterial)
                if !self.reduceTransparency {
                    shape.fill(Color(nsColor: .windowBackgroundColor).opacity(self.fillOpacity))
                }
            }
        }
    }
}

extension View {
    func dictationCardGlass(cornerRadius: CGFloat = 16) -> some View {
        self.modifier(DictationCardGlassModifier(cornerRadius: cornerRadius))
    }
}
