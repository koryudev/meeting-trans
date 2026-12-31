#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${MEETING_APP_PATH:-build/Meeting Trans.app}"
inputs=()
for source in Sources/*.swift; do
    if [[ "$source" != "Sources/MeetingTrans.swift" ]]; then inputs+=("$source"); fi
done
xcrun swiftc -j 4 -I Sources/CWebTranslation -target "$(uname -m)-apple-macosx15.0" -I build/tinyasr/module "${inputs[@]}" \
    Scripts/HYTranslationChecks.swift build/tinyasr/upstream/target/release/libtinyasr.a -lsqlite3 -o build/check-hymt
build/check-hymt "$app/Contents/Resources/HYMT"
