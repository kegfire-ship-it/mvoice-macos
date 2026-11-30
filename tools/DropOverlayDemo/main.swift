// Standalone check of Sources/mVoice/DropOverlay without the dictation pipeline.
// Build & run:  tools/DropOverlayDemo/run.sh [options]
//   --delay S        wait S seconds before the first cycle (time to click into a text field)
//   --cycles N       how many show → listen → think → finish cycles (default 3)
//   --listen S       seconds of listening per cycle (default 4)
//   --silent-last    the last cycle ends as "nothing said" (quiet fade)
//   --sim            simulated voice instead of the microphone
//   --mic            ask for microphone permission if it was never asked
//   --probe ID       print the caret of app ID (e.g. com.apple.Notes) and quit
//   --hotkey         instead of cycles: hold right ⌘ to listen, release to finish (Ctrl+C to quit)
import AppKit
import AVFoundation

setvbuf(stdout, nil, _IOLBF, 0)

let args = CommandLine.arguments
func value(_ name: String, _ def: Double) -> Double {
    guard let i = args.firstIndex(of: name), i + 1 < args.count, let v = Double(args[i + 1]) else { return def }
    return v
}
let delay = value("--delay", 2), cycles = Int(value("--cycles", 3)), listen = value("--listen", 4)
let silentLast = args.contains("--silent-last"), hotkey = args.contains("--hotkey")
var useSim = args.contains("--sim")

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // never steals focus from Notes/Chrome

print("AX trusted:", AXIsProcessTrusted())
var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
if micStatus == .notDetermined, args.contains("--mic") {
    // shows the system microphone prompt once
    let wait = DispatchSemaphore(value: 0)
    AVCaptureDevice.requestAccess(for: .audio) { _ in wait.signal() }
    wait.wait()
    micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
}
print("mic status:", micStatus.rawValue, "(3 = authorized)")
if micStatus != .authorized, !useSim {
    print("no microphone permission -> simulated voice")
    useSim = true
}

// MARK: level source

@MainActor final class Levels {
    var listening = false
    var engine: AVAudioEngine?
    var simStart = Date()
    var simTimer: Timer?

    func start() {
        listening = true
        if useSim {
            simStart = Date()
            simTimer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let t = Date().timeIntervalSince(self.simStart)
                    // 0.6 s quiet, then syllables, a short pause in the middle
                    let speaking = t > 0.6 && !(t > 2.0 && t < 2.5)
                    let syl = 0.5 + 0.5 * sin(2 * .pi * 4.3 * t)
                    let db = speaking ? -40 + 22 * syl + Double.random(in: -3...3) : -70 + Double.random(in: -4...4)
                    DropOverlay.setDecibels(db)
                }
            }
            return
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.installTap(onBus: 0, bufferSize: 512, format: format) { buffer, _ in
            guard let ch = buffer.floatChannelData?[0] else { return }
            let n = Int(buffer.frameLength)
            var s: Float = 0
            for i in 0..<n { s += ch[i] * ch[i] }
            let db = 20 * log10(Double(sqrt(s / Float(max(n, 1)))) + 1e-9)
            DispatchQueue.main.async { MainActor.assumeIsolated { DropOverlay.setDecibels(db) } }
        }
        do { try engine.start(); self.engine = engine } catch { print("mic start failed:", error) }
    }

    func stop() {
        listening = false
        simTimer?.invalidate(); simTimer = nil
        engine?.inputNode.removeTap(onBus: 0); engine?.stop(); engine = nil
    }
}

let levels = MainActor.assumeIsolated { Levels() }

@MainActor func begin() {
    DropOverlay.show()
    print(String(format: "%.2f show -> source: %@  app: %@", Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1000),
                 DropOverlay.lastSource?.rawValue ?? "?", NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))
    levels.start()
}

@MainActor func end(inserted: Bool) {
    levels.stop()
    DropOverlay.thinking()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
        MainActor.assumeIsolated { DropOverlay.finish(inserted: inserted) }
        print("finish inserted:", inserted)
    }
}

// --probe BUNDLE_ID: print where the caret of that app is (it may stay in the background) and quit
if let i = args.firstIndex(of: "--probe"), i + 1 < args.count {
    let target = NSRunningApplication.runningApplications(withBundleIdentifier: args[i + 1]).first
    let rect = MainActor.assumeIsolated { CaretLocator.caretRect(in: target) }
    let top = (NSScreen.screens.first?.frame.maxY ?? 0)
    if let r = rect { print(String(format: "caret %@: x=%.0f y(top-left)=%.0f..%.0f", args[i + 1], r.maxX, top - r.maxY, top - r.minY)) }
    else { print("caret \(args[i + 1]): not found") }
    exit(0)
}

// --snapshot DIR: save PNG frames of the drop and print where its panel really is on screen
let snapshotDir: String? = args.firstIndex(of: "--snapshot").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }

@MainActor func saveSnapshot(dir: String, name: String) {
    var line = name
    if let frame = DropOverlay.panelFrame {
        line += String(format: "  panel centre (AppKit) %.0f,%.0f", frame.midX, frame.midY)
    }
    if let caret = CaretLocator.caretRect() {
        line += String(format: "  caret x=%.0f y=%.0f h=%.0f", caret.maxX, caret.midY, caret.height)
    }
    // the window server's own list: is our panel really on screen, and where (top-left coords)
    let pid = ProcessInfo.processInfo.processIdentifier
    let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
    if let w = windows.first(where: { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }),
       let b = w[kCGWindowBounds as String] as? [String: CGFloat] {
        line += String(format: "  on-screen window %.0f,%.0f %.0fx%.0f layer %d", b["X"] ?? 0, b["Y"] ?? 0,
                       b["Width"] ?? 0, b["Height"] ?? 0, (w[kCGWindowLayer as String] as? Int) ?? -1)
    } else {
        line += "  (no window on screen)"
    }
    print(line)
    guard let image = DropOverlay.snapshot() else { return }
    let rep = NSBitmapImageRep(cgImage: image)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
}

if hotkey {
    var down = false
    let handler: (NSEvent) -> Void = { event in
        guard event.keyCode == 54 else { return } // right ⌘
        let pressed = event.modifierFlags.contains(.command)
        MainActor.assumeIsolated {
            if pressed, !down { down = true; begin() } else if !pressed, down { down = false; end(inserted: true) }
        }
    }
    NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler)
    print("hold right ⌘ to listen")
} else {
    var t = delay
    for i in 0..<cycles {
        let inserted = !(silentLast && i == cycles - 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated { begin() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + t + listen) { MainActor.assumeIsolated { end(inserted: inserted) } }
        if let dir = snapshotDir {
            let shots: [(Double, String)] = [(0.08, "1-appear"), (0.3, "2-quiet"), (1.2, "3-voice"), (1.9, "4-voice"),
                                             (listen + 0.3, "5-think"), (listen + 0.4 + 0.12, inserted ? "6-insert" : "6-silent"),
                                             (listen + 0.4 + 0.25, inserted ? "7-insert" : "7-silent")]
            for (at, name) in shots {
                DispatchQueue.main.asyncAfter(deadline: .now() + t + at) {
                    MainActor.assumeIsolated { saveSnapshot(dir: dir, name: "cycle\(i + 1)-\(name)") }
                }
            }
        }
        t += listen + 2
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + t) { print("done"); exit(0) }
}

app.run()
