#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

usage() {
    printf 'Usage: %s [--self-test | new-evidence-directory]\n' "$0" >&2
    exit 1
}

[[ $# -le 1 ]] || usage
mode="${1:-}"
if [[ "$mode" == --* && "$mode" != --self-test ]]; then usage; fi

tiny="$PWD/build/tinyasr"
library="$tiny/upstream/target/release/libtinyasr.a"
resources="$PWD/build/Meeting Trans.app/Contents/Resources/TinyASR"
for required in "$tiny/module/module.modulemap" "$tiny/module/tinyasr.h" "$tiny/module/tinylid.h" \
    "$library" "$resources/"{ja.tzf,en-es-it-pt.tzf,vi.tzf,zh.tzf,ko.tzf,silero_vad.onnx,tinylid.bin}; do
    if [[ ! -s "$required" ]]; then
        printf 'Missing local build artifact: %s\nRun Scripts/build.sh with local TinyASR artifacts first.\n' "$required" >&2
        exit 1
    fi
done

if [[ -z "$mode" || "$mode" == --self-test ]]; then
    output="$(mktemp -d "$PWD/build/r1-speech.XXXXXX")"
else
    mkdir -- "$mode"
    output="$(cd "$mode" && pwd)"
fi
printf 'R1 evidence directory: %s\n' "$output"

sources=()
for source in Sources/*.swift; do
    if [[ "$source" != "Sources/MeetingTrans.swift" ]]; then sources+=("$source"); fi
done
xcrun swiftc -j 4 -O -I Sources/CWebTranslation -target "$(uname -m)-apple-macosx15.0" -I "$tiny/module" \
    "${sources[@]}" Scripts/R1SpeechAcceptance.swift "$library" -lsqlite3 -o "$output/r1-speech"
"$output/r1-speech" --self-test
if [[ "$mode" == --self-test ]]; then exit 0; fi

voices="$(say -v '?')"
for voice in Kyoko Samantha Linh; do
    if ! awk -v voice="$voice" '$1 == voice { found = 1 } END { exit !found }' < <(printf '%s\n' "$voices"); then
        printf 'Missing macOS say voice: %s\n' "$voice" >&2
        exit 1
    fi
done

mkdir "$output/fixtures"
cp Scripts/r1-speech-phrases.tsv "$output/phrases.tsv"
{
    sw_vers
    uname -m
    sysctl -n machdep.cpu.brand_string hw.model hw.memsize
    xcrun swiftc --version
    printf 'Japanese: Kyoko\nEnglish: Samantha\nVietnamese: Linh\nsay rate: 155\n'
    shasum -a 256 "build/Meeting Trans.app/Contents/MacOS/MeetingTrans" \
        Sources/*.swift Scripts/check-r1-speech.sh Scripts/R1SpeechAcceptance.swift Scripts/r1-speech-phrases.tsv
    (cd "$resources" && shasum -a 256 ja.tzf en-es-it-pt.tzf vi.tzf silero_vad.onnx tinylid.bin)
} > "$output/environment.txt"

while IFS=$'\t' read -r id language phrase; do
    case "$language" in
        ja) voice=Kyoko ;;
        en) voice=Samantha ;;
        vi) voice=Linh ;;
        *) printf 'Unknown corpus language: %s\n' "$language" >&2; exit 1 ;;
    esac
    [[ "$id" =~ ^(ja|en|vi)[0-9][0-9]$ && -n "$phrase" ]] || exit 1
    aiff="$output/fixtures/$id.aiff"
    say -v "$voice" -r 155 -o "$aiff" "$phrase"
    afconvert -f WAVE -d LEI16@48000 -c 1 "$aiff" "$output/fixtures/$id.wav"
    rm "$aiff"
done < "$output/phrases.tsv"

# The Swift binary returns 2 after saving evidence if the clean R1 gate misses.
"$output/r1-speech" "$resources" "$output" | tee "$output/summary.tsv"
