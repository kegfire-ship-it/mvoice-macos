import SwiftUI

/// Shared product accents. Onboarding and feature surfaces use the same source of truth.
enum MVBrandColors {
    static let blue = Color(red: 0.10, green: 0.46, blue: 1.0)
}

/// Central theme definition for the mVoice app. All colors, spacings and materials
/// should be defined here to keep styling consistent and easy to evolve.
struct AppTheme {
    struct Palette {
        let windowBackground: Color
        let contentBackground: Color
        let sidebarBackground: Color
        let cardBackground: Color
        let elevatedCardBackground: Color
        let toolbarBackground: Color
        let cardBorder: Color
        let separator: Color
        let primaryText: Color
        let secondaryText: Color
        let tertiaryText: Color
        let accent: Color
        let warning: Color
        let success: Color
    }

    struct Typography {
        let displayTitle: Font
        let statement: Font
        let title: Font
        let titleIcon: Font
        let sectionTitle: Font
        let body: Font
        let bodyStrong: Font
        let bodySmall: Font
        let bodySmallStrong: Font
        let caption: Font
        let captionStrong: Font
        let captionSmall: Font
        let tiny: Font
        let tinyStrong: Font
        let badge: Font
        let metricTiny: Font
        let codeCaption: Font
        let sidebarItem: Font
        let sidebarSection: Font
        let chromeCaption: Font

        static let standard = Typography(
            displayTitle: .mvSystem(size: 42, weight: .semibold),
            statement: .mvSystem(size: 17, weight: .regular),
            title: .mvSystem(size: 22, weight: .bold),
            titleIcon: .mvSystem(size: 22, weight: .regular),
            sectionTitle: .mvSystem(size: 15, weight: .semibold),
            body: .mvSystem(size: 14, weight: .regular),
            bodyStrong: .mvSystem(size: 14, weight: .medium),
            bodySmall: .mvSystem(size: 13, weight: .regular),
            bodySmallStrong: .mvSystem(size: 13, weight: .medium),
            caption: .mvSystem(size: 12, weight: .regular),
            captionStrong: .mvSystem(size: 12, weight: .medium),
            captionSmall: .mvSystem(size: 11, weight: .regular),
            tiny: .mvSystem(size: 11, weight: .regular),
            tinyStrong: .mvSystem(size: 11, weight: .bold),
            badge: .mvSystem(size: 11, weight: .semibold),
            metricTiny: .mvSystem(size: 11, weight: .bold, design: .rounded),
            codeCaption: .mvSystem(size: 12, weight: .medium, design: .monospaced),
            sidebarItem: .mvSystem(size: 14, weight: .regular),
            sidebarSection: .mvSystem(size: 12, weight: .medium),
            chromeCaption: .mvSystem(size: 12, weight: .regular)
        )
    }

    struct Metrics {
        struct Spacing {
            let xs: CGFloat
            let sm: CGFloat
            let md: CGFloat
            let lg: CGFloat
            let xl: CGFloat
            let xxl: CGFloat

            static let standard = Spacing(
                xs: 4,
                sm: 8,
                md: 12,
                lg: 16,
                xl: 20,
                xxl: 28
            )
        }

        struct CornerRadius {
            let sm: CGFloat
            let md: CGFloat
            let lg: CGFloat
            let pill: CGFloat

            static let standard = CornerRadius(
                sm: 6,
                md: 10,
                lg: 16,
                pill: 999
            )
        }

        struct Shadow {
            let color: Color
            let radius: CGFloat
            let x: CGFloat
            let y: CGFloat
            let opacity: Double

            static func subtle(color: Color, opacity: Double = 0.45) -> Shadow {
                // mVoice: a thin contact shadow. Wide soft halos looked heavy, blended with
                // the card fill and got clipped at scroll-view edges.
                Shadow(color: color, radius: 2, x: 0, y: 1, opacity: opacity)
            }
        }

        struct FormRow {
            let horizontalPadding: CGFloat
            let verticalPadding: CGFloat
            let cornerRadius: CGFloat
            let materialOpacity: Double
            let borderOpacity: Double

            static let standard = FormRow(
                horizontalPadding: 12,
                verticalPadding: 10,
                cornerRadius: 8,
                materialOpacity: 0.5,
                borderOpacity: 0.8
            )
        }

        struct PickerControl {
            let horizontalPadding: CGFloat
            let verticalPadding: CGFloat
            let cornerRadius: CGFloat
            let borderOpacity: Double
            let searchBorderOpacity: Double
            let disclosureSize: CGFloat
            let disclosureBorderOpacity: Double
            let selectedRowOpacity: Double

            static let standard = PickerControl(
                horizontalPadding: 8,
                verticalPadding: 5,
                cornerRadius: 6,
                borderOpacity: 0.35,
                searchBorderOpacity: 0.3,
                disclosureSize: 20,
                disclosureBorderOpacity: 0.4,
                selectedRowOpacity: 0.15
            )
        }

        struct CardSurface {
            struct Variant {
                let borderOpacity: Double
                let hoverBorderOpacity: Double
                let borderWidth: CGFloat
                let hoverShadowBoost: Double
            }

            let defaultPadding: CGFloat
            let standard: Variant
            let prominent: Variant
            let subtle: Variant

            static let defaults = CardSurface(
                defaultPadding: 14,
                standard: Variant(
                    borderOpacity: 0.28,
                    hoverBorderOpacity: 0.5,
                    borderWidth: 1,
                    hoverShadowBoost: 0.12
                ),
                prominent: Variant(
                    borderOpacity: 0.25,
                    hoverBorderOpacity: 0.55,
                    borderWidth: 1.2,
                    hoverShadowBoost: 0.15
                ),
                subtle: Variant(
                    borderOpacity: 0.18,
                    hoverBorderOpacity: 0.32,
                    borderWidth: 0.8,
                    hoverShadowBoost: 0.08
                )
            )
        }

        struct OnboardingSurface {
            struct Landing {
                let contentWidth: CGFloat
                let heroPadding: CGFloat
                let heroIconSize: CGFloat
                let heroIconFrame: CGFloat
                let tileSpacing: CGFloat
                let sectionSpacing: CGFloat
                let heroCornerRadius: CGFloat
            }

            let normalFillOpacity: Double
            let selectedFillOpacity: Double
            let normalBorderOpacity: Double
            let selectedBorderOpacity: Double
            let editorBorderOpacity: Double
            let editorPadding: CGFloat
            let optionPadding: CGFloat
            let compactOptionPadding: CGFloat
            let optionCornerRadius: CGFloat
            let compactOptionCornerRadius: CGFloat
            let editorCornerRadius: CGFloat
            let landing: Landing

            static let standard = OnboardingSurface(
                normalFillOpacity: 0.55,
                selectedFillOpacity: 0.82,
                normalBorderOpacity: 0.32,
                selectedBorderOpacity: 0.45,
                editorBorderOpacity: 0.6,
                editorPadding: 10,
                optionPadding: 12,
                compactOptionPadding: 10,
                optionCornerRadius: 12,
                compactOptionCornerRadius: 10,
                editorCornerRadius: 8,
                landing: Landing(
                    contentWidth: 820,
                    heroPadding: 28,
                    heroIconSize: 48,
                    heroIconFrame: 68,
                    tileSpacing: 12,
                    sectionSpacing: 16,
                    heroCornerRadius: 18
                )
            )
        }

        /// The one place for the main window and sidebar sizes. Rules:
        /// - the sidebar is always `sidebarWidth` wide (not draggable), so the page never gets
        ///   narrower than `mainContentMinWidth` and nothing spills out of the window;
        /// - the page never asks the window for width (`ContentView` gives it `minWidth: 0`),
        ///   so showing the sidebar squeezes the page instead of growing the window;
        /// - the window's minimum is `mainMinWidth` whether the sidebar is shown or hidden, so
        ///   showing or hiding the sidebar never changes the window size, only the page width;
        /// - the app opens with the sidebar shown.
        struct Window {
            let sidebarWidth: CGFloat
            let sidebarMaxWidth: CGFloat
            /// Narrowest the page itself may get (Главная stacks its cards below ~800 pt).
            let mainContentMinWidth: CGFloat
            let mainMinHeight: CGFloat
            let onboardingMinWidth: CGFloat
            let onboardingMinHeight: CGFloat

            /// With the sidebar shown: page minimum + sidebar.
            var mainMinWidth: CGFloat { self.mainContentMinWidth + self.sidebarWidth }

            static let standard = Window(
                sidebarWidth: 264,
                sidebarMaxWidth: 264,
                mainContentMinWidth: 680,
                mainMinHeight: 520,
                onboardingMinWidth: 944,
                onboardingMinHeight: 640
            )
        }

        let spacing: Spacing
        let corners: CornerRadius
        let formRow: FormRow
        let pickerControl: PickerControl
        let cardSurface: CardSurface
        let onboardingSurface: OnboardingSurface
        let window: Window
        let cardShadow: Shadow
        let elevatedCardShadow: Shadow
    }

    struct Materials {
        let window: Material
        let sidebar: Material
        let card: Material
        let elevatedCard: Material
        let formRow: Material
        let toolbar: Material
    }

    let palette: Palette
    let typography: Typography
    let metrics: Metrics
    let materials: Materials

    static func adaptive(accent: Color, colorScheme: ColorScheme) -> AppTheme {
        switch colorScheme {
        case .light:
            return .light(accent: accent)
        case .dark:
            return .dark(accent: accent)
        @unknown default:
            return .dark(accent: accent)
        }
    }

    /// Light theme using system colors so macOS accessibility contrast settings stay in control.
    static func light(accent: Color) -> AppTheme {
        AppTheme(
            palette: Palette(
                windowBackground: Color(nsColor: .windowBackgroundColor),
                contentBackground: Color(nsColor: .mvRaisedContent),
                sidebarBackground: Color(nsColor: .windowBackgroundColor),
                cardBackground: Color(nsColor: .mvRaisedCard),
                elevatedCardBackground: Color(nsColor: .mvRaisedControl),
                toolbarBackground: Color(nsColor: .windowBackgroundColor),

                cardBorder: Color.black.opacity(0.12),
                separator: Color(nsColor: .separatorColor),
                primaryText: Color(nsColor: .labelColor),
                secondaryText: Color(nsColor: .secondaryLabelColor),
                tertiaryText: Color(nsColor: .tertiaryLabelColor),
                accent: accent,
                warning: Color(nsColor: .systemOrange),
                success: Color(nsColor: .systemGreen)
            ),
            typography: .standard,
            metrics: Metrics(
                spacing: .standard,
                corners: .standard,
                formRow: .standard,
                pickerControl: .standard,
                cardSurface: .defaults,
                onboardingSurface: .standard,
                window: .standard,
                cardShadow: .subtle(color: .black, opacity: 0.06),
                elevatedCardShadow: .subtle(color: .black, opacity: 0.08)
            ),
            materials: Materials(
                window: .thinMaterial,
                sidebar: .ultraThinMaterial,
                card: .thinMaterial,
                elevatedCard: .regularMaterial,
                formRow: .ultraThinMaterial,
                toolbar: .ultraThinMaterial
            )
        )
    }

    /// Default dark-forward theme tuned for macOS Sonoma / Sequoia aesthetics.
    /// Dark theme: the same system colours as light (they adapt), no custom near-black.
    static func dark(accent: Color) -> AppTheme {
        AppTheme(
            palette: Palette(
                windowBackground: Color(nsColor: .windowBackgroundColor),
                contentBackground: Color(nsColor: .mvRaisedContent),
                sidebarBackground: Color(nsColor: .windowBackgroundColor),
                cardBackground: Color(nsColor: .mvRaisedCard),
                elevatedCardBackground: Color(nsColor: .mvRaisedControl),
                toolbarBackground: Color(nsColor: .windowBackgroundColor),

                cardBorder: Color.white.opacity(0.10),
                separator: Color(nsColor: .separatorColor),
                primaryText: Color(nsColor: .labelColor),
                secondaryText: Color(nsColor: .secondaryLabelColor),
                tertiaryText: Color(nsColor: .tertiaryLabelColor),
                accent: accent,
                warning: Color(nsColor: .systemOrange),
                success: Color(nsColor: .systemGreen)
            ),
            typography: .standard,
            metrics: Metrics(
                spacing: .standard,
                corners: .standard,
                formRow: .standard,
                pickerControl: .standard,
                cardSurface: .defaults,
                onboardingSurface: .standard,
                window: .standard,
                cardShadow: .subtle(color: .black, opacity: 0.25),
                elevatedCardShadow: .subtle(color: .black, opacity: 0.3)
            ),
            materials: Materials(
                window: .thinMaterial,
                sidebar: .ultraThinMaterial,
                card: .thinMaterial,
                elevatedCard: .regularMaterial,
                formRow: .ultraThinMaterial,
                toolbar: .ultraThinMaterial
            )
        )
    }

    static let light = AppTheme.light(accent: .mvGreen)
    static let dark = AppTheme.dark(accent: .mvGreen)
}

// MARK: - Helpers
