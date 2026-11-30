# Upstream provenance

This package mirrors the official Swift bindings from
[`handy-computer/transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp).

Current pin:

- Release: `v0.1.2`
- Source commit: `33d5c383e43e6acbd572845866ea75b8c7959fa5`
- Swift source path: `bindings/swift/Sources/TranscribeCpp`
- Swift test path: `bindings/swift/Tests/TranscribeCppTests`
- Asset: `TranscribeCpp.xcframework.zip`
- Asset SHA-256: `4092276cd295860ae9637a2913cf2d8747f39d454bb7fb3c79d6af9f858a4bb8`

`Sources/TranscribeCpp` and `Tests/TranscribeCppTests` are copied unchanged from
that tag. `Package.swift` is intentionally smaller than the upstream development
manifest and omits upstream examples.

`TranscribeCpp.xcframework` is the macOS slice (`macos-arm64_x86_64`) of the
published asset, repackaged locally: the upstream zip stores the framework
without symlinks (`Versions/Current` is a copy, the top-level `CTranscribe`,
`Headers`, `Modules`, `Resources` are copies), and Xcode's `-exportArchive`
rejects such a bundle ("invalid products"). The binary itself is unchanged.

Repackaging (from the unzipped asset `SRC=…/TranscribeCpp.xcframework`):

```sh
FW=TranscribeCpp.xcframework/macos-arm64_x86_64/CTranscribe.framework
mkdir -p "$FW/Versions" && ditto "$SRC/macos-arm64_x86_64/CTranscribe.framework/Versions/A" "$FW/Versions/A"
(cd "$FW" && ln -s A Versions/Current && for n in CTranscribe Headers Modules Resources; do ln -s Versions/Current/$n $n; done)
cp "$SRC"/LICENSE* TranscribeCpp.xcframework/ && cp "$SRC/Info.plist" TranscribeCpp.xcframework/
/usr/libexec/PlistBuddy -c "Delete :AvailableLibraries:2" -c "Delete :AvailableLibraries:1" TranscribeCpp.xcframework/Info.plist
codesign --force --sign - "$FW/Versions/A"
```

## Updating

1. Check out the new upstream release tag.
2. Replace `Sources/TranscribeCpp`, `Tests/TranscribeCppTests`, `LICENSE`, and
   `THIRD-PARTY-LICENSES.md` from `bindings/swift` at that tag.
3. Download the new asset, check its SHA-256, and repackage the macOS slice as
   described above.
4. Update the release, commit, and checksum above.
5. Run `swift package reset && scripts/test.sh` on macOS.
6. Confirm the XCFramework macOS binary contains both `arm64` and `x86_64`.
7. Tag this package with the matching semantic version only after all checks pass.
