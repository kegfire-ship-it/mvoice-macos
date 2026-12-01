import Foundation

extension SettingsStore {
    /// Settings sent with usage statistics: on/off flags and choices from fixed lists only.
    /// No shortcuts' keys, no microphone names, no dictionary words: just how many words.
    func usageStatsSnapshot() -> [String: String] {
        func flag(_ value: Bool) -> String { value ? "1" : "0" }
        let words = self.customDictionaryEntries.count
        let dictionaryBucket = switch words {
        case 0: "0"
        case 1..<10: "1-9"
        case 10..<50: "10-49"
        case 50..<200: "50-199"
        default: "200-plus"
        }
        return [
            "hotkey_mode": self.hotkeyMode.rawValue,
            "insertion_mode": self.textInsertionMode.rawValue,
            "speech_model": self.selectedSpeechModel.analyticsDescriptor.model,
            "save_history": flag(self.saveTranscriptionHistory),
            "save_audio": flag(self.saveAudioWithTranscriptionHistory),
            "remove_fillers": flag(self.removeFillerWordsEnabled),
            "spoken_punctuation": flag(self.autoConvertPunctuationEnabled),
            "literal_formatting": flag(self.literalDictationFormattingEnabled),
            "lowercase_mode": flag(self.gaavModeEnabled),
            "continuous_dictation": flag(self.continuousDictationModeEnabled),
            "smart_capitalization": flag(self.contextAwareCapitalizationEnabled),
            "duck_output": flag(self.duckOutputDuringRecording),
            "pause_media": flag(self.pauseMediaDuringTranscription),
            "sounds": flag(self.enableTranscriptionSounds),
            "launch_at_login": flag(self.launchAtStartup),
            "show_in_dock": flag(self.showInDock),
            "theme": self.themePreference.rawValue,
            "mic_selection": self.microphoneSelectionMode.rawValue,
            "dictionary_words": dictionaryBucket,
            "auto_dictionary": flag(self.automaticDictionaryLearningEnabled),
            "pronunciation_matching": flag(self.pronunciationMatchingEnabled),
            "vocabulary_boost": flag(self.vocabularyBoostingEnabled),
            "spoken_send": flag(self.spokenSendEnabled),
            "paste_last_shortcut": flag(self.pasteLastTranscriptionShortcutEnabled),
            "cancel_shortcut": flag(self.cancelRecordingHotkeyShortcut != nil),
            "copy_to_clipboard": flag(self.copyTranscriptionToClipboard),
            "return_to_field": flag(self.returnDictationToStartingField),
            "skip_silent": flag(self.skipSilentRecordingsEnabled),
            "app_language": AppLanguagePreference.current.rawValue,
            "dictation_language": self.onboardingSelectedLanguageID,
            "show_paste_alerts": flag(self.showPasteCheckAlerts),
            "undelivered_card": flag(self.showUndeliveredTextCard),
            "shortcut_count": String(min(self.primaryDictationShortcuts.count, 9)),
            "accent": self.accentColorOption.rawValue,
        ].compactMapValues(AnalyticsService.token)
    }
}
