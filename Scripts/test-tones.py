#!/usr/bin/env python3
"""Generate two local, finite, non-musical fixtures. Nothing is captured."""
from array import array
from math import sin, tau
from pathlib import Path
import wave

output = Path(__file__).resolve().parents[1] / "build" / "tones"
output.mkdir(parents=True, exist_ok=True)
rate = 48000
for frequency, gain in [(997, 0.12), (431, 0.24)]:
    frames = array("h", (round(32767 * gain * sin(tau * frequency * n / rate))
                         for n in range(rate * 12)))
    with wave.open(str(output / f"{frequency}.wav"), "wb") as track:
        track.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        track.writeframes(frames.tobytes())
    (output / f"{frequency}.html").write_text(
        f"<!doctype html><html lang='en'><meta charset='utf-8'>"
        f"<title>Meeting Trans · {frequency} Hz</title><h1>{frequency} Hz test tone</h1>"
        f"<audio controls src='{frequency}.wav'></audio></html>", encoding="utf-8")
print(output)
