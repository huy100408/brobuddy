#!/usr/bin/env python3
"""Synthesize BroBuddy's original startup chime (MIT, same as the repo).

Run: python3 tools/make_startup_chime.py  (needs numpy and ffmpeg with libmp3lame)
Writes brobuddy-server/src/brobuddy_server/static/hud/startup.mp3 (~1.2 s, soft, rising major third).
"""
import subprocess, sys, tempfile, wave
from pathlib import Path
import numpy as np

SR = 44100
OUT = Path(__file__).resolve().parents[1] / "brobuddy-server/src/brobuddy_server/static/hud/startup.mp3"


def bell(freq, start, dur, amp):
    t = np.arange(int(SR * dur)) / SR
    env = (1 - np.exp(-t / 0.012)) * np.exp(-t / (dur / 4.5))  # soft attack, gentle decay
    tone = np.sin(2 * np.pi * freq * t) + 0.25 * np.sin(2 * np.pi * 2 * freq * t) * np.exp(-t / 0.15) \
        + 0.08 * np.sin(2 * np.pi * 3.01 * freq * t) * np.exp(-t / 0.08)
    out = np.zeros(int(SR * 1.2))
    i = int(SR * start)
    n = min(len(tone), len(out) - i)
    out[i:i + n] = amp * env[:n] * tone[:n]
    return out


# E5 -> G5 -> C6: friendly rising arpeggio.
sig = bell(659.25, 0.00, 0.9, 0.8) + bell(783.99, 0.14, 0.9, 0.8) + bell(1046.5, 0.30, 0.9, 1.0)
fade = int(SR * 0.08)
sig[-fade:] *= np.linspace(1, 0, fade)
sig *= 0.5 / np.abs(sig).max()
with tempfile.TemporaryDirectory() as d:
    wav = Path(d) / "c.wav"
    with wave.open(str(wav), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes((sig * 32767).astype("<i2").tobytes())
    # loudnorm single pass toward -16 LUFS with a -2 dBTP ceiling to avoid clipping.
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav), "-af", "loudnorm=I=-16:TP=-2:LRA=7",
                    "-ar", "44100", "-ac", "1", "-codec:a", "libmp3lame", "-b:a", "96k", str(OUT)], check=True)
print(OUT, OUT.stat().st_size, "bytes")
