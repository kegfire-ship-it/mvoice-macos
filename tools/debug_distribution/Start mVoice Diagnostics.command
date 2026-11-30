#!/bin/zsh

set -euo pipefail

fv_app="/Applications/mVoice.app"
fv_log_dir="${HOME}/Desktop/mVoice Debug Logs"

if [[ ! -d "${fv_app}" ]]; then
    echo "mVoice is not installed."
    echo "Drag mVoice.app from the DMG into Applications, then run this helper again."
    read -r "?Press Return to close."
    exit 1
fi

if pgrep -f '/Applications/mVoice.app/Contents/MacOS/mVoice' >/dev/null 2>&1; then
    echo "mVoice is already running."
    echo "Quit it normally, then run this helper again so diagnostics are enabled at launch."
    read -r "?Press Return to close."
    exit 1
fi

mkdir -p "${fv_log_dir}"

open \
    --env MVOICE_AUDIO_TOPOLOGY_DIAGNOSTICS=1 \
    --env "MVOICE_AUDIO_TOPOLOGY_TRACE_DIRECTORY=${fv_log_dir}" \
    --env MVOICE_AUDIO_TOPOLOGY_STALL_SECONDS=2 \
    -a "${fv_app}"

echo "mVoice started with diagnostics enabled."
echo "Logs will be written to: ${fv_log_dir}"
echo
echo "Reproduce the issue. If the app freezes, leave it running and use Collect mVoice Logs.command."
read -r "?Press Return to close."
