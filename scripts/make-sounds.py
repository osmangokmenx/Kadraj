#!/usr/bin/env python3
"""Makes the sounds of Kadraj from scratch: scripts/make-sounds.py. Standard library only.

All of them share one voice, a soft wooden tap with a warm tone, so they belong together. Quiet on purpose.
"""
import math, random, struct, wave
from pathlib import Path

RATE = 48_000
OUT = Path(__file__).resolve().parent.parent / "App/Resources/Sounds"
random.seed(7)


def tone(frequency, length, decay, level, glide=0.0, overtones=((1, 1.0), (2.01, 0.22), (3.98, 0.07))):
    samples, phase = [], 0.0
    for index in range(int(length * RATE)):
        time = index / RATE
        phase += 2 * math.pi * (frequency + glide * math.exp(-time * 60)) / RATE
        attack = min(1, time / 0.003)
        samples.append(level * attack * sum(part * math.sin(phase * ratio) * math.exp(-time * decay * (0.6 + 0.4 * ratio)) for ratio, part in overtones))
    return samples


def tap(length, decay, level, smooth):
    """A short breath of filtered noise: the contact of two things."""
    samples, low, high = [], 0.0, 0.0
    for index in range(int(length * RATE)):
        noise = random.uniform(-1, 1)
        low += smooth * (noise - low)
        high += 0.04 * (low - high)
        samples.append(level * (low - high) * min(1, index / 40) * math.exp(-index / RATE * decay))
    return samples


def mix(length, *parts):
    total = [0.0] * int(length * RATE)
    for start, samples in parts:
        offset = int(start * RATE)
        for index, value in enumerate(samples):
            if offset + index < len(total):
                total[offset + index] += value
    fade = int(0.02 * RATE)
    for index in range(fade):
        total[-1 - index] *= index / fade
    return total


def write(name, samples):
    # Rounds the loudest peaks instead of cutting them.
    data = b"".join(struct.pack("<h", int(32767 * math.tanh(value))) for value in samples)
    with wave.open(str(OUT / f"{name}.wav"), "wb") as file:
        file.setnchannels(1)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(data)


OUT.mkdir(parents=True, exist_ok=True)
# The frame locks: two close taps, the second one lands.
write("Capture", mix(0.24, (0, tap(0.05, 95, 0.55, 0.55)), (0, tone(520, 0.09, 55, 0.10, glide=240)), (0.052, tap(0.07, 70, 0.75, 0.38)), (0.052, tone(330, 0.18, 30, 0.20, glide=160))))
# Two rising notes, a fifth apart.
write("Done", mix(0.42, (0, tone(587.33, 0.25, 22, 0.15)), (0.07, tone(880, 0.35, 15, 0.17)), (0, tap(0.03, 140, 0.15, 0.5))))
# The end of a recording: the same two notes, falling and deeper. The beginning stays silent, a microphone would hear it.
write("Stop", mix(0.44, (0, tone(587.33, 0.25, 20, 0.16)), (0.085, tone(392, 0.35, 13, 0.19))))
