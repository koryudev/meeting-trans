#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$1"
cache="$PWD/build/gipformer"
engine=4e2eb1ceeb73a647bd0df336229eafec93de76ae
weights=130795a0ec4410b7b88c248db27506dd73e3971e
model_url="https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs/resolve/$weights/onnx-int8"
mkdir -p "$cache/onnx-int8" "$dest"
tmp="$(mktemp -d "$cache/staging.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

fetch_verified() {
    local file="$cache/$1" url="$2" digest="$3"
    if [[ ! -s "$file" ]]; then
        curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$tmp/download"
        printf '%s  %s\n' "$digest" "$tmp/download" | shasum -a 256 -c -
        mv "$tmp/download" "$file"
    else
        printf '%s  %s\n' "$digest" "$file" | shasum -a 256 -c -
    fi
}

fetch_verified engine.tar.gz "https://codeload.github.com/bkai-research/bkai-gipformer-rs/tar.gz/$engine" 932afd3a301eda5c60ee9aa076f4a22f5741f3760f25950c493bd5a4a16d43b7
fetch_verified ort.tgz https://github.com/microsoft/onnxruntime/releases/download/v1.28.2/onnxruntime-osx-arm64-1.28.2.tgz c4fceacfc53765d0869dc9180c31ec91054d149017a99d1e80ffe28dc79596de
if [[ "${MEETING_BUNDLED_SPEECH:-0}" == 1 ]]; then
    fetch_verified onnx-int8/tokens.txt "$model_url/tokens.txt" f536d03c2e95ebd2930cf0abec88e823bd17d3c1933da7ae6a82db3b80605e15
    fetch_verified onnx-int8/encoder.onnx "$model_url/encoder.onnx" 1b496ddb5e9a6b25b05820c567a75e54067988fd3925b6fbe69cd94d042ffa29
    fetch_verified onnx-int8/decoder.onnx "$model_url/decoder.onnx" ecd49517e26990ed6160a9963d1d86b383b8cf7afc754b6af06e838c1621ee63
    fetch_verified onnx-int8/joiner.onnx "$model_url/joiner.onnx" b513b1c6737d8f311cf7eb4b656dc16ee5ea1d1289e054540486e8b3906de0e4
fi

mkdir "$tmp/src"
tar xzf "$cache/engine.tar.gz" -C "$tmp/src" --strip-components=1
mkdir -p "$tmp/src/ort/src/bin"
cp Scripts/GipformerWorker.rs "$tmp/src/ort/src/bin/meeting-gipformer.rs"
export CARGO_TARGET_DIR="$cache/target"
cargo build --locked --release --manifest-path "$tmp/src/Cargo.toml" -p gipformer-ort --bin meeting-gipformer
cp "$cache/target/release/meeting-gipformer" "$tmp/meeting-gipformer"
codesign --force --sign - "$tmp/meeting-gipformer"
mv -f "$tmp/meeting-gipformer" "$dest/"
if [[ "${MEETING_BUNDLED_SPEECH:-0}" == 1 ]]; then
    cp "$cache/onnx-int8/"{tokens.txt,encoder.onnx,decoder.onnx,joiner.onnx} "$dest/"
fi
cp "$tmp/src/"{LICENSE,NOTICE} "$dest/"
cat >> "$dest/NOTICE" <<EOF

Meeting Trans adds a local PCM pipe entry point to the BKAI Rust engine.
https://github.com/bkai-research/bkai-gipformer-rs/tree/$engine
BKAI Vietnamese INT8 weights, based on GipFormer 1.5 by G-Group AI Lab
https://huggingface.co/bkai-foundation-models/bkai-gipformer-rs/tree/$weights
Research and non-commercial use only (CC BY-NC 4.0).
EOF
ort=onnxruntime-osx-arm64-1.28.2
tar xzf "$cache/ort.tgz" -C "$tmp" "$ort/"{lib/libonnxruntime.1.28.2.dylib,LICENSE,ThirdPartyNotices.txt}
codesign --force --sign - "$tmp/$ort/lib/libonnxruntime.1.28.2.dylib"
mv -f "$tmp/$ort/lib/libonnxruntime.1.28.2.dylib" "$dest/libonnxruntime.dylib"
cp "$tmp/$ort/LICENSE" "$dest/ONNXRuntime-LICENSE"
cp "$tmp/$ort/ThirdPartyNotices.txt" "$dest/"
