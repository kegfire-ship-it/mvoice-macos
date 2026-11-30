import Foundation

/// Test slots A/B/C (and the XCTest host, see `isTestHost`): permanent side-by-side debug copies of mVoice for parallel sessions.
///
/// `./build.sh --slot A` builds `com.kegfire.mvoice.debug.slotA` named "mVoice A" and writes
/// `MVoiceSlot = A` into Info.plist. A slot keeps everything apart from Max's own mVoice:
/// - UserDefaults and Keychain items: its own bundle id, and a slot-suffixed Keychain service;
/// - files: `~/Library/Application Support/mVoice Slots/A/` replaces `~/Library/Application Support/`,
///   with the same `mVoice/…` layout inside; logs go to `~/Library/Logs/mVoice Slot A/`;
/// - global hotkeys and event taps are off unless `MVOICE_SLOT_GLOBAL_INPUT=1` is set in the
///   environment or `MVoiceSlotGlobalInputEnabled` is true in the slot's defaults;
/// - debug distributed notifications reach it only when posted with `object` = its bundle id.
///
/// Speech models stay shared (`sharedApplicationSupport`): they are gigabytes, MVoiceAudio (vendored)
/// downloads them to the real Application Support anyway, and a slot only reads them.
///
/// Without a slot every value here equals what the app used before, so the main build reads and
/// writes exactly the same paths and keys.
nonisolated enum AppSlot {
    /// "A", "B" or "C" in a slot build, nil in the main build.
    static let current: String? = {
        let raw = Bundle.main.object(forInfoDictionaryKey: "MVoiceSlot") as? String
        let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        return value.isEmpty ? nil : value
    }()

    static var isSlot: Bool { self.current != nil }

    /// The app runs as the XCTest host (`xcodebuild test`, ⌘U). The host shares the main build's bundle id,
    /// so without care tests would read and write Max's own mVoice. `TestHostIsolation` (run first in
    /// `MVMain`) points `UserDefaults.standard` at `testDefaultsSuiteName`; the values below keep files,
    /// logs, Keychain items and login items apart, the same way a slot does.
    static let isTestHost: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] != nil
            || env["XCTestBundlePath"] != nil
            || env["XCTestSessionIdentifier"] != nil
            || NSClassFromString("XCTestCase") != nil
    }()

    /// Defaults domain the test host uses instead of its bundle id's domain. Cleared at each test host launch.
    static let testDefaultsSuiteName = "com.kegfire.mvoice.tests"

    /// A copy that must never touch Max's own data or system registrations: a slot or the test host.
    static var isIsolatedCopy: Bool { self.isSlot || self.isTestHost }

    /// The real `~/Library/Application Support`, shared by every copy. Only for read-mostly
    /// shared assets such as downloaded speech models.
    static var sharedApplicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
    }

    /// Where this copy keeps its own data. Main build: the real Application Support.
    /// Slot: `Application Support/mVoice Slots/<slot>`.
    static var applicationSupport: URL {
        if self.isTestHost {
            let url = self.sharedApplicationSupport.appendingPathComponent("mVoice Tests", isDirectory: true)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        guard let slot = self.current else { return self.sharedApplicationSupport }
        let url = self.sharedApplicationSupport
            .appendingPathComponent("mVoice Slots", isDirectory: true)
            .appendingPathComponent(slot, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// `~/Library/Logs/<folder>`: "mVoice" in the main build (older builds wrote to "Fluid"), "mVoice Slot A" in a slot.
    static var logsFolderName: String {
        if self.isTestHost { return "mVoice Tests" }
        guard let slot = self.current else { return "mVoice" }
        return "mVoice Slot \(slot)"
    }

    /// Data folder names inside Application Support (or a slot's folder). Builds before the rename
    /// used `FluidVoice/`; `AppDataMigration` (app only) copies it into `mVoice/` and writes the marker.
    static let dataFolderName = "mVoice"
    static let legacyDataFolderName = "FluidVoice"
    static let dataMigrationMarker = ".mvoice-data-migration-complete"
    static let legacyDataMigrationMarker = ".migrated-from-FluidVoice"

    /// Speech models of the MVoiceAudio library (`ModelCacheLocation.defaultFolderName`), shared by all copies.
    static let modelFolderName = "mVoiceAudio"
    /// Where builds from before the rename downloaded them (read only, to copy them once).
    static let legacyModelFolderName = "FluidAudio"
    static let modelMigrationMarker = ".mvoice-model-migration-complete"
    static let legacyModelMigrationMarker = ".migrated-from-FluidAudio"

    /// `<base>/mVoice` once the old folder was copied there (or there was none),
    /// otherwise the old `<base>/FluidVoice`, which stays the fallback.
    static func resolvedDataDirectory(in base: URL, fileManager: FileManager = .default) -> URL {
        let current = base.appendingPathComponent(self.dataFolderName, isDirectory: true)
        if [self.dataMigrationMarker, self.legacyDataMigrationMarker].contains(where: {
            fileManager.fileExists(atPath: current.appendingPathComponent($0).path)
        }) {
            return current
        }
        let legacy = base.appendingPathComponent(self.legacyDataFolderName, isDirectory: true)
        return fileManager.fileExists(atPath: legacy.path) ? legacy : current
    }

    /// Keychain service name, suffixed in a slot so it never reads or overwrites Max's keys.
    static func keychainService(_ base: String) -> String {
        if self.isTestHost { return "\(base).tests" }
        guard let slot = self.current else { return base }
        return "\(base).slot\(slot)"
    }

    /// Global hotkeys and event taps. Always on in the main build; off in a slot unless asked for.
    static var globalInputEnabled: Bool {
        guard self.isSlot else { return true }
        if ProcessInfo.processInfo.environment["MVOICE_SLOT_GLOBAL_INPUT"] == "1" { return true }
        return UserDefaults.standard.bool(forKey: "MVoiceSlotGlobalInputEnabled")
    }

    /// Debug distributed notifications (`com.kegfire.mvoice.dev.*`) are delivered to every running copy.
    /// A sender addresses one copy with that copy's bundle id, either as `object` or, when `object`
    /// carries a payload (text, screen name), as `userInfo["target"]`.
    /// Unaddressed notifications reach only the main build, as before; a slot needs its own id.
    static func acceptsDebugNotification(_ notification: Notification) -> Bool {
        if let target = self.debugTarget(notification) { return target == Bundle.main.bundleIdentifier }
        return !self.isSlot
    }

    /// The notification's `object` when it is a payload rather than the target address.
    static func debugPayload(_ notification: Notification) -> String? {
        guard let object = notification.object as? String, !object.isEmpty else { return nil }
        return self.looksLikeBundleID(object) ? nil : object
    }

    private static func debugTarget(_ notification: Notification) -> String? {
        if let target = notification.userInfo?["target"] as? String, !target.isEmpty { return target }
        if let object = notification.object as? String, self.looksLikeBundleID(object) { return object }
        return nil
    }

    private static func looksLikeBundleID(_ value: String) -> Bool {
        value.hasPrefix("com.kegfire.mvoice")
    }
}
