import AppKit
import SwiftUI

/// Главная, top-right of the window: «Светлая / Тёмная / Как в системе» as three round icons.
/// Same setting as Настройки → Основные → Тема. The violet dot glides to the chosen icon.
struct ThemeQuickSwitch: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Namespace private var dot
    @State private var hovered: SettingsStore.ThemePreference?

    private static let order: [SettingsStore.ThemePreference] = [.light, .dark, .system]
    private static let size: CGFloat = 26

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.order) { pref in
                let selected = self.settings.themePreference == pref
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                        self.settings.themePreference = pref
                    }
                } label: {
                    ZStack {
                        if selected {
                            Circle()
                                .fill(Color(nsColor: .mvViolet).opacity(0.16))
                                .matchedGeometryEffect(id: "dot", in: self.dot)
                        } else if self.hovered == pref {
                            Circle().fill(Color.primary.opacity(0.06))
                        }
                        Image(systemName: Self.icon(pref))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(selected ? Color(nsColor: .mvViolet) : Color.secondary)
                    }
                    .frame(width: Self.size, height: Self.size)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .onHover { inside in
                    withAnimation(.easeOut(duration: 0.12)) {
                        if inside { self.hovered = pref } else if self.hovered == pref { self.hovered = nil }
                    }
                }
                .help(pref.displayName)
                .accessibilityLabel(pref.displayName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        // Same surface as the cards: lighter than the page, so it stands out on glass too.
        .modifier(MVCardSurface(cornerRadius: (Self.size + 6) / 2))
    }

    private static func icon(_ pref: SettingsStore.ThemePreference) -> String {
        switch pref {
        case .light: "sun.max"
        case .dark: "moon"
        case .system: "circle.lefthalf.filled"
        }
    }
}
