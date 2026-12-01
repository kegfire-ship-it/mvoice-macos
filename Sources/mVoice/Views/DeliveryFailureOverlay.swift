import AppKit
import SwiftUI

/// Panel near the caret for a transcript that could not be delivered: the
/// dictated text with «Скопировать» (`DictationTextCard`), plus «Открыть
/// настройки» when Accessibility is missing.
@MainActor
final class DeliveryFailureOverlayController {
    static let shared = DeliveryFailureOverlayController()

    enum Kind: Equatable {
        case noEditableTarget
        case pasteNotLanded
        case pasteUnverified
        case accessibilityNotTrusted
        case deliveryFailed

        /// Every failure the user can act on maps to a card; only an empty
        /// transcript has nothing to show.
        init?(failure: TextDeliveryFailure) {
            switch failure {
            case .noEditableTarget: self = .noEditableTarget
            case .pasteNotLanded: self = .pasteNotLanded
            case .accessibilityNotTrusted: self = .accessibilityNotTrusted
            case .clipboardSnapshotFailed, .clipboardWriteFailed, .pasteCommandFailed,
                 .targetUnavailable, .targetRestoreFailed: self = .deliveryFailed
            case .emptyText: return nil
            }
        }

        var offersAccessibilitySettings: Bool { self == .accessibilityNotTrusted }

        /// One line on the text window saying why the text was not inserted (nil: the text alone says enough).
        var reason: String? {
            return self == .accessibilityNotTrusted ? "Не вставлено: нет Универсального доступа" : nil
        }

        /// mVoice: every kind shows the dictated text near the caret (`DictationTextCard`).
        /// False only for missing Accessibility: that window also carries «Открыть настройки»
        /// and is the only way out, so it is never one of the optional ones.
        var usesTextCard: Bool { self != .accessibilityNotTrusted }
    }

    static let accessibilitySettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    /// mVoice: the text window near the caret runs its own 30 s timer (`DictationTextCard.lifetime`).
    private var panel: NSPanel?
    private var hostingView: NSHostingView<DeliveryFailureOverlayRoot>?
    private var dismissTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    private init() {}

    /// The text window can be turned off in Settings, but only while History is on:
    /// History is then the one place the text is kept, so it is never lost.
    nonisolated static func suppressesTextCard(kind: Kind, cardEnabled: Bool, savesHistory: Bool) -> Bool {
        kind.usesTextCard && !cardEnabled && savesHistory
    }

    func show(kind: Kind, transcript: String) {
        let settings = SettingsStore.shared
        if Self.suppressesTextCard(
            kind: kind,
            cardEnabled: settings.showUndeliveredTextCard,
            savesHistory: settings.saveTranscriptionHistory
        ) {
            DebugLogger.shared.info("TEXT_CARD suppressed kind=\(kind) reason=setting_off", source: "DeliveryFailureOverlay")
            self.hide()
            return
        }
        self.generation &+= 1
        let currentGeneration = self.generation
        self.dismissTask?.cancel()
        self.dragStart = nil
        // Expanded recording card on screen: the text window opens out of it (same top edge).
        self.recordingCardFrame = DropOverlay.takeCardFrameForTextWindow()

        let rootView = DeliveryFailureOverlayView(
            kind: kind,
            transcript: transcript,
            growFromHeight: self.recordingCardFrame?.height,
            onCopied: { [weak self] in
                guard let self, self.hostingView?.rootView.generation == currentGeneration else { return }
                self.hide(after: 0.9)
            },
            onCopyFailed: { [weak self] in
                guard let self, self.panel?.isVisible == true,
                      self.hostingView?.rootView.generation == currentGeneration else { return }
                self.show(kind: kind, transcript: transcript)
            },
            onDismiss: { [weak self] in
                guard let self, self.hostingView?.rootView.generation == currentGeneration else { return }
                self.hide()
            },
            onDragChanged: { [weak self] in
                guard let self, self.generation == currentGeneration else { return }
                self.dragMoved()
            },
            onDragEnded: { [weak self] in self?.dragStart = nil }
        )
        let presentation = DeliveryFailureOverlayRoot(generation: currentGeneration, content: rootView)
        if let hostingView = self.hostingView {
            hostingView.rootView = presentation
        } else {
            self.createPanel(rootView: presentation)
        }
        guard let panel = self.panel else { return }
        // The text card draws its own shadow and grows out of the drop by itself.
        panel.hasShadow = false
        self.resizeAndPositionPanel()
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        // mVoice: the text window closes only by its cross, «Скопировать» or its own 30 s line;
        // no click-outside and no Esc, so it cannot vanish before Max copies.
        DebugLogger.shared.info("Delivery failure card shown kind=\(kind) frame=\(panel.frame)", source: "DeliveryFailureOverlay")
    }

    /// Visible frame of the expanded recording card this window replaces (nil: grow from the drop).
    private var recordingCardFrame: CGRect?

    /// Start mouse point and window origin of the current drag.
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    /// Follows the mouse in screen coordinates, so moving the window mid-drag does not feed back.
    private func dragMoved() {
        guard let panel else { return }
        let mouse = NSEvent.mouseLocation
        if self.dragStart == nil { self.dragStart = (mouse, panel.frame.origin) }
        guard let start = self.dragStart else { return }
        panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                     y: start.origin.y + mouse.y - start.mouse.y))
    }

    func hide(after delay: TimeInterval = 0) {
        self.generation &+= 1
        let hideGeneration = self.generation
        self.dismissTask?.cancel()
        self.dismissTask = nil
        guard let panel, panel.isVisible else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.generation == hideGeneration else { return }
            self.animate(duration: 0.1) {
                panel.animator().alphaValue = 0
            } completion: { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == hideGeneration else { return }
                    self.panel?.orderOut(nil)
                    self.panel?.alphaValue = 1
                }
            }
        }
    }

    private func createPanel(rootView: DeliveryFailureOverlayRoot) {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear
        panel.contentView = hostingView
        self.panel = panel
        self.hostingView = hostingView
    }

    private func resizeAndPositionPanel() {
        guard let panel, let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let fittingSize = hostingView.fittingSize
        let size = NSSize(width: ceil(fittingSize.width), height: ceil(fittingSize.height))
        guard size.width > 0, size.height > 0 else { return }
        hostingView.frame = NSRect(origin: .zero, size: size)
        panel.setFrame(Self.textCardFrame(size: size, card: self.recordingCardFrame), display: true)
    }

    /// Under the drop (where the caret was), otherwise under the mouse; kept on screen.
    private static func textCardFrame(size: NSSize, card: CGRect?) -> NSRect {
        // The card view has a transparent margin for its shadow; place the visible card.
        let inset = DictationTextCard.shadowInset
        let origin: NSPoint
        if let card {
            origin = NSPoint(x: card.minX - inset, y: card.maxY + inset - size.height)
        } else if let drop = DropOverlayBridge.lastDropFrame {
            origin = NSPoint(x: drop.midX - 20 - inset, y: drop.midY - 18 - size.height + inset)
        } else {
            let mouse = NSEvent.mouseLocation
            origin = NSPoint(x: mouse.x + 8 - inset, y: mouse.y - 24 - size.height + inset)
        }
        var frame = NSRect(origin: origin, size: size)
        let anchor = NSPoint(x: origin.x, y: origin.y + size.height)
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX + 8), visible.maxX - size.width - 8)
            if frame.minY < visible.minY + 8 {
                // No room below: open above the anchor instead.
                frame.origin.y = min(anchor.y + 36, visible.maxY - size.height - 8)
            }
            frame.origin.y = min(frame.minY, visible.maxY - size.height - 8)
        }
        return frame
    }

    private func animate(duration: TimeInterval, changes: () -> Void, completion: (() -> Void)? = nil) {
        guard NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == false else {
            changes()
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            changes()
        } completionHandler: {
            completion?()
        }
    }
}

private struct DeliveryFailureOverlayRoot: View {
    let generation: UInt64
    let content: DeliveryFailureOverlayView

    // Own window: follows a live interface-language switch (LiveLocalization.swift).
    var body: some View { self.liveLanguageContent.mvLiveLanguage() }

    @ViewBuilder private var liveLanguageContent: some View {
        self.content.id(self.generation)
    }
}

private struct DeliveryFailureOverlayView: View {
    let kind: DeliveryFailureOverlayController.Kind
    let transcript: String
    var growFromHeight: CGFloat?
    let onCopied: () -> Void
    let onCopyFailed: () -> Void
    let onDismiss: () -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    @State private var didCopy = false

    var body: some View {
        DictationTextCard(
            text: self.transcript,
            didCopy: self.didCopy,
            onCopy: self.copy,
            onClose: self.onDismiss,
            growFromHeight: self.growFromHeight,
            reason: self.kind.reason,
            onOpenSettings: self.settingsAction
        )
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { _ in self.onDragChanged() }
                .onEnded { _ in self.onDragEnded() }
        )
    }

    /// «Открыть настройки» only when the text was not inserted for lack of Accessibility.
    private var settingsAction: (() -> Void)? {
        guard self.kind.offersAccessibilitySettings else { return nil }
        let dismiss = self.onDismiss
        return {
            if let url = DeliveryFailureOverlayController.accessibilitySettingsURL {
                NSWorkspace.shared.open(url)
            }
            dismiss()
        }
    }

    private func copy() {
        guard ClipboardService.copyToClipboard(self.transcript) else {
            self.didCopy = false
            self.onCopyFailed()
            return
        }
        withAnimation(.easeOut(duration: 0.15)) { self.didCopy = true }
        self.onCopied()
    }
}
