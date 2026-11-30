//
//  NotchOverlayManager.swift
//  mVoice
//
//  Created by Assistant
//

import AppKit
import Combine
import SwiftUI

// MARK: - Overlay Mode

enum OverlayMode: String {
    case dictation = "Dictation"
}

/// mVoice: the drop near the caret (`DropOverlayBridge`) is the only recording indicator.
/// What is left here is the recording state shared by ContentView and MenuBarManager
/// and the global cancel-shortcut monitor.
@MainActor
final class NotchOverlayManager {
    static let shared = NotchOverlayManager()

    // Cancel shortcut monitor for dismissing the current recording
    private var globalEscapeMonitor: Any?

    private init() {
        self.setupEscapeKeyMonitors()
    }

    deinit {
        if let monitor = globalEscapeMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    /// Setup the global cancel shortcut monitor (other apps have focus)
    private func setupEscapeKeyMonitors() {
        let escapeHandler: (NSEvent) -> NSEvent? = { [weak self] event in
            guard SettingsStore.shared.cancelRecordingHotkeyShortcut?.matches(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags
            ) == true else { return event }

            Task { @MainActor in
                guard self != nil else { return }
                NotchContentState.shared.onCancelRequested?()
            }
            return nil // Consume the event
        }

        // Global monitor - catches the cancel shortcut when OTHER apps have focus
        self.globalEscapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            _ = escapeHandler(event)
        }
    }

    /// Ends the recording/processing state once the recording is over.
    func hide() {
        if NotchContentState.shared.isProcessing {
            NotchContentState.shared.setProcessing(false)
        }
        NotchContentState.shared.setSpokenSendIndicatorState(.hidden)
    }

    func setMode(_ mode: OverlayMode) {
        NotchContentState.shared.mode = mode
    }

    func setProcessing(_ processing: Bool) {
        NotchContentState.shared.setProcessing(processing)
    }
}

// MARK: - Spoken Send state

enum SpokenSendIndicatorState: Equatable {
    case hidden
    case detected
    case countingDown
    case sending
    case sent
    case failed

    var isVisible: Bool {
        self != .hidden
    }
}

// MARK: - Shared recording state (Singleton)

@MainActor
class NotchContentState: ObservableObject {
    static let shared = NotchContentState()

    @Published var mode: OverlayMode = .dictation
    @Published var isProcessing: Bool = false // AI processing state
    @Published private(set) var spokenSendIndicatorState: SpokenSendIndicatorState = .hidden
    @Published private(set) var spokenSendCountdownID: UInt64 = 0
    @Published var isTextDeliveryFailureVisible: Bool = false
    @Published private(set) var textDeliveryFailureMessage: String = "Text could not be inserted"
    private(set) var textDeliveryFailureID = UUID()
    private(set) var textDeliveryFailureTranscript: String = ""
    private(set) var textDeliveryFailure: TextDeliveryFailure?

    /// The PID of the app we should restore focus to after interacting with overlays.
    /// Captured at recording start to keep the target stable for the session.
    @Published var recordingTargetPID: pid_t? = nil
    var recordingTargetContext: TypingService.RecordingTargetContext?

    /// Called when the user requests cancelling the current recording.
    var onCancelRequested: (() -> Void)?

    private init() {}

    /// Set AI processing state
    func setProcessing(_ processing: Bool) {
        if processing {
            self.clearTextDeliveryFailure()
        }
        self.isProcessing = processing
    }

    func setSpokenSendIndicatorState(_ state: SpokenSendIndicatorState) {
        guard self.spokenSendIndicatorState != state else { return }
        self.spokenSendIndicatorState = state
    }

    @discardableResult
    func beginSpokenSendCountdown() -> UInt64 {
        self.spokenSendCountdownID &+= 1
        self.spokenSendIndicatorState = .countingDown
        return self.spokenSendCountdownID
    }

    func recordTextDeliveryFailure(_ failure: TextDeliveryFailure, transcript: String) {
        self.textDeliveryFailureID = UUID()
        self.textDeliveryFailureTranscript = transcript
        self.textDeliveryFailure = failure
        self.textDeliveryFailureMessage = failure.userFacingMessage ?? ""
        self.isTextDeliveryFailureVisible = failure.userFacingMessage != nil
    }

    func clearTextDeliveryFailure() {
        self.isTextDeliveryFailureVisible = false
        self.textDeliveryFailure = nil
    }

    @discardableResult
    func clearTextDeliveryFailure(ifPresentationID id: UUID) -> Bool {
        guard self.isTextDeliveryFailureVisible, self.textDeliveryFailureID == id else { return false }
        self.clearTextDeliveryFailure()
        return true
    }
}
