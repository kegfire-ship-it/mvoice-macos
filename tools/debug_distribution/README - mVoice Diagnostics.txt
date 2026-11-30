mVoice diagnostics build
==================================

1. Drag mVoice.app to the Applications shortcut in this DMG.
2. Grant macOS permissions if prompted. Permissions are expected once on a new Mac.
3. Quit mVoice if it is already running.
4. Control-click "Start mVoice Diagnostics.command" and choose Open.
5. Start dictation, reproduce the issue, then stop dictation.
6. If mVoice freezes, leave it running.
7. Control-click "Collect mVoice Logs.command" and choose Open.
8. Send back the ZIP created inside "mVoice Debug Logs" on the Desktop.

The collector gathers the diagnostic trace, a process sample, recent mVoice
system logs, the macOS version, and the visible audio-device topology. Review the ZIP before sharing because logs may
still contain private metadata such as device names and file paths.

This is an internal Apple Development-signed build and is not notarized for public
distribution. macOS may require Control-click > Open or confirmation in Privacy &
Security the first time it is opened.
