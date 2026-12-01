import Foundation

/// Reads and edits this app's tiles in the Dock's preferences (`com.apple.dock`).
///
/// Turning «Показывать в Dock» off only switches the activation policy to `.accessory`. The Dock
/// then drops the running tile, but a tile the user pinned («Параметры → Оставить в Dock») stays,
/// without the running dot. The Dock has no API for pins, so the only way to remove or restore one
/// is to edit `persistent-apps` and restart the Dock, which redraws it once.
///
/// mVoice never pins itself, so a pin is always the user's: it is removed only after the user
/// agrees in `DockIconCleanup`, and the removed tile is kept so turning the setting back on puts
/// it back where it was.
enum DockTiles {
    static let dockDomain = "com.apple.dock" as CFString
    static let pinnedKey = "persistent-apps"
    static let recentKey = "recent-apps"

    /// Whether a Dock tile is this app: by bundle id, or by path for entries without one.
    static func matches(_ item: [String: Any], bundleID: String, bundleURL: URL) -> Bool {
        guard let tile = item["tile-data"] as? [String: Any] else { return false }
        if let identifier = tile["bundle-identifier"] as? String {
            return identifier == bundleID
        }
        guard let fileData = tile["file-data"] as? [String: Any],
              let string = fileData["_CFURLString"] as? String,
              let url = URL(string: string), url.isFileURL
        else { return false }
        return url.standardizedFileURL.path == bundleURL.standardizedFileURL.path
    }

    /// The first tile of this app in a list, with its position.
    static func find(in items: [[String: Any]], bundleID: String, bundleURL: URL) -> (index: Int, tile: [String: Any])? {
        guard let index = items.firstIndex(where: { self.matches($0, bundleID: bundleID, bundleURL: bundleURL) }) else { return nil }
        return (index, items[index])
    }

    /// The list without any tile of this app, or nil when it has none.
    static func removing(from items: [[String: Any]], bundleID: String, bundleURL: URL) -> [[String: Any]]? {
        let kept = items.filter { !self.matches($0, bundleID: bundleID, bundleURL: bundleURL) }
        return kept.count == items.count ? nil : kept
    }

    /// The list with a saved tile put back at its old position (or at the end if the list got shorter).
    /// Nil when the app is already pinned.
    static func restoring(_ tile: [String: Any], at index: Int, in items: [[String: Any]], bundleID: String, bundleURL: URL) -> [[String: Any]]? {
        guard self.find(in: items, bundleID: bundleID, bundleURL: bundleURL) == nil else { return nil }
        var result = items
        result.insert(tile, at: min(max(index, 0), items.count))
        return result
    }

    // MARK: - Dock preferences

    static func read(_ key: String) -> [[String: Any]] {
        CFPreferencesAppSynchronize(self.dockDomain)
        return CFPreferencesCopyAppValue(key as CFString, self.dockDomain) as? [[String: Any]] ?? []
    }

    static func write(_ items: [[String: Any]], for key: String) -> Bool {
        CFPreferencesSetAppValue(key as CFString, items as CFArray, self.dockDomain)
        return CFPreferencesAppSynchronize(self.dockDomain)
    }

    /// The Dock reads its tiles only at launch; launchd starts it again at once.
    static func restartDock() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }
}
