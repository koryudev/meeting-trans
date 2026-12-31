#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD/build/tinyasr"
revision="c2e03f26442ab2e4b9e14c3919a85eede2f86d84"
model_revision="0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
mkdir -p "$root/models"
fetch_model() {
    local pack="$1"
    if [[ ! -s "$root/models/$pack" ]]; then
        curl -fsSL --retry 2 --max-time 240 "https://huggingface.co/TelegramMessenger/TinyASR/resolve/$model_revision/models/$pack.gz" -o "$root/models/$pack.gz"
        gzip -dc "$root/models/$pack.gz" > "$root/models/$pack.tmp"
        mv "$root/models/$pack.tmp" "$root/models/$pack"
        rm "$root/models/$pack.gz"
    fi
}
python3 Scripts/fetch-tinyasr-source.py "$revision" "$root/upstream"
cargo build --manifest-path "$root/upstream/Cargo.toml" --release --offline --features c-api
if [[ "${MEETING_BUNDLED_SPEECH:-0}" == 1 ]]; then
    for name in ja.tzf en-es-it-pt.tzf vi.tzf zh.tzf ko.tzf silero_vad.onnx tinylid.bin; do
        fetch_model "$name"
    done
fi
