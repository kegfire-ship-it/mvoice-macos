import AppKit
import ApplicationServices

/// Keeps a pinned Dock icon in line with «Показывать в Dock» when the user flips it.
///
/// Turning the setting off only switches the activation policy to `.accessory`. The Dock then
/// drops the running tile, but a tile the user pinned («Параметры → Оставить в Dock») stays,
/// without the running dot. mVoice never pins itself, so a pin is always the user's: we ask, and
/// only if they agree we unpin it and remember that we did. Turning the setting back on pins it
/// again. Called only from the switches in Settings and the «mVoice готов» card, so restoring a
/// settings backup never touches the Dock.
///
/// The pin is changed the way the user would do it: the tile's own Dock menu, «Параметры →
/// Убрать из Dock / Оставить в Dock», pressed through Accessibility (mVoice has that permission
/// for dictation). The Dock does not restart, so nothing blinks and minimized windows stay put.
/// Without Accessibility we fall back to editing `persistent-apps` and restarting the Dock.
@MainActor
enum DockIconCleanup {
    /// Set when mVoice unpinned its own tile at the user's request. Holds the removed tile as a
    /// property list for the fallback path.
    static let removedPinKey = "DockPinRemovedByMVoice"

    static func showInDockChanged(to visible: Bool) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let bundleURL = Bundle.main.bundleURL
        // SettingsStore applies the activation policy after 0.5 s; act once the Dock has caught up.
        DispatchQueue.main.asyncAfter(deadline: .now() + (visible ? 1.2 : 0.7)) {
            guard SettingsStore.shared.showInDock == visible else { return }
            if visible {
                self.restoreRemovedPin(bundleID: bundleID, bundleURL: bundleURL)
            } else {
                self.offerToUnpin(bundleID: bundleID, bundleURL: bundleURL)
            }
        }
    }

    private static func offerToUnpin(bundleID: String, bundleURL: URL) {
        let pinned = DockTiles.read(DockTiles.pinnedKey)
        guard let found = DockTiles.find(in: pinned, bundleID: bundleID, bundleURL: bundleURL) else { return }

        let alert = NSAlert()
        alert.messageText = String(localized: "Убрать значок mVoice из Dock?")
        alert.informativeText = String(localized: "Значок закреплён в Dock, поэтому остаётся там, даже когда mVoice только в строке меню. Если снова включить «Показывать в Dock», значок вернётся.")
        alert.addButton(withTitle: String(localized: "Убрать из Dock"))
        alert.addButton(withTitle: String(localized: "Оставить"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else {
            DebugLogger.shared.info("User kept the pinned Dock icon", source: "DockIconCleanup")
            return
        }

        let saved: [String: Any] = ["index": found.index, "tile": found.tile]
        let data = (try? PropertyListSerialization.data(fromPropertyList: saved, format: .binary, options: 0)) ?? Data()
        UserDefaults.standard.set(data, forKey: self.removedPinKey)

        DispatchQueue.global(qos: .userInitiated).async {
            let viaMenu = DockTileMenu.setPinned(false, bundleURL: bundleURL)
            DispatchQueue.main.async {
                if viaMenu {
                    DebugLogger.shared.info("Unpinned mVoice through the Dock menu", source: "DockIconCleanup")
                    return
                }
                let current = DockTiles.read(DockTiles.pinnedKey)
                guard let kept = DockTiles.removing(from: current, bundleID: bundleID, bundleURL: bundleURL),
                      DockTiles.write(kept, for: DockTiles.pinnedKey), DockTiles.restartDock()
                else {
                    DebugLogger.shared.warning("Could not unpin mVoice from the Dock", source: "DockIconCleanup")
                    return
                }
                DebugLogger.shared.info("Unpinned mVoice by editing Dock preferences", source: "DockIconCleanup")
            }
        }
    }

    private static func restoreRemovedPin(bundleID: String, bundleURL: URL) {
        guard let data = UserDefaults.standard.data(forKey: self.removedPinKey) else { return }
        UserDefaults.standard.removeObject(forKey: self.removedPinKey)
        guard DockTiles.find(in: DockTiles.read(DockTiles.pinnedKey), bundleID: bundleID, bundleURL: bundleURL) == nil else { return }

        DispatchQueue.global(qos: .userInitiated).async {
            let viaMenu = DockTileMenu.setPinned(true, bundleURL: bundleURL)
            DispatchQueue.main.async {
                if viaMenu {
                    DebugLogger.shared.info("Pinned mVoice back through the Dock menu", source: "DockIconCleanup")
                    return
                }
                guard let saved = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let tile = saved["tile"] as? [String: Any],
                      let index = saved["index"] as? Int,
                      let restored = DockTiles.restoring(tile, at: index, in: DockTiles.read(DockTiles.pinnedKey), bundleID: bundleID, bundleURL: bundleURL),
                      DockTiles.write(restored, for: DockTiles.pinnedKey), DockTiles.restartDock()
                else {
                    DebugLogger.shared.warning("Could not pin mVoice back to the Dock", source: "DockIconCleanup")
                    return
                }
                DebugLogger.shared.info("Pinned mVoice back by editing Dock preferences", source: "DockIconCleanup")
            }
        }
    }
}

/// Presses «Параметры → Оставить в Dock / Убрать из Dock» in a Dock tile's menu through Accessibility.
///
/// Matched by structure, not by localized titles: the tile is found by its `AXURL`, «Параметры»
/// is the only item of the tile menu with a submenu, and the pin switch is that submenu's first
/// item («Оставить в Dock» with ✓ while pinned, or «Убрать из Dock» on a pinned app that is not
/// running). Runs off the main thread; each step waits at most half a second.
enum DockTileMenu {
    static func setPinned(_ pinned: Bool, bundleURL: URL) -> Bool {
        guard AXIsProcessTrusted(),
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return false }
        let dockApp = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(dockApp, 1)

        guard let tile = self.waitFor({ self.tile(in: dockApp, bundleURL: bundleURL) }) else { return false }
        guard AXUIElementPerformAction(tile, kAXShowMenuAction as CFString) == .success else { return false }
        guard let menu = self.waitFor({ self.children(tile).first { self.role($0) == kAXMenuRole } }) else { return false }

        let options = self.children(menu).first { item in
            self.role(item) == kAXMenuItemRole && self.children(item).contains { self.role($0) == kAXMenuRole }
        }
        guard let options,
              let submenu = self.children(options).first(where: { self.role($0) == kAXMenuRole }),
              let toggle = self.children(submenu).first(where: { self.role($0) == kAXMenuItemRole })
        else {
            self.cancel(menu)
            return false
        }

        let checked = (self.attribute(toggle, kAXMenuItemMarkCharAttribute) as? String)?.isEmpty == false
        // To pin, the app is running and unpinned: the item is «Оставить в Dock» without ✓.
        if pinned, checked {
            self.cancel(menu)
            return true
        }
        guard AXUIElementPerformAction(toggle, kAXPressAction as CFString) == .success else {
            self.cancel(menu)
            return false
        }
        if pinned { return true }
        // Unpinned and not running: the tile leaves the Dock.
        return self.waitFor({ self.tile(in: dockApp, bundleURL: bundleURL) == nil ? true : nil }) ?? false
    }

    private static func tile(in dockApp: AXUIElement, bundleURL: URL) -> AXUIElement? {
        let target = bundleURL.standardizedFileURL.path
        for list in self.children(dockApp) {
            for item in self.children(list) {
                guard let value = self.attribute(item, kAXURLAttribute) else { continue }
                let url = (value as? URL) ?? (value as? NSURL as URL?)
                if url?.standardizedFileURL.path == target { return item }
            }
        }
        return nil
    }

    private static func waitFor<T>(_ probe: () -> T?) -> T? {
        for _ in 0..<10 {
            if let value = probe() { return value }
            usleep(50_000)
        }
        return nil
    }

    private static func cancel(_ menu: AXUIElement) {
        AXUIElementPerformAction(menu, kAXCancelAction as CFString)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        self.attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func role(_ element: AXUIElement) -> String? {
        self.attribute(element, kAXRoleAttribute) as? String
    }
}
