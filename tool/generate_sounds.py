#!/usr/bin/env python3
"""Generate original FAIRY TAIL UI and call tones for Android/Flutter."""
import math, os, wave, struct
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "assets" / "sounds"
RAW = ROOT / "android" / "app" / "src" / "main" / "res" / "raw"
ASSETS.mkdir(parents=True, exist_ok=True)
RAW.mkdir(parents=True, exist_ok=True)
RATE = 22050

def write_tone(name, notes, gap=0.04, volume=0.24):
    samples = []
    for freq, duration in notes:
        count = int(RATE * duration)
        for i in range(count):
            t = i / RATE
            attack = min(1.0, i / max(1, int(RATE * 0.012)))
            release = min(1.0, (count - i) / max(1, int(RATE * 0.035)))
            env = min(attack, release)
            wavev = math.sin(2 * math.pi * freq * t) + 0.22 * math.sin(2 * math.pi * freq * 2 * t)
            samples.append(int(max(-1, min(1, wavev * volume * env)) * 32767))
        samples.extend([0] * int(RATE * gap))
    path = ASSETS / (name + ".wav")
    with wave.open(str(path), "wb") as out:
        out.setnchannels(1); out.setsampwidth(2); out.setframerate(RATE)
        out.writeframes(b"".join(struct.pack("<h", x) for x in samples))
    return path

notification = write_tone("fairy_notification", [(880, .12), (1174, .16), (1568, .22)], .025, .20)
ring = write_tone("fairy_ring", [(660, .28), (880, .32), (990, .28), (880, .32)], .08, .22)
calling = write_tone("fairy_calling", [(520, .24), (660, .24)], .10, .17)
click = write_tone("fairy_click", [(1320, .055)], 0, .13)
for source in (notification, ring):
    (RAW / source.name).write_bytes(source.read_bytes())
print("Generated:", ", ".join(p.name for p in (notification, ring, calling, click)))
