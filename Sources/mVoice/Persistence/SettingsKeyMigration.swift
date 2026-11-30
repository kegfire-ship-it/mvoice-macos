import Foundation

/// Settings saved under names from before the rename. At launch, before any setting is read, each old
/// value is copied once to its new key when the new key has no value of its own yet. The old keys are
/// left in place, so an older build still finds its settings.
nonisolated enum SettingsKeyMigration {
    /// old key -> new key
    static let renamedKeys: [(old: String, new: String)] = [
        ("FluidMeetEnabled", "MVoiceMeetEnabled"),
        ("FluidDebugRemoteToggleEnabled", "MVoiceDebugRemoteToggleEnabled"),
        ("FluidServeMeetingAccessEnabled", "MVoiceServeMeetingAccessEnabled"),
        ("FluidServeOtherAgentsShared", "MVoiceServeOtherAgentsShared"),
    ]

    private static let lock = NSLock()
    private nonisolated(unsafe) static var didRun = false

    /// Safe to call more than once; only the first call per process does the work.
    static func runOnce(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        self.lock.lock()
        defer { self.lock.unlock() }
        guard !self.didRun else { return }
        self.didRun = true
        self.migrate(defaults: defaults, domain: domain)
    }

    /// Copies the old values. Only values the user actually stored count, not registered defaults.
    static func migrate(defaults: UserDefaults, domain: String?) {
        let stored = domain.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        for (old, new) in self.renamedKeys where stored[new] == nil {
            if let value = stored[old] { defaults.set(value, forKey: new) }
        }
    }
}
