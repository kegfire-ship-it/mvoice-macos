import AppKit
import Combine
import SwiftUI

enum MenuBarNavigationDestination: String {
    case customDictionary
    case microphoneSettings
    case settings
    case preferences
}

@MainActor
final class MenuBarManager: NSObject, ObservableObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    /// The menu bar icon, for the «mVoice готов» popover that points at it.
    var statusItemButton: NSStatusBarButton? { self.statusItem?.button }
    private var menu: NSMenu?
    private var isSetup: Bool = false
    private var hostedWindow: NSWindow?

    // Cached menu items to avoid rebuilding entire menu
    private var statusMenuItem: NSMenuItem?
    private var microphoneMenuItem: NSMenuItem?
    private var microphoneSubmenu: NSMenu?

    // References to app state
    private weak var asrService: ASRService?
    private var cancellables = Set<AnyCancellable>()
    private var hasDeferredStopMenuRefresh = false
    private var hasDeferredStoppedRecordingState = false
    private var configuredASRIdentifier: ObjectIdentifier?

    /// Overlay management (persistent, independent of window lifecycle)
    private var overlayVisible: Bool = false

    /// Track when AI processing is active.
    /// When recording stops, ASRService flips `isRunning` to false, which would normally hide the
    /// overlay. During post-processing we want the overlay to stay visible until processing ends.
    private var isProcessingActive: Bool = false
    private let pasteRecoveryInbox = PasteRecoveryInbox()
    private var pasteRecoveryExpiryTask: Task<Void, Never>?

    @Published var isRecording: Bool = false

    /// Recording or still turning speech into text: updates wait until this is false.
    var isDictationBusy: Bool { self.isRecording || self.isProcessingActive }

    /// «Обновить до 1.1…» on top of the menu while a new version is waiting.
    private var updateMenuItem: NSMenuItem?
    private var updateMenuSeparator: NSMenuItem?
    private var updaterObservation: AnyCancellable?

    /// One-shot navigation requests from the menu bar into the main window UI.
    /// The manager clears each generation after the front-most view has handled it.
    @Published var requestedNavigationDestination: MenuBarNavigationDestination? = nil
    private var navigationRequestGeneration: UInt64 = 0

    /// Track current overlay mode for notch
    private var currentOverlayMode: OverlayMode = .dictation

    // Track pending overlay operations to prevent spam
    private var pendingShowOperation: DispatchWorkItem?
    private var pendingHideOperation: DispatchWorkItem?
    private var pendingProcessingShowOperation: DispatchWorkItem?
    /// Show immediately so users see the processing state right away.
    private let processingVisualDelay: DispatchTimeInterval = .milliseconds(0)
    /// Legacy debounce used by generic processing callers. Successful dictation
    /// completion dispatches output first, then hides the overlay asynchronously.
    private let processingHideDelay: DispatchTimeInterval = .milliseconds(80)

    override init() {
        super.init()
    }

    func initializeMenuBar() {
        guard !self.isSetup else { return }

        // Ensure we're on main thread and app is active
        DispatchQueue.main.async { [weak self] in
            self?.setupMenuBarSafely()
        }
    }

    deinit {
        statusItem = nil
    }

    func configure(asrService: ASRService) {
        let identifier = ObjectIdentifier(asrService)
        guard self.configuredASRIdentifier != identifier else { return }
        self.configuredASRIdentifier = identifier
        self.asrService = asrService
        asrService.audioCaptureFailurePresented
            .sink { [weak self, weak asrService] in
                guard let self, let asrService,
                      self.asrService === asrService,
                      asrService.showError, asrService.isRunning == false
                else { return }
                // The recording error must also be visible when the user only
                // uses the menu bar and has closed the main window.
                self.openMainWindow()
            }
            .store(in: &self.cancellables)
        // Warm the caret drop / card panels so the first dictation's appear animation is smooth.
        DispatchQueue.main.async { DropOverlay.prepare() }

        NotificationCenter.default.addObserver(forName: .mvPasteRecoveryAvailable, object: nil, queue: .main) { [weak self] note in
            guard let transcript = note.userInfo?["transcript"] as? String,
                  let verificationID = note.userInfo?["verificationID"] as? UInt64 else { return }
            let unverified = note.userInfo?["unverified"] as? Bool ?? false
            Task { @MainActor [weak self] in self?.queuePasteRecovery(transcript: transcript, verificationID: verificationID, unverified: unverified) }
        }

        // A live interface-language switch rebuilds the menu bar menu in the new language.
        NotificationCenter.default.publisher(for: .mvAppLanguageDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.statusMenuItem != nil else { return }
                self.buildMenuStructure()
            }
            .store(in: &self.cancellables)

        // Subscribe to recording state changes
        asrService.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] isRunning in
                guard let self else { return }
                if isRunning == false, self.isProcessingActive {
                    self.hasDeferredStoppedRecordingState = true
                    self.overlayBench("recording_state_deferred reason=processing_active")
                    self.handleOverlayState(isRunning: false, asrService: asrService)
                    return
                }
                if isRunning {
                    self.hasDeferredStoppedRecordingState = false
                    DebugLogger.shared.debug("WAVEFORM_LIVE", source: "StopTiming")
                }
                self.isRecording = isRunning
                self.updateMenuBarIcon()
                if asrService.defersStopUIInvalidation {
                    self.hasDeferredStopMenuRefresh = true
                } else {
                    self.updateMenu()
                }

                // Handle overlay lifecycle (independent of window state)
                self.handleOverlayState(isRunning: isRunning, asrService: asrService)
            }
            .store(in: &self.cancellables)

        asrService.deferredStopUIInvalidationDidFlush
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self,
                      self.hasDeferredStopMenuRefresh,
                      self.hasDeferredStoppedRecordingState == false
                else { return }
                self.hasDeferredStopMenuRefresh = false
                self.updateMenu()
            }
            .store(in: &self.cancellables)

        #if DEBUG
        // Queue behind the initial Combine values so app-hosted layout tests do
        // not race startup's empty transcript or stopped-recording notification.
        DispatchQueue.main.async { [weak asrService] in
            asrService?.initialMenuBarStateDeliveredForTests = true
        }
        #endif
    }

    private func handleOverlayState(isRunning: Bool, asrService: ASRService) {
        defer { if !isRunning { self.presentPendingPasteRecovery() } }
        self.overlayBench("handle_state isRunning=\(isRunning) overlayVisible=\(self.overlayVisible) processing=\(self.isProcessingActive) mode=\(self.currentOverlayMode.rawValue)")

        // Dictionary training owns its recording controls, so showing the
        // regular dictation notch here would create two competing overlays.
        if asrService.isDictionaryTrainingCaptureActive {
            self.pendingShowOperation?.cancel()
            self.pendingShowOperation = nil
            if self.overlayVisible {
                self.overlayVisible = false
                NotchOverlayManager.shared.hide()
            }
            return
        }

        // Don't hide the overlay while AI processing is active.
        // Without this, the notch can disappear during the short "Refining..." phase because
        // `isRunning` becomes false before post-processing completes.
        if !isRunning, self.isProcessingActive {
            self.overlayBench("handle_state_return reason=processing_active")
            return
        }

        // Prevent rapid state changes that could cause cycles
        guard self.overlayVisible != isRunning else {
            self.overlayBench("handle_state_return reason=visibility_unchanged")
            return
        }

        if isRunning {
            // Cancel any pending hide operation
            self.pendingHideOperation?.cancel()
            self.pendingHideOperation = nil

            self.overlayVisible = true
            self.overlayBench("show_request mode=\(self.currentOverlayMode.rawValue)")

        } else {
            // Cancel any pending show operation
            self.pendingShowOperation?.cancel()
            self.pendingShowOperation = nil

            self.overlayVisible = false
            self.overlayBench("hide_request delayMs=30")

            let hideItem = DispatchWorkItem { [weak self] in
                guard let self = self, !self.overlayVisible else { return }

                // Hide notch overlay
                self.overlayBench("hide_workitem_execute")
                NotchOverlayManager.shared.hide()
                self.overlayBench("hide_workitem_return")

                self.pendingHideOperation = nil
            }
            self.pendingHideOperation = hideItem
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30), execute: hideItem)
        }
    }

    private func queuePasteRecovery(transcript: String, verificationID: UInt64, unverified: Bool) {
        let accepted = self.pasteRecoveryInbox.submit(
            id: verificationID,
            transcript: transcript,
            unverified: unverified,
            now: ProcessInfo.processInfo.systemUptime,
            alertsEnabled: SettingsStore.shared.showPasteCheckAlerts
        )
        DebugLogger.shared.info("PASTE_RECOVERY queued id=\(verificationID) accepted=\(accepted) unverified=\(unverified)", source: "MenuBarManager")
        guard accepted else { return }
        self.pasteRecoveryExpiryTask?.cancel()
        self.pasteRecoveryExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(PasteRecoveryInbox.lifetime * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if let id = self?.pasteRecoveryInbox.pendingID {
                DebugLogger.shared.info("PASTE_RECOVERY expired id=\(id)", source: "MenuBarManager")
            }
            self?.pasteRecoveryInbox.expire(now: ProcessInfo.processInfo.systemUptime)
            self?.pasteRecoveryExpiryTask = nil
        }
        self.presentPendingPasteRecovery()
    }

    private func presentPendingPasteRecovery() {
        let now = ProcessInfo.processInfo.systemUptime
        let isBusy = self.overlayVisible || self.isProcessingActive || self.asrService?.isRunning == true
        let alerts = SettingsStore.shared.showPasteCheckAlerts
        if let id = self.pasteRecoveryInbox.pendingID {
            let decision = self.pasteRecoveryInbox.disposition(now: now, isBusy: isBusy, alertsEnabled: alerts)
            DebugLogger.shared.info("PASTE_RECOVERY decision id=\(id) state=\(decision.rawValue)", source: "MenuBarManager")
        }
        guard let entry = self.pasteRecoveryInbox.take(
            now: now,
            isBusy: isBusy,
            alertsEnabled: alerts
        ) else { return }
        self.pasteRecoveryExpiryTask?.cancel()
        self.pasteRecoveryExpiryTask = nil
        DeliveryFailureOverlayController.shared.show(kind: entry.unverified ? .pasteUnverified : .pasteNotLanded, transcript: entry.transcript)
        DebugLogger.shared.info("PASTE_RECOVERY shown id=\(entry.id) unverified=\(entry.unverified)", source: "MenuBarManager")
    }

    func showRecordingOverlayImmediately() {
        AutomaticDictionaryCorrectionTracker.shared.cancel()

        guard let asrService else {
            self.overlayBench("instant_show_return reason=no_asr_service")
            return
        }
        // mVoice: the drop at the caret replaces mVoice's notch/bottom overlay.
        DropOverlayBridge.begin(asr: asrService)

        self.pendingHideOperation?.cancel()
        self.pendingHideOperation = nil
        self.pendingShowOperation?.cancel()
        self.pendingShowOperation = nil

        guard !self.overlayVisible else {
            self.overlayBench("instant_show_return reason=already_visible")
            return
        }

        self.overlayVisible = true
        DeliveryFailureOverlayController.shared.hide()
        self.overlayBench("instant_show_request mode=\(self.currentOverlayMode.rawValue)")
    }

    func hideRecordingOverlayImmediately(reason: String) {
        DropOverlayBridge.cancel(reason: reason)
        self.pendingShowOperation?.cancel()
        self.pendingShowOperation = nil
        self.pendingHideOperation?.cancel()
        self.pendingHideOperation = nil

        guard !self.isProcessingActive else {
            self.overlayBench("instant_hide_return reason=\(reason) processing_active")
            return
        }

        guard self.overlayVisible else {
            self.overlayBench("instant_hide_return reason=\(reason) already_hidden")
            return
        }

        self.overlayVisible = false
        self.overlayBench("instant_hide_request reason=\(reason)")

        NotchOverlayManager.shared.hide()
        self.overlayBench("instant_hide_return")
    }

    // MARK: - Public API for overlay management

    func setOverlayMode(_ mode: OverlayMode) {
        self.overlayBench("set_mode mode=\(mode.rawValue)")
        self.currentOverlayMode = mode
        NotchOverlayManager.shared.setMode(mode)
    }

    /// Keeps the recording overlay owned by the active pipeline without
    /// publishing processing UI. The latency-critical stop path uses this so
    /// SwiftUI work cannot queue ahead of final transcription.
    func reserveProcessingOverlay() {
        self.overlayBench(
            "reserve_processing overlayVisible=\(self.overlayVisible) active=\(self.isProcessingActive)"
        )
        self.isProcessingActive = true
        // Diagnostics only: three Accessibility round-trips on the stop path
        // are not worth paying in Release just to audit the focused element.
        if DebugLogger.diagnosticsEnabled {
            let assessStartedAt = ProcessInfo.processInfo.systemUptime
            let assessment = DeliveryTargetAssessment.assessFocusedElement()
            DebugLogger.shared.info(
                "FOCUS_ASSESS at=stop \(assessment.logDescription) " +
                    "frontApp=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil") " +
                    "elapsedUs=\(Int((ProcessInfo.processInfo.systemUptime - assessStartedAt) * 1_000_000))",
                source: "TypingService"
            )
        }
        self.pendingProcessingShowOperation?.cancel()
        self.pendingProcessingShowOperation = nil
        self.pendingHideOperation?.cancel()
        self.pendingHideOperation = nil
        self.overlayVisible = true
    }

    func setProcessing(_ processing: Bool) {
        defer { if !processing { self.presentPendingPasteRecovery() } }
        self.overlayBench("set_processing_request processing=\(processing) overlayVisible=\(self.overlayVisible) active=\(self.isProcessingActive)")

        if processing {
            self.reserveProcessingOverlay()

            let showItem = DispatchWorkItem { [weak self] in
                guard let self = self, self.isProcessingActive else { return }
                self.overlayBench("processing_show_workitem_execute delayMs=0")
                NotchOverlayManager.shared.setProcessing(true)
                self.overlayBench("processing_show_workitem_return")
                self.pendingProcessingShowOperation = nil
            }
            self.pendingProcessingShowOperation = showItem
            DispatchQueue.main.asyncAfter(deadline: .now() + self.processingVisualDelay, execute: showItem)
        } else {
            defer { self.flushDeferredStoppedRecordingState() }
            self.isProcessingActive = false
            self.pendingProcessingShowOperation?.cancel()
            self.pendingProcessingShowOperation = nil
            // When processing ends, schedule the hide (unless expanded output is showing)
            self.overlayVisible = false

            let hideItem = DispatchWorkItem { [weak self] in
                guard let self = self, !self.overlayVisible else { return }

                self.overlayBench("processing_hide_workitem_execute delayMs=80")
                NotchOverlayManager.shared.hide()
                self.overlayBench("processing_hide_workitem_return")
                self.pendingHideOperation = nil
            }
            self.pendingHideOperation = hideItem
            DispatchQueue.main.asyncAfter(deadline: .now() + self.processingHideDelay, execute: hideItem)
            NotchOverlayManager.shared.setProcessing(false)
            self.overlayBench("processing_forwarded processing=false hideDelayMs=80")
            return
        }
    }

    /// Removes the completed recording overlay immediately unless the optional
    /// closing transition is enabled.
    func beginProcessingCompletionAndHideOverlay() {
        let startedAt = ProcessInfo.processInfo.systemUptime
        self.prepareForProcessingCompletion()
        self.overlayBench("finish_hide_request")
        NotchOverlayManager.shared.hide()
        let windowHideReturnedAt = ProcessInfo.processInfo.systemUptime
        // The status item refresh is a WindowServer fence; keep it out of the
        // transaction that removes the overlay.
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                let refreshStartedAt = ProcessInfo.processInfo.systemUptime
                self?.flushDeferredStoppedRecordingState()
                DebugLogger.shared.debug(
                    "HIDE_NOW postCommitMenuRefreshUs=\(Int((ProcessInfo.processInfo.systemUptime - refreshStartedAt) * 1_000_000))",
                    source: "StopTiming"
                )
            }
        }
        DebugLogger.shared.debug(
            "HIDE_NOW windowHideUs=\(Int((windowHideReturnedAt - startedAt) * 1_000_000)) " +
                "menuRefreshUs=\(Int((ProcessInfo.processInfo.systemUptime - windowHideReturnedAt) * 1_000_000))",
            source: "StopTiming"
        )
        DebugLogger.shared.debug(
            "STOP_TRACE phase=hide_dispatched elapsedMs=\(Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000))",
            source: "StopTiming"
        )
        self.overlayBench(
            "finish_hide_dispatched elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000).rounded()))"
        )
    }

    /// Ends processing and hides the recording overlay.
    func finishProcessingAndHideOverlay() async {
        self.beginProcessingCompletionAndHideOverlay()
    }

    /// Ends processing without dismissing an actionable overlay, such as the
    /// AI fallback state that offers reprocessing and settings actions.
    func finishProcessingKeepingOverlayVisible() {
        // A delivery failure must always be visible. The transient card is
        // used when the dictation overlay is already gone (the no-AI fast
        // path hides it before delivery), when the failure needs the
        // Accessibility settings action, or for the no-text-field case.
        let state = NotchContentState.shared
        if state.isTextDeliveryFailureVisible,
           let failure = state.textDeliveryFailure,
           let kind = DeliveryFailureOverlayController.Kind(failure: failure)
        {
            let transcript = state.textDeliveryFailureTranscript
            state.clearTextDeliveryFailure()
            self.beginProcessingCompletionAndHideOverlay()
            DeliveryFailureOverlayController.shared.show(kind: kind, transcript: transcript)
            return
        }
        self.cancelPendingProcessingCompletionOperations()
        self.isProcessingActive = false
        // Keep the physical overlay visible, but release recording/processing
        // ownership so the next recording can establish a fresh lifecycle.
        self.overlayVisible = false
        NotchOverlayManager.shared.setProcessing(false)
        self.flushDeferredStoppedRecordingState()
        self.overlayBench("finish_keep_visible")
        self.presentPendingPasteRecovery()
    }

    /// Recording-state observers rebuild AppKit/SwiftUI surfaces. Hold that work
    /// while a fast ASR/AI result is in flight, then publish it after output.
    /// Slow paths call this when their processing status becomes visible.
    func flushDeferredStoppedRecordingState() {
        guard self.hasDeferredStoppedRecordingState else { return }
        let startedAt = ProcessInfo.processInfo.systemUptime
        self.hasDeferredStoppedRecordingState = false
        self.hasDeferredStopMenuRefresh = false
        self.isRecording = false
        self.updateMenuBarIcon()
        self.updateMenu()
        self.overlayBench(
            "recording_state_flushed elapsedMs=\(Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000).rounded()))"
        )
    }

    private func cancelPendingProcessingCompletionOperations() {
        self.pendingProcessingShowOperation?.cancel()
        self.pendingProcessingShowOperation = nil
        self.pendingHideOperation?.cancel()
        self.pendingHideOperation = nil
        self.pendingShowOperation?.cancel()
        self.pendingShowOperation = nil
    }

    private func prepareForProcessingCompletion() {
        defer { self.presentPendingPasteRecovery() }
        self.cancelPendingProcessingCompletionOperations()
        self.isProcessingActive = false
        self.overlayVisible = false
    }

    private func overlayBench(_ message: @autoclosure () -> String) {
        DebugLogger.shared.benchmark("OVERLAY_BENCH", message: "manager \(message())", source: "OverlayBenchmark")
    }

    private func setupMenuBarSafely() {
        do {
            try self.setupMenuBar()
            self.isSetup = true
        } catch {
            // If setup fails, retry after delay
            DebugLogger.shared.error("MenuBar setup failed, retrying: \(error)", source: "MenuBarManager")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.setupMenuBarSafely()
            }
        }
    }

    private func setupMenuBar() throws {
        // Ensure we're not already set up
        guard !self.isSetup else { return }

        // Create status item with error handling
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        guard let statusItem = statusItem else {
            throw NSError(domain: "MenuBarManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create status item"])
        }

        // Set initial icon
        self.updateMenuBarIcon()

        // Create menu
        self.menu = NSMenu()
        self.menu?.autoenablesItems = false
        self.menu?.delegate = self
        statusItem.menu = self.menu

        self.updateMenu()
    }

    private func updateMenuBarIcon() {
        guard let statusItem = statusItem, let button = statusItem.button else { return }
        // mVoice: the round blob (MenuBarBlob) is the icon. It animates itself while dictating,
        // so the button image stays nil and is not swapped on every start/stop.
        MenuBarBlob.install(in: button)
        if button.image != nil { button.image = nil }
        MenuBarBlob.setHidden(false)
        button.setAccessibilityLabel("mVoice")
    }

    private func buildMenuStructure() {
        guard let menu = menu else { return }

        menu.removeAllItems()

        let updateItem = NSMenuItem(title: "", action: #selector(performPendingUpdate), keyEquivalent: "")
        updateItem.target = self
        updateItem.isHidden = true
        menu.addItem(updateItem)
        self.updateMenuItem = updateItem
        let updateSeparator = NSMenuItem.separator()
        updateSeparator.isHidden = true
        menu.addItem(updateSeparator)
        self.updateMenuSeparator = updateSeparator
        self.refreshUpdateMenuItem()
        if self.updaterObservation == nil {
            self.updaterObservation = MVUpdater.shared.objectWillChange
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    DispatchQueue.main.async { self?.refreshUpdateMenuItem() }
                }
        }

        // Одна короткая строка: клавиша записи или текущее состояние.
        self.statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        self.statusMenuItem?.isEnabled = false
        if let statusItem = statusMenuItem {
            menu.addItem(statusItem)
        }

        menu.addItem(.separator())

        // Open Main Window
        let openItem = NSMenuItem(title: String(localized: "Открыть mVoice"), action: #selector(openMainWindow), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        // Preferences
        let preferencesItem = NSMenuItem(title: String(localized: "Настройки…"), action: #selector(openPreferences), keyEquivalent: ",")
        preferencesItem.target = self
        preferencesItem.keyEquivalentModifierMask = [.command]
        menu.addItem(preferencesItem)

        let microphoneSubmenu = NSMenu(title: String(localized: "Микрофон"))
        let microphoneMenuItem = NSMenuItem(title: String(localized: "Микрофон"), action: nil, keyEquivalent: "")
        microphoneMenuItem.submenu = microphoneSubmenu
        menu.addItem(microphoneMenuItem)
        self.microphoneMenuItem = microphoneMenuItem
        self.microphoneSubmenu = microphoneSubmenu

        menu.addItem(.separator())

        // Quit
        let quitItem = NSMenuItem(
            title: String(localized: "Закрыть"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApp
        menu.addItem(quitItem)

        // Now update the text content
        self.updateMenuItemsText()
    }

    private func updateMenu() {
        // If menu structure hasn't been built yet, build it
        if self.statusMenuItem == nil {
            self.buildMenuStructure()
        } else {
            // Just update the text of existing items
            self.updateMenuItemsText()
        }
    }

    private func updateMenuItemsText() {
        // Одна строка: в покое — только клавиша записи («Правый ⌘»), в работе — короткое состояние.
        let hotkeyDisplay = SettingsStore.shared.primaryDictationShortcuts
            .map(\.displayString)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { MVKeycap.keys($0).joined(separator: " ") }
            .joined(separator: " / ")
        let statusTitle: String
        if self.isRecording {
            statusTitle = String(localized: "Идёт запись")
        } else {
            statusTitle = hotkeyDisplay.isEmpty ? String(localized: "Клавиша не задана") : hotkeyDisplay
        }
        self.statusMenuItem?.title = statusTitle
        self.statusMenuItem?.subtitle = nil
        self.microphoneMenuItem?.isEnabled = true
    }

    private func refreshUpdateMenuItem() {
        let title = MVUpdater.shared.pendingActionTitle
        self.updateMenuItem?.title = title ?? ""
        self.updateMenuItem?.isHidden = title == nil
        self.updateMenuSeparator?.isHidden = title == nil
        MenuBarBlob.setBadge(title != nil)
    }

    @objc private func performPendingUpdate() {
        MVUpdater.shared.performPendingAction()
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === self.menu {
            self.refreshUpdateMenuItem()
            AnalyticsService.shared.recordAppActivity()
            self.updateMenuItemsText()
            self.refreshMicrophoneMenu()
        }
    }

    private func refreshMicrophoneMenu() {
        guard let submenu = self.microphoneSubmenu else { return }

        submenu.removeAllItems()
        let loadingItem = NSMenuItem(title: String(localized: "Загрузка…"), action: nil, keyEquivalent: "")
        loadingItem.isEnabled = false
        submenu.addItem(loadingItem)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let inputDevices = AudioDevice.listInputDevicesRefreshingLiveness()
            let defaultInputUID = AudioDevice.getDefaultInputDevice()?.uid

            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.populateMicrophoneMenu(
                    inputDevices: inputDevices,
                    defaultInputUID: defaultInputUID
                )
            }
        }
    }

    private func populateMicrophoneMenu(inputDevices: [AudioDevice.Device], defaultInputUID: String?) {
        guard let submenu = self.microphoneSubmenu else { return }

        submenu.removeAllItems()

        guard !inputDevices.isEmpty else {
            let emptyItem = NSMenuItem(title: String(localized: "Микрофоны не найдены"), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
            return
        }

        let microphonePreferenceCoordinator = AppServices.shared.microphonePreferenceCoordinator
        let currentUID = microphonePreferenceCoordinator.reconcileMicrophoneSelection(
            availableInputs: inputDevices,
            defaultInputUID: defaultInputUID
        )?.uid

        guard SettingsStore.shared.microphonePriority.isEmpty == false else {
            let emptyItem = NSMenuItem(title: String(localized: "Список микрофонов пуст"), action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            submenu.addItem(emptyItem)
            return
        }

        let devicesByUID = Dictionary(
            inputDevices.map { ($0.uid, $0) },
            uniquingKeysWith: { current, _ in current }
        )
        for (index, entry) in SettingsStore.shared.microphonePriority.enumerated() {
            guard let device = devicesByUID[entry.uid],
                  microphonePreferenceCoordinator.isInputDeviceAvailable(device)
            else {
                let item = NSMenuItem(
                    title: String(localized: "\(index + 1). \(entry.name) (недоступен)"),
                    action: nil,
                    keyEquivalent: ""
                )
                item.isEnabled = false
                submenu.addItem(item)
                continue
            }
            let title = "\(index + 1). \(device.name)"
            let item = NSMenuItem(title: title, action: #selector(selectMicrophone(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device
            item.state = device.uid == currentUID ? .on : .off
            item.isEnabled = !self.isRecording
            submenu.addItem(item)
        }

        if self.isRecording {
            submenu.addItem(.separator())
            let recordingItem = NSMenuItem(title: String(localized: "Недоступно во время записи"), action: nil, keyEquivalent: "")
            recordingItem.isEnabled = false
            submenu.addItem(recordingItem)
        }
    }

    @objc private func selectMicrophone(_ sender: NSMenuItem) {
        guard self.isRecording == false else { return }
        guard let device = sender.representedObject as? AudioDevice.Device else { return }

        SettingsStore.shared.recordInputDeviceSelection(device.uid, name: device.name)

        self.refreshMicrophoneMenu()
    }

    @objc private func openMainWindow() {
        // First, unhide the app if it's hidden
        if NSApp.isHidden {
            NSApp.unhide(nil)
        }

        // Activate the app and bring it to the front
        NSApp.activate(ignoringOtherApps: true)

        var mainWindows = NSApp.windows.filter(self.isMVMainWindow)
        if let hostedWindow,
           mainWindows.contains(where: { $0 !== hostedWindow })
        {
            hostedWindow.close()
            self.hostedWindow = nil
            mainWindows = NSApp.windows.filter(self.isMVMainWindow)
        }

        // Find an existing *non-minimized* primary window.
        // Important: avoid programmatic deminiaturize() — it creates internal window transform animations
        // (NSWindowTransformAnimation) that have been unstable on macOS 26.x for this app.
        if let window = mainWindows.first {
            self.ensureUsableMainWindow(window)
            window.animationBehavior = .none
            self.bringToFront(window)
            if let hostedWindow, window !== hostedWindow {
                self.hostedWindow = nil
            }
        } else if let window = hostedWindow, window.isReleasedWhenClosed == false {
            self.ensureUsableMainWindow(window)
            window.animationBehavior = .none
            self.bringToFront(window)
        } else {
            // If there is no suitable window (or it's minimized), create a fresh one.
            self.createAndShowMainWindow()
        }

        // Final attempt: ensure app is active and visible
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func isMVMainWindow(_ window: NSWindow) -> Bool {
        guard MainWindowIdentity.matches(window) else { return false }
        guard window.canBecomeKey else { return false }
        guard window.isMiniaturized == false else { return false }
        return true
    }

    @objc private func openPreferences() {
        self.openNavigationDestination(.settings)
    }

    @objc private func openCustomDictionary() {
        self.openNavigationDestination(.customDictionary)
    }

    private func openNavigationDestination(_ destination: MenuBarNavigationDestination) {
        self.navigationRequestGeneration &+= 1
        let requestGeneration = self.navigationRequestGeneration
        // Ensure a fresh one-shot request every time the menu item is clicked.
        self.requestedNavigationDestination = nil
        self.requestedNavigationDestination = destination

        self.openMainWindow()

        // Nudge again after the window is front-most, so an already-open ContentView
        // will still switch tabs even if it consumed a previous navigation request.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.navigationRequestGeneration == requestGeneration else { return }
            self.requestedNavigationDestination = nil
            self.requestedNavigationDestination = destination
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self,
                      self.navigationRequestGeneration == requestGeneration,
                      self.requestedNavigationDestination == destination
                else { return }
                self.requestedNavigationDestination = nil
            }
        }
    }

    /// Public entry-point for non-menu UI surfaces (e.g. overlay controls) to open Preferences.
    func openPreferencesFromUI() {
        self.openPreferences()
    }

    /// Create and present a fresh main window hosting `ContentView`
    private func createAndShowMainWindow() {
        // Build the SwiftUI root view with required environment
        let rootView = AdaptiveAppTheme(accent: SettingsStore.shared.accentColor) {
            ContentView()
                .environmentObject(self)
                .environmentObject(AppServices.shared)
        }

        // Host inside an AppKit window
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
            // Full-size content like the SwiftUI scene window: without it the content starts
            // below the title bar, and with glass on (clear window background) the bare
            // desktop shows through the title bar strip.
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "mVoice"
        // The title follows the page («Основные»…), so identify the window by id, as the
        // scene window is; otherwise each «Открыть mVoice» would build yet another window.
        window.identifier = NSUserInterfaceItemIdentifier("main-AppWindow-hosted")
        // Match the SwiftUI main scene when recreating a closed window.
        window.toolbarStyle = .unified
        window.animationBehavior = .none
        window.minSize = self.mainWindowMinimumSize
        window.isReleasedWhenClosed = false
        window.contentViewController = hostingController
        window.setFrame(self.defaultWindowFrame(), display: false)
        self.bringToFront(window)
        self.hostedWindow = window

        // Bring app to front in case we're running as an accessory app (no Dock)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func ensureUsableMainWindow(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        // If the window is too small (e.g., height collapsed), reset to the default frame.
        let minSize = self.mainWindowMinimumSize
        if window.minSize != minSize { window.minSize = minSize }

        let frame = window.frame
        if frame.height < minSize.height || frame.width < minSize.width {
            window.setFrame(self.defaultWindowFrame(), display: false)
        }
    }

    private func defaultWindowFrame() -> NSRect {
        // Center a sensible default frame on the main screen.
        let size = NSSize(width: 1000, height: 700)
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: size.width, height: size.height)
        let origin = NSPoint(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.midY - size.height / 2
        )
        return NSRect(origin: origin, size: size)
    }

    private var mainWindowMinimumSize: NSSize {
        let window = AppTheme.dark.metrics.window
        return NSSize(width: window.mainMinWidth, height: window.mainMinHeight)
    }

    private func bringToFront(_ window: NSWindow) {
        // Keep ordering explicit to avoid "opened but behind other apps" behavior.
        if window.alphaValue <= 0.01 {
            window.alphaValue = 1
        }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
    }
}
