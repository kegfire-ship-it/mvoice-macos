import SwiftUI

struct VoiceEngineSettingsScreen: View {
    let appServices: AppServices
    let theme: AppTheme

    @StateObject private var viewModel: VoiceEngineSettingsViewModel

    init(appServices: AppServices, theme: AppTheme) {
        self.appServices = appServices
        self.theme = theme
        _viewModel = StateObject(wrappedValue: VoiceEngineSettingsViewModel(
            settings: SettingsStore.shared,
            appServices: appServices
        ))
    }

    var body: some View {
        VoiceEngineSettingsView(
            viewModel: self.viewModel,
            settings: self.viewModel.settings,
            theme: self.theme
        )
        .mvPageContent(width: .expanding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// Панель «Выбрать модель» на Главной и в Основных: раскрывается на месте, как «Добавить модель».
/// Внутри те же строки, что на странице «Модель»: выбор, скачивание, отмена, обновление, удаление.
struct MVModelPickerPanel: View {
    let theme: AppTheme

    @StateObject private var viewModel: VoiceEngineSettingsViewModel

    init(appServices: AppServices, theme: AppTheme) {
        self.theme = theme
        _viewModel = StateObject(wrappedValue: VoiceEngineSettingsViewModel(
            settings: SettingsStore.shared,
            appServices: appServices
        ))
    }

    var body: some View {
        VoiceEngineSettingsView(
            viewModel: self.viewModel,
            settings: self.viewModel.settings,
            theme: self.theme,
            pickerMode: true
        )
        // Своя высота всегда целиком: раскрытие только обрезает список, строки не сжимаются.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Кнопка, что раскрывает панель выбора модели. Та же стеклянная капсула, что у кнопок списка моделей.
struct MVModelPickerToggle: View {
    @Binding var isOpen: Bool
    let title: String

    var body: some View {
        Button {
            withAnimation(VoiceEngineSettingsView.mvSpring) { self.isOpen.toggle() }
        } label: {
            // Ширина по более длинной подписи (невидимые копии), сами подписи сменяются
            // стандартным push-переходом сверху, как «Скачать» в списке: не накладываются.
            ZStack {
                Text(self.title).hidden()
                Text("Скрыть").hidden()
                if self.isOpen {
                    Text("Скрыть").transition(.push(from: .top))
                } else {
                    Text(self.title).transition(.push(from: .top))
                }
            }
            .clipped()
        }
        .buttonStyle(MVModelButtonStyle(prominent: false))
        .focusEffectDisabled()
        .accessibilityLabel(self.isOpen ? String(localized: "Скрыть список моделей") : self.title)
    }
}

extension SettingsStore.SpeechModel {
    /// Подпись выбранной модели: «Parakeet v3 · 461 МБ».
    var mvCaption: String {
        guard let size = Self.mvSizeText(self.downloadSize) else { return self.mvName }
        return "\(self.mvName) · \(size)"
    }
}
