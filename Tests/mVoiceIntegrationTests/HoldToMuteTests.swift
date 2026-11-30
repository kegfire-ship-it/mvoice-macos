import AppKit
import AVFoundation
@testable import mVoice
import XCTest

final class DictationInputRegressionTests: XCTestCase {
    func testPipelinePreservesExactAudio() {
        let buffer = ThreadSafeAudioBuffer()
        let pipeline = self.pipeline(buffer: buffer)
        let samples = (0..<1600).map { Float($0) / 1600 }
        pipeline.setRecordingEnabled(true, sessionID: 1, startHostTime: self.hostTime(1))
        self.feed(pipeline, samples: samples, time: 1)
        XCTAssertEqual(buffer.getAll(), samples)
    }

    @MainActor
    func testSpacePassesThroughActiveAndInactiveDictationDespiteLegacyMutePreference() throws {
        try self.withMuteSetting {
            let asr = ASRService()
            defer { asr.isRunning = false }
            let manager = self.manager(asr: asr)
            for running in [false, true, false, true] {
                asr.isRunning = running
                for modifiers: CGEventFlags in [[], .maskShift, .maskCommand, .maskAlternate, .maskControl, .maskSecondaryFn] {
                    XCTAssertNotNil(try self.send(manager, type: .keyDown, modifiers: modifiers))
                    XCTAssertNotNil(try self.send(manager, type: .keyDown, modifiers: modifiers, isRepeat: true))
                    XCTAssertNotNil(try self.send(manager, type: .keyUp, modifiers: modifiers))
                }
            }
        }
    }

    private func hostTime(_ seconds: Double) -> UInt64 {
        AVAudioTime.hostTime(forSeconds: seconds)
    }

    private func pipeline(buffer: ThreadSafeAudioBuffer) -> AudioCapturePipeline {
        AudioCapturePipeline(audioBuffer: buffer, onFirstAudio: { _, _, _, _, _, _, _ in }, onLevel: { _ in }, onCaptureHealth: { _, _, _, _, _, _ in })
    }

    private func feed(_ pipeline: AudioCapturePipeline, samples: [Float], rate: Double = 16_000, time: Double, sampleTime: Int64 = -1) {
        samples.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            pipeline.handle(samples: base, frameCount: samples.count, sampleRate: rate, inputHostTime: self.hostTime(time), inputSampleTime: sampleTime)
        }
    }

    @MainActor
    private func withMuteSetting(_ body: () throws -> Void) rethrows {
        let defaults = UserDefaults.standard
        let key = "HoldSpaceToMute"
        let previous = defaults.object(forKey: key)
        defer {
            if let previous { defaults.set(previous, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        defaults.set(true, forKey: key)
        try body()
    }

    @MainActor
    private func manager(asr: ASRService, isDictation: Bool = true) -> GlobalHotkeyManager {
        let manager = GlobalHotkeyManager(
            asrService: asr,
            primaryShortcuts: [HotkeyShortcut(keyCode: 61, modifierFlags: [])],
            startRecordingCallback: {},
            stopAndProcessCallback: { _ in },
            isDictateRecordingProvider: { isDictation }
        )
        manager.setHotkeyMode(.toggle)
        return manager
    }

    @MainActor
    private func send(_ manager: GlobalHotkeyManager, type: CGEventType, modifiers: CGEventFlags = [], isRepeat: Bool = false, at timestamp: UInt64? = nil, keyCode: CGKeyCode = 49, text: String = " ") throws -> CGEvent? {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: type == .keyDown))
        if let timestamp {
            event.timestamp = timestamp
        }
        let characters = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: characters.count, unicodeString: characters)
        event.flags = modifiers
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        return withExtendedLifetime(event) {
            manager.handleKeyEvent(type: type, event: event)?.takeUnretainedValue()
        }
    }
}
