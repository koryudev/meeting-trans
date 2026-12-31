#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${MEETING_APP_PATH:-build/Meeting Trans.app}"
if [[ ! -s "$app/Contents/Resources/TinyASR/vi.tzf" ]]; then
    app="build/test-bundle/Meeting Trans.app"
    if [[ ! -s "$app/Contents/Resources/TinyASR/vi.tzf" ]]; then
        MEETING_BUNDLED_SPEECH=1 MEETING_APP_PATH="$app" ./Scripts/build.sh
    fi
fi
tmp="$(mktemp -d "$PWD/build/mac-live.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
for name in TinyASR HYMT Gipformer; do
    if [[ "$name" == Gipformer && ! -d "$app/Contents/Resources/$name" ]]; then continue; fi
    ln -s "$(cd "$app/Contents/Resources/$name" && pwd)" "$tmp/$name"
done
inputs=()
for src in Sources/*.swift; do
    if [[ "$src" != Sources/MeetingTrans.swift ]]; then inputs+=("$src"); fi
done
xcrun swiftc -j 4 -I Sources/CWebTranslation -target "$(uname -m)-apple-macosx15.0" -I build/tinyasr/module "${inputs[@]}" \
    Scripts/MVPChecks.swift Scripts/PlaybackChecks.swift build/tinyasr/upstream/target/release/libtinyasr.a -lsqlite3 -o "$tmp/check"
"$tmp/check" mac-live "$tmp/store"
