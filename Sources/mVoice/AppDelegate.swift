//
//  AppDelegate.swift
//  mVoice
//
//  Created by Barathwaj Anandan on 9/22/25.
//

import AppKit
import Carbon
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    private static var restartPrepared = false
    private static var restartInProgress = false

    @MainActor
    static func restartAfterSaving() {
        guard !self.restartInProgress else { return }
        self.restartInProgress = true
        Task { @MainActor in
            await TranscriptionHistoryStore.shared.finishPendingWrites()
            guard TranscriptionHistoryStore.shared.persistenceError == nil else {
                self.restartInProgress = false
                DebugLogger.shared.error("Restart cancelled: history could not be saved", source: "AppDelegate")
                return
            }
            UserDefaults.standard.synchronize()
            await AppServices.shared.shutdownForTermination()
            self.restartPrepared = true
            NSApp.terminate(nil)
        }
    }

    private var didRevealMainWindowOnLaunch = false
    private var didRequestMainWindowReopen = false
    private var shouldSuppressNextReopenActivation = false
    private var wasLaunchedAsLoginItem = false
    private var analyticsActivationSuppressionDeadline: Date?

    var shouldPresentStartupMicrophoneNotice: Bool {
        !self.wasLaunchedAsLoginItem || SettingsStore.shared.showMainWindowAtLoginLaunch
    }

    /// mVoice: справка не нужна — убираем меню Help, которое macOS добавляет сама.
    static func removeHelpMenu() {
        guard let mainMenu = NSApp.mainMenu else { return }
        if let help = NSApp.helpMenu, let item = mainMenu.items.first(where: { $0.submenu === help }) {
            mainMenu.removeItem(item)
        }
        for item in mainMenu.items where item.title == "Help" || item.submenu?.title == "Help" {
            mainMenu.removeItem(item)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async { Self.removeHelpMenu() }
        NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            guard let menu = note.object as? NSMenu, menu === NSApp.mainMenu else { return }
            DispatchQueue.main.async { Self.removeHelpMenu() }
        }
        AccessibilityMessagingTimeout.configure()
        DictionaryBackup.start()
        MVAlertFocusRing.install()
        FeedbackOutbox.shared.start()
        MVPermissionPane.accessibility.rememberIfGranted()
        MVPermissionPane.screenRecording.rememberIfGranted()
        #if DEBUG
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { MVPermissionGuide.shared.showPreviewIfRequested() }
        // Must precede every Core Audio observer. Disabled unless explicitly
        // requested through the Phase 0 diagnostics environment.
        AudioTopologyDiagnostics.shared.startIfRequested()
        #endif
        // Bring up file logging + crash handlers immediately during launch.
        _ = FileLogger.shared
        TypingService.startKeyboardLayoutTracking()
        DictationAccessibilityPreparation.shared.start()
        _ = TranscriptionHistoryStore.shared
        #if arch(arm64)
        Task {
            SpeechModelInstallationSnapshot.shared.refresh()
        }
        #endif
        // Must be read during the launch callback - the current Apple Event identifies
        // login-item launches (used to optionally start silently, see issue #369).
        // macOS reopening the app after a restart is also a login launch, but has no such event.
        let loginItemLaunch = Self.detectLoginItemLaunch()
        let sessionRestoreLaunch = !loginItemLaunch && LoginSessionLaunch.currentProcessStartedWithLoginSession()
        self.wasLaunchedAsLoginItem = loginItemLaunch || sessionRestoreLaunch
        if self.wasLaunchedAsLoginItem {
            self.analyticsActivationSuppressionDeadline = Date().addingTimeInterval(3)
        }
        DebugLogger.shared.info(
            "Application launched [loginItemLaunch=\(loginItemLaunch), sessionRestoreLaunch=\(sessionRestoreLaunch)]",
            source: "AppDelegate"
        )

        // Initialize app settings (dock visibility, etc.)
        SettingsStore.shared.initializeAppSettings()

        // Record first-open synchronously before async analytics bootstrap so
        // onboarding initialization is deterministic on brand-new installs.
        let isTrueFirstOpen = AnalyticsIdentityStore.shared.ensureFirstOpenRecorded()
        SettingsStore.shared.bootstrapOnboardingState(isTrueFirstOpen: isTrueFirstOpen)

        AnalyticsService.shared.settingsSnapshotProvider = { SettingsStore.shared.usageStatsSnapshot() }
        if isTrueFirstOpen { AnalyticsService.shared.recordFirstOpen() }
        AnalyticsService.shared.bootstrap()

        // mVoice: обновления через Sparkle (фоновая проверка раз в сутки).
        MVUpdater.shared.start()

        // Login Items can launch hidden; reveal the real SwiftUI window so ContentView startup runs.
        self.openMainWindowOnLaunch()

        // Note: App UI is designed with dark color scheme in mind
        // All gradients and effects are optimized for dark mode
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        self.applyMainWindowRestorability()
        if Self.restartPrepared { return .terminateNow }
        Task { @MainActor in
            await TranscriptionHistoryStore.shared.finishPendingWrites()
            if let error = TranscriptionHistoryStore.shared.persistenceError {
                let alert = NSAlert()
                alert.messageText = String(localized: "History could not be saved")
                alert.informativeText = error
                alert.addButton(withTitle: String(localized: "Keep Open"))
                alert.addButton(withTitle: String(localized: "Quit Anyway"))
                sender.reply(toApplicationShouldTerminate: alert.runModal() == .alertSecondButtonReturn)
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if Self.restartPrepared {
            // Launch only after this process exits: never overlap two app instances.
            let helper = Process()
            helper.executableURL = URL(fileURLWithPath: "/bin/sh")
            let waitForExit = "i=0; while kill -0 \"$1\" 2>/dev/null; do i=$((i+1)); [ \"$i\" -lt 1200 ] || exit 1; sleep 0.1; done; exec /usr/bin/open \"$2\""
            helper.arguments = ["-c", waitForExit, "mvoice-restart", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath]
            do { try helper.run() } catch {
                DebugLogger.shared.error("Could not schedule relaunch: \(error)", source: "AppDelegate")
            }
        }
        DebugLogger.shared.info("Application will terminate", source: "AppDelegate")
        if !Self.restartPrepared {
            self.shutdownASRRuntimeForTermination()
        }
        self.stopSearchForTermination()
        #if DEBUG
        AudioTopologyDiagnostics.shared.stop()
        #endif
    }

    /// Gives the search coordinator a short window to drain an active update.
    private func stopSearchForTermination() {
        AppSearchService.shared.stop()
        var didStop = false
        Task {
            await SearchIndexCoordinator.shared.stop()
            didStop = true
        }

        let deadline = Date().addingTimeInterval(2)
        while !didStop, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        if !didStop {
            DebugLogger.shared.warning(
                "Timed out stopping search during termination",
                source: "AppDelegate"
            )
        }
    }

    private func shutdownASRRuntimeForTermination() {
        var didFinishShutdown = false
        Task { @MainActor in
            await AppServices.shared.shutdownForTermination()
            didFinishShutdown = true
        }

        let deadline = Date().addingTimeInterval(12)
        while !didFinishShutdown, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        if !didFinishShutdown {
            DebugLogger.shared.warning(
                "Timed out waiting for ASR runtime shutdown during termination",
                source: "AppDelegate"
            )
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if self.shouldSuppressNextReopenActivation {
            self.shouldSuppressNextReopenActivation = false
            return true
        }

        // LaunchServices can restore the bundle's regular activation policy when
        // reopening a running app, so reapply the user's Dock preference first.
        self.applyDockVisibilityPolicy()
        sender.activate(ignoringOtherApps: true)

        return !self.bringMainWindowToFrontIfPresent()
    }

    func applicationDidResignActive(_ notification: Notification) {
        self.applyMainWindowRestorability()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        Self.removeHelpMenu()
        DispatchQueue.main.async { Self.removeHelpMenu() }
        if let deadline = self.analyticsActivationSuppressionDeadline, Date() <= deadline {
            self.analyticsActivationSuppressionDeadline = nil
        } else {
            self.analyticsActivationSuppressionDeadline = nil
            AnalyticsService.shared.recordAppActivity()
        }
    }

    /// Whether this launch came from macOS Login Items. Reads the launch Apple Event,
    /// which is only valid during applicationDidFinishLaunching.
    /// MVOICE_SIMULATE_LOGIN_LAUNCH=1 forces this on for testing, since real login-item
    /// launches can only be produced by logging in.
    private static func detectLoginItemLaunch() -> Bool {
        if ProcessInfo.processInfo.environment["MVOICE_SIMULATE_LOGIN_LAUNCH"] == "1" {
            return true
        }
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == AEEventID(kAEOpenApplication)
            && event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue
            == OSType(keyAELaunchedAsLogInItem)
    }

    /// Apply the user's dock-visibility preference ("Hide from dock", issue #162).
    /// Re-applied after operations that can reset the process activation policy - notably the
    /// LaunchServices reopen below, which restores the bundle default (.regular) even when the
    /// app is reopened without activation, so hide-from-dock is honored on login launches (#396).
    private func applyDockVisibilityPolicy() {
        NSApp.setActivationPolicy(SettingsStore.shared.showInDock ? .regular : .accessory)
    }

    private func openMainWindowOnLaunch() {
        self.applyDockVisibilityPolicy()

        // Users can opt out of showing the window for login-item launches (#369).
        // The window must still be CREATED either way - ContentView's appearance
        // bootstraps the menu bar and services - so the silent path realizes it
        // invisibly instead of skipping it.
        let revealWindow = !self.wasLaunchedAsLoginItem || SettingsStore.shared.showMainWindowAtLoginLaunch

        if !revealWindow {
            self.bootMainWindowHiddenWhenCreated()
        }

        for delay in [0.1, 0.6, 1.2, 2.5, 4.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                guard self.didRevealMainWindowOnLaunch == false else { return }

                if revealWindow {
                    NSApp.unhide(nil)
                    NSApp.activate(ignoringOtherApps: true)

                    if self.bringMainWindowToFrontIfPresent() {
                        self.didRevealMainWindowOnLaunch = true
                        return
                    }
                } else if self.bootMainWindowHiddenIfPresent() {
                    self.didRevealMainWindowOnLaunch = true
                    return
                }

                DebugLogger.shared.debug("Main window not ready during launch reveal retry", source: "AppDelegate")
                if delay >= 0.6 {
                    self.requestMainWindowReopenIfNeeded(activate: revealWindow)
                }
            }
        }
    }

    /// The launch retries stop after four seconds, but a busy login can create the window later,
    /// and visible. Hide it in the run-loop pass that creates it instead of at the next retry.
    private func bootMainWindowHiddenWhenCreated() {
        let observer = CFRunLoopObserverCreateWithHandler(
            nil,
            CFRunLoopActivity.beforeWaiting.rawValue,
            true,
            0
        ) { [weak self] observer, _ in
            guard let self, !self.didRevealMainWindowOnLaunch else {
                CFRunLoopObserverInvalidate(observer)
                return
            }
            if self.bootMainWindowHiddenIfPresent() {
                self.didRevealMainWindowOnLaunch = true
                CFRunLoopObserverInvalidate(observer)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            CFRunLoopObserverInvalidate(observer)
        }
    }

    /// Realize the main window invisibly so ContentView's startup runs, then order it out.
    /// Used for login-item launches when "Show window when launched at login" is off.
    @discardableResult
    private func bootMainWindowHiddenIfPresent() -> Bool {
        guard let mainWindow = NSApp.windows.first(where: self.isMainWindow) else { return false }

        let originalAlpha = mainWindow.alphaValue
        mainWindow.alphaValue = 0
        mainWindow.orderFrontRegardless()
        self.applyMainWindowRestorability()
        DebugLogger.shared.info("Main window concealed for silent login launch", source: "AppDelegate")

        // Give ContentView.onAppear time to finish its startup work (menu bar setup plus
        // the delayed service initialization), then put the window away. Alpha is restored
        // so opening it later from the menu bar shows it normally.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak mainWindow] in
            guard let mainWindow, mainWindow.alphaValue <= 0.01 else { return }
            mainWindow.orderOut(nil)
            mainWindow.alphaValue = originalAlpha
            DebugLogger.shared.info(
                "Main window booted hidden (show-at-login-launch disabled)",
                source: "AppDelegate"
            )
        }
        return true
    }

    private func requestMainWindowReopenIfNeeded(activate: Bool = true) {
        guard !self.didRequestMainWindowReopen else { return }
        self.didRequestMainWindowReopen = true

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        if !activate {
            self.shouldSuppressNextReopenActivation = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.shouldSuppressNextReopenActivation = false
            }
        }

        DebugLogger.shared.info("Requesting LaunchServices reopen to create SwiftUI main window", source: "AppDelegate")
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] _, error in
            if let error {
                DebugLogger.shared.error("LaunchServices reopen failed: \(error.localizedDescription)", source: "AppDelegate")
            }
            // The reopen restores the app's bundle default activation policy (.regular), which
            // would surface the Dock icon even when the user enabled "Hide from dock". Re-apply
            // the configured policy so login launches honor the setting (#396). The completion
            // runs off the main thread, so hop back before touching NSApp.
            DispatchQueue.main.async {
                self?.applyDockVisibilityPolicy()
            }
        }
    }

    private func bringMainWindowToFront() {
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)

        if !self.bringMainWindowToFrontIfPresent() {
            DebugLogger.shared.debug("Main window not ready", source: "AppDelegate")
        }
    }

    @discardableResult
    private func bringMainWindowToFrontIfPresent() -> Bool {
        if let mainWindow = NSApp.windows.first(where: self.isMainWindow) {
            if mainWindow.alphaValue <= 0.01 {
                mainWindow.alphaValue = 1
            }
            mainWindow.orderFrontRegardless()
            mainWindow.makeKeyAndOrderFront(nil)
            self.applyMainWindowRestorability()
            DebugLogger.shared.debug("Brought main window to front", source: "AppDelegate")
            return true
        }

        return false
    }

    /// macOS shows a saved picture of each restorable window as soon as the user logs back in,
    /// before the app is running to hide it. Opt the main window out when it should stay hidden.
    private func applyMainWindowRestorability() {
        let restorable = SettingsStore.shared.showMainWindowAtLoginLaunch
        for window in NSApp.windows where self.isMainWindow(window) && window.isRestorable != restorable {
            window.isRestorable = restorable
        }
    }

    func isMainWindow(_ window: NSWindow) -> Bool {
        MainWindowIdentity.matches(window)
    }
}
