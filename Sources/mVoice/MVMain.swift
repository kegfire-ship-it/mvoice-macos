import AppKit
import SwiftUI

/// Entry point. Under XCTest the app is only a test host: no SwiftUI scene, no main window,
/// no menu bar icon, no hotkeys, no Dock icon. Tests build what they need themselves.
@main
enum MVMain {
    static var isRunningUnitTests: Bool { AppSlot.isTestHost }

    static func main() {
        if self.isRunningUnitTests {
            // Tests check the Russian source strings: run them in Russian whatever the Mac's language.
            // Set on the real standard defaults, before they are swapped for the test suite.
            let defaults = UserDefaults.standard
            var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments["AppleLanguages"] = ["ru"]
            defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            // Tests must never write Max's own settings (same bundle id as his mVoice).
            TestHostIsolation.install()
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)
            app.run()
        } else {
            AppLanguage.applyAtLaunch()
            MVApp.main()
        }
    }
}
