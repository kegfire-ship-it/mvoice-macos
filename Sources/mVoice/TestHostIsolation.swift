import Foundation
import ObjectiveC

/// Keeps tests away from Max's own mVoice settings.
///
/// The XCTest host is the Debug app, `com.kegfire.mvoice.debug`, the same bundle id as the mVoice Max runs,
/// so `UserDefaults.standard` would be his real settings. Before anything reads defaults, the test host
/// replaces `+[NSUserDefaults standardUserDefaults]` with a suite in its own domain
/// (`AppSlot.testDefaultsSuiteName`). This covers every caller: our code, `@AppStorage`, Sparkle and the
/// tests themselves. The suite starts empty at every test host launch.
///
/// Only the test host calls this. Files, logs, Keychain items and login items are kept apart by `AppSlot`.
nonisolated enum TestHostIsolation {
    nonisolated(unsafe) private(set) static var isInstalled = false

    static func install() {
        precondition(AppSlot.isTestHost, "TestHostIsolation is for the XCTest host only")
        guard !self.isInstalled else { return }
        let suiteName = AppSlot.testDefaultsSuiteName
        guard let suite = UserDefaults(suiteName: suiteName) else {
            fatalError("Cannot open defaults suite \(suiteName)")
        }
        suite.removePersistentDomain(forName: suiteName)

        let selector = NSSelectorFromString("standardUserDefaults")
        guard let method = class_getClassMethod(UserDefaults.self, selector) else {
            fatalError("+[NSUserDefaults standardUserDefaults] not found")
        }
        let block: @convention(block) (AnyObject) -> UserDefaults = { _ in suite }
        method_setImplementation(method, imp_implementationWithBlock(block))
        precondition(UserDefaults.standard === suite, "UserDefaults.standard still points at the app domain")
        self.isInstalled = true
    }
}
