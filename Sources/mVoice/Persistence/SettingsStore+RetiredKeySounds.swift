import Foundation

extension SettingsStore {
    /// Звуки клавиш убраны из mVoice. Один раз чистим то, что от них осталось:
    /// три настройки и папку тем звуков (уходит в Корзину, а не стирается).
    func removeRetiredKeySoundsIfNeeded() {
        let doneKey = "MVKeySoundsRetired"
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)

        for key in ["MVKeySoundsEnabled", "MVKeySoundsVolume", "MVKeySoundsTheme"] {
            defaults.removeObject(forKey: key)
        }

        let fileManager = FileManager.default
        guard let support = Optional(AppSlot.applicationSupport) else { return }
        let folder = support.appendingPathComponent("mVoice/KeySounds", isDirectory: true)
        guard fileManager.fileExists(atPath: folder.path) else { return }
        do {
            try fileManager.trashItem(at: folder, resultingItemURL: nil)
            DebugLogger.shared.info("Retired key sounds folder moved to Trash", source: "SettingsStore")
        } catch {
            DebugLogger.shared.warning("Could not move key sounds folder to Trash: \(error)", source: "SettingsStore")
        }
    }
}
