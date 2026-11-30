import Foundation
import XCTest

/// Guard: Sparkle must accept only an update feed signed with our EdDSA key and must check the
/// archive signature before unpacking it. Without these keys anyone who can change the feed on the
/// server (or in transit) can point users at another download. `scripts/publish-update.sh` signs
/// the feed; `scripts/test_publish_update_signing.sh` checks the script side.
final class UpdateFeedSecurityTests: XCTestCase {
    private func infoValue(_ key: String) -> Any? {
        Bundle.main.object(forInfoDictionaryKey: key)
    }

    func testRequiresSignedFeed() {
        XCTAssertEqual(infoValue("SURequireSignedFeed") as? Bool, true)
    }

    func testVerifiesUpdateBeforeExtraction() {
        // Sparkle refuses to start with SURequireSignedFeed unless this is also on.
        XCTAssertEqual(infoValue("SUVerifyUpdateBeforeExtraction") as? Bool, true)
    }

    func testHasPublicEdKeyAndHttpsFeed() {
        let key = infoValue("SUPublicEDKey") as? String ?? ""
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)
        let feed = infoValue("SUFeedURL") as? String ?? ""
        XCTAssertTrue(feed.hasPrefix("https://"), feed)
    }
}
