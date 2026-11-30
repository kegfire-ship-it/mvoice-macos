@testable import ASRBaselineHost
import XCTest

/// Pins the explicit `enhancementOptions` path of `MVoiceAudioProvider`. These tests never
/// touch `SettingsStore.shared` and never prepare models; under the baseline host any
/// transitive settings/credentials access would trip the `KeychainService` fatalError guard.
@MainActor
final class ProviderEnhancementOptionsTests: XCTestCase {
    private func makeEntry() -> SettingsStore.CustomDictionaryEntry {
        SettingsStore.CustomDictionaryEntry(
            // Fixed test fixture: missing required audio storage or evidence is a setup failure.
            // swiftlint:disable:next force_unwrapping
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            triggers: ["cedar creek", "cedar peak"],
            replacement: "CedarCreek"
        )
    }

    func testExplicitEnhancementOptionsDriveEffectiveGetters() {
        let entry = self.makeEntry()
        let options = MVoiceAudioProviderEnhancementOptions(
            experimentalUnifiedFinalEnabled: true,
            pronunciationMatchingEnabled: true,
            customDictionaryEntries: [entry]
        )
        let provider = MVoiceAudioProvider(configureWordBoosting: false, enhancementOptions: options)
        #if arch(arm64) && DEBUG
        let snapshot = provider.effectiveEnhancementOptionsForTesting
        XCTAssertTrue(snapshot.experimentalUnifiedFinalEnabled)
        XCTAssertTrue(snapshot.pronunciationMatchingEnabled)
        XCTAssertEqual(snapshot.customDictionaryEntries, [entry])
        #endif
    }

    func testExplicitlyDisabledOptionsAreNotTreatedAsNil() {
        let options = MVoiceAudioProviderEnhancementOptions(
            experimentalUnifiedFinalEnabled: false,
            pronunciationMatchingEnabled: false,
            customDictionaryEntries: []
        )
        let provider = MVoiceAudioProvider(enhancementOptions: options)
        #if arch(arm64) && DEBUG
        let snapshot = provider.effectiveEnhancementOptionsForTesting
        XCTAssertFalse(snapshot.experimentalUnifiedFinalEnabled)
        XCTAssertFalse(snapshot.pronunciationMatchingEnabled)
        XCTAssertTrue(snapshot.customDictionaryEntries.isEmpty)
        #endif
    }
}
