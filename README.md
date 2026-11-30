# mVoice

Voice dictation for macOS. Hold a key, speak, release: the text appears where the cursor is, in any app.
Speech recognition runs on the Mac itself (Parakeet, Whisper, Apple Speech). No account, no subscription.

**[Download mVoice for Mac](https://github.com/kegfire-ship-it/mvoice-macos/releases/latest/download/mVoice.dmg)**
(signed and notarized by Apple)

## Requirements

- Mac with Apple Silicon (M1 or newer)
- macOS 15 Sequoia or newer
- About 1 GB of free disk space for a voice model
- Microphone and Accessibility permissions (the app asks for them on first launch)

## Install

Open the DMG and drag mVoice to Applications. On first launch mVoice downloads a voice model
and walks you through the permissions.

## Privacy

Voice, audio and transcribed text stay on the Mac unless you turn on a cloud AI provider yourself.
API keys for cloud providers are stored in the macOS Keychain. The app sends no analytics.

## Building from source

Xcode 26 or newer.

```bash
./build.sh unsigned
```

The Debug build is written to `DerivedData/Build/Products/Debug/mVoice.app`.
With an Apple Developer signing identity, `./build.sh` makes a signed build, and
`release/build-release.sh` makes the notarized release DMG.

## License

mVoice is free software under the [GNU General Public License v3.0](LICENSE).
© 2026 Maxim Lupascu. Bundled third-party components keep their own licenses (`Vendor/*/LICENSE`).

<sub>Based on [FluidVoice](https://github.com/altic-dev/FluidVoice) by altic-dev.</sub>
