#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tiny="$PWD/build/tinyasr"
resources="${MEETING_APP_PATH:-build/Meeting Trans.app}/Contents/Resources/TinyASR"
if [[ ! -s "$tiny/module/tinyasr.h" || ! -s "$tiny/module/tinylid.h" || ! -s "$tiny/module/module.modulemap" ||
      ! -s "$tiny/upstream/target/release/libtinyasr.a" ||
      ! -s "$resources/ja.tzf" || ! -s "$resources/en-es-it-pt.tzf" || ! -s "$resources/vi.tzf" || ! -s "$resources/zh.tzf" || ! -s "$resources/ko.tzf" ||
      ! -s "$resources/silero_vad.onnx" || ! -s "$resources/tinylid.bin" ]]; then
    export MEETING_APP_PATH="build/test-bundle/Meeting Trans.app"
    MEETING_BUNDLED_SPEECH=1 ./Scripts/build.sh
    resources="$MEETING_APP_PATH/Contents/Resources/TinyASR"
fi
if [[ ! -s build/tones/ja.wav || ! -s build/tones/en.wav || ! -s build/tones/vi.wav || ! -s build/tones/zh.wav || ! -s build/tones/ko.wav ]]; then
    ./Scripts/speech-fixtures.sh
fi
inputs=()
for source in Sources/*.swift; do
    if [[ "$source" != "Sources/MeetingTrans.swift" ]]; then inputs+=("$source"); fi
done
xcrun swiftc -j 4 -O -I Sources/CWebTranslation -target "$(uname -m)-apple-macosx15.0" -I "$tiny/module" "${inputs[@]}" \
    Scripts/MVPChecks.swift Scripts/PlaybackChecks.swift "$tiny/upstream/target/release/libtinyasr.a" -lsqlite3 -o build/mvp-checks
xcrun swiftc -j 4 -O -I Sources/CWebTranslation -target "$(uname -m)-apple-macosx15.0" -I "$tiny/module" "${inputs[@]}" \
    Scripts/ArchiveChecks.swift "$tiny/upstream/target/release/libtinyasr.a" -lsqlite3 -o build/archive-checks
archive_store="$(mktemp -d "$PWD/build/archive-check-store.XXXXXX")"
verification_store="$(mktemp -d "$PWD/build/mvp-check-store.XXXXXX")"
playback_store="$(mktemp -d "$PWD/build/playback-check-store.XXXXXX")"
trap 'rm -rf "$playback_store" "$archive_store" "$verification_store"' EXIT
build/archive-checks "$archive_store"
if [[ -x "$resources/../Gipformer/meeting-gipformer" ]]; then
    build/mvp-checks gipformer "$verification_store"
fi
build/mvp-checks engine "$verification_store"
build/mvp-checks cloud "$verification_store"
build/mvp-checks reopen "$verification_store"

build/mvp-checks playback "$playback_store"
