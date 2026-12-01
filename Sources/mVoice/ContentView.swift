//
//  ContentView.swift
//  mVoice
//
//  Created by Barathwaj Anandan on 7/30/25.
//

import AppKit
import AVFoundation
import Combine
import CoreAudio
import CoreGraphics
import Security
import SwiftUI

enum PrimaryDictationShortcutEdit: Hashable {
    case add
    case replace(Int)

    var replacementIndex: Int? {
        if case let .replace(index) = self { return index }
        return nil
    }
}

/// mVoice: a plain click while recording cancels it. If that click lands on the recording chip
/// itself, the chip's action (on mouse up) would start the same recording again: `isEcho` spots it.
enum ShortcutCaptureClick {
    @MainActor private static var cancelled: (target: ShortcutRecordingTarget, at: Date)?

    @MainActor static func markCancelled(_ target: ShortcutRecordingTarget?) {
        self.cancelled = target.map { ($0, Date()) }
    }

    @MainActor static func isEcho(_ target: ShortcutRecordingTarget) -> Bool {
        guard let cancelled, cancelled.target == target else { return false }
        self.cancelled = nil
        return Date().timeIntervalSince(cancelled.at) < 0.8
    }
}

enum ShortcutRecordingTarget: Hashable {
    case primaryDictation(PrimaryDictationShortcutEdit)
    case cancel
    case pasteLast
    case screenshot
    case screenshotSecond

    var isScreenshot: Bool { self == .screenshot || self == .screenshotSecond }

    var title: String {
        switch self {
        case .screenshot:
            return String(localized: "Скриншот зоны")
        case .screenshotSecond:
            return String(localized: "Скриншот зоны, второе сочетание")
        case .primaryDictation:
            return String(localized: "Диктовка")
        case .cancel:
            return String(localized: "Отмена записи")
        case .pasteLast:
            return String(localized: "Вставить последний текст")
        }
    }

    var enablesFeatureOnAssignment: Bool {
        switch self {
        case .pasteLast:
            return true
        case .primaryDictation, .cancel, .screenshot, .screenshotSecond:
            return false
        }
    }

    var allowsMouseShortcut: Bool {
        switch self {
        case .primaryDictation, .pasteLast, .screenshot, .screenshotSecond:
            return true
        case .cancel:
            return false
        }
    }

    var isPrimaryDictation: Bool {
        if case .primaryDictation = self { return true }
        return false
    }

    var primaryDictationReplacementIndex: Int? {
        if case let .primaryDictation(edit) = self {
            return edit.replacementIndex
        }
        return nil
    }
}

// MARK: - Minimal MVoiceAudio ASR Service (finalized text, macOS)

// swiftlint:disable type_body_length file_length
struct ContentView: View {
    init() {
        Self.forgetCollapsedSidebar()
    }

    /// mVoice opens with the sidebar shown. AppKit autosaves the sidebar's collapsed state
    /// ("NSSplitView Subview Frames …SidebarNavigationSplitView") and would reopen the window
    /// without it; drop that record before each main window builds its split view.
    private static func forgetCollapsedSidebar() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys
            where key.hasPrefix("NSSplitView Subview Frames") && key.contains("SidebarNavigationSplitView")
        {
            defaults.removeObject(forKey: key)
        }
    }

    private enum ActiveRecordingMode: String {
        case none
        case dictate
    }

    enum DictationOutputRoute: String {
        case normal
        case onboardingSandbox
        case historyOnly

        var savesHistory: Bool { self != .onboardingSandbox }
        var deliversText: Bool { self == .normal }
        var publishesEditorResult: Bool { self != .historyOnly }
    }

    @EnvironmentObject private var appServices: AppServices
    @StateObject private var mouseTracker = MousePositionTracker()
    @EnvironmentObject private var menuBarManager: MenuBarManager
    @ObservedObject private var settings = SettingsStore.shared
    /// Interface language: a switch redraws the window in place (sidebar and pages are rebuilt).
    @ObservedObject private var language = AppLanguageObserver.shared

    /// Computed properties to access shared services from AppServices container
    /// This maintains backward compatibility with the existing code while
    /// removing the duplicate service instances that cause startup crashes.
    private var asr: ASRService {
        return self.appServices.asr
    }

    private var audioObserver: AudioHardwareObserver {
        self.appServices.audioObserver
    }

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    @State private var hotkeyManager: GlobalHotkeyManager? = nil
    @State private var hotkeyManagerInitialized: Bool = false
    @State private var processingDictationLifecycleID: UInt64?
    @State private var cancelledOutputLifecycleID: UInt64?
    @State private var isSavingCancelledRecording = false

    @State private var appear = false
    @State private var accessibilityEnabled = false
    @State private var primaryDictationShortcuts: [HotkeyShortcut] = SettingsStore.shared.primaryDictationShortcuts
    @State private var cancelRecordingHotkeyShortcut: HotkeyShortcut? = SettingsStore.shared.cancelRecordingHotkeyShortcut
    @State private var pasteLastTranscriptionHotkeyShortcut: HotkeyShortcut? = SettingsStore.shared.pasteLastTranscriptionHotkeyShortcut
    @State private var isPasteLastTranscriptionShortcutEnabled: Bool = SettingsStore.shared.pasteLastTranscriptionShortcutEnabled
    @State private var activeRecordingMode: ActiveRecordingMode = .none
    @State private var activeShortcutRecordingTarget: ShortcutRecordingTarget? = nil
    @State private var currentRecordingModifierKeyCodes: Set<UInt16> = []
    @State private var pendingModifierKeyCodes: Set<UInt16> = []
    @State private var pendingModifierFlags: NSEvent.ModifierFlags = []
    @State private var pendingModifierKeyCode: UInt16?
    @State private var pendingModifierOnly = false
    @State private var shortcutRecordingMessage: String? = nil
    @State private var shortcutCaptureMonitor: Any?
    @FocusState private var isTranscriptionFocused: Bool

    @State private var selectedSidebarItem: SidebarItem?
    @State private var previousSidebarItem: SidebarItem? = nil // Track previous for mode transitions
    @State private var settingsNavigation = SettingsNavigationState()
    @State private var settingsSearchScrollRequest = 0
    /// A settings row chosen from the sidebar search, highlighted like a settings
    /// search match until the user searches or leaves settings.
    @State private var settingsRevealTarget: SettingsSearchTarget?
    @ObservedObject private var appSearch = AppSearchService.shared
    @State private var isShowingFeedback = false
    @State private var isFeedbackButtonHovered = false
    /// Refused feedback reports: the sidebar button says so until they are retried or deleted.
    @ObservedObject private var feedbackOutbox = FeedbackOutbox.shared
    @State private var appSearchCursor: AppSearchHit.Target?
    /// A dictionary, vocabulary, punctuation or prompt row chosen from the sidebar
    /// search. The screen it belongs to opens that row and clears this.
    @State private var appSearchRevealTarget: AppSearchHit.Target?
    @State private var appSearchExpanded: Set<AppSearchKind> = []

    @State private var playgroundUsed: Bool = SettingsStore.shared.playgroundUsed
    @State private var recordingAppInfo: (name: String, bundleId: String, windowTitle: String)? = nil
    @State private var recordingPrecedingText: String = ""
    @State private var recordingFocusTarget: TypingService.CapturedFocusTarget? = nil

    // Audio Settings Tab State
    @State private var visualizerNoiseThreshold: Double = SettingsStore.shared.visualizerNoiseThreshold
    @State private var inputDevices: [AudioDevice.Device] = []
    @State private var outputDevices: [AudioDevice.Device] = []
    // Populated by gated audio initialization; querying Core Audio while SwiftUI
    // constructs this view can race AttributeGraph metadata processing.
    @State private var selectedInputUID: String = ""
    @State private var selectedOutputUID: String = SettingsStore.shared.preferredOutputDeviceUID ?? ""

    @State private var enableDebugLogs: Bool = SettingsStore.shared.enableDebugLogs
    @State private var hotkeyMode: HotkeyActivationMode = SettingsStore.shared.hotkeyMode
    @State private var copyToClipboard: Bool = SettingsStore.shared.copyTranscriptionToClipboard

    // Preferences Tab State
    @State private var launchAtStartup: Bool = SettingsStore.shared.launchAtStartup
    @State private var showInDock: Bool = SettingsStore.shared.showInDock
    @State private var showRestartPrompt: Bool = false
    @State private var didOpenAccessibilityPane: Bool = false
    private let accessibilityRestartFlagKey = "mVoice_AccessibilityRestartPending"
    private let hasAutoRestartedForAccessibilityKey = "mVoice_HasAutoRestartedForAccessibility"
    @State private var accessibilityPollingTask: Task<Void, Never>?
    @State private var accessibilityGuideRequestID: UUID?
    @State private var overlayLifecycleID: UInt64 = 0
    @State private var spokenSendAutoStopTask: Task<Void, Never>?
    @State private var spokenSendAutoStopTriggered = false
    @State private var spokenSendArming = SpokenSendArmingState()
    @State private var spokenSendCountdownStartedAt: TimeInterval?
    @State private var spokenSendLastVoiceActivityAt: TimeInterval = 0
    @State private var spokenSendVoiceActivityCancellable: AnyCancellable?

    private var isRecordingAnyShortcutCapture: Bool {
        self.activeShortcutRecordingTarget != nil
    }

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var toolbarTrailingInset: CGFloat = 80

    @ViewBuilder
    var body: some View {
        self.appBody
    }

    private var appBody: some View {
        let layout = AnyView(
            Group {
                if self.settings.shouldShowOnboarding {
                    self.onboardingOnlyView
                } else {
                    NavigationSplitView(columnVisibility: self.$columnVisibility) {
                        self.sidebarContent
                            .id(self.language.language)
                            .frame(minWidth: self.windowMetrics.sidebarWidth, maxWidth: self.windowMetrics.sidebarMaxWidth)
                            .navigationSplitViewColumnWidth(
                                min: self.windowMetrics.sidebarWidth,
                                ideal: self.windowMetrics.sidebarWidth,
                                max: self.windowMetrics.sidebarMaxWidth
                            )
                            .toolbar(removing: .sidebarToggle)
                    } detail: {
                        // The page never pushes the window wider: when the sidebar comes back,
                        // AppKit would otherwise grow the window by the whole sidebar width
                        // whenever a page's content minimum doesn't fit. Window minimums live in
                        // `windowSizing` (AppTheme.Metrics.Window), not in the pages.
                        self.detailView
                            .id(self.language.language)
                            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                            .onGeometryChange(for: CGFloat.self) { geometry in
                                (geometry.size.width * 0.1).rounded()
                            } action: { inset in
                                self.toolbarTrailingInset = inset
                            }
                    }
                    .navigationSplitViewStyle(.balanced)
                }
            }
        )

        let tracked = layout.withMouseTracking(self.mouseTracker)
        let env = tracked.environmentObject(self.mouseTracker)
        let nav = env.onChange(of: self.menuBarManager.requestedNavigationDestination) { _, destination in
            self.handleMenuBarNavigation(destination)
        }
        let sized = nav.mvWindowSizing(self.windowSizing)

        let observed = self.applyShortcutStateChanges(to: sized)
        let withToolbar = self.applyMainWindowToolbar(to: observed)

        return withToolbar
            .environment(\.mvToolbarTrailingInset, self.toolbarTrailingInset)
            .environment(\.locale, self.language.language.locale)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                self.refreshAccessibilityPermissionState()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openCustomDictionaryFromVoiceEngine)) { _ in
                self.navigateToApp(.customDictionary)
            }
            .onReceive(NotificationCenter.default.publisher(for: .appNavigationRequested)) { _ in
                self.handlePendingAppNavigation()
            }
            .onAppear {
                ReadyTipPresenter.shared.showIfForced(self.menuBarManager)
                MVUpdater.shared.attach(self.menuBarManager)
                MVSupportPrompt.shared.attach(self.menuBarManager)
            }
            #if DEBUG
            // Local UI diagnostics, same defaults gate as GlobalHotkeyManager+DebugTrigger.
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.toggleSidebar"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note) else { return }
                self.toggleSidebar()
            }
            // Payload: ru, en or system. Switches the interface language live, as the pickers do.
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.setLanguage"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note),
                      let preference = AppSlot.debugPayload(note).flatMap(AppLanguagePreference.init(rawValue:)) else { return }
                AppLanguage.switchTo(preference)
            }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.openSettings"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note) else { return }
                // Optional payload: a section name (general, dictation, shortcuts, snapshots),
                // or `textCard` to scroll to the «Показывать текст без поля ввода» row.
                if AppSlot.debugPayload(note) == "textCard" {
                    self.openSettings(SettingsSearchTarget.undeliveredTextCard.section)
                    self.settingsRevealTarget = .undeliveredTextCard
                    self.settingsSearchScrollRequest += 1
                } else if let section = AppSlot.debugPayload(note).flatMap(SettingsSection.init(rawValue:)) {
                    self.openSettings(section)
                } else {
                    self.menuBarManager.openPreferencesFromUI()
                }
            }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.closeSettings"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note) else { return }
                self.navigateToApp(.history)
            }
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.openModel"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note) else { return }
                self.selectedSidebarItem = .voiceEngine
            }
            // userInfo["screen"]: a SettingsSection raw value (general, dictation, shortcuts, snapshots),
            // or home / dictionary / model. Used to screenshot every screen in a test slot.
            .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("com.kegfire.mvoice.dev.navigate"))) { note in
                guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled"), AppSlot.acceptsDebugNotification(note),
                      let screen = note.userInfo?["screen"] as? String else { return }
                if let section = SettingsSection(rawValue: screen) {
                    self.openSettings(section)
                } else {
                    switch screen {
                    case "dictionary": self.navigateToApp(.customDictionary)
                    case "model": self.navigateToApp(.voiceEngine)
                    default: self.navigateToApp(.history)
                    }
                }
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .settingsBackupDidRestore)) { _ in
                self.reloadSettingsStateAfterBackupRestore()
            }
            .onReceive(self.asr.partialTranscriptionPublisher) { text in
                self.handleSpokenSendPartialTranscription(text)
            }
            .overlay(alignment: .center) {}
            .alert(
                self.asr.errorTitle,
                isPresented: Binding(
                    get: { self.asr.showError },
                    set: { self.asr.showError = $0 }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(self.asr.errorMessage)
            }
            .onChange(of: self.audioObserver.changeTick) { _, _ in
                // Hardware change detected → refresh device lists
                self.refreshDevices()

                if let sysOut = AudioDevice.getDefaultOutputDevice()?.uid {
                    self.selectedOutputUID = sysOut
                }
            }
            .onChange(of: self.audioObserver.inputAvailabilityTick) { _, _ in
                self.refreshInputDevices()
            }
            .onDisappear {
                Task { await self.asr.stopWithoutTranscription() }
                // Note: Overlay lifecycle is now managed by MenuBarManager
                // Note: NotchContentState handlers capture self (a struct value copy) and are
                // intentionally kept alive so the overlay remains fully functional when the
                // settings window is closed. No retain cycle risk since ContentView is a value type.

                // Stop accessibility polling
                self.finishAccessibilityPermissionFlow()
                self.removeShortcutCaptureMonitor()
                SystemShortcuts.setSystemShortcutsPaused(false)
            }
            .onChange(of: self.primaryDictationShortcuts) { _, newValue in
                SettingsStore.shared.primaryDictationShortcuts = newValue
                let storedShortcuts = SettingsStore.shared.primaryDictationShortcuts
                if storedShortcuts != newValue {
                    self.primaryDictationShortcuts = storedShortcuts
                    return
                }

                let display = storedShortcuts.map(\.displayString).joined(separator: ", ")
                DebugLogger.shared.debug("Primary dictation shortcuts changed to \(display)", source: "ContentView")
                self.hotkeyManager?.updatePrimaryShortcuts(storedShortcuts)

                // Update initialization status after shortcut change
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.hotkeyManagerInitialized = self.hotkeyManager?.validateEventTapHealth() ?? false
                    DebugLogger.shared.debug(
                        "Hotkey manager initialized: \(self.hotkeyManagerInitialized)",
                        source: "ContentView"
                    )
                }
            }
            .onChange(of: self.selectedSidebarItem) { _, newValue in
                self.handleModeTransition(from: self.previousSidebarItem, to: newValue)
                self.previousSidebarItem = newValue
            }
    }

    private func applyShortcutStateChanges<Content: View>(to view: Content) -> some View {
        view
            .onAppear {
                self.handleContentAppear()
            }
            .onChange(of: self.accessibilityEnabled) { _, enabled in
                if enabled {
                    self.finishAccessibilityPermissionFlow()
                }

                if enabled && self.hotkeyManager != nil && !self.hotkeyManagerInitialized {
                    DebugLogger.shared.debug("Accessibility enabled, reinitializing hotkey manager", source: "ContentView")
                    self.hotkeyManager?.reinitialize()
                }
            }
            .onChange(of: self.activeShortcutRecordingTarget) { _, newValue in
                if let newValue, ShortcutCaptureClick.isEcho(newValue) {
                    self.activeShortcutRecordingTarget = nil
                    return
                }
                // While recording, macOS shortcuts are paused so ⌘⇧4 or ⌘Space reach the recorder
                // (and get «Занято macOS») instead of taking a screenshot or opening Spotlight.
                SystemShortcuts.setSystemShortcutsPaused(newValue != nil)
                self.hotkeyManager?.resetModifierOnlyShortcutTracking()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                // Leaving the app ends recording, so system shortcuts never stay paused elsewhere.
                if self.activeShortcutRecordingTarget != nil { self.clearShortcutRecordingMode() }
            }
            .onChange(of: self.cancelRecordingHotkeyShortcut) { _, newValue in
                SettingsStore.shared.cancelRecordingHotkeyShortcut = newValue
            }
            .onChange(of: self.pasteLastTranscriptionHotkeyShortcut) { _, newValue in
                SettingsStore.shared.pasteLastTranscriptionHotkeyShortcut = newValue
                self.hotkeyManager?.refreshMouseShortcutTapIfNeeded()
            }
            .onChange(of: self.isPasteLastTranscriptionShortcutEnabled) { newValue in
                self.handlePasteLastTranscriptionShortcutEnabledChange(newValue)
            }
    }

    private func handlePasteLastTranscriptionShortcutEnabledChange(_ isEnabled: Bool) {
        SettingsStore.shared.pasteLastTranscriptionShortcutEnabled = isEnabled
        self.hotkeyManager?.refreshMouseShortcutTapIfNeeded()
        if !isEnabled, self.activeShortcutRecordingTarget == .pasteLast {
            self.clearShortcutRecordingMode()
        }
    }

    private func handleContentAppear() {
        self.appear = true
        self.refreshAccessibilityPermissionState()

        Task {
            await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
        }

        self.handleMenuBarNavigation(self.menuBarManager.requestedNavigationDestination)
        if UserDefaults.standard.bool(forKey: self.accessibilityRestartFlagKey) {
            UserDefaults.standard.set(false, forKey: self.accessibilityRestartFlagKey)
            self.showRestartPrompt = false
        }

        if self.accessibilityEnabled {
            self.finishAccessibilityPermissionFlow()
        }

        if self.selectedSidebarItem == nil, !self.settingsNavigation.isPresented {
            self.selectedSidebarItem = .history
        }
        self.handlePendingAppNavigation()

        if !self.accessibilityEnabled {
            UserDefaults.standard.set(false, forKey: self.hasAutoRestartedForAccessibilityKey)
        }

        self.menuBarManager.initializeMenuBar()
        self.scheduleDelayedAudioInitialization()
        self.startAccessibilityPolling()
        self.initializeHotkeyManagerIfNeeded()

        Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await self.preloadASRModel()
        }

        self.installShortcutCaptureMonitor()
    }

    private func scheduleDelayedAudioInitialization() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            DebugLogger.shared.info("🚦 Startup delay complete, signaling UI ready...", source: "ContentView")
            self.appServices.signalUIReady()
            Task { @MainActor in
                await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
                await AudioStartupGate.shared.waitUntilOpen()

                DebugLogger.shared.info("🔊 Starting gated audio initialization...", source: "ContentView")
                self.audioObserver.startObserving()
                await self.asr.initialize()
                self.menuBarManager.configure(asrService: self.appServices.asr)
                self.refreshDevices()

                if self.selectedOutputUID.isEmpty, let defOut = AudioDevice.getDefaultOutputDevice()?.uid {
                    self.selectedOutputUID = defOut
                }

                if let prefOut = SettingsStore.shared.preferredOutputDeviceUID,
                   !prefOut.isEmpty,
                   outputDevices.first(where: { $0.uid == prefOut }) != nil
                {
                    self.selectedOutputUID = prefOut
                }

                DebugLogger.shared.info("✅ Audio subsystems initialized", source: "ContentView")
            }
        }
    }

    private func installShortcutCaptureMonitor() {
        self.removeShortcutCaptureMonitor()
        self.shortcutCaptureMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { event in
            self.handleShortcutCaptureEvent(event)
        }
    }

    private func removeShortcutCaptureMonitor() {
        guard let monitor = self.shortcutCaptureMonitor else { return }
        NSEvent.removeMonitor(monitor)
        self.shortcutCaptureMonitor = nil
    }

    private func handleShortcutCaptureEvent(_ event: NSEvent) -> NSEvent? {
        let eventModifiers = event.modifierFlags.intersection(HotkeyShortcut.shortcutModifierMask)
        let isRecordingAnyShortcut = self.isRecordingAnyShortcutCapture
        let recordingTarget = self.activeShortcutRecordingTarget

        if event.type == .keyDown {
            return self.handleShortcutKeyDownEvent(event, modifiers: eventModifiers, isRecordingAnyShortcut: isRecordingAnyShortcut, recordingTarget: recordingTarget)
        } else if event.type == .flagsChanged {
            return self.handleShortcutFlagsChangedEvent(event, modifiers: eventModifiers.intersection(HotkeyShortcut.relevantModifierMask), isRecordingAnyShortcut: isRecordingAnyShortcut, recordingTarget: recordingTarget)
        } else if event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown {
            return self.handleShortcutMouseDownEvent(event, modifiers: eventModifiers, isRecordingAnyShortcut: isRecordingAnyShortcut, recordingTarget: recordingTarget)
        }

        return event
    }

    private func handleShortcutKeyDownEvent(
        _ event: NSEvent,
        modifiers eventModifiers: NSEvent.ModifierFlags,
        isRecordingAnyShortcut: Bool,
        recordingTarget: ShortcutRecordingTarget?
    ) -> NSEvent? {
        guard isRecordingAnyShortcut else {
            if self.cancelRecordingHotkeyShortcut?.matches(keyCode: event.keyCode, modifiers: eventModifiers) == true,
               self.handleCancelShortcut()
            {
                return nil
            }
            self.shortcutRecordingMessage = nil
            self.resetPendingShortcutState()
            return event
        }

        let keyCode = event.keyCode
        if keyCode == 53, eventModifiers.isEmpty, recordingTarget != .cancel {
            DebugLogger.shared.debug("NSEvent monitor: Escape pressed, cancelling shortcut recording", source: "ContentView")
            self.clearShortcutRecordingMode()
            return nil
        }

        let newShortcut = HotkeyShortcut(keyCode: keyCode, modifierFlags: eventModifiers)
        if recordingTarget != .cancel, recordingTarget != .pasteLast, newShortcut.requiresModifierForRecording {
            self.shortcutRecordingMessage = String(localized: "Добавьте модификатор (⌘, ⌥, ⌃ или ⇧), иначе клавиша перестанет печатать")
            self.resetPendingShortcutState()
            return nil
        }
        DebugLogger.shared.debug("NSEvent monitor: Recording new shortcut: \(newShortcut.displayString)", source: "ContentView")

        if let recordingTarget,
           let conflictMessage = self.shortcutConflictMessage(for: newShortcut, target: recordingTarget)
        {
            self.shortcutRecordingMessage = conflictMessage
            self.resetPendingShortcutState()
            DebugLogger.shared.debug("NSEvent monitor: Shortcut conflict while recording: \(conflictMessage)", source: "ContentView")
            return nil
        }

        self.shortcutRecordingMessage = nil
        if let recordingTarget {
            self.assignRecordedShortcut(newShortcut, to: recordingTarget)
        }
        self.resetPendingShortcutState()
        DebugLogger.shared.debug("NSEvent monitor: Finished recording shortcut", source: "ContentView")
        return nil
    }

    private func handleShortcutMouseDownEvent(
        _ event: NSEvent,
        modifiers eventModifiers: NSEvent.ModifierFlags,
        isRecordingAnyShortcut: Bool,
        recordingTarget: ShortcutRecordingTarget?
    ) -> NSEvent? {
        guard isRecordingAnyShortcut else {
            self.shortcutRecordingMessage = nil
            self.resetPendingShortcutState()
            return event
        }

        let newShortcut = HotkeyShortcut(mouseButton: event.buttonNumber, modifierFlags: eventModifiers)
        DebugLogger.shared.debug("NSEvent monitor: Recording new mouse shortcut: \(newShortcut.displayString)", source: "ContentView")

        // A plain click elsewhere (another chip, «Назад», «Дальше») ends recording and still works.
        if newShortcut.isUnmodifiedLeftOrRightClick {
            ShortcutCaptureClick.markCancelled(recordingTarget)
            self.clearShortcutRecordingMode()
            return event
        }

        if let recordingTarget,
           let conflictMessage = self.shortcutConflictMessage(for: newShortcut, target: recordingTarget)
        {
            self.shortcutRecordingMessage = conflictMessage
            self.resetPendingShortcutState()
            DebugLogger.shared.debug("NSEvent monitor: Mouse shortcut conflict while recording: \(conflictMessage)", source: "ContentView")
            return nil
        }

        self.shortcutRecordingMessage = nil
        if let recordingTarget {
            self.assignRecordedShortcut(newShortcut, to: recordingTarget)
        }
        self.resetPendingShortcutState()
        DebugLogger.shared.debug("NSEvent monitor: Finished recording mouse shortcut", source: "ContentView")
        return nil
    }

    private func handleShortcutFlagsChangedEvent(
        _ event: NSEvent,
        modifiers eventModifiers: NSEvent.ModifierFlags,
        isRecordingAnyShortcut: Bool,
        recordingTarget: ShortcutRecordingTarget?
    ) -> NSEvent? {
        guard isRecordingAnyShortcut else {
            self.shortcutRecordingMessage = nil
            self.resetPendingShortcutState()
            return event
        }

        let changedModifierFlag = HotkeyShortcut.modifierFlag(forKeyCode: event.keyCode)

        if eventModifiers.isEmpty {
            if self.pendingModifierOnly, let modifierKeyCode = pendingModifierKeyCode {
                let newShortcut = HotkeyShortcut(
                    keyCode: modifierKeyCode,
                    modifierFlags: self.pendingModifierFlags,
                    modifierKeyCodes: Array(self.pendingModifierKeyCodes)
                )
                DebugLogger.shared.debug("NSEvent monitor: Recording modifier-only shortcut: \(newShortcut.displayString)", source: "ContentView")

                if let recordingTarget,
                   let conflictMessage = self.shortcutConflictMessage(for: newShortcut, target: recordingTarget)
                {
                    self.shortcutRecordingMessage = conflictMessage
                    self.resetPendingShortcutState()
                    DebugLogger.shared.debug("NSEvent monitor: Modifier shortcut conflict while recording: \(conflictMessage)", source: "ContentView")
                    return nil
                }

                self.shortcutRecordingMessage = nil
                if let recordingTarget {
                    self.assignRecordedShortcut(newShortcut, to: recordingTarget)
                }
                self.resetPendingShortcutState()
                DebugLogger.shared.debug("NSEvent monitor: Finished recording modifier shortcut", source: "ContentView")
                return nil
            }

            self.resetPendingShortcutState()
            DebugLogger.shared.debug("NSEvent monitor: Modifiers released without recording, continuing to wait", source: "ContentView")
            return nil
        }

        if let changedModifierFlag {
            let isRelease = self.currentRecordingModifierKeyCodes.contains(event.keyCode)

            if isRelease {
                self.currentRecordingModifierKeyCodes.remove(event.keyCode)
            } else if eventModifiers.contains(changedModifierFlag) {
                self.currentRecordingModifierKeyCodes.insert(event.keyCode)
                self.pendingModifierKeyCodes.insert(event.keyCode)
                self.pendingModifierFlags = self.pendingModifierFlags.union(eventModifiers)
                self.pendingModifierKeyCode = event.keyCode
                self.pendingModifierOnly = true
                DebugLogger.shared.debug("NSEvent monitor: Modifier key pressed during recording, pending modifiers: \(self.pendingModifierFlags)", source: "ContentView")
            }
        }
        return nil
    }

    // MARK: - Analytics helpers

    private func currentTranscriptionModelInfo() -> (provider: String, model: String) {
        let selectedModel = SettingsStore.shared.selectedSpeechModel
        return (
            provider: selectedModel.provider.rawValue.lowercased(),
            model: selectedModel.rawValue
        )
    }

    /// Counts a dictation, its seconds of speech and its number of words (never the words).
    private func recordDictationUsage(text: String, cancelled: Bool, spokenSend: Bool) {
        let audioMilliseconds = self.asr.consumeLastCapturedAudioMilliseconds()
        if cancelled {
            AnalyticsService.shared.recordCancelledDictation()
            return
        }
        AnalyticsService.shared.recordUsage(
            mode: .dictation,
            transcriptionModel: self.settings.selectedSpeechModel.analyticsDescriptor,
            audioMilliseconds: audioMilliseconds,
            words: text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        )
        if spokenSend { AnalyticsService.shared.recordSpokenSend() }
    }

    // MARK: - Mode Transition Handler

    /// Centralized handler for sidebar mode transitions to ensure proper cleanup and state management
    private func handleModeTransition(from oldValue: SidebarItem?, to newValue: SidebarItem?) {
        DebugLogger.shared.debug("Mode transition: \(String(describing: oldValue)) → \(String(describing: newValue))", source: "ContentView")

        if oldValue != newValue {
            self.clearShortcutRecordingMode()
            if let newValue { AnalyticsService.shared.recordScreen(newValue) }
        }

        // Set up state for the new mode
        if let new = newValue {
            switch new {
            default:
                // For all other views, set to dictation mode
                self.menuBarManager.setOverlayMode(.dictation)
            }
        } else {
            // If newValue is nil, default to dictation
            self.menuBarManager.setOverlayMode(.dictation)
        }
    }

    @MainActor
    private func handleMenuBarNavigation(_ destination: MenuBarNavigationDestination?) {
        guard let destination else { return }
        guard !self.settings.shouldShowOnboarding else { return }

        switch destination {
        case .customDictionary:
            self.navigateToApp(.customDictionary)
        case .microphoneSettings:
            self.openSettings(.dictation)
        case .settings:
            self.openSettings(.general)
        case .preferences:
            self.openSettings(.general)
        }
    }

    private func handlePendingAppNavigation() {
        guard let destination = AppNavigationRouter.shared.consumePendingDestination() else { return }

        switch destination {
        case .history:
            self.navigateToApp(.history)
        case .dictationShortcuts:
            self.openSettings(.shortcuts)
        }
    }

    private func navigateToApp(_ destination: SidebarItem) {
        self.clearShortcutRecordingMode()
        self.resetSettingsSearch()
        self.settingsNavigation.leaveForApp()
        self.selectedSidebarItem = destination
    }

    private func openSettings(_ section: SettingsSection) {
        self.clearShortcutRecordingMode()
        self.resetSettingsSearch()
        self.settingsNavigation.present(section)
        AnalyticsService.shared.recordSettingsTab(section)
    }

    /// From the keycaps on Главная: Клавиши opens and that shortcut's row blinks.
    private func editDictationShortcut(_ index: Int) {
        self.openSettings(.shortcuts)
        RowFlash.shared.flash(RowFlash.shortcutKey(index))
    }

    /// From the model switch on Главная: «Модель» opens and that model's row blinks.
    private func showModel(_ model: SettingsStore.SpeechModel) {
        self.selectedSidebarItem = .voiceEngine
        RowFlash.shared.flash(RowFlash.modelKey(model.id))
    }

    private func resetSettingsSearch() {
        self.settingsRevealTarget = nil
        self.settingsSearchScrollRequest += 1
    }

    private func resetPendingShortcutState() {
        self.currentRecordingModifierKeyCodes = []
        self.pendingModifierKeyCodes = []
        self.pendingModifierFlags = []
        self.pendingModifierKeyCode = nil
        self.pendingModifierOnly = false
    }

    func shortcutConflictMessage(for shortcut: HotkeyShortcut, target: ShortcutRecordingTarget) -> String? {
        if target.isScreenshot {
            return self.screenshotShortcutConflictMessage(for: shortcut, target: target)
        }
        // Checked even while the screenshot is off: turning it on later must not wake a clash.
        if ScreenshotRegionService.shortcuts.contains(where: { $0.hasSameTrigger(as: shortcut) }) {
            return String(localized: "Уже занято скриншотом зоны")
        }
        if let owner = SystemShortcuts.owner(of: shortcut) {
            return String(localized: "Занято macOS: \(owner)")
        }
        if target == .cancel, shortcut.isModifierOnlyShortcut {
            return String(localized: "Одна клавиша-модификатор не подходит для отмены. Добавьте обычную клавишу")
        }
        if shortcut.isMouseShortcut {
            guard target.allowsMouseShortcut else {
                return String(localized: "Кнопку мыши можно назначить только диктовке и вставке последнего текста")
            }

            if shortcut.isUnmodifiedLeftOrRightClick {
                return String(localized: "Добавьте к кнопке мыши модификатор")
            }
        }

        let replacingPrimaryIndex = target.primaryDictationReplacementIndex
        for (index, configuredShortcut) in self.primaryDictationShortcuts.enumerated() where replacingPrimaryIndex != index {
            if configuredShortcut.hasSameTrigger(as: shortcut) {
                return String(localized: "Уже занято диктовкой")
            }
            if shortcut.conflictsWith(configuredShortcut) {
                return String(localized: "Пересекается с клавишей диктовки, возьмите другой модификатор")
            }
        }

        var configuredShortcuts: [(ShortcutRecordingTarget, HotkeyShortcut)] = []
        if self.isPasteLastTranscriptionShortcutEnabled, let shortcut = self.pasteLastTranscriptionHotkeyShortcut {
            configuredShortcuts.append((.pasteLast, shortcut))
        }
        if let shortcut = self.cancelRecordingHotkeyShortcut {
            configuredShortcuts.append((.cancel, shortcut))
        }

        for (otherTarget, configuredShortcut) in configuredShortcuts where otherTarget != target {
            if configuredShortcut.hasSameTrigger(as: shortcut) {
                return String(localized: "Уже занято: \(otherTarget.title)")
            }
            if shortcut.conflictsWith(configuredShortcut) {
                return String(localized: "Пересекается с «\(otherTarget.title)», возьмите другой модификатор")
            }
        }

        return nil
    }

    /// The screenshot only has to differ from the other triggers: it is held with the mouse
    /// or arms a frame, so a shared modifier with a modifier-only dictation key is fine.
    private func screenshotShortcutConflictMessage(for shortcut: HotkeyShortcut, target: ShortcutRecordingTarget) -> String? {
        if shortcut.isModifierOnlyShortcut {
            return String(localized: "Нужна обычная клавиша или кнопка мыши, не только модификатор")
        }
        if shortcut.isMouseShortcut, shortcut.relevantModifierFlags.isEmpty {
            return String(localized: "Добавьте к кнопке мыши модификатор, иначе обычные клики перестанут работать")
        }
        if !shortcut.isMouseShortcut, shortcut.relevantModifierFlags.isEmpty {
            return String(localized: "Добавьте модификатор (⌘, ⌥, ⌃ или ⇧), иначе клавиша перестанет печатать")
        }
        var others: [HotkeyShortcut] = self.primaryDictationShortcuts
        if self.isPasteLastTranscriptionShortcutEnabled, let other = self.pasteLastTranscriptionHotkeyShortcut { others.append(other) }
        if let other = self.cancelRecordingHotkeyShortcut { others.append(other) }
        if target == .screenshot, let other = ScreenshotRegionService.secondShortcut { others.append(other) }
        if target == .screenshotSecond { others.append(ScreenshotRegionService.shortcut) }
        if self.primaryDictationShortcuts.contains(where: { $0.hasSameTrigger(as: shortcut) }) {
            return String(localized: "Уже занято диктовкой")
        }
        if others.contains(where: { $0.hasSameTrigger(as: shortcut) }) {
            return String(localized: "Это сочетание уже занято")
        }
        if let owner = SystemShortcuts.owner(of: shortcut) {
            return String(localized: "Занято macOS: \(owner)")
        }
        return nil
    }

    private func assignRecordedShortcut(_ shortcut: HotkeyShortcut, to target: ShortcutRecordingTarget) {
        self.applyRecordedShortcut(shortcut, to: target)
        if target.enablesFeatureOnAssignment {
            self.setShortcutTargetEnabled(true, for: target)
        }
        self.setShortcutRecording(false, for: target)
    }

    private func applyRecordedShortcut(_ shortcut: HotkeyShortcut, to target: ShortcutRecordingTarget) {
        switch target {
        case let .primaryDictation(edit):
            self.applyPrimaryDictationShortcut(shortcut, edit: edit)
        case .cancel:
            self.cancelRecordingHotkeyShortcut = shortcut
            SettingsStore.shared.cancelRecordingHotkeyShortcut = shortcut
        case .pasteLast:
            // The hotkey manager reads this shortcut directly from SettingsStore, so no manager update is needed.
            self.pasteLastTranscriptionHotkeyShortcut = shortcut
            SettingsStore.shared.pasteLastTranscriptionHotkeyShortcut = shortcut
        case .screenshot:
            ScreenshotRegionService.shortcut = shortcut
        case .screenshotSecond:
            ScreenshotRegionService.secondShortcut = shortcut
        }
    }

    private func applyPrimaryDictationShortcut(_ shortcut: HotkeyShortcut, edit: PrimaryDictationShortcutEdit) {
        var shortcuts = self.primaryDictationShortcuts
        switch edit {
        case .add:
            shortcuts.append(shortcut)
        case let .replace(index):
            if shortcuts.indices.contains(index) {
                shortcuts[index] = shortcut
            } else {
                shortcuts.append(shortcut)
            }
        }
        self.primaryDictationShortcuts = shortcuts
    }

    private func setShortcutTargetEnabled(_ enabled: Bool, for target: ShortcutRecordingTarget) {
        switch target {
        case .pasteLast:
            self.isPasteLastTranscriptionShortcutEnabled = enabled
            SettingsStore.shared.pasteLastTranscriptionShortcutEnabled = enabled
        case .primaryDictation, .cancel, .screenshot, .screenshotSecond:
            break
        }
    }

    private func setShortcutRecording(_ isRecording: Bool, for target: ShortcutRecordingTarget) {
        if isRecording {
            self.activeShortcutRecordingTarget = target
        } else if self.activeShortcutRecordingTarget == target {
            self.activeShortcutRecordingTarget = nil
        }
    }

    private func clearShortcutRecordingMode() {
        self.activeShortcutRecordingTarget = nil
        self.shortcutRecordingMessage = nil
        self.resetPendingShortcutState()
    }

    private var sidebarContent: some View {
        self.appSidebarView
            .tint(self.theme.palette.accent)
    }

    private var appSidebarView: some View {
        VStack(spacing: 0) {
            SidebarSearchField(
                text: self.$appSearch.query,
                placeholder: String(localized: "Поиск"),
                isActive: true,
                onCommand: self.handleAppSearchCommand
            )
            .padding(.horizontal, self.theme.metrics.spacing.md)
            .padding(.top, self.theme.metrics.spacing.sm)
            .padding(.bottom, self.theme.metrics.spacing.sm)

            Group {
                if self.isAppSearchActive {
                    AppSearchResultsView(
                        service: self.appSearch,
                        cursor: self.$appSearchCursor,
                        expanded: self.$appSearchExpanded,
                        open: self.open(searchHit:)
                    )
                } else {
                    self.appSidebarSections
                }
            }
            .frame(maxHeight: .infinity)
            .clipped()

            self.feedbackSidebarButton
                .padding(.horizontal, self.theme.metrics.spacing.md)
                .padding(.bottom, self.theme.metrics.spacing.md)
        }
        .sheet(isPresented: self.$isShowingFeedback) {
            FeedbackSheet()
        }
        .onChange(of: self.appSearch.groups) {
            self.appSearchCursor = nil
            self.appSearchExpanded = []
        }
    }

    /// «Отправить отзыв» and the app version, pinned to the bottom of the sidebar.
    private var feedbackSidebarButton: some View {
        Button {
            self.isShowingFeedback = true
        } label: {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                Text("Отправить отзыв")
                    .font(self.theme.typography.sidebarItem)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 4)
                // Both labels share one slot so the row keeps its layout when the state changes.
                ZStack(alignment: .trailing) {
                    Text(FeedbackSystemInfo.appVersion)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .opacity(self.feedbackOutbox.rejected.isEmpty ? 1 : 0)
                    Text("Не отправлен")
                        .foregroundStyle(Color.orange)
                        .opacity(self.feedbackOutbox.rejected.isEmpty ? 0 : 1)
                }
                .font(.system(size: 12))
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(self.isFeedbackButtonHovered ? 0.1 : 0.06))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { self.isFeedbackButtonHovered = $0 }
        .accessibilityLabel(self.feedbackOutbox.rejected.isEmpty ? String(localized: "Отправить отзыв") : String(localized: "Отправить отзыв, один отзыв не отправлен"))
        .help("Версия \(FeedbackSystemInfo.appVersion) (\(FeedbackSystemInfo.appBuild))")
    }

    private var isAppSearchActive: Bool {
        !self.appSearch.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var appSidebarSections: some View {
        // mVoice: plain buttons instead of a List selection, so only our pill highlights a row.
        List {
            self.sidebarNavigationLink(.history, title: String(localized: "Главная"), systemImage: "house")
            self.sidebarNavigationLink(.customDictionary, title: String(localized: "Словарь"), systemImage: "character.book.closed")

            // Settings sections sit right in the app menu, after a small gap, no header.
            ForEach(SettingsSection.allCases) { section in
                self.sidebarRow(
                    title: section.title,
                    systemImage: section.systemImage,
                    // «Модель» left the menu for a card on Основные; its page keeps Основные lit.
                    isSelected: self.settingsNavigation.selectedSection == section
                        || (section == .general && !self.settingsNavigation.isPresented
                            && self.selectedSidebarItem == .voiceEngine)
                ) {
                    self.showSettingsSection(section)
                }
                .padding(.top, section == SettingsSection.allCases.first ? 12 : 0)
            }
        }
        .listStyle(.sidebar)
        .accentColor(self.theme.palette.accent)
        .animation(nil, value: self.selectedSidebarItem)
        .animation(nil, value: self.settingsNavigation.selectedSection)
    }

    // MARK: - App search

    /// Up and Down move the cursor through the visible rows, Return opens the
    /// cursor or the first row. Anything else is left to the field.
    private func handleAppSearchCommand(_ selector: Selector) -> Bool {
        let hits = AppSearchResultsView.visibleHits(self.appSearch.groups, expanded: self.appSearchExpanded)
        guard !hits.isEmpty else { return false }
        let position = hits.firstIndex { $0.target == self.appSearchCursor }
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            self.appSearchCursor = hits[min((position ?? -1) + 1, hits.count - 1)].target
        case #selector(NSResponder.moveUp(_:)):
            self.appSearchCursor = hits[max((position ?? hits.count) - 1, 0)].target
        case #selector(NSResponder.insertNewline(_:)):
            self.open(searchHit: hits[position ?? 0])
        default:
            return false
        }
        return true
    }

    private func open(searchHit hit: AppSearchHit) {
        switch hit.target {
        case let .history(id):
            TranscriptionHistoryStore.shared.selectEntryFromSearch(id: id)
            self.navigateToApp(.history)
        case .dictionaryEntry, .vocabulary, .punctuation:
            self.appSearchRevealTarget = hit.target
            self.navigateToApp(.customDictionary)
        case let .settings(target):
            self.openSettings(target.section)
            self.settingsRevealTarget = target
        }
        self.appSearch.query = ""
    }

    private func showSettingsSection(_ section: SettingsSection) {
        if self.settingsNavigation.isPresented {
            self.selectSettingsSection(section)
        } else {
            self.openSettings(section)
        }
        self.dropIdleSearchFocus()
    }

    /// When a settings page replaces the app page, AppKit hands keyboard focus to the
    /// next key view, which is «Поиск»: a caret would blink there unasked. Empty field only.
    private func dropIdleSearchFocus() {
        DispatchQueue.main.async {
            guard let window = NSApp.keyWindow,
                  let editor = window.firstResponder as? NSTextView,
                  SidebarSearchField.owns(editor, in: window),
                  editor.string.isEmpty
            else { return }
            window.makeFirstResponder(nil)
        }
    }

    private func selectSettingsSection(_ section: SettingsSection) {
        guard self.settingsNavigation.selectedSection != section else { return }
        if self.settingsNavigation.isLeaving(.shortcuts, for: section) {
            self.clearShortcutRecordingMode()
        }
        self.settingsNavigation.selectedSection = section
        AnalyticsService.shared.recordSettingsTab(section)
        self.settingsSearchScrollRequest += 1
    }

    /// Global «Поиск» opens a section and highlights one row; nothing else filters settings now.
    private var settingsSearchResults: [SettingsSearchResult] {
        guard let target = self.settingsRevealTarget else { return [] }
        return [SettingsSearchResult(target: target, score: 0)]
    }

    private var modeTransitionAnimation: Animation {
        let duration = self.settingsNavigation.isPresented ? 0.16 : 0.1
        return self.accessibilityReduceMotion
            ? .easeOut(duration: 0.08)
            : .snappy(duration: duration, extraBounce: 0)
    }

    private func sidebarNavigationLink(_ item: SidebarItem, title: String, systemImage: String) -> some View {
        self.sidebarRow(
            title: title,
            systemImage: systemImage,
            isSelected: !self.settingsNavigation.isPresented && self.selectedSidebarItem == item
        ) {
            if self.settingsNavigation.isPresented {
                self.navigateToApp(item)
            } else if self.selectedSidebarItem != item {
                self.selectedSidebarItem = item
            }
        }
    }

    private func sidebarRow(
        title: String,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: self.theme.metrics.spacing.sm) {
                Image(nsImage: SidebarSymbolCache.image(named: systemImage))
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(isSelected ? Color.white.opacity(0.9) : Color.secondary)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)

                Text(title)
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
            }
            .font(self.theme.typography.sidebarItem)
            .padding(.vertical, self.theme.metrics.spacing.xs / 2)
            .padding(.leading, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .sidebarOptionHover(
            isSelected: isSelected,
            reduceMotion: self.accessibilityReduceMotion
        )
    }

    private var detailView: some View {
        ZStack {
            WindowGlassBackground()
                .ignoresSafeArea()

            // Preserve the app destination so Back never waits on expensive detail initialization.
            self.appDetailContent
                .environment(\.mvPageToolbarVisible, self.pagePresentation.showsPageActions)
                .opacity(self.settingsNavigation.isPresented ? 0 : 1)
                .offset(x: self.settingsNavigation.isPresented ? -6 : 0)
                .allowsHitTesting(!self.settingsNavigation.isPresented)
                .accessibilityHidden(self.settingsNavigation.isPresented)

            if self.settingsNavigation.isPresented {
                self.preferencesView
                    .transition(self.settingsDetailTransition)
            }
        }
        // Switches, segments and keycaps pick up the violet of «Тонированное».
        .environment(\.mvTintedGlass, self.settings.windowGlass == .tinted)
        .animation(self.modeTransitionAnimation, value: self.settingsNavigation.isPresented)
        .navigationTitle(self.pagePresentation.title)
    }

    private var pagePresentation: AppPagePresentation {
        AppPagePresentation(destination: self.selectedSidebarItem, settings: self.settingsNavigation)
    }

    private var settingsDetailTransition: AnyTransition {
        if self.accessibilityReduceMotion {
            return .opacity
        }
        return .offset(x: 8).combined(with: .opacity)
    }

    private var appDetailContent: AnyView {
        switch self.selectedSidebarItem ?? .history {
        case .voiceEngine:
            return AnyView(VoiceEngineSettingsScreen(
                appServices: self.appServices,
                theme: self.theme
            ))
        case .customDictionary:
            return AnyView(CustomDictionaryView(revealTarget: self.$appSearchRevealTarget))
        case .history:
            return AnyView(TranscriptionHistoryView(
                onEditShortcut: { self.editDictationShortcut($0) },
                onShowModel: { self.showModel($0) },
                activeShortcutRecordingTarget: self.$activeShortcutRecordingTarget,
                shortcutRecordingMessage: self.$shortcutRecordingMessage
            ).task {
                await AudioStartupGate.shared.scheduleOpenAfterInitialUISettled()
                await AudioStartupGate.shared.waitUntilOpen()
                guard !Task.isCancelled else { return }
                self.asr.micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                await self.asr.checkIfModelsExistAsync()
            })
        }
    }

    private var onboardingOnlyView: some View {
        // mVoice: own five-step setup (MVOnboardingView); the old mVoice flow is no longer shown.
        MVOnboardingView(
            currentStep: Binding(
                get: { self.settings.onboardingCurrentStep },
                set: { self.settings.onboardingCurrentStep = $0 }
            ),
            accessibilityEnabled: self.accessibilityEnabled,
            openAccessibilitySettings: self.openAccessibilitySettings,
            activeShortcutRecordingTarget: self.$activeShortcutRecordingTarget,
            shortcutRecordingMessage: self.$shortcutRecordingMessage,
            finish: { self.completeOnboardingIfPossible() }
        )
        .environmentObject(self.appServices)
        // SwiftUI derives the window's minimum size from the content. Without a minimum width
        // the text column shrinks to the 96 pt drop, every text wraps word by word, and the
        // minimum height grows to ~4000 pt: on first launch the window opens taller than the screen.
        .frame(minWidth: self.windowMetrics.onboardingMinWidth, minHeight: self.windowMetrics.onboardingMinHeight)
        .ignoresSafeArea(.container, edges: .top)
    }

    private func toggleSidebar() {
        withAnimation(self.accessibilityReduceMotion ? nil : .easeInOut(duration: 0.2)) {
            self.columnVisibility = self.columnVisibility == .detailOnly ? .all : .detailOnly
        }
    }

    private var windowMetrics: AppTheme.Metrics.Window {
        self.theme.metrics.window
    }

    private var windowSizing: MVWindowSizing {
        let window = self.windowMetrics
        if self.settings.shouldShowOnboarding {
            return .minimum(width: window.onboardingMinWidth, height: window.onboardingMinHeight)
        }
        // Let SwiftUI and the screen choose the upper size; a hard cap can
        // fight the hosting view's content bounds while switching pages.
        // mVoice: the minimum is the same with and without the sidebar, so toggling the
        // sidebar never resizes the window: hiding it widens the page, showing it narrows it.
        return .minimum(width: window.mainMinWidth, height: window.mainMinHeight)
    }

    @ViewBuilder
    private func applyMainWindowToolbar<Content: View>(to content: Content) -> some View {
        if self.settings.shouldShowOnboarding {
            content
        } else {
            content
                .toolbar {
                    // Keep one navigation control alive in both sidebar states. An overlay
                    // belongs to the sidebar content and shifts below AppKit-hosted title bars.
                    ToolbarItem(placement: .navigation) {
                        Button(action: self.toggleSidebar) {
                            Image(systemName: "sidebar.left")
                                .mvToolbarIcon()
                        }
                        .buttonStyle(.automatic)
                        .help(self.columnVisibility == .detailOnly ? String(localized: "Show sidebar") : String(localized: "Hide sidebar"))
                        .accessibilityLabel(self.columnVisibility == .detailOnly ? String(localized: "Show sidebar") : String(localized: "Hide sidebar"))
                    }
                    if self.showsThemeQuickSwitch {
                        if #available(macOS 26, *) {
                            ToolbarItem(placement: .primaryAction) { ThemeQuickSwitch() }
                                .sharedBackgroundVisibility(.hidden)
                        } else {
                            ToolbarItem(placement: .primaryAction) { ThemeQuickSwitch() }
                        }
                    }
                    if !self.hasPageToolbarActions {
                        MVToolbarEdgeSpace(width: self.showsThemeQuickSwitch ? 9 : self.toolbarTrailingInset)
                    }
                }
                .toolbar(removing: .sidebarToggle)
                // No band behind the toolbar: macOS otherwise lights the whole strip up on
                // hover / inactive window. Only the buttons keep their own hover.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
    }

    /// Theme switch lives only on Главная, top right.
    private var showsThemeQuickSwitch: Bool {
        !self.settingsNavigation.isPresented && self.selectedSidebarItem == .history
    }

    private var hasPageToolbarActions: Bool {
        guard !self.settingsNavigation.isPresented else { return false }
        // No screen adds its own toolbar actions now; the dictionary keeps them in the page.
        return false
    }

    // MARK: - Preferences View

    @ViewBuilder
    private var preferencesView: some View {
            SettingsView(
                selectedSection: self.settingsNavigation.selectedSection ?? .general,
                searchResults: self.settingsSearchResults,
                searchScrollRequest: self.settingsSearchScrollRequest,
                microphonePreferenceCoordinator: self.appServices.microphonePreferenceCoordinator,
                appear: self.$appear,
                visualizerNoiseThreshold: self.$visualizerNoiseThreshold,
                selectedInputUID: self.$selectedInputUID,
                selectedOutputUID: self.$selectedOutputUID,
                inputDevices: self.$inputDevices,
                outputDevices: self.$outputDevices,
                accessibilityEnabled: self.$accessibilityEnabled,
                primaryDictationShortcuts: self.$primaryDictationShortcuts,
                activeShortcutRecordingTarget: self.$activeShortcutRecordingTarget,
                shortcutRecordingMessage: self.$shortcutRecordingMessage,
                cancelRecordingShortcut: self.$cancelRecordingHotkeyShortcut,
                pasteLastTranscriptionShortcut: self.$pasteLastTranscriptionHotkeyShortcut,
                pasteLastTranscriptionShortcutEnabled: self.$isPasteLastTranscriptionShortcutEnabled,
                hotkeyManagerInitialized: self.$hotkeyManagerInitialized,
                hotkeyMode: self.$hotkeyMode,
                copyToClipboard: self.$copyToClipboard,
                hotkeyManager: self.hotkeyManager,
                menuBarManager: self.menuBarManager,
                startRecording: { _ = self.startRecording() },
                refreshDevices: self.refreshDevices,
                openAccessibilitySettings: self.openAccessibilitySettings,
                restartApp: self.restartApp,
                revealAppInFinder: self.revealAppInFinder,
                openApplicationsFolder: self.openApplicationsFolder
            )
    }

    // Audio settings merged into SettingsView

    private func refreshDevices() {
        // Query CoreAudio off the main thread — during device topology changes, synchronous
        // CoreAudio calls on main can deadlock while the HAL is still settling.
        DispatchQueue.global(qos: .userInitiated).async {
            let inputs = AudioDevice.listInputDevicesRefreshingLiveness()
            let outputs = AudioDevice.listOutputDevices()
            let defaultInputUID = AudioDevice.getDefaultInputDevice()?.uid
            DispatchQueue.main.async {
                self.inputDevices = inputs
                self.outputDevices = outputs
                if let selectedInput = self.appServices.microphonePreferenceCoordinator
                    .reconcileMicrophoneSelection(
                        availableInputs: inputs,
                        defaultInputUID: defaultInputUID
                    )
                {
                    self.selectedInputUID = selectedInput.uid
                }
            }
        }
    }

    private func refreshInputDevices() {
        DispatchQueue.global(qos: .userInitiated).async {
            let inputs = AudioDevice.listInputDevicesRefreshingLiveness()
            let defaultInputUID = AudioDevice.getDefaultInputDevice()?.uid
            DispatchQueue.main.async {
                self.inputDevices = inputs
                if let selectedInput = self.appServices.microphonePreferenceCoordinator
                    .reconcileMicrophoneSelection(
                        availableInputs: inputs,
                        defaultInputUID: defaultInputUID
                    )
                {
                    self.selectedInputUID = selectedInput.uid
                }
            }
        }
    }

    // MARK: - App Detection and Context-Aware Prompts

    private func getCurrentAppInfo() -> (name: String, bundleId: String, windowTitle: String) {
        if let frontmostApp = NSWorkspace.shared.frontmostApplication {
            let name = frontmostApp.localizedName ?? "Unknown"
            let bundleId = frontmostApp.bundleIdentifier ?? "unknown"
            let title = self.getFrontmostWindowTitle(ownerPid: frontmostApp.processIdentifier) ?? ""
            return (name: name, bundleId: bundleId, windowTitle: title)
        }
        return (name: "Unknown", bundleId: "unknown", windowTitle: "")
    }

    private func isSpokenSendBlockedApp(
        _ appInfo: (name: String, bundleId: String, windowTitle: String)
    ) -> Bool {
        let identity = "\(appInfo.name) \(appInfo.bundleId)".lowercased()
        return identity.contains("terminal")
            || identity.contains("iterm")
            || identity.contains("warp")
            || identity.contains("ghostty")
            || identity.contains("kitty")
            || identity.contains("alacritty")
    }

    private func deliverSpokenSend(
        _ outputPlan: DictationLiteralOutputPlan,
        targetPID: pid_t?,
        textReadyAt: TimeInterval,
        toggleStopRequestedAt: TimeInterval?,
        preserveTranscriptOnClipboard: Bool,
        stopSnapshot: DictationStopSnapshot? = nil,
        isOutputValid: @escaping @MainActor () -> Bool = { true }
    ) async -> TypingService.DeliveryOutcome {
        let outcome = await self.asr.typeOutputPlanToActiveFieldAndWait(
            outputPlan,
            preferredTargetPID: targetPID,
            textReadyAt: textReadyAt,
            toggleStopRequestedAt: toggleStopRequestedAt,
            postInsertionKey: self.settings.spokenSendKey,
            requiredFocusTarget: stopSnapshot == nil ? self.recordingFocusTarget : stopSnapshot?.focusTarget,
            preserveTranscriptOnClipboard: preserveTranscriptOnClipboard,
            isOutputValid: isOutputValid
        )
        guard isOutputValid() else { return outcome }
        if outcome.didDispatchAction {
            NotchContentState.shared.setSpokenSendIndicatorState(.sent)
            try? await Task.sleep(nanoseconds: 350_000_000)
            return outcome
        }

        NotchContentState.shared.setSpokenSendIndicatorState(.failed)
        DebugLogger.shared.warning(
            "Spoken Send skipped because delivery safety checks did not pass",
            source: "ContentView"
        )
        return outcome
    }

    /// Best-effort frontmost window title lookup for the current app
    private func getFrontmostWindowTitle(ownerPid: pid_t) -> String? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windowInfo = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in windowInfo {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid == ownerPid else { continue }
            if let name = info[kCGWindowName as String] as? String, name.isEmpty == false {
                return name
            }
        }
        return nil
    }

    private func captureRecordingTargetContext() {
        // Capture the focused target PID BEFORE any overlay/UI changes.
        // Used to restore focus when the user interacts with overlay dropdowns.
        let targetContext = TypingService.captureRecordingTargetContext()
        if let targetContext, let element = targetContext.element {
            self.recordingFocusTarget = TypingService.CapturedFocusTarget(
                pid: targetContext.pid,
                window: targetContext.window,
                element: element
            )
        } else {
            self.recordingFocusTarget = TypingService.captureSystemFocusTarget()
        }
        NotchContentState.shared.recordingTargetContext = targetContext
        NotchContentState.shared.recordingTargetPID = targetContext?.pid
            ?? self.recordingFocusTarget?.pid
            ?? NSWorkspace.shared.frontmostApplication?.processIdentifier

        let info = self.getCurrentAppInfo()
        self.recordingAppInfo = info
        DebugLogger.shared.debug(
            "Captured recording app context: app=\(info.name), bundleId=\(info.bundleId), title=\(info.windowTitle)",
            source: "ContentView"
        )
    }

    private func captureRecordingFormattingContextIfNeeded() {
        // Capture text before the caret only when formatting needs focused-field context.
        if SettingsStore.shared.needsDictationFormattingContext {
            self.recordingPrecedingText = TypingService.textBeforeCursorInFocusedField()
            DebugLogger.shared.debug(
                "Captured preceding text for continuous dictation (chars=\(self.recordingPrecedingText.count))",
                source: "ContentView"
            )
        } else {
            self.recordingPrecedingText = ""
        }
    }

    private func captureRecordingContext() {
        self.captureRecordingTargetContext()
        self.captureRecordingFormattingContextIfNeeded()
    }

    private func captureDictationStopSnapshot() -> DictationStopSnapshot {
        let current = TypingService.captureRecordingTargetContext()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let isOverlay = current?.pid == ownPID && (NSApp.keyWindow == nil || NSApp.keyWindow is NSPanel)
        let useOriginal = self.settings.returnDictationToStartingField || isOverlay
        let target = DictationStopSnapshot.selectTarget(
            current: current,
            original: NotchContentState.shared.recordingTargetContext,
            returnToStartingField: self.settings.returnDictationToStartingField,
            ownOverlayFocused: isOverlay
        )
        let app = target.flatMap { NSRunningApplication(processIdentifier: $0.pid) }
        // Window title and preceding text need WindowServer and Accessibility
        // round-trips; completeDictationStopSnapshot fills them after the
        // microphone has stopped.
        let info = (
            name: app?.localizedName ?? "Unknown",
            bundleId: target?.bundleIdentifier ?? "unknown",
            windowTitle: ""
        )
        return .capture(
            target: target,
            appInfo: info,
            precedingText: useOriginal ? self.recordingPrecedingText : "",
            readsContextFromFocusedField: !useOriginal
        )
    }

    private func completeDictationStopSnapshot(_ stopSnapshot: inout DictationStopSnapshot?) {
        guard var snapshot = stopSnapshot else { return }
        let windowTitle = snapshot.target.flatMap { self.getFrontmostWindowTitle(ownerPid: $0.pid) }
        var precedingText: String?
        if snapshot.readsContextFromFocusedField,
           self.settings.needsDictationFormattingContext,
           let target = snapshot.target,
           TypingService.currentFocusedPID() == target.pid
        {
            precedingText = TypingService.textBeforeCursorInFocusedField()
        }
        snapshot.completeContext(windowTitle: windowTitle, precedingText: precedingText)
        stopSnapshot = snapshot
    }

    private func prepareStoppedDictationDelivery(_ text: String, keepBackup: Bool, snapshot: DictationStopSnapshot?, needsRestoration: Bool, isOutputValid: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        if let snapshot { return await snapshot.prepareDelivery(text, keepBackup: keepBackup, isOutputValid: isOutputValid) }
        return await self.prepareRecordingTargetForDelivery(text, keepBackup: keepBackup, needsRestoration: needsRestoration, isOutputValid: isOutputValid)
    }

    private func showStoppedDictationDeliveryFailure(_ failure: TextDeliveryFailure, transcript: String, snapshot: DictationStopSnapshot?) {
        if let snapshot {
            // Retry retains its captured-target behavior, now for the field selected at stop.
            NotchContentState.shared.recordingTargetContext = snapshot.target
            NotchContentState.shared.recordingTargetPID = snapshot.target?.pid
        }
        self.showTextDeliveryFailure(failure, transcript: transcript)
    }

    private func resolveTypingTargetPID(returnToStartingField: Bool = true) -> (pid: pid_t?, shouldRestoreOriginalFocus: Bool) {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let context = NotchContentState.shared.recordingTargetContext
        let focusedPID = TypingService.currentFocusedPID()
        let pidFinishedAt = ProcessInfo.processInfo.systemUptime
        let checksElement = returnToStartingField && context?.pid == focusedPID && context?.element != nil
        let elementIsFocused = !checksElement || context.map { TypingService.isCapturedFocusStillActive($0) } == true
        let target = DictationTargetPolicy.resolve(
            returnToStartingField: returnToStartingField,
            focusedPID: focusedPID,
            ownPID: ProcessInfo.processInfo.processIdentifier,
            originalPID: context?.pid ?? NotchContentState.shared.recordingTargetPID,
            originalFieldIsFocused: context != nil && context?.pid == focusedPID && elementIsFocused
        )
        let finishedAt = ProcessInfo.processInfo.systemUptime
        self.appBench(
            "focus_target_check totalMs=\((finishedAt - startedAt) * 1000) pidMs=\((pidFinishedAt - startedAt) * 1000) " +
                "elementMs=\((finishedAt - pidFinishedAt) * 1000) elementChecked=\(checksElement) returnToStartingField=\(returnToStartingField)"
        )
        return target
    }

    // MARK: - Commented out app-specific prompts - using general processing only

    /*
     private func getContextualPrompt(for appInfo: (name: String, bundleId: String, windowTitle: String)) -> String {
         let appName = appInfo.name
         let bundleId = appInfo.bundleId.lowercased()
         let windowTitle = appInfo.windowTitle.lowercased()

         // Code editors and IDEs
         if bundleId.contains("xcode") || bundleId.contains("vscode") || bundleId.contains("sublime") ||
            bundleId.contains("atom") || bundleId.contains("jetbrains") || bundleId.contains("cursor") ||
            bundleId.contains("vim") || bundleId.contains("emacs") || appName.lowercased().contains("code")
         {
             return "Clean up this transcribed text for code editor \(appName). Make the smallest necessary mechanical edits; do not add or invent content or answer questions. Remove fillers and false starts. Correct programming terms and obvious transcription errors. Preserve meaning and tone."
         }

         // Email applications
         else if bundleId.contains("mail") || bundleId.contains("outlook") || bundleId.contains("thunderbird") ||
                 bundleId.contains("airmail") || bundleId.contains("spark")
         {
             return "Clean up this transcribed text for email app \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix grammar, punctuation, and capitalization while preserving meaning and tone."
         }

         // Messaging and chat applications
         else if bundleId.contains("messages") || bundleId.contains("slack") || bundleId.contains("discord") ||
                 bundleId.contains("telegram") || bundleId.contains("whatsapp") || bundleId.contains("signal") ||
                 bundleId.contains("teams") || bundleId.contains("zoom")
         {
             return "Clean up this transcribed text for messaging app \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix basic grammar and clarity while keeping the casual tone."
         }

         // Document editors and word processors
         else if bundleId.contains("pages") || bundleId.contains("word") || bundleId.contains("docs") ||
                 bundleId.contains("writer") || bundleId.contains("notion") || bundleId.contains("bear") ||
                 bundleId.contains("ulysses") || bundleId.contains("scrivener")
         {
             return "Clean up this transcribed text for document editor \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix grammar, punctuation, and structure while preserving meaning."
         }

         // Note-taking applications
         else if bundleId.contains("notes") || bundleId.contains("obsidian") || bundleId.contains("roam") ||
                 bundleId.contains("logseq") || bundleId.contains("evernote") || bundleId.contains("onenote")
         {
             return "Clean up this transcribed text for note-taking app \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix grammar and organize into clear, readable notes without adding information."
         }

         // Browsers (various web apps). Include: Safari, Chrome, Firefox, Edge, Arc, Brave, Dia, Comet
         else if bundleId.contains("safari") || bundleId.contains("chrome") || bundleId.contains("firefox") ||
                 bundleId.contains("edge") || bundleId.contains("arc") || bundleId.contains("brave") ||
                 bundleId.contains("dia") || bundleId.contains("comet") ||
                 appName.lowercased().contains("safari") || appName.lowercased().contains("chrome") ||
                 appName.lowercased().contains("arc") || appName.lowercased().contains("brave") ||
                 appName.lowercased().contains("dia") || appName.lowercased().contains("comet")
         {
             // Infer common web apps from window title for better context
             if let inferred = inferWebContext(from: windowTitle, appName: appName) {
                 return inferred
             }
             return "Clean up this transcribed text for web browser \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix grammar and basic formatting while preserving meaning."
         }

         // Terminal and command line tools
         else if bundleId.contains("terminal") || bundleId.contains("iterm") || bundleId.contains("console") ||
                 appName.lowercased().contains("terminal")
         {
             return "Clean up this transcribed text for terminal \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix command syntax, file paths, and technical terms without adding options or commands."
         }

         // Social media and creative apps
         else if bundleId.contains("twitter") || bundleId.contains("facebook") || bundleId.contains("instagram") ||
                 bundleId.contains("tiktok") || bundleId.contains("linkedin")
         {
             return "Clean up this transcribed text for social media app \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix basic grammar while keeping the natural, engaging tone."
         }

         // Default fallback
         else
         {
             return "Clean up this transcribed text for \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix grammar, punctuation, and formatting while preserving meaning and tone."
         }
     }
     */

    /*
     /// Infer web-app specific prompt from a browser window title
     private func inferWebContext(from windowTitle: String, appName: String) -> String? {
         let title = windowTitle
         // Email (Gmail, Outlook Web)
         if title.contains("gmail") || title.contains("inbox") || title.contains("outlook") {
             return "Clean up this transcribed text for email app \(appName) (web). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix grammar, punctuation, and capitalization while preserving meaning."
         }
         // Messaging (Slack, Discord, Teams, Telegram, WhatsApp)
         if title.contains("slack") || title.contains("discord") || title.contains("teams") || title.contains("telegram") || title.contains("whatsapp") {
             return "Clean up this transcribed text for messaging app \(appName) (web). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Fix basic grammar and clarity while keeping the casual tone."
         }
         // Documents (Google Docs/Sheets, Notion, Confluence)
         if title.contains("google docs") || title.contains("docs") || title.contains("notion") || title.contains("confluence") || title.contains("google sheets") || title.contains("sheet") {
             return "Clean up this transcribed text for a document editor in \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Improve grammar, structure, and readability without adding information."
         }
         // Code (GitHub, Stack Overflow, online IDEs)
         if title.contains("github") || title.contains("stack overflow") || title.contains("stackexchange") || title.contains("replit") || title.contains("codesandbox") {
             return "Clean up this transcribed text for code-related context in \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Correct programming terms and obvious errors without adding explanations."
         }
         // Project/issue tracking (Jira, Linear, Asana)
         if title.contains("jira") || title.contains("linear") || title.contains("asana") || title.contains("clickup") {
             return "Clean up this transcribed text for project management context in \(appName). Make minimal edits only; do not add or invent content or answer questions. Remove fillers and false starts. Keep the text concise and clear without adding commentary."
         }
         return nil
     }
     */

    // MARK: - Stop and Process Transcription

    private func stopAndProcessTranscription(route: DictationOutputRoute = .normal, toggleStopRequestedAt: TimeInterval? = nil) async {
        guard self.processingDictationLifecycleID == nil else { return }
        let outputLifecycleID = self.overlayLifecycleID
        self.processingDictationLifecycleID = outputLifecycleID
        defer {
            if self.processingDictationLifecycleID == outputLifecycleID {
                self.processingDictationLifecycleID = nil
            }
        }
        let pipelineID = UUID().uuidString
        DropOverlayBridge.thinking()
        defer { DropOverlayBridge.end() }
        await DebugLogger.$pipelineID.withValue(pipelineID) {
            await self.processStoppedTranscription(route: route, pipelineID: pipelineID, toggleStopRequestedAt: toggleStopRequestedAt)
        }
    }

    // Keep the ordered dictation delivery path intact during integration.

    // swiftlint:disable:next function_body_length
    private func processStoppedTranscription(route: DictationOutputRoute, pipelineID: String, toggleStopRequestedAt: TimeInterval?) async {
        let pipelineStartedAt = ProcessInfo.processInfo.systemUptime
        let expectedOverlayLifecycleID = self.overlayLifecycleID
        self.appBench("pipeline_begin id=\(pipelineID) route=\(route.rawValue) toggleStopRequestedAt=\(toggleStopRequestedAt.map { String($0) } ?? "nil") loadAvg1m=\(self.benchmarkLoadAverage())")
        defer {
            self.appBench("pipeline_handler_return id=\(pipelineID) elapsedMs=\((ProcessInfo.processInfo.systemUptime - pipelineStartedAt) * 1000) deliveryMayBePending=true")
        }
        DebugLogger.shared.info("Output route selected: \(route.rawValue)", source: "ContentView")
        self.appBench("stop_path_enter route=\(route.rawValue)")
        let isOnboardingTryout = route == .onboardingSandbox && self.isOnboardingVoicePlaygroundStepActive

        let modeAtStop = self.activeRecordingMode
        var stopSnapshot = route.savesHistory
            ? self.captureDictationStopSnapshot() : nil
        let shouldHideOverlayOnStop = route == .historyOnly || self.cancelledOutputLifecycleID == expectedOverlayLifecycleID || (route == .normal
            && !self.settings.spokenSendEnabled)
        DebugLogger.shared.info(
            "Routing decision snapshot | activeMode=\(modeAtStop.rawValue) | overlay=\(NotchContentState.shared.mode.rawValue)",
            source: "ContentView"
        )

        self.clearActiveRecordingMode()
        let stopOverlay = self.prepareOverlayForASRStop(shouldHideOverlayOnStop: shouldHideOverlayOnStop, lifecycleID: expectedOverlayLifecycleID)
        let stopUIInvalidationHold = self.holdStopUIInvalidation(whileProcessing: !stopOverlay.didRequestHide)
        defer { self.releaseStopUIInvalidation(stopUIInvalidationHold) }

        // Stop the ASR service and wait for transcription to complete
        // The processing indicator will stay visible during this phase
        let asrStopStartedAt = ProcessInfo.processInfo.systemUptime
        self.appBench("asr_stop_call")
        // Play the stop cue as soon as the audio engine has stopped, before the
        // (potentially slow) final transcription pass.
        let transcribedText = await asr.stop(
            onCaptureStopped: {
                TranscriptionSoundPlayer.shared.playStopSound()
            },
            onFinalTranscriptionStarted: stopOverlay.onFinalTranscriptionStarted
        )
        self.appBench("asr_stop_return elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - asrStopStartedAt) * 1000).rounded()))")
        self.completeDictationStopSnapshot(&stopSnapshot)
        let audioSnapshot = self.asr.consumeLastCompletedAudioSnapshot()
        let dictionaryLearningRecording = self.asr.consumeDictionaryLearningRecording()
        let correctionRecording = self.asr.consumeCorrectionRecording()
        let transcriptionDurationMilliseconds = self.asr.consumeLastFinalTranscriptionDurationMs()
        let parakeetProcessingDurationMilliseconds = self.asr.consumeLastFinalParakeetProcessingMs()
        let recordedSeconds = self.asr.consumeLastCompletedRecordingSeconds()
        DebugLogger.shared.info(
            "Stop transcription result | chars=\(transcribedText.count) | empty=\(transcribedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)",
            source: "ContentView"
        )

        guard transcribedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            DebugLogger.shared.debug("Transcription returned empty text", source: "ContentView")
            if isOnboardingTryout {
                if self.asr.lastStopOutcome == .failed {
                    AnalyticsService.shared.recordOnboardingTryoutAttemptResult(
                        outcome: .error,
                        failureStage: .transcription
                    )
                } else {
                    AnalyticsService.shared.recordOnboardingTryoutAttemptResult(outcome: .empty)
                }
            }
            if route == .normal {
                _ = self.asr.consumeLastCapturedAudioMilliseconds()
                if self.asr.lastStopOutcome == .failed {
                    AnalyticsService.shared.recordFailedDictation()
                } else {
                    AnalyticsService.shared.recordEmptyDictation()
                }
                self.recordEmptyDictationPerformance(startedAt: pipelineStartedAt, asrMs: transcriptionDurationMilliseconds)
            }
            // Finish the same short exit transition even when no text is emitted.
            if !stopOverlay.didRequestHide {
                await self.menuBarManager.finishProcessingAndHideOverlay()
            }
            return
        }

        let cancelledAtASRStop = route == .historyOnly || self.cancelledOutputLifecycleID == expectedOverlayLifecycleID
        if cancelledAtASRStop, route == .onboardingSandbox { return }

        var finalText: String
        let appInfo = stopSnapshot?.appInfo ?? self.recordingAppInfo ?? self.getCurrentAppInfo()
        let punctuationFormattedText = ASRService.applySpokenPunctuationFormatting(
            transcribedText,
            appName: appInfo.name,
            bundleID: appInfo.bundleId,
            windowTitle: appInfo.windowTitle
        )
        let spokenSendParse = SpokenSendParser.parseArmed(
            punctuationFormattedText,
            phrase: self.settings.spokenSendPhrase,
            enabled: !cancelledAtASRStop && route.deliversText && self.settings.spokenSendEnabled,
            wasArmed: self.spokenSendArming.wasArmed
        )
        self.updateSpokenSendIndicatorForFinalParse(shouldSend: spokenSendParse.shouldSend)
        let textNormalizer = await DictationTextNormalizationService.shared.formatter(for: spokenSendParse.text)
        let normalizedTranscribedText = textNormalizer.normalize(spokenSendParse.text, phase: .beforeCleanup)
        var sendsExistingDraft = spokenSendParse.shouldSend &&
            normalizedTranscribedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let transcriptionModelInfo = self.currentTranscriptionModelInfo()
        self.recordDictationUsage(
            text: normalizedTranscribedText,
            cancelled: cancelledAtASRStop,
            spokenSend: spokenSendParse.shouldSend
        )
        if route == .normal, !cancelledAtASRStop {
            // Local only: total dictation time for the rare «Поддержать автора» card.
            MVSupportPrompt.shared.dictationFinished(seconds: recordedSeconds, menuBar: self.menuBarManager)
        }
        finalText = normalizedTranscribedText

        finalText = textNormalizer.preservingLiteralCommands(in: finalText, from: normalizedTranscribedText)
        // Normalize literal command and mention syntax before final user preferences.
        finalText = ASRService.applyDictationLiteralFormatting(
            finalText,
            appName: appInfo.name,
            bundleID: appInfo.bundleId,
            windowTitle: appInfo.windowTitle
        )
        // Apply GAAV formatting as the FINAL step
        // This ensures the user's preference for no capitalization/period is respected
        finalText = ASRService.applyGAAVFormatting(finalText)
        // Apply Continuous Dictation Mode after GAAV so smart caps use the field
        // context captured at recording start, and the trailing space enables chaining.
        finalText = ASRService.applyContinuousDictationFormatting(finalText, precedingText: stopSnapshot?.precedingText ?? self.recordingPrecedingText)
        // Run after smart capitalization too: a continued sentence must not turn 5B into 5b.
        finalText = textNormalizer.normalize(finalText, phase: .afterCleanup)
        finalText = ASRService.applyTerminalLiteralAutocompleteSpacing(
            finalText,
            appName: appInfo.name,
            bundleID: appInfo.bundleId,
            windowTitle: appInfo.windowTitle
        )
        self.recordingPrecedingText = ""
        let outputRoute: DictationOutputRoute = route == .normal && self.cancelledOutputLifecycleID == expectedOverlayLifecycleID ? .historyOnly : route
        if outputRoute == .historyOnly, sendsExistingDraft {
            // Keep the spoken words recoverable when Escape cancels a send-only draft.
            sendsExistingDraft = false
            finalText = ASRService.applyGAAVFormatting(punctuationFormattedText)
        }
        if outputRoute.publishesEditorResult, self.cancelledOutputLifecycleID != expectedOverlayLifecycleID { self.asr.finalText = finalText }
        if route == .onboardingSandbox,
           self.cancelledOutputLifecycleID != expectedOverlayLifecycleID,
           self.isOnboardingVoicePlaygroundStepActive,
           !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            AnalyticsService.shared.finishOnboardingTryout(
                outcome: .success,
                failureStage: nil
            )
            self.settings.onboardingPlaygroundValidated = true
            self.settings.playgroundUsed = true
            self.playgroundUsed = true
        }

        DebugLogger.shared.info("Transcription finalized (chars: \(finalText.count))", source: "ContentView")
        let finalTextReadyAt = ProcessInfo.processInfo.systemUptime
        self.recordCompletedDictationPerformance(
            route: route,
            pipelineStartedAt: pipelineStartedAt,
            readyAt: finalTextReadyAt,
            transcriptionDurationMilliseconds: transcriptionDurationMilliseconds,
            outcome: "success"
        )
        let finalOutputPlan = ASRService.makeDictationLiteralOutputPlan(
            for: finalText,
            appName: appInfo.name,
            bundleID: appInfo.bundleId,
            windowTitle: appInfo.windowTitle
        )
        self.appBench("transcription_finalized chars=\(finalText.count)")
        self.appBench("text_ready chars=\(finalText.count)")
        self.appBench("pipeline_text_ready id=\(pipelineID) stopToReadyMs=\((finalTextReadyAt - pipelineStartedAt) * 1000)")

        let shouldPersistOutputs = outputRoute.savesHistory
        let shouldDeliverOutputs = outputRoute.deliversText
        if !shouldPersistOutputs {
            DebugLogger.shared.info(
                "Sandbox route active: suppressing clipboard/history/external typing side effects",
                source: "ContentView"
            )
        }

        let isMVFrontmost = stopSnapshot
            .map { $0.target?.pid == ProcessInfo.processInfo.processIdentifier } ?? (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Bundle.main.bundleIdentifier)

        // Save to transcription history (transcription mode only, if enabled)
        if shouldPersistOutputs, !sendsExistingDraft, SettingsStore.shared.saveTranscriptionHistory {
            let historyEntryID = UUID()
            let historyTimestamp = Date()
            TranscriptionHistoryStore.shared.addEntry(
                id: historyEntryID,
                timestamp: historyTimestamp,
                rawText: outputRoute.deliversText && spokenSendParse.shouldSend ? normalizedTranscribedText : transcribedText,
                processedText: finalText,
                appName: appInfo.name,
                windowTitle: appInfo.windowTitle,
                wasAIProcessed: false,
                transcriptionDurationMilliseconds: transcriptionDurationMilliseconds,
                parakeetProcessingDurationMilliseconds: parakeetProcessingDurationMilliseconds
            )
            self.persistDictationAudioIfNeeded(
                audioSnapshot,
                entryID: historyEntryID,
                timestamp: historyTimestamp,
                model: transcriptionModelInfo.model
            )
        }
        // When mVoice itself is frontmost, the bound editor already receives `finalText`.
        let shouldCopyToClipboard = shouldDeliverOutputs &&
            !sendsExistingDraft &&
            SettingsStore.shared.copyTranscriptionToClipboard
        let shouldTypeExternally = shouldDeliverOutputs && !isMVFrontmost

        // Send-only stops normally have no History row. Recover their words if
        // Escape arrives after the output decision but before delivery completes.
        func saveCancelledSendOnlyHistory() {
            guard sendsExistingDraft, self.settings.saveTranscriptionHistory else { return }
            let id = UUID()
            let timestamp = Date()
            TranscriptionHistoryStore.shared.addEntry(
                id: id,
                timestamp: timestamp,
                rawText: transcribedText,
                processedText: ASRService.applyGAAVFormatting(punctuationFormattedText),
                appName: appInfo.name,
                windowTitle: appInfo.windowTitle,
                wasAIProcessed: false,
                processingModel: nil,
                transcriptionDurationMilliseconds: transcriptionDurationMilliseconds
            )
            self.persistDictationAudioIfNeeded(audioSnapshot, entryID: id, timestamp: timestamp, model: transcriptionModelInfo.model)
        }

        var didTypeExternally = false
        var didFailTextDelivery = false
        var didInsertInApp = false

        self.appBench("typing_decision snapshotTarget=\(stopSnapshot != nil) external=\(shouldTypeExternally)")

        // A sidebar search field that was already focused when recording began gets
        // the text through its field editor, which also fires change notifications.
        // So does an in-app editor that opted in with `DictationTextTarget` (the onboarding try field).
        if isMVFrontmost, shouldDeliverOutputs, !sendsExistingDraft,
           let focusTarget = self.recordingFocusTarget,
           focusTarget.pid == ProcessInfo.processInfo.processIdentifier,
           TypingService.isExactFocusTargetActive(focusTarget),
           let window = NSApp.keyWindow,
           let editor = window.firstResponder as? NSTextView,
           SidebarSearchField.owns(editor, in: window) || DictationTextTarget.accepts(editor)
        {
            editor.insertText(finalText, replacementRange: editor.selectedRange())
            didInsertInApp = true
        }
        // mVoice: our own window is in front but none of its fields takes dictation —
        // show the text near the caret instead of dropping it.
        if isMVFrontmost, shouldDeliverOutputs, !sendsExistingDraft, !didInsertInApp,
           !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            DeliveryFailureOverlayController.shared.show(kind: .noEditableTarget, transcript: finalText)
        }

        if shouldTypeExternally {
            let typingTarget = stopSnapshot.map { (pid: $0.target?.pid, shouldRestoreOriginalFocus: true) }
                ?? self.resolveTypingTargetPID(returnToStartingField: self.settings.returnDictationToStartingField)
            let spokenSendRequested = spokenSendParse.shouldSend
            let sendFocus = stopSnapshot == nil ? self.recordingFocusTarget : stopSnapshot?.focusTarget
            let targetMatchesRecordingFocus = typingTarget.pid != nil
                && typingTarget.pid == sendFocus?.pid
            let spokenSendAllowed = spokenSendRequested
                && (sendsExistingDraft || !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                && targetMatchesRecordingFocus
                && (typingTarget.shouldRestoreOriginalFocus || sendFocus.map { TypingService.isExactFocusTargetActive($0) } == true)
                && !self.isSpokenSendBlockedApp(appInfo)
            // Dispatch insertion as soon as the destination app is ready; the
            // overlay hides asynchronously after output so it cannot delay paste.
            let focusReady = await self.prepareStoppedDictationDelivery(
                finalText,
                keepBackup: shouldCopyToClipboard,
                snapshot: stopSnapshot,
                needsRestoration: typingTarget.shouldRestoreOriginalFocus,
                isOutputValid: { self.cancelledOutputLifecycleID != expectedOverlayLifecycleID }
            )
            // Escape can arrive while focus restoration is suspended; History is already saved.
            guard self.cancelledOutputLifecycleID != expectedOverlayLifecycleID else {
                saveCancelledSendOnlyHistory()
                return
            }

            if spokenSendAllowed {
                NotchContentState.shared.setSpokenSendIndicatorState(.sending)
            }

            let deliveryResult: TextDeliveryResult
            if !focusReady {
                deliveryResult = .recoverableFailure(.targetRestoreFailed)
            } else if spokenSendAllowed {
                self.appBench(
                    "text_ready_to_type_request elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - finalTextReadyAt) * 1000).rounded()))"
                )
                let deliveryOutcome = await self.deliverSpokenSend(
                    finalOutputPlan,
                    targetPID: typingTarget.pid,
                    textReadyAt: finalTextReadyAt,
                    toggleStopRequestedAt: toggleStopRequestedAt,
                    preserveTranscriptOnClipboard: shouldCopyToClipboard,
                    stopSnapshot: stopSnapshot,
                    isOutputValid: { self.cancelledOutputLifecycleID != expectedOverlayLifecycleID }
                )
                self.logPipelineCompletion(
                    outcome: deliveryOutcome.pipelineLogOutcome,
                    pipelineID: pipelineID,
                    pipelineStartedAt: pipelineStartedAt,
                    textReadyAt: finalTextReadyAt
                )
                didTypeExternally = deliveryOutcome.didInsert
                if didTypeExternally { DropOverlayBridge.markInserted() }
                deliveryResult = deliveryOutcome.didInsert || deliveryOutcome.didDispatchAction
                    ? .commandPosted
                    : .recoverableFailure(.pasteCommandFailed)
            } else {
                self.appBench(
                    "text_ready_to_type_request elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - finalTextReadyAt) * 1000).rounded()))"
                )
                deliveryResult = await self.asr.typeOutputPlanToActiveField(
                    finalOutputPlan,
                    preferredTargetPID: typingTarget.pid,
                    textReadyAt: finalTextReadyAt,
                    toggleStopRequestedAt: toggleStopRequestedAt,
                    tracksDictionaryCorrections: true,
                    preserveTranscriptOnClipboard: shouldCopyToClipboard,
                    isOutputValid: { self.cancelledOutputLifecycleID != expectedOverlayLifecycleID }
                )
                didTypeExternally = deliveryResult.wasDispatched
                if didTypeExternally { DropOverlayBridge.markInserted() }
                self.handleTypingDelivery(
                    deliveryResult.wasDispatched ? .inserted : .insertionFailed,
                    pipelineID: pipelineID,
                    pipelineStartedAt: pipelineStartedAt,
                    textReadyAt: finalTextReadyAt,
                    shouldHideOverlay: deliveryResult.wasDispatched && !stopOverlay.didRequestHide && !spokenSendRequested,
                    expectedOverlayLifecycleID: expectedOverlayLifecycleID
                )
            }

            guard self.overlayLifecycleID == expectedOverlayLifecycleID, self.cancelledOutputLifecycleID != expectedOverlayLifecycleID else {
                if self.cancelledOutputLifecycleID == expectedOverlayLifecycleID { saveCancelledSendOnlyHistory() }
                self.appBench("delivery_ui_skipped reason=stale_recording")
                return
            }
            if spokenSendRequested, !spokenSendAllowed {
                NotchContentState.shared.setSpokenSendIndicatorState(.failed)
                DebugLogger.shared.warning(
                    "Spoken Send skipped because delivery safety checks did not pass",
                    source: "ContentView"
                )
            }
            guard self.overlayLifecycleID == expectedOverlayLifecycleID else { return }
            NotchContentState.shared.setSpokenSendIndicatorState(.hidden)

            if case let .recoverableFailure(failure) = deliveryResult {
                didFailTextDelivery = true
                self.showStoppedDictationDeliveryFailure(failure, transcript: finalText, snapshot: stopSnapshot)
            } else if !stopOverlay.didRequestHide {
                self.hideOverlayAfterOutput()
            }
            // Delivery UI must complete before correction tracking queries Accessibility.
            if didTypeExternally, !spokenSendAllowed {
                AutomaticDictionaryCorrectionTracker.shared.beginObservingInsertion(
                    finalOutputPlan.plainText,
                    targetPID: typingTarget.pid,
                    learningRecording: dictionaryLearningRecording,
                    correctionRecording: correctionRecording
                )
                self.appBench("dictionary_tracking_scheduled afterDeliveryUI=true")
            }
        }

        if !shouldTypeExternally {
            await PasteDeliveryCoordinator.shared.copyBackup(finalText, enabled: shouldCopyToClipboard, isOutputValid: { self.cancelledOutputLifecycleID != expectedOverlayLifecycleID })
        }

        guard self.cancelledOutputLifecycleID != expectedOverlayLifecycleID || outputRoute == .historyOnly else { return }

        if !didTypeExternally, !didFailTextDelivery, !stopOverlay.didRequestHide {
            self.hideOverlayAfterOutput()
        }
        if !shouldTypeExternally {
            self.logPipelineCompletion(
                outcome: outputRoute == .historyOnly ? "history_only" : (shouldPersistOutputs ? "internal_editor" : "sandbox"),
                pipelineID: pipelineID,
                pipelineStartedAt: pipelineStartedAt,
                textReadyAt: finalTextReadyAt
            )
        }
    }

    private func prepareOverlayForASRStop(
        shouldHideOverlayOnStop: Bool, lifecycleID: UInt64
    ) -> (didRequestHide: Bool, onFinalTranscriptionStarted: (@MainActor () -> Void)?) {
        if shouldHideOverlayOnStop {
            DebugLogger.shared.debug("Hiding dictation overlay at stop path", source: "ContentView")
            self.hideOverlayAsync(reason: "stop_path")
            return (true, nil)
        }

        guard self.asr.isFinalTranscriptionReady else {
            DebugLogger.shared.debug("Showing transcription processing state", source: "ContentView")
            self.appBench("processing_ui_request status=Transcribing")
            self.menuBarManager.setProcessing(true)
            self.appBench("processing_ui_requested status=Transcribing")
            return (false, nil)
        }

        // Own the overlay before isRunning changes, but publish processing UI
        // only after final ASR has entered its executor.
        self.menuBarManager.reserveProcessingOverlay()
        self.appBench("processing_ui_reserved trigger=warm_final_asr")
        let onFinalTranscriptionStarted: @MainActor () -> Void = {
            guard self.overlayLifecycleID == lifecycleID, self.cancelledOutputLifecycleID != lifecycleID else { return }
            self.menuBarManager.flushDeferredStoppedRecordingState()
            self.appBench("processing_ui_request status=Transcribing trigger=final_executor")
            self.menuBarManager.setProcessing(true)
            self.appBench("processing_ui_requested status=Transcribing trigger=final_executor")
        }
        return (false, onFinalTranscriptionStarted)
    }

    private func holdStopUIInvalidation(whileProcessing: Bool) -> UInt64? {
        whileProcessing ? self.asr.holdStopUIInvalidationForOutputPipeline() : nil
    }

    private func releaseStopUIInvalidation(_ generation: UInt64?) {
        guard let generation else { return }
        self.asr.releaseStopUIInvalidationForOutputPipeline(generation)
    }

    private func hideOverlayForDispatchedPaste(shouldHide: Bool, lifecycleID: UInt64) {
        guard shouldHide, self.overlayLifecycleID == lifecycleID else { return }
        self.appBench("overlay_hide_request reason=paste_dispatched")
        self.menuBarManager.beginProcessingCompletionAndHideOverlay()
    }

    private func handleTypingDelivery(
        _ outcome: TypingService.DeliveryOutcome,
        pipelineID: String,
        pipelineStartedAt: TimeInterval,
        textReadyAt: TimeInterval,
        shouldHideOverlay: Bool,
        expectedOverlayLifecycleID: UInt64
    ) {
        self.logPipelineCompletion(
            outcome: outcome.pipelineLogOutcome,
            pipelineID: pipelineID,
            pipelineStartedAt: pipelineStartedAt,
            textReadyAt: textReadyAt
        )
        guard shouldHideOverlay else { return }
        guard self.overlayLifecycleID == expectedOverlayLifecycleID else {
            self.appBench(
                "overlay_hide_skipped reason=delivery_complete staleLifecycle=\(expectedOverlayLifecycleID) currentLifecycle=\(self.overlayLifecycleID)"
            )
            return
        }
        // Preserve delivery-timed dismissal for the send-suppressed status path.
        // Ordinary dictation already hid in the dispatch turn and returns above.
        self.appBench("overlay_hide_request reason=delivery_complete outcome=\(outcome)")
        self.menuBarManager.beginProcessingCompletionAndHideOverlay()
    }

    private func logPipelineCompletion(
        outcome: String,
        pipelineID: String,
        pipelineStartedAt: TimeInterval,
        textReadyAt: TimeInterval
    ) {
        let finishedAt = ProcessInfo.processInfo.systemUptime
        DebugLogger.shared.info(
            "PIPELINE_SUMMARY id=\(pipelineID) t=\(finishedAt) " +
                "stopToReadyMs=\((textReadyAt - pipelineStartedAt) * 1000) readyToDeliveryMs=\((finishedAt - textReadyAt) * 1000) " +
                "totalMs=\((finishedAt - pipelineStartedAt) * 1000) outcome=\(outcome)",
            source: "AppBenchmark"
        )
    }

    private func recordCompletedDictationPerformance(
        route: DictationOutputRoute,
        pipelineStartedAt: TimeInterval,
        readyAt: TimeInterval = ProcessInfo.processInfo.systemUptime,
        transcriptionDurationMilliseconds: Int?,
        outcome: String
    ) {
        guard route == .normal else { return }
        let readyMilliseconds = Int(((readyAt - pipelineStartedAt) * 1000).rounded())
        DebugLogger.shared.info(
            DictationPerformanceLogSummary.line(
                asrMilliseconds: transcriptionDurationMilliseconds,
                aiMilliseconds: nil,
                readyMilliseconds: readyMilliseconds,
                outcome: outcome
            ),
            source: "AppBenchmark"
        )

    }

    private func recordEmptyDictationPerformance(startedAt: TimeInterval, asrMs: Int?) {
        self.recordCompletedDictationPerformance(
            route: .normal,
            pipelineStartedAt: startedAt,
            transcriptionDurationMilliseconds: asrMs,
            outcome: self.asr.lastStopOutcome == .failed ? "asr_failed" : "empty"
        )
    }

    private func hideOverlayAfterOutput() {
        self.hideOverlayAsync(reason: "after_output")
    }

    private func updateSpokenSendIndicatorForFinalParse(shouldSend: Bool) {
        if shouldSend, NotchContentState.shared.spokenSendIndicatorState == .sending {
            return
        }
        NotchContentState.shared.setSpokenSendIndicatorState(shouldSend ? .detected : .hidden)
    }

    private func showTextDeliveryFailure(_ failure: TextDeliveryFailure, transcript: String) {
        let failure = failure != .emptyText && !AXIsProcessTrusted() ? TextDeliveryFailure.accessibilityNotTrusted : failure
        DebugLogger.shared.warning("Text delivery failed: \(failure.rawValue)", source: "ContentView")
        NotchContentState.shared.recordTextDeliveryFailure(failure, transcript: transcript)
        guard failure.userFacingMessage != nil else {
            self.hideOverlayAfterOutput()
            return
        }
        self.menuBarManager.finishProcessingKeepingOverlayVisible()
    }

    private func advanceOverlayLifecycle() {
        self.spokenSendAutoStopTask?.cancel()
        self.spokenSendAutoStopTask = nil
        self.stopSpokenSendVoiceActivityMonitoring()
        self.spokenSendAutoStopTriggered = false
        self.spokenSendArming.reset()
        self.spokenSendCountdownStartedAt = nil
        self.spokenSendLastVoiceActivityAt = ProcessInfo.processInfo.systemUptime
        self.overlayLifecycleID &+= 1
        NotchContentState.shared.clearTextDeliveryFailure()
    }

    private func handleSpokenSendPartialTranscription(_ text: String) {
        guard self.settings.spokenSendEnabled else { return }
        let isDictationMode = self.activeRecordingMode == .dictate
        let isEligible = isDictationMode &&
            self.cancelledOutputLifecycleID != self.overlayLifecycleID &&
            self.currentDictationOutputRouteForHotkeyStop() == .normal &&
            self.asr.isRunning &&
            !self.spokenSendAutoStopTriggered
        let isArmed = self.spokenSendArming.update(
            partial: text,
            isEligible: isEligible,
            phrase: self.settings.spokenSendPhrase
        )

        guard self.settings.spokenSendImmediatelyEnabled else {
            if isEligible {
                NotchContentState.shared.setSpokenSendIndicatorState(isArmed ? .detected : .hidden)
            }
            return
        }

        guard isArmed else {
            self.spokenSendAutoStopTask?.cancel()
            self.spokenSendAutoStopTask = nil
            self.stopSpokenSendVoiceActivityMonitoring()
            self.spokenSendCountdownStartedAt = nil
            if !self.spokenSendAutoStopTriggered,
               NotchContentState.shared.spokenSendIndicatorState == .countingDown
            {
                NotchContentState.shared.setSpokenSendIndicatorState(.hidden)
            }
            return
        }

        guard self.spokenSendAutoStopTask == nil else {
            return
        }

        let expectedOverlayLifecycleID = self.overlayLifecycleID
        let countdownStartedAt = ProcessInfo.processInfo.systemUptime
        self.spokenSendCountdownStartedAt = countdownStartedAt
        self.spokenSendLastVoiceActivityAt = countdownStartedAt
        self.startSpokenSendVoiceActivityMonitoring()
        let expectedCountdownID = NotchContentState.shared.beginSpokenSendCountdown()
        self.spokenSendAutoStopTask = Task { @MainActor in
            // Keep one countdown across harmless streaming refinements such as punctuation or casing.
            try? await Task.sleep(nanoseconds: SpokenSendParser.immediateStopSettleNanoseconds)
            let quietDuration = ProcessInfo.processInfo.systemUptime - self.spokenSendLastVoiceActivityAt
            guard !Task.isCancelled,
                  self.overlayLifecycleID == expectedOverlayLifecycleID,
                  NotchContentState.shared.spokenSendCountdownID == expectedCountdownID,
                  self.asr.isRunning,
                  self.activeRecordingMode == .dictate,
                  self.currentDictationOutputRouteForHotkeyStop() == .normal,
                  !self.spokenSendAutoStopTriggered,
                  SpokenSendParser.canCompleteImmediateStop(
                      self.asr.partialTranscription,
                      phrase: self.settings.spokenSendPhrase,
                      spokenSendEnabled: self.settings.spokenSendEnabled,
                      sendImmediatelyEnabled: self.settings.spokenSendImmediatelyEnabled,
                      quietDuration: quietDuration,
                      armedText: self.spokenSendArming.armedText
                  )
            else {
                if self.overlayLifecycleID == expectedOverlayLifecycleID,
                   NotchContentState.shared.spokenSendCountdownID == expectedCountdownID
                {
                    self.spokenSendAutoStopTask = nil
                    self.stopSpokenSendVoiceActivityMonitoring()
                    self.spokenSendCountdownStartedAt = nil
                    if NotchContentState.shared.spokenSendIndicatorState == .countingDown {
                        NotchContentState.shared.setSpokenSendIndicatorState(.hidden)
                    }
                }
                return
            }

            self.spokenSendAutoStopTask = nil
            self.stopSpokenSendVoiceActivityMonitoring()
            self.spokenSendCountdownStartedAt = nil
            self.spokenSendAutoStopTriggered = true
            NotchContentState.shared.setSpokenSendIndicatorState(.sending)
            DebugLogger.shared.info("Spoken Send countdown completed; stopping dictation", source: "ContentView")
            await self.stopAndProcessTranscription(route: .normal)
        }
    }

    private func handleSpokenSendAudioLevel(_ level: CGFloat) {
        guard SpokenSendParser.isMeaningfulVoiceActivity(level) else { return }

        let activityAt = ProcessInfo.processInfo.systemUptime
        self.spokenSendLastVoiceActivityAt = activityAt
        guard let countdownStartedAt = self.spokenSendCountdownStartedAt,
              SpokenSendParser.shouldCancelCountdownForVoiceActivity(
                  countdownStartedAt: countdownStartedAt,
                  voiceActivityAt: activityAt
              ),
              self.spokenSendAutoStopTask != nil
        else {
            return
        }

        self.spokenSendAutoStopTask?.cancel()
        self.spokenSendAutoStopTask = nil
        self.stopSpokenSendVoiceActivityMonitoring()
        self.spokenSendCountdownStartedAt = nil
        if NotchContentState.shared.spokenSendIndicatorState == .countingDown {
            NotchContentState.shared.setSpokenSendIndicatorState(.hidden)
        }
    }

    private func startSpokenSendVoiceActivityMonitoring() {
        guard self.spokenSendVoiceActivityCancellable == nil else { return }
        self.spokenSendVoiceActivityCancellable = self.asr.audioLevelPublisher
            .receive(on: RunLoop.main)
            .sink { level in
                self.handleSpokenSendAudioLevel(level)
            }
    }

    private func stopSpokenSendVoiceActivityMonitoring() {
        self.spokenSendVoiceActivityCancellable?.cancel()
        self.spokenSendVoiceActivityCancellable = nil
    }

    private func hideOverlayAsync(reason: String) {
        let expectedOverlayLifecycleID = self.overlayLifecycleID
        self.appBench("overlay_hide_request reason=\(reason) lifecycle=\(expectedOverlayLifecycleID)")
        Task { @MainActor in
            guard self.overlayLifecycleID == expectedOverlayLifecycleID else {
                self.appBench(
                    "overlay_hide_skipped reason=\(reason) staleLifecycle=\(expectedOverlayLifecycleID) currentLifecycle=\(self.overlayLifecycleID)"
                )
                return
            }

            let overlayHideStartedAt = ProcessInfo.processInfo.systemUptime
            await self.menuBarManager.finishProcessingAndHideOverlay()
            self.appBench(
                "overlay_hidden reason=\(reason) elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - overlayHideStartedAt) * 1000).rounded()))"
            )
        }
    }

    private func persistDictationAudioIfNeeded(
        _ snapshot: DictationAudioSnapshot?,
        entryID: UUID,
        timestamp: Date,
        model: String
    ) {
        guard SettingsStore.shared.saveTranscriptionHistory,
              SettingsStore.shared.saveAudioWithTranscriptionHistory,
              let snapshot = snapshot
        else {
            return
        }
        let saveGeneration = TranscriptionHistoryStore.shared.audioSaveGeneration

        Task.detached(priority: .utility) {
            let result: (metadata: DictationAudioMetadata?, error: String?) = {
                do {
                    let metadata = try DictationAudioHistoryStore.shared.save(
                        snapshot: snapshot,
                        entryID: entryID,
                        timestamp: timestamp,
                        model: model
                    )
                    return (metadata, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }()

            await MainActor.run {
                if let metadata = result.metadata {
                    TranscriptionHistoryStore.shared.attachAudio(
                        metadata,
                        to: entryID,
                        expectedSaveGeneration: saveGeneration
                    )
                } else if let error = result.error {
                    DebugLogger.shared.error("Failed to save dictation audio: \(error)", source: "ContentView")
                }
            }
            if let metadata = result.metadata {
                DictationAudioHistoryStore.shared.completePendingSave(fileName: metadata.fileName)
            }
        }
    }

    // mVoice: the old mVoice onboarding (steps 4 and 5 caught dictation in a sandbox) is gone.
    // MVOnboardingView's try-it step is a normal text field, so dictation pastes as usual.
    private var isOnboardingVoicePlaygroundStepActive: Bool { false }

    private var isOnboardingSandboxRouteActive: Bool { false }

    private func currentDictationOutputRouteForHotkeyStop() -> DictationOutputRoute {
        let isDictationMode = self.activeRecordingMode == .dictate

        if OnboardingDictationOutputPolicy.usesSandbox(
            onboardingPracticeActive: self.isOnboardingSandboxRouteActive,
            isDictation: isDictationMode,
            targetProcessID: NotchContentState.shared.recordingTargetPID,
            mvVoiceProcessID: ProcessInfo.processInfo.processIdentifier
        ) {
            return .onboardingSandbox
        }
        return .normal
    }

    /// Re-inserts the most recent transcription into the focused text field using the same
    /// clipboard-free insertion path as live dictation. Unlike copy, this never touches the
    /// system clipboard, and unlike reprocess, it pastes the existing text verbatim (no new
    /// history entry, no reformatting). Useful when the original auto-insert dropped the tail.
    private func pasteLastDictationFromHistory() {
        AnalyticsService.shared.recordPasteLast()
        guard let last = TranscriptionHistoryStore.shared.entries.first else {
            DebugLogger.shared.info("Actions: Paste requested but history is empty", source: "ContentView")
            return
        }

        // Prefer the processed text (what was actually delivered, possibly AI-enhanced),
        // falling back to raw for older entries or when enhancement was off.
        let processed = last.processedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = last.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = processed.isEmpty ? raw : processed
        guard !text.isEmpty else {
            DebugLogger.shared.info("Actions: Paste skipped because latest history text is empty", source: "ContentView")
            return
        }
        self.pasteHistoryText(text)
    }

    private func pasteHistoryText(_ text: String) {
        Task { @MainActor in
            // Only one paste may be pending at a time. Because the paste waits for the modifier keys
            // to release, a quick double/triple-tap of the chord would otherwise queue several Tasks
            // that all insert at once on release. This collapses them to a single paste while still
            // allowing a deliberate repeat (press, it lands, then press again).
            guard !Self.isPasteLastInProgress else {
                DebugLogger.shared.info("Actions: Paste skipped - a paste is already pending", source: "ContentView")
                return
            }
            Self.isPasteLastInProgress = true
            defer { Self.isPasteLastInProgress = false }

            // The hotkey fires on key-down while its own modifier keys (e.g. ⌘⌃) are still
            // physically held. Synthesizing text in that state makes the target app treat the
            // characters as keyboard shortcuts and drop them, so the paste lands once the keys are
            // released — effectively "paste when you let go". The timeout is generous so a normal
            // hold (or a quick repeated press) still pastes on release; it only aborts if a modifier
            // is genuinely stuck, rather than typing a corrupted/destructive shortcut sequence.
            guard await Self.waitForHotkeyModifiersReleased(timeout: 5) else {
                DebugLogger.shared.info("Actions: Paste aborted - modifier keys still held after timeout", source: "ContentView")
                return
            }

            // Re-check here rather than only at the hotkey trigger: the overlay menu entry point
            // has no pre-check, and the wait above may have elapsed since the trigger fired.
            guard !self.asr.isRunning else {
                DebugLogger.shared.info("Actions: Paste skipped - recording in progress", source: "ContentView")
                return
            }

            // Paste Last is a new insertion at the current cursor, independent of
            // the previous recording's saved target. Never restore that older focus here.
            guard let targetPID = TypingService.currentFocusedPID(), targetPID != ProcessInfo.processInfo.processIdentifier else {
                DebugLogger.shared.info("Actions: Paste skipped - no external target field available", source: "ContentView")
                return
            }
            let appInfo = self.getCurrentAppInfo()
            let outputPlan = ASRService.makeDictationLiteralOutputPlan(
                for: text,
                appName: appInfo.name,
                bundleID: appInfo.bundleId,
                windowTitle: appInfo.windowTitle
            )
            let result = await self.asr.typeOutputPlanToActiveField(
                outputPlan,
                preferredTargetPID: targetPID
            )
            if case let .recoverableFailure(failure) = result {
                self.showTextDeliveryFailure(failure, transcript: text)
            } else {
                DebugLogger.shared.info("Actions: Pasted latest transcription into focused field", source: "ContentView")
            }
        }
    }

    /// Guards against overlapping paste insertions: only one "paste last transcription" may be
    /// pending at a time (see pasteLastDictationFromHistory). A rapid re-tap while one is still
    /// waiting for the modifier keys to release is ignored rather than queuing a duplicate insert.
    /// Only ever touched on the main actor.
    private static var isPasteLastInProgress = false

    /// Polls until the keyboard modifier keys are released, returning `true` once they are, or
    /// `false` if the timeout elapses with keys still held. Used before synthesizing a paste so the
    /// inserted characters aren't swallowed as modifier+key shortcuts.
    private static func waitForHotkeyModifiersReleased(timeout: TimeInterval) async -> Bool {
        let relevant: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
        let start = Date()
        while Date().timeIntervalSince(start) < timeout {
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if flags.isDisjoint(with: relevant) {
                return true
            }
            try? await Task.sleep(nanoseconds: 15_000_000) // 15ms
        }
        return false
    }

    private func setActiveRecordingMode(_ mode: ActiveRecordingMode) {
        self.activeRecordingMode = mode
    }

    private func clearActiveRecordingMode() {
        self.setActiveRecordingMode(.none)
    }

    /// Capture app context at start to avoid mismatches if the user switches apps mid-session
    private func startRecording() -> Task<Void, Never>? {
        guard !self.isSavingCancelledRecording, self.processingDictationLifecycleID == nil else { return nil }
        // Browsing the demo must not send dictation to a previously focused app.
        guard !self.presentExclusiveActivityBlockIfNeeded() else { return nil }
        let model = SettingsStore.shared.selectedSpeechModel
        DebugLogger.shared.info(
            "ContentView: startRecording() for model=\(model.displayName), supportsStreaming=\(model.supportsStreaming)",
            source: "ContentView"
        )
        guard !self.asr.isRunningOrStarting else {
            DebugLogger.shared.debug("ContentView: start ignored because capture is already active", source: "ContentView")
            return nil
        }
        self.advanceOverlayLifecycle()
        self.setActiveRecordingMode(.dictate)
        let shouldShowDictationOverlay = self.asr.micStatus == .authorized
        let shouldPlayStartSound = self.asr.micStatus == .authorized

        // Ensure normal dictation mode is set
        if shouldShowDictationOverlay {
            self.menuBarManager.setOverlayMode(.dictation)
            self.menuBarManager.showRecordingOverlayImmediately()
            DebugLogger.shared.benchmark(
                "APP_BENCH",
                message: "overlay_phase phase=connecting",
                source: "AppBenchmark"
            )
        }

        let captureOverlayLifecycleID = self.overlayLifecycleID
        let captureTask = Task {
            guard !Task.isCancelled else {
                self.clearCancelledCaptureStart(lifecycleID: captureOverlayLifecycleID, mode: .dictate)
                return
            }
            let startOutcome = await self.asr.start(onCaptureStarted: {
                if shouldPlayStartSound {
                    TranscriptionSoundPlayer.shared.playStartSound()
                }
                self.captureRecordingContext()
                DebugLogger.shared.benchmark(
                    "APP_BENCH",
                    message: "overlay_phase phase=recording trigger=first_pcm",
                    source: "AppBenchmark"
                )
            })
            guard !Task.isCancelled else {
                self.clearCancelledCaptureStart(lifecycleID: captureOverlayLifecycleID, mode: .dictate)
                return
            }
            if startOutcome == .failed {
                self.menuBarManager.hideRecordingOverlayImmediately(reason: "asr_start_failed")
            }
        }

        // Pre-load model in background while recording (avoids 10s freeze on stop)
        Task {
            do {
                DebugLogger.shared.debug("ContentView: pre-load model task started", source: "ContentView")
                try await self.asr.ensureAsrReady()
                DebugLogger.shared.debug("Model pre-loaded during recording", source: "ContentView")
            } catch {
                DebugLogger.shared.error("Failed to pre-load model: \(error)", source: "ContentView")
            }
        }
        return captureTask
    }

    private func awaitCaptureStart(_ captureTask: Task<Void, Never>?) async {
        guard let captureTask else { return }
        await withTaskCancellationHandler {
            await captureTask.value
        } onCancel: {
            captureTask.cancel()
        }
    }

    private func clearCancelledCaptureStart(lifecycleID: UInt64, mode: ActiveRecordingMode) {
        guard self.overlayLifecycleID == lifecycleID,
              !self.asr.isRunningOrStarting,
              self.activeRecordingMode == mode || self.activeRecordingMode == .none
        else { return }
        self.clearActiveRecordingMode()
        self.menuBarManager.hideRecordingOverlayImmediately(reason: "capture_start_cancelled")
    }

    private func presentExclusiveActivityBlockIfNeeded() -> Bool {
        guard let activity = self.asr.activeExclusiveActivity else { return false }
        let message = ASRActivityError.activityInProgress(activity).localizedDescription
        self.asr.errorTitle = String(localized: "Dictation Unavailable")
        self.asr.errorMessage = message
        self.asr.showError = true
        AccessibilityNotification.Announcement(String(localized: "Dictation unavailable. \(message)")).post()
        DebugLogger.shared.info(
            "ContentView: dictation start blocked by \(activity.rawValue)",
            source: "ContentView"
        )
        return true
    }

    /// Restores only the window and element captured when recording started.
    private func prepareRecordingTargetForDelivery(_ transcript: String, keepBackup: Bool, needsRestoration: Bool = true, isOutputValid: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard isOutputValid() else { return false }
        guard needsRestoration else { return true }
        return await PasteDeliveryCoordinator.shared.prepareForDelivery(transcript, preserveTranscriptOnClipboard: keepBackup, isOutputValid: isOutputValid) {
            await self.restoreFocusToRecordingTarget(isOutputValid: isOutputValid)
        }
    }

    private func restoreFocusToRecordingTarget(isOutputValid: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard let context = NotchContentState.shared.recordingTargetContext else { return false }
        let pid = context.pid
        let startedAt = ProcessInfo.processInfo.systemUptime
        self.appBench("focus_restore_start targetPID=\(pid)")
        let result = await TypingService.prepareTargetForDelivery(context, isOutputValid: isOutputValid)
        self.appBench(
            "focus_restore_result result=\(result.rawValue) elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000).rounded()))"
        )
        DebugLogger.shared.debug(
            "Restore focus result: \(result.rawValue), targetPID: \(pid)",
            source: "ContentView"
        )
        self.appBench("focus_restore_settle_done delayMs=0")
        return result.isReady
    }

    // MARK: - ASR Model Management

    /// Manual download trigger - downloads models when user clicks button
    private func downloadModels() async {
        DebugLogger.shared.debug("User initiated model download", source: "ContentView")

        do {
            try await self.asr.ensureAsrReady()
            DebugLogger.shared.info("Model download completed successfully", source: "ContentView")
        } catch {
            DebugLogger.shared.error("Failed to download models: \(error)", source: "ContentView")
        }
    }

    /// Delete models from disk
    private func deleteModels() async {
        DebugLogger.shared.debug("User initiated model deletion", source: "ContentView")

        do {
            try await self.asr.clearModelCache()
            DebugLogger.shared.info("Models deleted successfully", source: "ContentView")
        } catch {
            DebugLogger.shared.error("Failed to delete models: \(error)", source: "ContentView")
        }
    }

    // MARK: - ASR Model Preloading

    private func preloadASRModel() async {
        // DEPRECATED: No longer auto-loads on startup - models downloaded manually
        DebugLogger.shared.debug("Skipping auto-preload - models downloaded manually via UI", source: "ContentView")
    }

    // MARK: - Model Management

    private func initializeHotkeyManagerIfNeeded() {
        NotchContentState.shared.onCancelRequested = {
            _ = self.handleCancelShortcut()
        }

        guard self.hotkeyManager == nil else { return }

        self.hotkeyManager = GlobalHotkeyManager(
            asrService: self.asr,
            primaryShortcuts: self.primaryDictationShortcuts,
            startRecordingCallback: {
                DebugLogger.shared.debug("ContentView: startRecordingCallback invoked by hotkey", source: "ContentView")
                await self.awaitCaptureStart(self.startRecording())
            },
            dictationModeCallback: {
                DebugLogger.shared.info("Dictate mode triggered", source: "ContentView")
                DebugLogger.shared.debug(
                    "ContentView: selected model for dictate hotkey=\(SettingsStore.shared.selectedSpeechModel.displayName)",
                    source: "ContentView"
                )
                await self.awaitCaptureStart(self.beginDictationRecording(mode: .dictate))
            },
            stopAndProcessCallback: { toggleStopRequestedAt in
                let route = self.currentDictationOutputRouteForHotkeyStop()
                DebugLogger.shared.info("Hotkey stop callback using route: \(route.rawValue)", source: "ContentView")
                await self.stopAndProcessTranscription(
                    route: route,
                    toggleStopRequestedAt: toggleStopRequestedAt
                )
            },
            isDictateRecordingProvider: {
                self.activeRecordingMode == .dictate
            },
            isShortcutCaptureActiveProvider: {
                self.isRecordingAnyShortcutCapture
            },
            shortcutCaptureHandler: {
                self.handleShortcutCaptureEvent($0)
            }
        )
        #if DEBUG
        self.hotkeyManager?.registerDebugToggleTriggerIfEnabled()
        #endif

        self.hotkeyManagerInitialized = self.hotkeyManager?.validateEventTapHealth() ?? false

        self.hotkeyManager?.setHotkeyMode(self.hotkeyMode)

        // Set cancel callback for Escape key handling (closes transient UI, resets recording state)
        // Distinguishes suggestion dismissal from recording cancellation.
        self.hotkeyManager?.setCancelCallback {
            self.handleCancelShortcutResult()
        }

        // Re-insert the most recent transcription on demand (no clipboard involved).
        self.hotkeyManager?.setPasteLastTranscriptionCallback {
            self.pasteLastDictationFromHistory()
        }

        // Monitor initialization status
        Task {
            // Give some time for initialization
            try? await Task.sleep(nanoseconds: 3_000_000_000) // 3 seconds

            await MainActor.run {
                self.hotkeyManagerInitialized = self.hotkeyManager?.validateEventTapHealth() ?? false
                DebugLogger.shared.debug("Initial hotkey manager health check: \(self.hotkeyManagerInitialized)", source: "ContentView")

                // If still not initialized and accessibility is enabled, try reinitializing
                if !self.hotkeyManagerInitialized && self.accessibilityEnabled {
                    self.hotkeyManagerInitialized = self.hotkeyManager?.validateEventTapHealth() ?? false
                    DebugLogger.shared.debug("Initial hotkey manager health check: \(self.hotkeyManagerInitialized)", source: "ContentView")

                    // If still not initialized and accessibility is enabled, try reinitializing
                    if !self.hotkeyManagerInitialized && self.accessibilityEnabled {
                        DebugLogger.shared.debug("Hotkey manager not healthy, attempting reinitalization", source: "ContentView")
                        self.hotkeyManager?.reinitialize()
                    }
                }
            }
        }
    }

    @discardableResult
    private func handleCancelShortcut() -> Bool {
        self.handleCancelShortcutResult() != .unhandled
    }

    private func handleCancelShortcutResult() -> GlobalHotkeyManager.CancelHandlingResult {
        if self.isSavingCancelledRecording { return .cancelled }
        var handled = false

        if DictionaryCorrectionOverlayController.shared.isPresented {
            DictionaryCorrectionOverlayController.shared.dismiss()
            return .dismissedOverlay
        }
        if let lifecycleID = self.processingDictationLifecycleID {
            // A stop already owns the audio; suppress its pending output without stopping again.
            self.cancelledOutputLifecycleID = lifecycleID
            handled = true
        } else if self.asr.isRunningOrStarting {
            let preservesHistory = self.settings.saveTranscriptionHistory && self.asr.isRunning && !self.asr.isDictionaryTrainingCaptureActive
                && self.activeRecordingMode == .dictate
                && self.currentDictationOutputRouteForHotkeyStop() != .onboardingSandbox
            if preservesHistory {
                self.isSavingCancelledRecording = true
                self.cancelledOutputLifecycleID = self.overlayLifecycleID
                let manager = self.hotkeyManager
                let stopLockStartedAt = manager?.traceStopLocked()
                Task {
                    defer {
                        self.isSavingCancelledRecording = false
                        if let stopLockStartedAt { manager?.traceStopUnlocked(since: stopLockStartedAt) }
                    }
                    await self.stopAndProcessTranscription(route: .historyOnly)
                }
            } else {
                let isOnboardingTryout = self.isOnboardingVoicePlaygroundStepActive
                Task {
                    await self.asr.stopWithoutTranscription()
                    if isOnboardingTryout {
                        AnalyticsService.shared.recordOnboardingTryoutAttemptResult(outcome: .cancelled)
                    }
                }
                self.clearActiveRecordingMode()
            }
            handled = true
        } else if self.activeRecordingMode != .none {
            self.clearActiveRecordingMode()
            handled = true
        }

        if handled {
            self.menuBarManager.beginProcessingCompletionAndHideOverlay()
            handled = true
        }
        if handled {
            self.spokenSendAutoStopTask?.cancel()
            self.spokenSendAutoStopTask = nil
            self.stopSpokenSendVoiceActivityMonitoring()
            self.spokenSendCountdownStartedAt = nil
            self.hotkeyManager?.resetModifierOnlyShortcutTracking(reason: .cancel)
        }
        return handled ? .cancelled : .unhandled
    }

    // MARK: - Model Management Helpers

    // Deprecated: hotkey persistence is handled via SettingsStore
}

// SidebarItem enum moved to top of file

// AudioDevice and AudioHardwareObserver moved to Services/AudioDeviceService.swift

// MARK: - ContentView Playground & Onboarding Helpers

extension ContentView {

    private func canBeginDictationRecording() -> Bool {
        guard !self.isSavingCancelledRecording, self.processingDictationLifecycleID == nil else { return false }
        guard !self.presentExclusiveActivityBlockIfNeeded() else { return false }
        return !self.asr.isRunningOrStarting && !self.asr.isDictionaryTrainingCaptureActive
    }

    private func beginDictationRecording(
        mode: ActiveRecordingMode,
        startMethod: AnalyticsOnboardingTryoutStartMethod = .hotkey
    ) -> Task<Void, Never>? {
        guard self.canBeginDictationRecording() else { return nil }
        DebugLogger.shared.debug("CLOSE_DETAIL nextStartRequested uptime=\(ProcessInfo.processInfo.systemUptime)", source: "StopTiming")
        self.appBench("begin_recording mode=\(mode.rawValue)")
        if self.isOnboardingVoicePlaygroundStepActive {
            self.asr.finalText = ""
            self.settings.onboardingPlaygroundValidated = false
            self.settings.onboardingPlaygroundSkipped = false
            self.settings.playgroundUsed = false
            self.playgroundUsed = false
        }
        self.setActiveRecordingMode(mode)
        guard !self.asr.isRunningOrStarting else {
            self.appBench("asr_start_skipped reason=already_running_or_starting")
            return nil
        }
        let isOnboardingTryout = self.isOnboardingVoicePlaygroundStepActive && mode == .dictate
        if isOnboardingTryout {
            AnalyticsService.shared.recordOnboardingTryoutAttemptStarted(startMethod: startMethod)
        }
        self.advanceOverlayLifecycle()
        if self.asr.micStatus == .authorized {
            self.appBench("overlay_mode_request mode=Dictation")
            self.menuBarManager.setOverlayMode(.dictation)
            self.menuBarManager.showRecordingOverlayImmediately()
            self.appBench("overlay_mode_requested mode=Dictation")
            self.appBench("overlay_phase phase=connecting")
        }
        let captureOverlayLifecycleID = self.overlayLifecycleID
        return Task {
            guard !Task.isCancelled else {
                self.clearCancelledCaptureStart(lifecycleID: captureOverlayLifecycleID, mode: mode)
                return
            }
            let asrStartStartedAt = ProcessInfo.processInfo.systemUptime
            DebugLogger.shared.benchmark("APP_BENCH", message: "asr_start_call", source: "AppBenchmark")
            let startOutcome = await self.asr.start(onCaptureStarted: {
                if SettingsStore.shared.enableTranscriptionSounds {
                    TranscriptionSoundPlayer.shared.playStartSound()
                }
                self.captureRecordingContext()
                self.appBench("overlay_phase phase=recording trigger=first_pcm")
            })
            guard !Task.isCancelled else {
                self.clearCancelledCaptureStart(lifecycleID: captureOverlayLifecycleID, mode: mode)
                return
            }
            if startOutcome == .failed {
                self.menuBarManager.hideRecordingOverlayImmediately(reason: "asr_start_failed")
                if isOnboardingTryout {
                    AnalyticsService.shared.recordOnboardingTryoutAttemptResult(
                        outcome: .error,
                        failureStage: .audioStart
                    )
                }
            }
            DebugLogger.shared.benchmark(
                "APP_BENCH",
                message: "asr_start_return elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - asrStartStartedAt) * 1000).rounded()))",
                source: "AppBenchmark"
            )
        }
    }

    private func benchmarkLoadAverage() -> String {
        var loadAverages = [Double](repeating: 0, count: 3)
        let loadSampleCount = getloadavg(&loadAverages, 3)
        return loadSampleCount > 0 ? String(format: "%.1f", loadAverages[0]) : "nil"
    }

    private func appBench(_ message: @autoclosure () -> String) {
        DebugLogger.shared.benchmark("APP_BENCH", message: message(), source: "AppBenchmark")
    }

    private var onboardingVoiceModelReady: Bool {
        self.asr.isAsrReady
    }

    private var onboardingMicrophoneReady: Bool {
        self.asr.micStatus == .authorized
    }

    private var onboardingAccessibilityReady: Bool {
        self.accessibilityEnabled
    }

    @MainActor
    private func revealAppInFinder() {
        let appPath = Bundle.main.bundlePath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: appPath)])
    }

    private func openApplicationsFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
    }
}

// MARK: - ContentView Accessibility & Lifecycle Helpers

extension ContentView {
    func completeOnboardingIfPossible(selecting target: SidebarItem? = nil) {
        let missingRequirements = self.missingOnboardingCompletionRequirements()
        guard missingRequirements.isEmpty else {
            self.presentOnboardingCompletionBlocked(missingRequirements)
            return
        }

        self.completeOnboarding(selecting: target)
    }

    private func completeOnboarding(selecting target: SidebarItem? = nil) {
        self.settings.onboardingCompleted = true
        self.navigateToApp(target ?? .history)
        ReadyTipPresenter.shared.showAfterOnboarding(self.menuBarManager)
    }

    private func missingOnboardingCompletionRequirements() -> [String] {
        var missing: [String] = []

        if !self.onboardingVoiceModelReady {
            missing.append(String(localized: "voice model"))
        }
        if !self.onboardingMicrophoneReady {
            missing.append(String(localized: "microphone access"))
        }
        if !self.onboardingAccessibilityReady {
            missing.append(String(localized: "Accessibility access"))
        }

        return missing
    }

    private func presentOnboardingCompletionBlocked(_ missingRequirements: [String]) {
        let missingText = missingRequirements.joined(separator: ", ")
        DebugLogger.shared.warning(
            "Onboarding completion blocked; missing=\(missingText)",
            source: "ContentView"
        )
        self.asr.errorTitle = String(localized: "Setup Isn't Complete")
        self.asr.errorMessage = String(localized: "Finish \(missingText) to continue.")
        self.asr.showError = true
    }

    func checkAccessibilityPermissions() -> Bool {
        return AXIsProcessTrusted()
    }

    @discardableResult
    private func refreshAccessibilityPermissionState() -> Bool {
        let trusted = self.checkAccessibilityPermissions()
        MVPermissionPane.accessibility.rememberIfGranted(trusted)
        let newlyGranted = trusted && !self.accessibilityEnabled
        if trusted != self.accessibilityEnabled {
            self.accessibilityEnabled = trusted
        }
        if newlyGranted,
           UserDefaults.standard.bool(forKey: self.accessibilityRestartFlagKey),
           !UserDefaults.standard.bool(forKey: self.hasAutoRestartedForAccessibilityKey)
        {
            UserDefaults.standard.set(true, forKey: self.hasAutoRestartedForAccessibilityKey)
            DebugLogger.shared.info("Auto-restarting app after accessibility grant", source: "ContentView")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.restartApp()
            }
        }
        return trusted
    }

    func openAccessibilitySettings() {
        let requestID = UUID()
        self.accessibilityGuideRequestID = requestID
        self.didOpenAccessibilityPane = true
        UserDefaults.standard.set(true, forKey: self.accessibilityRestartFlagKey)
        self.startAccessibilityPolling()
        self.positionWindowBesideSystemSettings(requestID: requestID)
        MVPermissionGuide.shared.start(
            .accessibility,
            onGranted: {
                self.refreshAccessibilityPermissionState()
                self.finishAccessibilityPermissionFlow()
            },
            onDismissed: {
                self.finishAccessibilityPermissionFlow()
            }
        )
    }

    private func positionWindowBesideSystemSettings(requestID: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            guard self.accessibilityGuideRequestID == requestID else { return }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "mVoice" }) ?? NSApp.keyWindow else {
                return
            }

            let screen = MVPermissionGuide.settingsWindowFrame()
                .flatMap { settingsFrame in
                    NSScreen.screens.first { $0.frame.intersects(settingsFrame) }
                } ?? window.screen ?? NSScreen.main
            guard let screen else { return }

            let visibleFrame = screen.visibleFrame
            let currentSize = window.frame.size
            let guideWidth = min(currentSize.width, max(640, visibleFrame.width * 0.42))
            let guideHeight = min(currentSize.height, visibleFrame.height - 56)
            let targetSize = NSSize(width: guideWidth, height: guideHeight)

            let settingsFrame = MVPermissionGuide.settingsWindowFrame()
            let gap: CGFloat = 20
            let targetX: CGFloat
            if let settingsFrame, settingsFrame.maxX + gap + targetSize.width <= visibleFrame.maxX {
                targetX = settingsFrame.maxX + gap
            } else if let settingsFrame, settingsFrame.minX - gap - targetSize.width >= visibleFrame.minX {
                targetX = settingsFrame.minX - gap - targetSize.width
            } else {
                targetX = visibleFrame.maxX - targetSize.width - 24
            }

            let targetY: CGFloat
            if let settingsFrame {
                targetY = min(
                    visibleFrame.maxY - targetSize.height - 16,
                    max(visibleFrame.minY + 16, settingsFrame.maxY - targetSize.height)
                )
            } else {
                targetY = visibleFrame.midY - (targetSize.height / 2)
            }

            window.setFrame(
                NSRect(origin: NSPoint(x: targetX, y: targetY), size: targetSize),
                display: true,
                animate: true
            )
            window.orderBack(nil)
        }
    }

    private func finishAccessibilityPermissionFlow() {
        self.accessibilityGuideRequestID = nil
        self.didOpenAccessibilityPane = false
        self.showRestartPrompt = false
        UserDefaults.standard.set(false, forKey: self.accessibilityRestartFlagKey)
        MVPermissionGuide.shared.close(.accessibility)
        self.stopAccessibilityPolling()
    }

    func restartApp() {
        // Clear pending flag and hide prompt before restarting
        UserDefaults.standard.set(false, forKey: self.accessibilityRestartFlagKey)
        self.showRestartPrompt = false
        AppDelegate.restartAfterSaving()
    }

    func startAccessibilityPolling() {
        // Keep polling until macOS reports the current process is trusted. The restart guard
        // only prevents restart loops; it must not prevent the UI from noticing permission changes.
        guard !self.accessibilityEnabled else { return }

        // Cancel any existing polling task
        self.accessibilityPollingTask?.cancel()

        // Start background polling
        self.accessibilityPollingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000) // Poll every 2 seconds

                // Check if permission was granted
                let nowTrusted = AXIsProcessTrusted()
                if nowTrusted && !self.accessibilityEnabled {
                    await MainActor.run {
                        DebugLogger.shared.info("Accessibility permission granted", source: "ContentView")
                        self.refreshAccessibilityPermissionState()
                        self.finishAccessibilityPermissionFlow()
                    }
                    break // Stop polling after triggering restart
                }
            }
        }
    }

    private func stopAccessibilityPolling() {
        self.accessibilityPollingTask?.cancel()
        self.accessibilityPollingTask = nil
    }
}

// swiftlint:enable type_body_length

@MainActor
private enum SidebarSymbolCache {
    private static let symbolNames = [
        "waveform",
        "brain",
        "cpu",
        "wand.and.stars",
        "text.book.closed.fill",
        "terminal.fill",
        "doc.text.fill",
        "person.2.fill",
        "clock.arrow.circlepath",
        "chart.bar.fill",
        "house.fill",
        "house",
        "doc.text.magnifyingglass",
        "envelope.fill",
        "character.book.closed",
        // Settings sections (SettingsSection.systemImage)
        "gearshape",
        "mic",
        "keyboard",
        "speaker.wave.2",
        "lock.shield",
        "viewfinder",
    ]

    private static let images: [String: NSImage] = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
            .applying(.preferringHierarchical())
        var images: [String: NSImage] = [:]

        for name in symbolNames {
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
            else { continue }

            image.isTemplate = true
            image.cacheMode = .always
            images[name] = image
        }

        return images
    }()

    static func image(named name: String) -> NSImage {
        self.images[name] ?? NSImage(systemSymbolName: "questionmark", accessibilityDescription: nil) ?? NSImage()
    }
}

extension View {
    func sidebarOptionHover(isSelected: Bool, reduceMotion: Bool) -> some View {
        modifier(SidebarOptionHoverModifier(isSelected: isSelected, reduceMotion: reduceMotion))
    }
}

private struct SidebarOptionHoverModifier: ViewModifier {
    let isSelected: Bool
    let reduceMotion: Bool

    @Environment(\.theme) private var theme
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(self.backgroundColor)
            )
            .padding(.horizontal, -5)
            .padding(.vertical, -3)
            .contentShape(Rectangle())
            .onHover { self.isHovered = $0 }
            .animation(.easeOut(duration: self.reduceMotion ? 0.08 : 0.12), value: self.isHovered)
    }

    private var backgroundColor: Color {
        if self.isSelected {
            return self.theme.palette.accent
        }
        return Color.primary.opacity(self.isHovered ? 0.08 : 0)
    }
}

private extension ContentView {
    func reloadSettingsStateAfterBackupRestore() {
        self.primaryDictationShortcuts = SettingsStore.shared.primaryDictationShortcuts
        self.cancelRecordingHotkeyShortcut = SettingsStore.shared.cancelRecordingHotkeyShortcut
        self.playgroundUsed = SettingsStore.shared.playgroundUsed
        self.visualizerNoiseThreshold = SettingsStore.shared.visualizerNoiseThreshold
        self.selectedOutputUID = SettingsStore.shared.preferredOutputDeviceUID ?? ""
        self.enableDebugLogs = SettingsStore.shared.enableDebugLogs
        self.hotkeyMode = SettingsStore.shared.hotkeyMode
        self.copyToClipboard = SettingsStore.shared.copyTranscriptionToClipboard
        self.launchAtStartup = SettingsStore.shared.launchAtStartup
        self.showInDock = SettingsStore.shared.showInDock

        self.hotkeyManager?.updatePrimaryShortcuts(self.primaryDictationShortcuts)

        self.refreshDevices()
    }
}
