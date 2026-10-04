#!/usr/bin/env python3
"""Renders Matter's "recording saved" chime: two soft bell notes rising a
fifth (A5 -> E6), so finishing a recording sounds distinct from the
screenshot shutter. Output: Matter/Resources/Sounds/RecordingSaved.wav"""
import math, struct, sys, wave

RATE = 44100
NOTES = [(0.00, 880.00), (0.11, 1318.51)]  # (start seconds, frequency)
LENGTH = 0.75
GAIN = 0.32

def bell(t, freq):
    if t < 0:
        return 0.0
    attack = min(1.0, t / 0.006)
    decay = math.exp(-t * 7.5)
    tone = math.sin(2 * math.pi * freq * t) + 0.28 * math.sin(2 * math.pi * freq * 2.01 * t) * math.exp(-t * 14)
    return attack * decay * tone

frames = bytearray()
for i in range(int(RATE * LENGTH)):
    t = i / RATE
    sample = sum(bell(t - start, freq) for start, freq in NOTES) * GAIN
    fade = min(1.0, (LENGTH - t) / 0.05)
    frames += struct.pack("<h", int(max(-1, min(1, sample * fade)) * 32767))

out = sys.argv[1] if len(sys.argv) > 1 else "Matter/Resources/Sounds/RecordingSaved.wav"
with wave.open(out, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(bytes(frames))
print(out)
