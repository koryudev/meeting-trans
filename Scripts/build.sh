#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${MEETING_APP_PATH:-build/Meeting Trans.app}"
if ! command -v cargo >/dev/null && [[ -x build/toolchain/cargo/bin/cargo ]]; then
    export RUSTUP_HOME="$PWD/build/toolchain/rustup" CARGO_HOME="$PWD/build/toolchain/cargo"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
tiny="$PWD/build/tinyasr"
if [[ ! -s "$tiny/upstream/target/release/libtinyasr.a" || ! -s "$tiny/models/ja.tzf" ||
      ! -s "$tiny/models/en-es-it-pt.tzf" || ! -s "$tiny/models/vi.tzf" || ! -s "$tiny/models/zh.tzf" || ! -s "$tiny/models/ko.tzf" || ! -s "$tiny/models/silero_vad.onnx" ||
      ! -s "$tiny/models/tinylid.bin" ]]; then
    ./Scripts/prepare-tinyasr.sh
fi
if [[ ! -s build/tones/ja.wav || ! -s build/tones/en.wav || ! -s build/tones/vi.wav || ! -s build/tones/zh.wav || ! -s build/tones/ko.wav ]]; then
    echo "Thiếu mẫu giọng nói. Scripts/check-mvp.sh sẽ tạo các tệp WAV khi kiểm thử." >&2
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/TinyASR" "$tiny/module"
cp "$tiny/upstream/include/tinyasr.h" "$tiny/upstream/include/tinylid.h" "$tiny/module/"
printf 'module CTinyASR { header "tinyasr.h" header "tinylid.h" export * }\n' > "$tiny/module/module.modulemap"
cp "$tiny/upstream/LICENSE" "$tiny/models/"{ja.tzf,en-es-it-pt.tzf,vi.tzf,zh.tzf,ko.tzf,silero_vad.onnx,tinylid.bin} \
    "$app/Contents/Resources/TinyASR/"
iconset="$(mktemp -d "$PWD/build/icon.XXXXXX")"
trap 'rm -rf "$iconset"' EXIT
mkdir "$iconset/MeetingTrans.iconset"
xcrun swift Scripts/AppIcon.swift "$iconset/MeetingTrans.iconset"
iconutil -c icns "$iconset/MeetingTrans.iconset" -o "$app/Contents/Resources/MeetingTrans.icns"
./Scripts/prepare-hymt.sh "$app/Contents/Resources/HYMT"
if [[ "${MEETING_GIPFORMER:-1}" == 1 ]]; then
    ./Scripts/prepare-gipformer.sh "$app/Contents/Resources/Gipformer"
elif [[ -e "$app/Contents/Resources/Gipformer" ]]; then
    echo "Use a fresh bundle path to build without Gipformer." >&2
    exit 1
fi
cp Info.plist "$app/Contents/Info.plist"
arch="$(uname -m)"
xcrun swiftc -j "${SWIFT_JOBS:-4}" -O -I Sources/CWebTranslation -target "${arch}-apple-macosx15.0" -I "$tiny/module" Sources/*.swift \
    "$tiny/upstream/target/release/libtinyasr.a" -lsqlite3 \
    -o "$app/Contents/MacOS/MeetingTrans"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$PWD/$app"
