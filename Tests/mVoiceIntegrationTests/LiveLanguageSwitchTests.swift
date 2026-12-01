@testable import mVoice
import XCTest

/// The interface language switches without a restart: `String(localized:)` everywhere in the
/// app follows `AppLanguage.current` (LiveLocalization.swift), plurals and number formatting too.
@MainActor
final class LiveLanguageSwitchTests: XCTestCase {
    override func tearDown() {
        // Other tests check the Russian source strings.
        AppLanguage.switchTo(.russian)
        super.tearDown()
    }

    func testStringsFollowALiveSwitchBothWays() {
        AppLanguage.switchTo(.russian)
        XCTAssertEqual(LiveLocalization.string("Язык"), "Язык")

        AppLanguage.switchTo(.english)
        XCTAssertEqual(AppLanguage.current, .english)
        XCTAssertEqual(AppLanguageObserver.shared.language, .english)
        XCTAssertEqual(LiveLocalization.string("Язык"), "Language")

        AppLanguage.switchTo(.russian)
        XCTAssertEqual(LiveLocalization.string("Язык"), "Язык")
    }

    func testDefaultValueKeysAndPluralsFollowTheSwitch() {
        AppLanguage.switchTo(.english)
        XCTAssertEqual(LiveLocalization.string("update.skip", defaultValue: "Пропустить"), "Skip This Version")
        XCTAssertEqual(LiveLocalization.string("\(1) words"), "1 word")
        XCTAssertEqual(LiveLocalization.string("\(5) words"), "5 words")

        AppLanguage.switchTo(.russian)
        XCTAssertEqual(LiveLocalization.string("update.skip", defaultValue: "Пропустить"), "Пропустить")
        XCTAssertEqual(LiveLocalization.string("\(1) words"), "1 слово")
        XCTAssertEqual(LiveLocalization.string("\(5) words"), "5 слов")
    }

    func testSwitchSavesThePreferenceAndAnnouncesIt() {
        AppLanguage.switchTo(.russian)
        let announced = expectation(forNotification: .mvAppLanguageDidChange, object: nil)
        AppLanguage.switchTo(.english)
        wait(for: [announced], timeout: 1)
        XCTAssertEqual(AppLanguagePreference.current, .english)
    }
}
