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
fetch_model ja.tzf & ja_pid=$!
fetch_model en-es-it-pt.tzf & en_pid=$!
fetch_model vi.tzf & vi_pid=$!
fetch_model zh.tzf & zh_pid=$!
fetch_model ko.tzf & ko_pid=$!
fetch_model silero_vad.onnx & vad_pid=$!
fetch_model tinylid.bin & lid_pid=$!
python3 Scripts/fetch-tinyasr-source.py "$revision" "$root/upstream"
cargo build --manifest-path "$root/upstream/Cargo.toml" --release --offline --features c-api
wait "$ja_pid"
wait "$en_pid"
wait "$vi_pid"
wait "$zh_pid"
wait "$ko_pid"
wait "$vad_pid"
wait "$lid_pid"
