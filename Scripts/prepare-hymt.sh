#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$1"
cache="$PWD/build/hymt"
mkdir -p "$cache" "$dest/runtime"
source_url="https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/resolve/265b2e615a7dc9b06c435dc878829ad99a512ba2"
model=HY-MT1.5-1.8B-Q4_K_M.gguf
fetch_verified() {
    local name="$1" url="$2" digest="$3"
    if [[ ! -s "$cache/$name" ]]; then
        curl -fLsS --retry 3 --proto '=https' --proto-redir '=https' "$url" -o "$cache/$name.part"
        printf '%s  %s\n' "$digest" "$cache/$name.part" | shasum -a 256 -c -
        mv "$cache/$name.part" "$cache/$name"
    else
        printf '%s  %s\n' "$digest" "$cache/$name" | shasum -a 256 -c -
    fi
}
if [[ "${MEETING_EXTERNAL_HYMT:-0}" != 1 ]]; then
    fetch_verified "$model" "$source_url/$model?download=true" 4383ac0c3c8e476de98ff979c2a3f069f8c4fb385e7860cf2d28da896cc477c7
fi
fetch_verified License.txt "$source_url/License.txt" d7d9db858500ac9073f4b5decef8e208454357226f535f65079ce4376047569f
fetch_verified llama.tar.gz https://github.com/ggml-org/llama.cpp/releases/download/b13844/llama-b13844-bin-macos-arm64.tar.gz 5e0b0e6a28b22e19a813bb3a9ecc808d02f932882c24909fb0f665f89da9f3af
tmp=$(mktemp -d "$cache/runtime.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
tar xzf "$cache/llama.tar.gz" -C "$tmp" --strip-components=1
cp -L "$tmp"/{llama-server,LICENSE,libllama-server-impl.dylib,*.1.dylib} "$dest/runtime/"
cp "$cache/License.txt" "$dest/"
if [[ "${MEETING_EXTERNAL_HYMT:-0}" != 1 ]]; then
    cp -c "$cache/$model" "$dest/$model" 2>/dev/null || cp "$cache/$model" "$dest/$model"
elif [[ -e "$dest/$model" ]]; then
    echo "Use a new bundle directory for an external model build." >&2
    exit 1
fi
printf '%s\n' 'Tencent HY is licensed under the Tencent HY Community License Agreement, Copyright © 2025 Tencent. All Rights Reserved. The trademark rights of “Tencent HY” are owned by Tencent or its affiliate.' > "$dest/Notice.txt"
