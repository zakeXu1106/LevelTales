"""Render a seamless, mono night breeze without sampled audio."""
from pathlib import Path
import math
import random
import struct
import wave

rng = random.Random(83)
rate = 16000
length = rate * 8
low = high = 0.0
samples = bytearray()
for i in range(length):
    low += 0.12 * (rng.uniform(-1, 1) - low)
    high += 0.04 * (low - high)
    phase = math.pi * i / length
    envelope = math.sin(phase) ** 0.4 * (0.75 + 0.25 * math.cos(phase * 4))
    samples += struct.pack("<h", round(12000 * (low - high) * envelope))
with wave.open(str(Path(__file__).resolve().parents[1] / "LevelTales/ReadAlongMedia/Cottage/breeze.wav"), "wb") as out:
    out.setparams((1, 2, rate, 0, "NONE", ""))
    out.writeframes(samples)
