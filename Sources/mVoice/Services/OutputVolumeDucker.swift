import AudioToolbox
import CoreAudio
import Foundation

/// mVoice: quiets the default output device while dictation records, then brings it back.
///
/// - On start the volume fades down to `duckFactor` of what it was (after a short delay, so the
///   start sound still plays at full level).
/// - On stop it fades back to the saved level.
/// - If the volume was changed by someone else meanwhile (the user pressed a volume key),
///   mVoice leaves it alone and does not restore.
/// Devices without a settable main volume (some HDMI / USB outputs) are skipped.
///
/// All CoreAudio calls run on a private serial queue, never on the main thread: reading or
/// setting the volume of a USB/Thunderbolt output (Studio Display) takes tens of milliseconds
/// per call, and doing ~30 of them per fade on the main thread froze the recording overlay
/// at the start and at the end of every dictation.
nonisolated final class OutputVolumeDucker: @unchecked Sendable {
    static let shared = OutputVolumeDucker()

    static let duckFactor: Float32 = 0.2
    private static let startDelay: TimeInterval = 0.35
    private static let duckDuration: TimeInterval = 0.3
    private static let restoreDuration: TimeInterval = 0.5
    private static let tolerance: Float32 = 0.02

    private let queue = DispatchQueue(label: "mvoice.output-volume-ducker", qos: .userInitiated)

    // Touched only on `queue`.
    private var device: AudioObjectID?
    private var savedVolume: Float32?
    /// The last volume mVoice itself set; anything else means the user touched it.
    private var lastSetVolume: Float32?
    private var fadeTimer: DispatchSourceTimer?
    private var pendingDuck: DispatchWorkItem?

    private init() {}

    func recordingStarted(enabled: Bool) {
        guard enabled else { return }
        self.queue.async { self.startOnQueue() }
    }

    func recordingStopped() {
        self.queue.async { self.stopOnQueue() }
    }

    private func startOnQueue() {
        // A new recording while still ducked: keep the original saved level.
        if let saved = self.savedVolume, self.lastSetVolume != nil {
            self.fade(to: saved * Self.duckFactor, duration: Self.duckDuration)
            return
        }
        self.pendingDuck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.duckNow() }
        self.pendingDuck = work
        self.queue.asyncAfter(deadline: .now() + Self.startDelay, execute: work)
    }

    private func stopOnQueue() {
        self.pendingDuck?.cancel()
        self.pendingDuck = nil
        guard let device = self.device, let saved = self.savedVolume else { return }
        if self.userChangedVolume(device) {
            self.reset()
            return
        }
        self.fade(to: saved, duration: Self.restoreDuration) { [weak self] in
            self?.reset()
        }
    }

    // MARK: - Internals

    private func duckNow() {
        self.pendingDuck = nil
        guard let device = Self.defaultOutputDevice(),
              Self.isVolumeSettable(device),
              let current = Self.volume(of: device)
        else { return }
        self.device = device
        self.savedVolume = current
        self.lastSetVolume = current
        self.fade(to: current * Self.duckFactor, duration: Self.duckDuration)
    }

    private func reset() {
        self.fadeTimer?.cancel()
        self.fadeTimer = nil
        self.device = nil
        self.savedVolume = nil
        self.lastSetVolume = nil
    }

    private func userChangedVolume(_ device: AudioObjectID) -> Bool {
        guard let last = self.lastSetVolume, let now = Self.volume(of: device) else { return true }
        return abs(now - last) > Self.tolerance
    }

    private func fade(to target: Float32, duration: TimeInterval, completion: (() -> Void)? = nil) {
        self.fadeTimer?.cancel()
        self.fadeTimer = nil
        guard let device = self.device, let from = self.lastSetVolume else { return }
        let steps = max(1, Int(duration * 30))
        var step = 0
        let interval = duration / Double(steps)
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self, weak timer] in
            guard let self, let timer, self.fadeTimer === timer else { timer?.cancel(); return }
            if self.userChangedVolume(device) {
                self.reset()
                return
            }
            step += 1
            let p = Float32(step) / Float32(steps)
            let eased = p * p * (3 - 2 * p)
            let value = from + (target - from) * eased
            Self.setVolume(value, of: device)
            self.lastSetVolume = Self.volume(of: device) ?? value
            if step >= steps {
                timer.cancel()
                self.fadeTimer = nil
                completion?()
            }
        }
        self.fadeTimer = timer
        timer.resume()
    }

    // MARK: - CoreAudio

    private static func volumeAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultOutputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private static func isVolumeSettable(_ device: AudioObjectID) -> Bool {
        var address = self.volumeAddress()
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func volume(of device: AudioObjectID) -> Float32? {
        var address = self.volumeAddress()
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func setVolume(_ value: Float32, of device: AudioObjectID) {
        var v = min(1, max(0, value))
        var address = self.volumeAddress()
        let size = UInt32(MemoryLayout<Float32>.size)
        AudioObjectSetPropertyData(device, &address, 0, nil, size, &v)
    }
}
