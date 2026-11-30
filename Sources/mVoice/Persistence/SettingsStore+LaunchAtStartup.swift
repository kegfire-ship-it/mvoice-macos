import Foundation
#if os(macOS)
import ServiceManagement
#endif

extension SettingsStore {
    private static var launchAtStartupDefaults: UserDefaults {
        UserDefaults.standard
    }

    func refreshLaunchAtStartupStatus(clearError: Bool = false, logMismatch: Bool = true) {
        #if os(macOS)
        let storedValue = Self.launchAtStartupDefaults.bool(forKey: LaunchAtStartupKeys.preference)
        let systemState = self.currentLaunchAtStartupSystemState()
        let systemEnabled = systemState.isEnabled

        if logMismatch, storedValue != systemEnabled {
            DebugLogger.shared.warning(
                "Launch at startup preference mismatch. Stored: \(storedValue), actual: \(systemEnabled). Preferring macOS state.",
                source: "SettingsStore"
            )
        }

        Self.launchAtStartupDefaults.set(systemEnabled, forKey: LaunchAtStartupKeys.preference)

        let nextErrorMessage = clearError ? nil : self.launchAtStartupErrorMessage
        let nextStatusMessage = systemState.message
        if self.launchAtStartupEnabled != systemEnabled ||
            self.launchAtStartupStatusMessage != nextStatusMessage ||
            self.launchAtStartupErrorMessage != nextErrorMessage
        {
            self.applyLaunchAtStartupStatus(
                enabled: systemEnabled,
                statusMessage: nextStatusMessage,
                errorMessage: nextErrorMessage
            )
        }
        #else
        let unavailableMessage = String(localized: "Запуск при входе доступен только в macOS.", locale: AppLanguage.current.locale)
        let nextErrorMessage = clearError ? nil : self.launchAtStartupErrorMessage
        if self.launchAtStartupEnabled ||
            self.launchAtStartupStatusMessage != unavailableMessage ||
            self.launchAtStartupErrorMessage != nextErrorMessage
        {
            self.applyLaunchAtStartupStatus(
                enabled: false,
                statusMessage: unavailableMessage,
                errorMessage: nextErrorMessage
            )
        }
        #endif
    }

    /// New installs start with launch at login on. Runs before the first status refresh:
    /// that refresh always writes the preference key, so a missing key means a fresh install.
    /// Existing installs (and anyone who already turned it off) are never touched.
    func enableLaunchAtStartupOnFirstRunIfNeeded() {
        #if os(macOS)
        // A test slot or the XCTest host is a throwaway copy: it never adds itself to login items.
        guard !AppSlot.isIsolatedCopy else { return }
        let defaults = Self.launchAtStartupDefaults
        guard defaults.object(forKey: LaunchAtStartupKeys.firstRunDefaultApplied) == nil else { return }
        defaults.set(true, forKey: LaunchAtStartupKeys.firstRunDefaultApplied)
        guard defaults.object(forKey: LaunchAtStartupKeys.preference) == nil else { return }
        DebugLogger.shared.info("Fresh install: turning on launch at startup", source: "SettingsStore")
        self.setLaunchAtStartup(true)
        #endif
    }

    func setLaunchAtStartup(_ enabled: Bool) {
        #if os(macOS)
        // The XCTest host has Max's bundle id: registering or unregistering it would change his login items.
        guard !AppSlot.isTestHost else {
            DebugLogger.shared.info("Test host: launch at startup left unchanged", source: "SettingsStore")
            return
        }
        let service = SMAppService.mainApp
        let statusBeforeChange = self.currentLaunchAtStartupSystemState()

        if statusBeforeChange.isEnabled == enabled {
            if enabled == false {
                self.cleanupLegacyCompatibilityLoginItemAfterDisable()
            }
            self.refreshLaunchAtStartupStatus(clearError: true, logMismatch: false)
            return
        }

        do {
            if enabled {
                try service.register()
                DebugLogger.shared.info("Requested registration for launch at startup", source: "SettingsStore")
            } else {
                try service.unregister()
                self.cleanupLegacyCompatibilityLoginItemAfterDisable()
                DebugLogger.shared.info("Requested unregistration from launch at startup", source: "SettingsStore")
            }

            self.refreshLaunchAtStartupStatus(clearError: true, logMismatch: false)

            if self.launchAtStartupEnabled != enabled {
                let mismatchMessage = enabled
                    ? String(localized: "macOS не добавила mVoice в объекты входа. Проверьте: Системные настройки → Основные → Объекты входа.", locale: AppLanguage.current.locale)
                    : String(localized: "mVoice всё ещё в объектах входа macOS. Проверьте: Системные настройки → Основные → Объекты входа.", locale: AppLanguage.current.locale)
                self.applyLaunchAtStartupErrorMessage(mismatchMessage)
                DebugLogger.shared.warning(mismatchMessage, source: "SettingsStore")
            }
        } catch {
            DebugLogger.shared.error("Failed to update launch at startup: \(error)", source: "SettingsStore")
            self.refreshLaunchAtStartupStatus(clearError: false, logMismatch: false)

            let message = self.launchAtStartupFailureMessage(for: error, enabling: enabled)
            if self.launchAtStartupErrorMessage != message {
                self.applyLaunchAtStartupErrorMessage(message)
            }
        }
        #else
        let message = String(localized: "Запуск при входе доступен только в macOS.", locale: AppLanguage.current.locale)
        if self.launchAtStartupErrorMessage != message {
            self.applyLaunchAtStartupErrorMessage(message)
        }
        #endif
    }

    #if os(macOS)
    private func currentLaunchAtStartupSystemState() -> LaunchAtStartupSystemState {
        let service = SMAppService.mainApp
        switch service.status {
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .disabled
        case .notRegistered:
            return .disabled
        @unknown default:
            return .disabled
        }
    }

    private func launchAtStartupFailureMessage(for error: Error, enabling: Bool) -> String {
        let nsError = error as NSError
        let action = enabling ? String(localized: "включить", locale: AppLanguage.current.locale) : String(localized: "выключить", locale: AppLanguage.current.locale)
        let lowercasedDescription = nsError.localizedDescription.lowercased()

        if lowercasedDescription.contains("developer") ||
            lowercasedDescription.contains("sign") ||
            lowercasedDescription.contains("entitlement")
        {
            return String(localized: "mVoice не удалось \(action) запуск при входе. Возможно, эта сборка неправильно подписана для объектов входа macOS.", locale: AppLanguage.current.locale)
        }

        if lowercasedDescription.contains("approval") ||
            lowercasedDescription.contains("authorize")
        {
            return String(localized: "Чтобы \(action) запуск mVoice при входе, нужно разрешение macOS. Проверьте: Системные настройки → Основные → Объекты входа.", locale: AppLanguage.current.locale)
        }

        return String(localized: "mVoice не удалось \(action) запуск при входе. Ответ macOS: \(nsError.localizedDescription)", locale: AppLanguage.current.locale)
    }

    private func cleanupLegacyCompatibilityLoginItemAfterDisable() {
        do {
            try self.unregisterCompatibilityLoginItemIfNeeded()
        } catch {
            DebugLogger.shared.warning(
                "Failed to remove legacy compatibility login item after disabling launch at startup: \(error)",
                source: "SettingsStore"
            )
        }
    }

    private func unregisterCompatibilityLoginItemIfNeeded() throws {
        guard Self.launchAtStartupDefaults.bool(forKey: LaunchAtStartupKeys.legacyCompatibilityItem) else { return }

        let appName = self.compatibilityLoginItemName
        let script = """
        tell application "System Events"
            if exists login item "\(self.appleScriptEscaped(appName))" then
                delete login item "\(self.appleScriptEscaped(appName))"
            end if
        end tell
        """

        try self.runLaunchAtStartupAppleScript(script)
        Self.launchAtStartupDefaults.set(false, forKey: LaunchAtStartupKeys.legacyCompatibilityItem)
    }

    private var compatibilityLoginItemName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "mVoice"
    }

    private func appleScriptEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func runLaunchAtStartupAppleScript(_ source: String) throws {
        var errorInfo: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            throw NSError(
                domain: "mVoiceLaunchAtStartup",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not create launch at startup cleanup script.", locale: AppLanguage.current.locale)]
            )
        }

        script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "Unknown AppleScript error"
            let number = errorInfo[NSAppleScript.errorNumber] as? Int ?? 2
            throw NSError(
                domain: "mVoiceLaunchAtStartup",
                code: number,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }
    #endif
}

#if os(macOS)
private enum LaunchAtStartupSystemState {
    case enabled
    case disabled
    case requiresApproval

    var isEnabled: Bool {
        switch self {
        case .enabled:
            return true
        case .disabled, .requiresApproval:
            return false
        }
    }

    var message: String {
        switch self {
        // Same (empty) note on and off, so toggling never shifts the rows below.
        case .enabled, .disabled:
            return ""
        case .requiresApproval:
            return String(localized: "Разрешите mVoice в «Системные настройки → Основные → Объекты входа», чтобы автозапуск заработал.", locale: AppLanguage.current.locale)
        }
    }
}
#endif

private enum LaunchAtStartupKeys {
    static let preference = "LaunchAtStartup"
    static let legacyCompatibilityItem = "LaunchAtStartupCompatibilityFallback"
    static let firstRunDefaultApplied = "LaunchAtStartupFirstRunDefaultApplied"
}
