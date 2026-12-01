#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
task_developer_dir="${DEVELOPER_DIR:-$(xcode-select -p)}"
test -d "$task_developer_dir/Platforms/MacOSX.platform"
export DEVELOPER_DIR="$task_developer_dir"
task_test_dir=$(mktemp -d /tmp/mvoice-support-prompt-tests.XXXXXX)
trap 'rm -rf "$task_test_dir"' EXIT
xcrun swiftc -O -parse-as-library Sources/mVoice/Services/SupportPromptSchedule.swift Tests/SupportPromptScheduleTests.swift -o "$task_test_dir/SupportPromptScheduleTests"
"$task_test_dir/SupportPromptScheduleTests"
