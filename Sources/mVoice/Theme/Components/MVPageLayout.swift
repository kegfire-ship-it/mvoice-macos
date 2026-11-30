import SwiftUI

/// Shared page geometry. Pane interiors and readable document columns retain their own layouts.
enum MVPageLayout {
    static let inset: CGFloat = 20
    static let sectionSpacing: CGFloat = 20

    enum Width {
        case overview, standard, reading, form, expanding

        var maximum: CGFloat {
            switch self {
            case .expanding: .infinity
            case .overview: 1440
            case .standard: 1080
            case .reading: 880
            case .form: 720
            }
        }
    }
}

private struct MVPageToolbarVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

private struct MVToolbarTrailingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 80
}

extension EnvironmentValues {
    var mvToolbarTrailingInset: CGFloat {
        get { self[MVToolbarTrailingInsetKey.self] }
        set { self[MVToolbarTrailingInsetKey.self] = newValue }
    }

    /// Hidden app content remains mounted behind Settings, but must not contribute actions.
    var mvPageToolbarVisible: Bool {
        get { self[MVPageToolbarVisibleKey.self] }
        set { self[MVPageToolbarVisibleKey.self] = newValue }
    }
}

private struct MVPageActions<Actions: View>: ViewModifier {
    @Environment(\.mvPageToolbarVisible) private var isVisible
    @Environment(\.mvToolbarTrailingInset) private var trailingInset
    let enabled: Bool
    let actions: Actions

    func body(content: Content) -> some View {
        content.toolbar {
            if self.isVisible, self.enabled {
                // Keep page actions separate from the shared trailing controls.
                if #available(macOS 26, *) {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    self.actions
                        .buttonStyle(.automatic)
                        .labelStyle(MVToolbarLabelStyle())
                }
                MVToolbarEdgeSpace(width: self.trailingInset)
            }
        }
    }
}

/// Match symbol geometry without replacing native macOS toolbar chrome or interaction.
private struct MVToolbarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.icon.mvToolbarIcon()
    }
}

extension View {
    func mvToolbarIcon() -> some View {
        self.font(.system(size: 17, weight: .medium))
            .imageScale(.medium)
            .frame(width: 22, height: 22)
    }

    func mvPageContent(width: MVPageLayout.Width = .standard, alignment: Alignment = .leading) -> some View {
        self.padding(MVPageLayout.inset)
            .frame(maxWidth: width.maximum, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: alignment)
    }

    func mvPageActions<Actions: View>(enabled: Bool = true, @ViewBuilder actions: () -> Actions) -> some View {
        self.modifier(MVPageActions(enabled: enabled, actions: actions()))
    }
}

/// A separate invisible item leaves the native glass and button hit areas intact.
struct MVToolbarEdgeSpace: ToolbarContent {
    let width: CGFloat

    var body: some ToolbarContent {
        if #available(macOS 26, *) {
            ToolbarItem(placement: .primaryAction) { self.space }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { self.space }
        }
    }

    private var space: some View {
        Color.clear
            .frame(width: max(0, self.width - 8), height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
