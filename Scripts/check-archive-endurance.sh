#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tiny="$PWD/build/tinyasr"
checks="$(mktemp -d "$PWD/build/archive-endurance.XXXXXX")"
inputs=()
for source in Sources/*.swift; do
    if [[ "$source" != "Sources/MeetingTrans.swift" ]]; then inputs+=("$source"); fi
done
trap 'rm -rf "$checks"' EXIT
xcrun swiftc -j 4 -O -I Sources/CWebTranslation -target "$(uname -m)-apple-macosx15.0" -I "$tiny/module" "${inputs[@]}" \
    Scripts/ArchiveEndurance.swift "$tiny/upstream/target/release/libtinyasr.a" -lsqlite3 -o "$checks/check"
mkdir "$checks/store"
/usr/bin/time -l "$checks/check" "$checks/store"
du -sh "$checks/store"
