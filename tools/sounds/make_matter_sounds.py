#!/usr/bin/env python3
"""Renders Matter's sound set: dry, short and precise, like the mark's hard
edges. Every sound is under a quarter of a second except the recording
pair, and none uses a bell or a reverb tail.

    capture          a shutter: noise snap, a 4 kHz click, a short low body
    record-start     a hard clack, then a low square tone that rises: armed
    record-stop      the same clack, then two falling tones: done and saved
    copy             a 2.4 kHz tick
    dictation-start  a short blip up
    dictation-done   a short blip down, slightly softer
    error            two low buzzes

Output: Matter/Resources/Sounds/Matter-<name>.wav (44.1 kHz, 16-bit mono).
Each one can be replaced by the user's own recording (Sound Studio)."""
import math, random, struct, sys, wave, os

RATE = 44100
random.seed(7)


def env(t, attack, decay):
    """Instant-ish attack, exponential decay."""
    if t < 0:
        return 0.0
    return min(1.0, t / attack) * math.exp(-t / decay)


def tone(t, freq, shape="sine"):
    phase = 2 * math.pi * freq * t
    if shape == "square":
        # Band-limited-ish square: odd harmonics up to the 9th.
        return sum(math.sin(phase * k) / k for k in (1, 3, 5, 7, 9)) * 0.8
    return math.sin(phase)


def noise():
    return random.uniform(-1, 1)


def glide(t, f0, f1, length):
    """Phase of a tone gliding from f0 to f1 over `length` seconds."""
    x = min(t, length)
    k = (f1 - f0) / length
    return f0 * x + 0.5 * k * x * x + (t - x) * f1


SOUNDS = {
    "capture": (0.16, lambda t:
        0.55 * noise() * env(t, 0.0005, 0.006)
        + 0.35 * tone(t, 4000) * env(t, 0.0005, 0.010)
        + 0.70 * tone(t, 170) * env(t - 0.004, 0.002, 0.035)),
    "record-start": (0.28, lambda t:
        0.45 * noise() * env(t, 0.0004, 0.005)
        + 0.30 * tone(t, 2600) * env(t, 0.0004, 0.008)
        + 0.32 * math.sin(2 * math.pi * glide(t - 0.03, 220, 330, 0.12) * 1) * env(t - 0.03, 0.004, 0.09)
        + 0.12 * tone(max(0, t - 0.03), 330, "square") * env(t - 0.03, 0.004, 0.05)),
    "record-stop": (0.34, lambda t:
        0.45 * noise() * env(t, 0.0004, 0.005)
        + 0.30 * tone(t, 2600) * env(t, 0.0004, 0.008)
        + 0.32 * tone(t - 0.04, 392) * env(t - 0.04, 0.003, 0.05)
        + 0.32 * tone(t - 0.12, 262) * env(t - 0.12, 0.003, 0.08)),
    "copy": (0.06, lambda t:
        0.45 * tone(t, 2400) * env(t, 0.0005, 0.008)
        + 0.15 * noise() * env(t, 0.0003, 0.002)),
    "dictation-start": (0.10, lambda t:
        0.40 * math.sin(2 * math.pi * glide(t, 620, 930, 0.05)) * env(t, 0.003, 0.03)),
    "dictation-done": (0.10, lambda t:
        0.32 * math.sin(2 * math.pi * glide(t, 930, 620, 0.05)) * env(t, 0.003, 0.03)),
    "error": (0.26, lambda t:
        0.55 * tone(t, 140, "square") * env(t, 0.002, 0.04)
        + 0.55 * tone(t - 0.11, 120, "square") * env(t - 0.11, 0.002, 0.05)),
}


def render(name, length, fn, folder):
    frames = bytearray()
    total = int(RATE * length)
    peak = 0.0
    samples = []
    for i in range(total):
        t = i / RATE
        fade = min(1.0, (length - t) / 0.01)
        s = fn(t) * fade
        samples.append(s)
        peak = max(peak, abs(s))
    gain = 0.89 / peak if peak > 0.89 else 1.0  # keep 1 dB of headroom
    for s in samples:
        frames += struct.pack("<h", int(max(-1, min(1, s * gain)) * 32767))
    path = os.path.join(folder, f"Matter-{name}.wav")
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(bytes(frames))
    return path


folder = sys.argv[1] if len(sys.argv) > 1 else "Matter/Resources/Sounds"
for name, (length, fn) in SOUNDS.items():
    print(render(name, length, fn, folder))
