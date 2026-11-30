import AppKit
@testable import mVoice
import SwiftUI
import XCTest

@MainActor
final class SettingsBackupRoundTripTests: XCTestCase {
    func testModernBackupExportsAndRestoresMeetingConfiguration() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            let meeting = self.meetingDefaults()
            UserDefaults.standard.set(try JSONEncoder().encode(meeting), forKey: "MeetingRecordingDefaults")
            let payload = settings.makeBackupPayload()
            let encoded = try JSONEncoder().encode(payload)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            XCTAssertNotNil(json["meetingRecordingDefaults"])

            UserDefaults.standard.removeObject(forKey: "MeetingRecordingDefaults")
            try settings.restore(
                from: JSONDecoder().decode(SettingsBackupPayload.self, from: encoded)
            )
            XCTAssertEqual(settings.makeBackupPayload().meetingRecordingDefaults, meeting)
            XCTAssertEqual(settings.primaryDictationShortcuts, payload.primaryDictationShortcuts)
        }
    }

    func testLegacyAbsentFieldsPreserveCurrentPreferences() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            let payload = try self.payload(removing: [
                "meetingRecordingDefaults",
            ])
            let meeting = self.meetingDefaults()
            UserDefaults.standard.set(try JSONEncoder().encode(meeting), forKey: "MeetingRecordingDefaults")
            settings.restore(from: payload)
            XCTAssertEqual(settings.makeBackupPayload().meetingRecordingDefaults, meeting)
        }
    }

    func testCustomAccentColorRoundTripsAndPresetClearsIt() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            XCTAssertEqual(Color(hex: "#3AC8C6")?.hexString, "#3AC8C6")

            settings.accentColorOption = .purple
            settings.customAccentColorHex = "#FF2D55"
            let encoded = try JSONEncoder().encode(settings.makeBackupPayload())

            settings.accentColorOption = .green
            XCTAssertNil(settings.customAccentColorHex)
            try settings.restore(
                from: JSONDecoder().decode(SettingsBackupPayload.self, from: encoded)
            )
            XCTAssertEqual(settings.accentColorOption, .purple)
            XCTAssertEqual(settings.customAccentColorHex, "#FF2D55")

            settings.restore(
                from: try self.payload(removing: ["customAccentColorHex"])
            )
            XCTAssertNil(settings.customAccentColorHex)
        }
    }

    /// Backups from builds with AI post-processing carry provider and prompt fields; they are ignored.
    func testOldBackupWithAIFieldsStillRestores() throws {
        try self.withSavedDefaults {
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(SettingsStore.shared.makeBackupPayload())) as? [String: Any])
            json["selectedProviderID"] = "openai"
            json["savedProviders"] = [["id": "custom", "name": "Custom", "baseURL": "http://localhost", "models": ["m"]]]
            json["rewriteModeShortcutEnabled"] = true
            json["dictationPromptConfigurations"] = ["__default__": ["providerID": "openai"]]
            let payload = try JSONDecoder().decode(SettingsBackupPayload.self, from: JSONSerialization.data(withJSONObject: json))
            SettingsStore.shared.restore(from: payload)
            XCTAssertEqual(SettingsStore.shared.primaryDictationShortcuts, payload.primaryDictationShortcuts)
        }
    }

    func testDictionaryPromptDelayDefaultsAndRejectsUnknownStoredValues() throws {
        try self.withSavedDefaults {
            let defaults = UserDefaults.standard
            let settings = SettingsStore.shared
            defaults.removeObject(forKey: "AutomaticDictionaryPromptDelay")
            XCTAssertEqual(settings.automaticDictionaryPromptDelay, .three)
            for invalid in [-1, 0, 999, 4000] {
                defaults.set(invalid, forKey: "AutomaticDictionaryPromptDelay")
                XCTAssertEqual(settings.automaticDictionaryPromptDelay, .three)
            }
        }
    }

    func testDictionaryPromptDelayBackupRoundTripAndLegacyPreservation() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            let enabled = settings.automaticDictionaryLearningEnabled
            let frequency = settings.automaticDictionarySuggestionFrequency
            for delay in SettingsStore.AutomaticDictionaryPromptDelay.allCases {
                settings.automaticDictionaryPromptDelay = delay
                let data = try JSONEncoder().encode(settings.makeBackupPayload())
                let payload = try JSONDecoder().decode(SettingsBackupPayload.self, from: data)
                settings.automaticDictionaryPromptDelay = .three
                settings.restore(from: payload)
                XCTAssertEqual(settings.automaticDictionaryPromptDelay, delay)
                XCTAssertEqual(settings.automaticDictionaryLearningEnabled, enabled)
                XCTAssertEqual(settings.automaticDictionarySuggestionFrequency, frequency)
            }
            let legacy = try self.payload(removing: ["automaticDictionaryPromptDelay"])
            settings.automaticDictionaryPromptDelay = .threeQuarters
            settings.restore(from: legacy)
            XCTAssertEqual(settings.automaticDictionaryPromptDelay, .threeQuarters)
        }
    }

    private func payload(removing keys: [String]) throws -> SettingsBackupPayload {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(SettingsStore.shared.makeBackupPayload())) as? [String: Any])
        for key in keys {
            json.removeValue(forKey: key)
        }
        return try JSONDecoder().decode(SettingsBackupPayload.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func meetingDefaults() -> SettingsBackupPayload.LegacyMeetingRecordingDefaults {
        .init(
            isConfigured: true,
            mode: "inRoom",
            applicationBundleIdentifier: "fixture.meeting",
            applicationDisplayName: "Fixture Meeting",
            microphoneCaptureDeviceID: "fixture-capture",
            microphoneCoreAudioUID: "fixture-core-audio",
            microphoneRole: "shared",
            languageCode: "fr"
        )
    }

    private func withSavedDefaults(_ body: () throws -> Void) throws {
        let defaults = UserDefaults.standard
        let domain = try XCTUnwrap(Bundle.main.bundleIdentifier)
        let original = defaults.persistentDomain(forName: domain)
        defer {
            if let original {
                defaults.setPersistentDomain(original, forName: domain)
            } else {
                defaults.removePersistentDomain(forName: domain)
            }
        }
        try body()
    }
}

extension SettingsBackupRoundTripTests {
    func testLegacyMeetingSettingsSurviveRestoreAndReexport() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            let shortcut = HotkeyShortcut(keyCode: 46, modifierFlags: [.control, .option, .command])
            let primary = settings.primaryDictationShortcuts
            let snapshot = try JSONEncoder().encode(settings.makeBackupPayload())
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: snapshot) as? [String: Any])
            json["meetingRecordingHotkeyShortcut"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(shortcut))
            json["meetingRecordingShortcutEnabled"] = false
            json["meetingTranscriptionBackendID"] = "legacy-fixture"
            json["meetingOverlayPreference"] = "captions"
            let archive = try JSONDecoder().decode(SettingsBackupPayload.self, from: JSONSerialization.data(withJSONObject: json))

            settings.restore(from: archive)
            let exported = settings.makeBackupPayload()
            XCTAssertEqual(exported.meetingRecordingHotkeyShortcut, shortcut)
            XCTAssertEqual(exported.meetingRecordingShortcutEnabled, false)
            XCTAssertEqual(exported.meetingTranscriptionBackendID, "legacy-fixture")
            XCTAssertEqual(exported.meetingOverlayPreference, "captions")
            XCTAssertEqual(settings.primaryDictationShortcuts, primary)
        }
    }
}

extension SettingsBackupRoundTripTests {
    func testLegacySoundDefaultsAndBackupJSONWriteCurrentIdentifiers() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            let names = ["original", "ember", "rise", "drift", "echo"]
            for (index, name) in names.enumerated() {
                let legacy = "fluid_sfx_\(index)"
                UserDefaults.standard.set(legacy, forKey: "TranscriptionStartSound")
                let sound = settings.transcriptionStartSound
                XCTAssertEqual(sound.rawValue, "cue_\(name)")
                XCTAssertEqual(sound.startSoundFileName, "cue_\(name)_start")
                XCTAssertEqual(sound.stopSoundFileName, "cue_\(name)_stop")
                XCTAssertEqual(UserDefaults.standard.string(forKey: "TranscriptionStartSound"), sound.rawValue)
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings.makeBackupPayload())) as? [String: Any])
                json["transcriptionStartSound"] = legacy
                let payload = try JSONDecoder().decode(SettingsBackupPayload.self, from: JSONSerialization.data(withJSONObject: json))
                XCTAssertEqual(payload.transcriptionStartSound, sound)
                let exported = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any])
                XCTAssertEqual(exported["transcriptionStartSound"] as? String, sound.rawValue)
            }
        }
    }

    func testLegacyCoreMLProviderDefaultsWriteCurrentIdentifier() throws {
        try self.withSavedDefaults {
            let settings = SettingsStore.shared
            UserDefaults.standard.set("fluidAudio", forKey: "SelectedTranscriptionProvider")
            XCTAssertEqual(settings.selectedTranscriptionProvider, .coreML)
            XCTAssertEqual(UserDefaults.standard.string(forKey: "SelectedTranscriptionProvider"), "coreML")
        }
    }

    func testRemovedSpeechModelFallsBackToDefault() throws {
        try self.withSavedDefaults {
            UserDefaults.standard.set("nemotron-3.5-streaming", forKey: "SelectedSpeechModel")
            XCTAssertEqual(SettingsStore.shared.selectedSpeechModel, SettingsStore.SpeechModel.defaultModel)
            XCTAssertEqual(UserDefaults.standard.string(forKey: "SelectedSpeechModel"), SettingsStore.SpeechModel.defaultModel.rawValue)
        }
        let decoded = try JSONDecoder().decode([SettingsStore.SpeechModel].self, from: Data(#"["cohere-transcribe-6bit"]"#.utf8))
        XCTAssertEqual(decoded, [SettingsStore.SpeechModel.defaultModel])
    }
}
