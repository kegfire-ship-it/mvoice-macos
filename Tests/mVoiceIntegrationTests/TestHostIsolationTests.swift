import Foundation
@testable import mVoice
import XCTest

/// Guard: the test host has the same bundle id as Max's own mVoice (`com.kegfire.mvoice.debug`).
/// If any of these fail, tests are writing into his real settings or data. Do not skip them.
final class TestHostIsolationTests: XCTestCase {
    private var appDomain: String { Bundle.main.bundleIdentifier ?? "com.kegfire.mvoice.debug" }

    func testRunsAsIsolatedTestHost() {
        XCTAssertTrue(AppSlot.isTestHost)
        XCTAssertTrue(AppSlot.isIsolatedCopy)
        XCTAssertTrue(TestHostIsolation.isInstalled)
    }

    func testSettingsStoreDoesNotUseMaxsDefaultsDomain() throws {
        let defaults = SettingsStore.shared.userDefaults
        XCTAssertTrue(defaults === UserDefaults.standard)

        let key = "MVTestHostIsolationSentinel-\(UUID().uuidString)"
        defaults.set(true, forKey: key)
        defer { defaults.removeObject(forKey: key) }

        let testDomain = defaults.persistentDomain(forName: AppSlot.testDefaultsSuiteName) ?? [:]
        XCTAssertEqual(testDomain[key] as? Bool, true, "SettingsStore must write into \(AppSlot.testDefaultsSuiteName)")
        for domain in ["com.kegfire.mvoice.debug", "com.kegfire.mvoice", self.appDomain] {
            let real = defaults.persistentDomain(forName: domain) ?? [:]
            XCTAssertNil(real[key], "SettingsStore wrote into \(domain), Max's own settings")
        }
    }

    func testDataStaysOutOfMaxsApplicationSupport() {
        let shared = AppSlot.sharedApplicationSupport.standardizedFileURL.path
        let own = AppSlot.applicationSupport.standardizedFileURL.path
        XCTAssertNotEqual(own, shared)
        XCTAssertTrue(own.hasSuffix("/mVoice Tests"), own)
        XCTAssertTrue(AppSlot.dataDirectory.standardizedFileURL.path.hasPrefix(own + "/"))
        XCTAssertNotEqual(AppSlot.logsFolderName, "mVoice")
    }

    func testKeychainServiceIsSeparate() {
        XCTAssertNotEqual(AppSlot.keychainService("com.kegfire.mvoice"), "com.kegfire.mvoice")
    }
}
