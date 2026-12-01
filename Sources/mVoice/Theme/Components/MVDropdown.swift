import SwiftUI

enum MVDropdownAppearance {
    case standard
    case inline
}

/// Shared dropdown surface. Native menus, pickers, and searchable popovers use
/// this appearance while retaining their own selection and presentation logic.
struct MVDropdownSurface: ViewModifier {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    var cornerRadius: CGFloat = 10
    var appearance: MVDropdownAppearance = .standard

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.mvTintedGlass) private var tinted

    func body(content: Content) -> some View {
        let highlighted = self.isHovered && self.isEnabled
        let dark = self.colorScheme == .dark
        // mVoice: a light glass capsule with a hairline edge (as in the Liquid Glass mock).
        let shape = self.cornerRadius == 10
            ? AnyShape(Capsule())
            : AnyShape(RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous))
        content
            .background {
                if self.appearance == .inline {
                    RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
                        .fill(self.theme.palette.primaryText.opacity(highlighted ? 0.055 : 0))
                } else {
                    shape
                        .fill(self.tinted
                            ? (dark ? Color(nsColor: .mvViolet).opacity(highlighted ? 0.32 : 0.24)
                                    : Color(red: 0.975, green: 0.97, blue: 1).opacity(highlighted ? 0.95 : 0.8))
                            : Color.white.opacity(dark ? (highlighted ? 0.16 : 0.11) : (highlighted ? 0.95 : 0.8)))
                        .overlay {
                            // Soft top light, like the edge of a glass pebble.
                            shape.fill(LinearGradient(colors: [Color.white.opacity(dark ? 0.06 : 0.4), .clear],
                                                      startPoint: .top, endPoint: .center))
                        }
                        .shadow(color: .black.opacity(dark ? 0.18 : 0.07), radius: 2, y: 1)
                }
            }
            .overlay {
                if self.appearance == .standard {
                    shape
                        .stroke(self.tinted
                            ? MVControlColor.hairline(dark: dark, tinted: true)
                            : (dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09)), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .onHover { self.isHovered = $0 }
            .animation(self.reduceMotion ? nil : .easeOut(duration: 0.14), value: highlighted)
    }
}

struct MVDropdownChevron: View {
    @Environment(\.theme) private var theme
    var isExpanded = false
    var tone: Color?

    var body: some View {
        // One down chevron: the stacked up/down pair reads as a stock macOS control.
        Image(systemName: "chevron.down")
            .font(.mvSystem(size: 9, weight: .bold))
            .foregroundStyle(self.tone ?? self.theme.palette.secondaryText)
            .accessibilityHidden(true)
    }
}

private struct MVDropdownControlStyle: ViewModifier {
    var fillsWidth = false
    var appearance: MVDropdownAppearance = .standard
    var tone: Color?

    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .buttonStyle(MVDropdownButtonStyle(fillsWidth: self.fillsWidth, appearance: self.appearance, tone: self.tone))
            .menuIndicator(.hidden)
            .labelsHidden()
    }
}

/// Keep the surface inside the native control's label, so its padding and
/// expanded width participate in hit testing, not just the selected text.
private struct MVDropdownButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    let fillsWidth: Bool
    let appearance: MVDropdownAppearance
    let tone: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(self.appearance == .inline ? self.theme.typography.statement : self.theme.typography.bodySmall)
            .foregroundStyle(self.tone ?? self.theme.palette.primaryText)
            .frame(maxWidth: self.fillsWidth ? .infinity : nil, alignment: .leading)
            .padding(.leading, self.appearance == .inline ? 8 : 12)
            .padding(.trailing, self.appearance == .inline ? 24 : 30)
            .padding(.vertical, self.appearance == .inline ? 8 : 9)
            .mvDropdownSurface(appearance: self.appearance)
            .overlay(alignment: .trailing) {
                MVDropdownChevron().padding(.trailing, self.appearance == .inline ? 8 : 12).allowsHitTesting(false)
            }
    }
}

extension View {
    /// Apply outside a native menu/picker, rather than inside its label:
    /// macOS may flatten label styling when building the native control.
    /// Use MVDropdownPicker for selections. Native menu Pickers and
    /// borderless menus ignore custom ButtonStyle hit geometry.
    func mvDropdownStyle(fillsWidth: Bool = false, appearance: MVDropdownAppearance = .standard, tone: Color? = nil) -> some View {
        modifier(MVDropdownControlStyle(fillsWidth: fillsWidth, appearance: appearance, tone: tone))
    }

    /// For custom searchable controls that provide their own label and chevron.
    func mvDropdownSurface(cornerRadius: CGFloat = 10, appearance: MVDropdownAppearance = .standard) -> some View {
        modifier(MVDropdownSurface(cornerRadius: cornerRadius, appearance: appearance))
    }
}

struct MVDropdown<Content: View>: View {
    let title: String
    var width: CGFloat = 192
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: self.content) { Text(self.title) }
            .mvDropdownStyle()
            .frame(width: self.width)
    }
}

/// Native menu pickers ignore custom button hit geometry. Keep the native
/// selection/checkmark behavior inside a Menu whose entire label is clickable.
struct MVDropdownPicker<Selection: Hashable, Options: View>: View {
    let title: String
    let selectedTitle: String
    @Binding var selection: Selection
    @ViewBuilder let options: () -> Options

    init(_ title: String, selectedTitle: String, selection: Binding<Selection>, @ViewBuilder content: @escaping () -> Options) {
        self.title = title
        self.selectedTitle = selectedTitle
        self._selection = selection
        self.options = content
    }

    var body: some View {
        Menu {
            Picker(self.title, selection: self.$selection, content: self.options)
                .pickerStyle(.inline)
        } label: {
            Text(self.selectedTitle)
                .lineLimit(1)
        }
        .accessibilityLabel(self.title.isEmpty ? self.selectedTitle : self.title)
        .accessibilityValue(self.selectedTitle)
    }
}
