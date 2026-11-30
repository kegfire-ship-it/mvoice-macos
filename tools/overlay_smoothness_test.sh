#!/bin/bash
# mVoice: measures how smooth the recording overlay is during a real ~30 s dictation.
#
#   tools/overlay_smoothness_test.sh --slot A   # test slot A (./build.sh --slot A), recommended
#   tools/overlay_smoothness_test.sh            # this worktree's own ./build.sh product
#
# Needs `defaults write <bundle id> MVoiceDebugRemoteToggleEnabled -bool true` for the copy under test
# (com.kegfire.mvoice.debug.slotA for slot A, com.kegfire.mvoice.debug without a slot).
# Restarts only that copy (matched by its full executable path, never other mVoice copies), opens an
# empty TextEdit document (the text is inserted there), starts a dictation addressed to that copy's
# bundle id, speaks through the speakers with `say`, stops, and prints the overlay frame stats
# (CARD_FRAMES / CARD_GAP from RecordingCard.swift). Smooth = no gaps over 50 ms.
#
# A slot has global hotkeys off, which this test does not need: it drives recording through the
# debug notification. It does paste into TextEdit, so it needs Accessibility for that copy.
set -u
SLOT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --slot) SLOT="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"; shift 2 ;;
    --slot=*) SLOT="$(printf '%s' "${1#--slot=}" | tr '[:lower:]' '[:upper:]')"; shift ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done
case "$SLOT" in ""|A|B|C) ;; *) echo "Unknown slot: $SLOT (A, B or C)" >&2; exit 1 ;; esac

if [ -n "$SLOT" ]; then
  APP="$HOME/Library/Developer/mVoice Slots/$SLOT/Build/Products/Debug/mVoice $SLOT.app"
  EXE="$APP/Contents/MacOS/mVoice $SLOT"
  BUNDLE_ID="com.kegfire.mvoice.debug.slot$SLOT"
  LOG_DIR="$HOME/Library/Logs/mVoice Slot $SLOT"
else
  APP="$(cd "$(dirname "$0")/.." && pwd)/DerivedData/Build/Products/Debug/mVoice.app"
  EXE="$APP/Contents/MacOS/mVoice"
  BUNDLE_ID="com.kegfire.mvoice.debug"
  LOG_DIR="$HOME/Library/Logs/mVoice"
fi
[ -x "$EXE" ] || { echo "Not built: $APP" >&2; exit 1; }

DIR="${TMPDIR:-/tmp}/mvoice-smoothness"; mkdir -p "$DIR"
# post NAME [OBJECT]: OBJECT addresses one copy by bundle id (see AppSlot.acceptsDebugNotification).
if [ ! -x "$DIR/post2" ]; then
  printf '%s\n' 'import Foundation' \
    'let args = CommandLine.arguments' \
    'DistributedNotificationCenter.default().postNotificationName(.init(args[1]), object: args.count > 2 ? args[2] : nil, userInfo: nil, deliverImmediately: true)' > "$DIR/post2.swift"
  swiftc -O "$DIR/post2.swift" -o "$DIR/post2"
fi

# Quit only this copy: an exact match on its executable path.
pkill -x -f "$EXE"; sleep 1
open "$APP"; sleep 8
: > "$DIR/dictation-test.txt"; open -a TextEdit "$DIR/dictation-test.txt"; sleep 2
MARK=$(date +%H:%M:%S)
"$DIR/post2" com.kegfire.mvoice.dev.toggleRecording "$BUNDLE_ID"
sleep 1.5
say -v Milena "Проверяю, как работает диктовка в раскрытом окне. Сейчас я говорю длинную фразу, чтобы распознавание успело как следует поработать. Окно записи должно двигаться плавно, без рывков и задержек. Слова появляются одно за другим, волна бежит справа налево. Чем дольше я говорю, тем больше текста накапливается, и раньше именно в этот момент интерфейс начинал тормозить. Посмотрим, что покажут замеры кадров в этот раз."
sleep 0.5
"$DIR/post2" com.kegfire.mvoice.dev.toggleRecording "$BUNDLE_ID"
sleep 4
cat "$LOG_DIR/mVoice.log.1" "$LOG_DIR/mVoice.log" 2>/dev/null \
  | awk -v m="[$MARK" '$1 >= m && $1 < "[2"' \
  | grep -E "CARD_FRAMES|CARD_GAP|DICTATION_SUMMARY" | cut -c1-170
