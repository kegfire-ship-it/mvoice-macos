import SwiftUI

struct VoiceEngineSettingsView: View {
    @ObservedObject var viewModel: VoiceEngineSettingsViewModel
    @ObservedObject var settings: SettingsStore
    @Environment(\.colorScheme) var colorScheme
    @State var isShowingWhisperLanguagePicker = false
    @State var whisperLanguageSearchText = ""
    @State var isShowingAppleSpeechLocalePicker = false
    @State var appleSpeechLocaleSearchText = ""
    @State var appleSpeechLocaleOptions: [AppleSpeechLocaleOption] = []
    /// Строка, в которой сейчас спрашиваем «Скачать?» (подтверждение на месте, без окна).
    @State var mvConfirmDownloadID: String?
    /// Развёрнут ли список «Добавить модель».
    @State var mvShowsAddModels = false
    /// Прокрутка списка «Добавить модель»: y = сдвиг, width = высота содержимого, height = высота окна списка.
    @State var mvAddScroll = CGRect.zero
    /// Строка под курсором в панели выбора модели.
    @State var mvHoveredModelID: String?
    /// Порядок строк панели, запомненный при открытии: скачанная модель не переезжает, пока список открыт.
    @State var mvPickerOrder: [SettingsStore.SpeechModel] = []
    /// Сколько раз в строке нажали «Скачать»: кнопки скачивания после загрузки рисуются заново, а не старой копией.
    @State var mvDownloadEpochs: [String: Int] = [:]
    /// Модель, скачанная из списка: после загрузки она становится выбранной.
    @ObservedObject var mvActivation = MVDownloadActivation.shared
    let theme: AppTheme
    /// Панель выбора модели (Главная, Основные): только список всех моделей, без страницы вокруг.
    var pickerMode = false

    var voiceEngineTitleText: Color {
        Color(nsColor: .labelColor)
    }

    var voiceEngineSecondaryText: Color {
        self.colorScheme == .light ? Color(nsColor: .labelColor).opacity(0.90) : self.theme.palette.primaryText.opacity(0.82)
    }

    var voiceEngineTertiaryText: Color {
        self.colorScheme == .light ? Color(nsColor: .labelColor).opacity(0.85) : self.theme.palette.secondaryText
    }

    var body: some View {
        Group {
            if self.pickerMode {
                self.mvPickerList
            } else {
                self.speechRecognitionCard
            }
        }
            .onAppear { self.viewModel.onAppear() }
            .onChange(of: self.settings.selectedSpeechModel) { _, newValue in
                self.viewModel.handleSelectedSpeechModelChange(newValue)
            }
    }
}
