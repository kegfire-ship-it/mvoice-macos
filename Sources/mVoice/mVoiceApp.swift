//
//  mvApp.swift
//  mVoice
//
//  Created by Barathwaj Anandan on 7/30/25.
//

import AppKit
import ApplicationServices
import SwiftUI

struct MVApp: App {
    @StateObject private var menuBarManager = MenuBarManager()
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var updater = MVUpdater.shared
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // Before anything reads a setting: values saved under pre-rename keys move to the new keys.
        SettingsKeyMigration.runOnce()
        // Before any speech model is touched: models of older builds move to mVoiceAudio/.
        AppDataMigration.prepareModelFolder()
        // mVoice: scroll bars float over content without a track and hide when not scrolling,
        // even if the system is set to always show them.
        UserDefaults.standard.set("WhenScrolling", forKey: "AppleShowScrollBars")
    }

    var body: some Scene {
        WindowGroup(id: "main") {
            self.applicationContent
        }
        .defaultSize(width: 1000, height: 700)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .appInfo) {
                if MVUpdater.isEnabled {
                    Button("Проверить обновления…") {
                        self.updater.checkForUpdates()
                    }
                    .disabled(!self.updater.canCheckForUpdates)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Настройки…") {
                    self.menuBarManager.openPreferencesFromUI()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Button("Find") {
                    NotificationCenter.default.post(name: .sidebarSearchFocusRequested, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            CommandGroup(replacing: .help) {}
        }
    }

    private var applicationContent: some View {
        AdaptiveAppTheme(accent: .mvGreen) {
            ContentView()
                .environmentObject(self.menuBarManager)
                // Resolve the singleton only when the normal application content branch is built.
                // The DEBUG C2 autorun branch returns Color.clear before this view is evaluated.
                .environmentObject(AppServices.shared)
        }
    }
}
