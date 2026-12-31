#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="${MEETING_APP_PATH:-build/Meeting Trans.app}"
if ! command -v cargo >/dev/null && [[ -x build/toolchain/cargo/bin/cargo ]]; then
    export RUSTUP_HOME="$PWD/build/toolchain/rustup" CARGO_HOME="$PWD/build/toolchain/cargo"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
tiny="$PWD/build/tinyasr"
export MEETING_EXTERNAL_HYMT="${MEETING_EXTERNAL_HYMT:-1}"
if [[ ! -s "$tiny/upstream/target/release/libtinyasr.a" || "${MEETING_BUNDLED_SPEECH:-0}" == 1 ]]; then
    ./Scripts/prepare-tinyasr.sh
fi
if [[ ! -s build/tones/ja.wav || ! -s build/tones/en.wav || ! -s build/tones/vi.wav || ! -s build/tones/zh.wav || ! -s build/tones/ko.wav ]]; then
    echo "Thiếu mẫu giọng nói. Scripts/check-mvp.sh sẽ tạo các tệp WAV khi kiểm thử." >&2
fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/TinyASR" "$tiny/module"
cp "$tiny/upstream/include/tinyasr.h" "$tiny/upstream/include/tinylid.h" "$tiny/module/"
printf 'module CTinyASR { header "tinyasr.h" header "tinylid.h" export * }\n' > "$tiny/module/module.modulemap"
cp Resources/SpeechCatalog.json "$app/Contents/Resources/"
cp "$tiny/upstream/LICENSE" "$app/Contents/Resources/TinyASR/"
if [[ "${MEETING_BUNDLED_SPEECH:-0}" == 1 ]]; then
    cp "$tiny/models/"{ja.tzf,en-es-it-pt.tzf,vi.tzf,zh.tzf,ko.tzf,silero_vad.onnx,tinylid.bin} "$app/Contents/Resources/TinyASR/"
else
    rm -f "$app/Contents/Resources/TinyASR/"{ja.tzf,en-es-it-pt.tzf,vi.tzf,zh.tzf,ko.tzf,silero_vad.onnx,tinylid.bin}
    rm -f "$app/Contents/Resources/Gipformer/"{tokens.txt,encoder.onnx,decoder.onnx,joiner.onnx}
fi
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
codesign --force --sign "${MEETING_SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
printf '%s\n' "$PWD/$app"
