#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/tones
say -v Samantha -r 155 -o build/tones/en.aiff 'This is a local test. Alex will bring three reports on Tuesday.'
say -v Kyoko -r 155 -o build/tones/ja.aiff '会議の音声を確認しています。田中さんは火曜日に三つの資料を持ってきます。'
voice_vi="$(say -v '?' | awk '/vi_VN/ && !found++ {print $1}')"
[[ -n "$voice_vi" ]] || { echo "Cài giọng tiếng Việt (Linh) trong Trợ năng của macOS rồi chạy lại." >&2; exit 1; }
say -v "$voice_vi" -r 155 -o build/tones/vi.aiff 'Tôi sẽ gửi báo cáo vào sáng thứ sáu.'
say -v Tingting -r 155 -o build/tones/zh.aiff '今天的会议开始了。我们明天上午一起讨论新的工作计划。'
say -v Yuna -r 155 -o build/tones/ko.aiff '오늘 회의를 시작하겠습니다. 내일 아침에 새로운 계획을 함께 이야기하겠습니다.'
for lang in en ja vi zh ko; do
    afconvert -f WAVE -d LEI16@48000 "build/tones/$lang.aiff" "build/tones/$lang.wav"
    printf '%s\n' "<!doctype html><html><meta charset='utf-8'><title>Meeting Trans · $lang</title><audio controls src='$lang.wav'></audio></html>" > "build/tones/$lang.html"
done
