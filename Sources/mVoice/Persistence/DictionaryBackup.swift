import Foundation

/// mVoice: копия словаря замен в файле, чтобы слова Макса не терялись.
///
/// Словарь живёт в UserDefaults, а они свои у каждого идентификатора приложения
/// (`com.kegfire.mvoice.debug` и `com.kegfire.mvoice`) и пропадают, если настройки сбросить.
/// Поэтому при каждом изменении словарь копируется в
/// `~/Library/Application Support/mVoice/dictionary.json` (прошлая версия — `dictionary.previous.json`),
/// а при запуске, если в настройках словаря нет вовсе, он восстанавливается из файла.
/// Пустой словарь, который Макс очистил сам, не восстанавливается: ключ тогда есть, просто пустой.
enum DictionaryBackup {
    private static let key = "CustomDictionaryEntries"
    private static var observer: NSObjectProtocol?
    private static var lastSaved: Data?

    private static var folder: URL {
        AppSlot.applicationSupport
            .appendingPathComponent("mVoice", isDirectory: true)
    }

    private static var fileURL: URL { self.folder.appendingPathComponent("dictionary.json") }
    private static var previousURL: URL { self.folder.appendingPathComponent("dictionary.previous.json") }

    static func start() {
        self.restoreIfMissing()
        self.saveIfChanged()
        guard self.observer == nil else { return }
        self.observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            self.saveIfChanged()
        }
    }

    private static func restoreIfMissing() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: self.key) == nil,
              let data = try? Data(contentsOf: self.fileURL),
              let entries = try? JSONSerialization.jsonObject(with: data) as? [Any],
              !entries.isEmpty
        else { return }
        defaults.set(data, forKey: self.key)
        self.lastSaved = data
        DebugLogger.shared.info("Dictionary restored from backup: \(entries.count) entries", source: "DictionaryBackup")
    }

    private static func saveIfChanged() {
        guard let data = UserDefaults.standard.data(forKey: self.key), data != self.lastSaved else { return }
        if let onDisk = try? Data(contentsOf: self.fileURL), onDisk == data {
            self.lastSaved = data
            return
        }
        do {
            try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: self.fileURL.path) {
                try? FileManager.default.removeItem(at: self.previousURL)
                try? FileManager.default.copyItem(at: self.fileURL, to: self.previousURL)
            }
            try data.write(to: self.fileURL, options: .atomic)
            self.lastSaved = data
        } catch {
            DebugLogger.shared.error("Dictionary backup failed: \(error.localizedDescription)", source: "DictionaryBackup")
        }
    }
}
