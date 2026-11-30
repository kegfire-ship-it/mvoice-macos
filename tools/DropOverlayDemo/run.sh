#!/bin/bash
# Builds the drop demo from Sources/mVoice/DropOverlay + main.swift and runs it.
# Usage: tools/DropOverlayDemo/run.sh [--delay 3] [--cycles 3] [--listen 4] [--silent-last] [--sim] [--mic] [--hotkey]
# The binary is wrapped in a tiny .app (so it has a name and a microphone prompt text) but is started
# directly from the shell, so it borrows the terminal's Accessibility / Microphone permissions.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${DIR}/../.." && pwd)"
APP="${TMPDIR:-/tmp}/mVoiceDropDemo.app"
mkdir -p "${APP}/Contents/MacOS"
cat > "${APP}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.mvoice.dropdemo</string>
  <key>CFBundleName</key><string>mVoiceDropDemo</string>
  <key>CFBundleExecutable</key><string>mVoiceDropDemo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Drop demo reacts to your voice level.</string>
</dict></plist>
PLIST
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 \
    "${ROOT}"/Sources/mVoice/DropOverlay/*.swift "${DIR}/main.swift" -o "${APP}/Contents/MacOS/mVoiceDropDemo"
codesign --force --sign - "${APP}" >/dev/null 2>&1 || true
exec "${APP}/Contents/MacOS/mVoiceDropDemo" "$@"
