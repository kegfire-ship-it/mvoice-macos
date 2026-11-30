import Foundation

// MARK: - Local diagnostics trigger

nonisolated(unsafe) private var debugTriggersRegisteredStorage = false

extension GlobalHotkeyManager {
    fileprivate static var debugTriggersRegistered: Bool {
        get { debugTriggersRegisteredStorage }
        set { debugTriggersRegisteredStorage = newValue }
    }

    /// Lets a local script run the exact hotkey toggle path for latency
    /// reproduction. Inert unless the defaults flag is set on this machine.
    /// Post with `object` = the target copy's bundle id (e.g. `com.kegfire.mvoice.debug.slotA`);
    /// test slots ignore `object: nil`, see `AppSlot.acceptsDebugNotification`.
    func registerDebugToggleTriggerIfEnabled() {
        guard UserDefaults.standard.bool(forKey: "MVoiceDebugRemoteToggleEnabled") else { return }
        // Register once per process: a second registration made every notification toggle twice
        // (start, then an instant cancel).
        guard !Self.debugTriggersRegistered else { return }
        Self.debugTriggersRegistered = true
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.toggleRecording"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard AppSlot.acceptsDebugNotification(note) else { return }
            Task { @MainActor [weak self] in
                DebugLogger.shared.info("Debug toggle trigger received", source: "GlobalHotkeyManager")
                self?.toggleRecording()
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.pasteLastTranscript"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard AppSlot.acceptsDebugNotification(note) else { return }
            Task { @MainActor [weak self] in
                DebugLogger.shared.info("Debug paste-last trigger received", source: "GlobalHotkeyManager")
                self?.triggerPasteLastTranscription(isAutorepeat: false)
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.showPasteFailure"),
            object: nil,
            queue: .main
        ) { note in
            guard AppSlot.acceptsDebugNotification(note) else { return }
            // Optional object = custom text (e.g. a long one to check scrolling);
            // userInfo["kind"] = "accessibility" shows the missing-Accessibility window.
            let text = AppSlot.debugPayload(note) ?? "The quick brown fox jumps over the lazy dog and keeps going for a while"
            let kind: DeliveryFailureOverlayController.Kind =
                note.userInfo?["kind"] as? String == "accessibility" ? .accessibilityNotTrusted : .noEditableTarget
            Task { @MainActor in
                DeliveryFailureOverlayController.shared.show(kind: kind, transcript: text)
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.showCorrectionPrompt"),
            object: nil,
            queue: .main
        ) { note in
            guard AppSlot.acceptsDebugNotification(note) else { return }
            // Optional object: choice / success / add / undo / hold / test (throwaway word) / hide.
            let screen = AppSlot.debugPayload(note) ?? "choice"
            Task { @MainActor in
                #if DEBUG
                DictionaryCorrectionOverlayController.shared.debugShow(screen: screen)
                #endif
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.showRecordingCard"),
            object: nil,
            queue: .main
        ) { note in
            guard AppSlot.acceptsDebugNotification(note) else { return }
            // Optional object: insert (default) / fail — a simulated dictation on the recording overlay.
            let mode = AppSlot.debugPayload(note) ?? "insert"
            Task { @MainActor in
                #if DEBUG
                RecordingCardDebugDemo.run(mode)
                #endif
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.kegfire.mvoice.dev.showRecordingStyleHint"),
            object: nil,
            queue: .main
        ) { note in
            guard AppSlot.acceptsDebugNotification(note) else { return }
            // Object: 0 (drop) / 1 (card) / close — the Главная hint without a real mouse.
            let index = AppSlot.debugPayload(note).flatMap(Int.init)
            Task { @MainActor in
                #if DEBUG
                NotificationCenter.default.post(name: RecordingStyleHintState.debugHover, object: index)
                #endif
            }
        }
        DebugLogger.shared.info("Debug toggle trigger enabled", source: "GlobalHotkeyManager")
    }
}
