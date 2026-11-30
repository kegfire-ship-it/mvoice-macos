import AppKit
import Foundation

assert(
    Bundle.main.bundleIdentifier == "com.kegfire.mvoice.asr-baseline-host",
    "ASRBaselineHost must run as com.kegfire.mvoice.asr-baseline-host"
)

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
app.run()
