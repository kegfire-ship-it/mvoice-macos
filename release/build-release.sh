#!/bin/bash
# mVoice release build: archive → Developer ID export → notarize + staple → DMG → checks.
#
# Usage:
#   release/build-release.sh [--out DIR] [--version 1.0] [--build 1]
#                            [--notary-profile NAME] [--skip-notarize]
#
# Output (default DIR = release/build/<version>-<git sha>):
#   mVoice.app (notarized, stapled), mVoice-<version>.dmg, SHA256SUMS, logs/
#
# Notarization, two ways (chosen automatically):
#   1. notarytool keychain profile (default name "mvoice-notary"), used for the app and the DMG.
#      One-time setup (app-specific password from account.apple.com → Sign-In and Security):
#        xcrun notarytool store-credentials mvoice-notary --apple-id <Apple ID> --team-id YMLT899GKN
#   2. No profile: the app goes through the Apple ID signed in to Xcode
#      (-exportArchive destination=upload, then -exportNotarizedApp). The DMG is then built
#      around the stapled app but is not notarized itself.
#
# DMG signing needs a local "Developer ID Application" identity in the keychain
# (Xcode → Settings → Accounts → Manage Certificates → + Developer ID Application).
# Without it the DMG stays unsigned; the app inside is still signed and notarized.
#
# Apple Silicon only (ARCHS=arm64), macOS 15+.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEAM_ID="YMLT899GKN"
SCHEME="mVoice"
APP_NAME="mVoice"
VOLNAME="mVoice"
NOTARY_PROFILE="${MVOICE_NOTARY_PROFILE:-mvoice-notary}"
VERSION=""
BUILD_NUMBER=""
OUT=""
SKIP_NOTARIZE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --out) OUT="$2"; shift 2 ;;
        --version) VERSION="$2"; shift 2 ;;
        --build) BUILD_NUMBER="$2"; shift 2 ;;
        --notary-profile) NOTARY_PROFILE="$2"; shift 2 ;;
        --skip-notarize) SKIP_NOTARIZE=1; shift ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mWARN: %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

cd "$ROOT"
SHA="$(git rev-parse --short=8 HEAD)"
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    warn "working tree has uncommitted changes; the build will not match commit $SHA"
    SHA="${SHA}-dirty"
fi
if [ -z "$VERSION" ]; then
    VERSION="$(xcodebuild -project mVoice.xcodeproj -scheme "$SCHEME" -configuration Release -showBuildSettings 2>/dev/null \
        | awk -F' = ' '/^ *MARKETING_VERSION = /{print $2; exit}')"
fi
[ -n "$VERSION" ] || die "could not read MARKETING_VERSION; pass --version"
OUT="${OUT:-$ROOT/release/build/${VERSION}${BUILD_NUMBER:+-b$BUILD_NUMBER}-${SHA}}"
mkdir -p "$OUT/logs"
OUT="$(cd "$OUT" && pwd)"
LOGS="$OUT/logs"
ARCHIVE="$OUT/$APP_NAME.xcarchive"
EXPORT="$OUT/export"
FINAL_APP="$OUT/$APP_NAME.app"
DMG="$OUT/$APP_NAME-$VERSION.dmg"

# --- preflight -----------------------------------------------------------------------------
log "Preflight ($VERSION, $SHA → $OUT)"
DEVID_IDENTITY="$(security find-identity -v -p codesigning \
    | sed -n "s/.*\"\(Developer ID Application: .*($TEAM_ID)\)\"/\1/p" | head -1)"
if [ -n "$DEVID_IDENTITY" ]; then
    echo "DMG signing identity: $DEVID_IDENTITY"
else
    warn "no local 'Developer ID Application ($TEAM_ID)' identity: the DMG will be unsigned"
fi
NOTARY_MODE="none"
if [ "$SKIP_NOTARIZE" = 0 ]; then
    if probe="$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" 2>&1)"; then
        NOTARY_MODE="notarytool"
    elif grep -qiE "no keychain password item|could not find|not found in the keychain" <<<"$probe"; then
        NOTARY_MODE="xcode"
        warn "notarytool profile '$NOTARY_PROFILE' not found: app via Xcode account, DMG not notarized"
    else
        echo "$probe" >&2; die "notarytool profile '$NOTARY_PROFILE' exists but does not work (see above)"
    fi
fi
echo "Notarization: $NOTARY_MODE"

# --- archive -------------------------------------------------------------------------------
log "Archive (Release, arm64)"
VERSION_ARGS=(MARKETING_VERSION="$VERSION")
[ -n "$BUILD_NUMBER" ] && VERSION_ARGS+=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")
rm -rf "$ARCHIVE"
xcodebuild archive \
    -project mVoice.xcodeproj -scheme "$SCHEME" -configuration Release \
    -destination 'generic/platform=macOS' \
    -archivePath "$ARCHIVE" -derivedDataPath "$OUT/DerivedData" \
    -allowProvisioningUpdates \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
    DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic \
    "${VERSION_ARGS[@]}" \
    > "$LOGS/archive.log" 2>&1 || { tail -40 "$LOGS/archive.log"; die "archive failed (logs/archive.log)"; }
ARCHIVED_APP="$ARCHIVE/Products/Applications/$APP_NAME.app"
[ -d "$ARCHIVED_APP" ] || die "no app in archive"

# --- versioned frameworks must have real symlinks, or -exportArchive says "invalid products" --
# CTranscribe is fixed at the source (Vendor/transcribe-cpp-swift/TranscribeCpp.xcframework);
# this repairs any other framework that arrives the same way and fails if it can't.
log "Check framework bundle layout"
for fw in "$ARCHIVED_APP"/Contents/Frameworks/*.framework; do
    [ -d "$fw/Versions" ] || continue
    name="$(basename "$fw" .framework)"
    if [ -L "$fw/Versions/Current" ] && [ -L "$fw/$name" ]; then
        echo "ok: $name"; continue
    fi
    warn "$name.framework has no symlinks, repairing"
    ver=A
    for d in "$fw/Versions"/*; do
        b="$(basename "$d")"; [ "$b" != Current ] && [ -d "$d" ] && { ver="$b"; break; }
    done
    if [ ! -L "$fw/Versions/Current" ]; then
        [ -d "$fw/Versions/$ver" ] || mv "$fw/Versions/Current" "$fw/Versions/$ver"
        rm -rf "$fw/Versions/Current"; ln -s "$ver" "$fw/Versions/Current"
    fi
    for item in "$fw/Versions/$ver"/*; do
        n="$(basename "$item")"; [ "$n" = "_CodeSignature" ] && continue
        rm -rf "${fw:?}/$n"; ln -s "Versions/Current/$n" "$fw/$n"
    done
    codesign --force --sign - --preserve-metadata=identifier,flags "$fw/Versions/$ver"
done

# --- export (Developer ID) -----------------------------------------------------------------
log "Export (developer-id)"
rm -rf "$EXPORT"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
    -exportOptionsPlist "$ROOT/release/ExportOptions.plist" -allowProvisioningUpdates \
    > "$LOGS/export.log" 2>&1 || { tail -40 "$LOGS/export.log"; die "export failed (logs/export.log)"; }
rm -rf "$FINAL_APP"; ditto "$EXPORT/$APP_NAME.app" "$FINAL_APP"

check_app_signature() {
    local app="$1"
    codesign --verify --deep --strict --verbose=2 "$app" >> "$LOGS/codesign.log" 2>&1 \
        || { tail -20 "$LOGS/codesign.log"; die "codesign --verify failed for $app"; }
    local info; info="$(codesign -dvv "$app" 2>&1)"
    grep -q "Authority=Developer ID Application" <<<"$info" || die "app is not signed with Developer ID"
    grep -q "TeamIdentifier=$TEAM_ID" <<<"$info" || die "wrong team in signature"
    grep -q "flags=.*runtime" <<<"$info" || die "hardened runtime is off"
}
check_app_signature "$FINAL_APP"
ARCHS_FOUND="$(lipo -archs "$FINAL_APP/Contents/MacOS/$APP_NAME")"
[ "$ARCHS_FOUND" = "arm64" ] || die "main binary archs: '$ARCHS_FOUND' (want arm64)"
echo "signature ok, archs: $ARCHS_FOUND"

# --- notarize the app ----------------------------------------------------------------------
notarize_file() {  # notarytool path; $1 = file to submit, $2 = log name
    local out; out="$(xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 2h 2>&1 | tee "$LOGS/$2.log")"
    local id; id="$(awk '/^  id: /{print $2; exit}' <<<"$out")"
    if ! grep -q "status: Accepted" <<<"$out"; then
        [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" > "$LOGS/$2-details.json" 2>&1 || true
        die "notarization of $(basename "$1") not accepted (logs/$2.log, $2-details.json)"
    fi
    [ -n "$id" ] && xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" > "$LOGS/$2-details.json" 2>&1 || true
}

case "$NOTARY_MODE" in
    notarytool)
        log "Notarize app (notarytool)"
        ditto -c -k --keepParent "$FINAL_APP" "$OUT/notarize-app.zip"
        notarize_file "$OUT/notarize-app.zip" notarize-app
        rm -f "$OUT/notarize-app.zip"
        xcrun stapler staple "$FINAL_APP" > "$LOGS/staple-app.log" 2>&1 || { cat "$LOGS/staple-app.log"; die "staple failed"; }
        ;;
    xcode)
        log "Notarize app (Xcode account upload)"
        xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT/upload" \
            -exportOptionsPlist "$ROOT/release/ExportOptions-upload.plist" -allowProvisioningUpdates \
            > "$LOGS/upload.log" 2>&1 || { tail -40 "$LOGS/upload.log"; die "upload for notarization failed"; }
        echo "uploaded; waiting for Apple (checks every 60 s, up to 2 h)"
        deadline=$(( $(date +%s) + 7200 ))
        until xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$OUT/notarized" \
                > "$LOGS/notarized.log" 2>&1; do
            if ! grep -qiE "not ready for distribution|is processing|in progress" "$LOGS/notarized.log"; then
                tail -30 "$LOGS/notarized.log"; die "-exportNotarizedApp failed (logs/notarized.log)"
            fi
            [ "$(date +%s)" -lt "$deadline" ] || { tail -20 "$LOGS/notarized.log"; die "notarization timed out"; }
            sleep 60
        done
        rm -rf "$FINAL_APP"; ditto "$OUT/notarized/$APP_NAME.app" "$FINAL_APP"
        check_app_signature "$FINAL_APP"
        ;;
    none) warn "skipping notarization" ;;
esac
if [ "$NOTARY_MODE" != none ]; then
    xcrun stapler validate "$FINAL_APP" || die "app ticket is not stapled"
    spctl -a -vv -t exec "$FINAL_APP" 2>&1 | tee "$LOGS/spctl-app.log"
    grep -q "source=Notarized Developer ID" "$LOGS/spctl-app.log" || die "Gatekeeper does not accept the app as notarized"
fi

# --- DMG -----------------------------------------------------------------------------------
log "Build DMG"
STAGE="$OUT/dmg-stage"; RW="$OUT/rw.dmg"; MNT="$OUT/dmg-mount"
rm -rf "$STAGE" "$RW" "$DMG"; mkdir -p "$STAGE/.background"
ditto "$FINAL_APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
cp "$ROOT/release/dmg/background.tiff" "$STAGE/.background/background.tiff"
cp "$FINAL_APP/Contents/Resources/AppIcon.icns" "$STAGE/.VolumeIcon.icns" 2>/dev/null || true
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" > "$LOGS/dmg.log" 2>&1
if [ -e "/Volumes/$VOLNAME" ]; then
    warn "/Volumes/$VOLNAME is already mounted: skipping the Finder window layout"
else
    ATTACH="$(hdiutil attach -readwrite -noverify -noautoopen "$RW")"
    DEV="$(awk '/\/Volumes\//{print $1; exit}' <<<"$ATTACH")"
    trap 'hdiutil detach -force "$DEV" >/dev/null 2>&1 || true' EXIT
    [ -f "/Volumes/$VOLNAME/.VolumeIcon.icns" ] && SetFile -a C "/Volumes/$VOLNAME" 2>/dev/null || true
    sleep 1
    if ! grep -q "/Volumes/$VOLNAME\$" <<<"$ATTACH"; then
        warn "image mounted elsewhere ($(awk -F'\t' '/\/Volumes\//{print $NF; exit}' <<<"$ATTACH")): skipping the Finder layout"
    elif ! osascript > "$LOGS/dmg-finder.log" 2>&1 <<OSA
tell application "Finder"
  tell disk "$VOLNAME"
    open
    set cw to container window
    set current view of cw to icon view
    set toolbar visible of cw to false
    set statusbar visible of cw to false
    set bounds of cw to {200, 120, 860, 468}
    set vo to icon view options of cw
    set arrangement of vo to not arranged
    set icon size of vo to 128
    set text size of vo to 13
    set background picture of vo to file ".background:background.tiff"
    set position of item "$APP_NAME.app" of cw to {180, 135}
    set position of item "Applications" of cw to {480, 135}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA
    then
        warn "Finder layout failed (logs/dmg-finder.log): the DMG opens with default icon placement"
    fi
    sync; sleep 1
    hdiutil detach "$DEV" >/dev/null 2>&1 || { sleep 3; hdiutil detach -force "$DEV" >/dev/null; }
    trap - EXIT
fi
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >> "$LOGS/dmg.log" 2>&1
rm -rf "$STAGE" "$RW" "$MNT"

DMG_SIGNED=0; DMG_NOTARIZED=0
if [ -n "$DEVID_IDENTITY" ]; then
    codesign --sign "$DEVID_IDENTITY" --timestamp "$DMG"
    codesign --verify --strict --verbose=2 "$DMG"
    DMG_SIGNED=1
fi
if [ "$NOTARY_MODE" = notarytool ]; then
    log "Notarize DMG"
    notarize_file "$DMG" notarize-dmg
    xcrun stapler staple "$DMG" > "$LOGS/staple-dmg.log" 2>&1 || { cat "$LOGS/staple-dmg.log"; die "DMG staple failed"; }
    xcrun stapler validate "$DMG"
    if [ "$DMG_SIGNED" = 1 ]; then
        spctl -a -vv -t open --context context:primary-signature "$DMG" 2>&1 | tee "$LOGS/spctl-dmg.log"
        grep -q "source=Notarized Developer ID" "$LOGS/spctl-dmg.log" || die "Gatekeeper does not accept the DMG"
    fi
    DMG_NOTARIZED=1
fi

# --- final checks on what is inside the DMG ------------------------------------------------
log "Verify the app inside the DMG"
VMNT="$(mktemp -d /tmp/mvoice-dmg-verify.XXXXXX)"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$VMNT" "$DMG" >/dev/null
trap 'hdiutil detach "$VMNT" >/dev/null 2>&1 || true' EXIT
check_app_signature "$VMNT/$APP_NAME.app"
[ "$(lipo -archs "$VMNT/$APP_NAME.app/Contents/MacOS/$APP_NAME")" = arm64 ] || die "DMG app is not arm64"
[ -L "$VMNT/Applications" ] || die "no Applications link in DMG"
DMG_VER="$(defaults read "$VMNT/$APP_NAME.app/Contents/Info.plist" CFBundleShortVersionString)"
DMG_BUILD="$(defaults read "$VMNT/$APP_NAME.app/Contents/Info.plist" CFBundleVersion)"
[ "$DMG_VER" = "$VERSION" ] || die "DMG app version $DMG_VER != $VERSION"
[ -z "$BUILD_NUMBER" ] || [ "$DMG_BUILD" = "$BUILD_NUMBER" ] || die "DMG app build $DMG_BUILD != $BUILD_NUMBER"
if [ "$NOTARY_MODE" != none ]; then
    xcrun stapler validate "$VMNT/$APP_NAME.app" >/dev/null || die "DMG app is not stapled"
fi
hdiutil detach "$VMNT" >/dev/null; trap - EXIT; rmdir "$VMNT" 2>/dev/null || true

(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > SHA256SUMS)
log "Done"
cat <<EOF
version:        $VERSION ($(defaults read "$FINAL_APP/Contents/Info.plist" CFBundleVersion)), commit $SHA
app:            $FINAL_APP
dmg:            $DMG ($(du -h "$DMG" | cut -f1))
sha256:         $(cut -d' ' -f1 "$OUT/SHA256SUMS")
app notarized:  $([ "$NOTARY_MODE" != none ] && echo yes || echo NO)
dmg signed:     $([ $DMG_SIGNED = 1 ] && echo yes || echo NO)
dmg notarized:  $([ $DMG_NOTARIZED = 1 ] && echo yes || echo NO)
EOF
