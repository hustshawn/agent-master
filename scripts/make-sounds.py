"""Synthesizes the app's alert sounds and writes Assets/Sounds/*.wav.

Usage: python3 scripts/make-sounds.py   (standard library only)
"""
import math, random, struct, wave
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent / "Assets" / "Sounds"
SR = 48000
random.seed(7)
F = lambda m: 440 * 2 ** ((m - 69) / 12)   # MIDI note -> Hz

def note(buf, at, midi, partials, gain=1.0, attack=.003):
    """partials: (frequency ratio, level, decay seconds)"""
    s = int(at * SR)
    for r, lv, d in partials:
        w = 2 * math.pi * F(midi) * r / SR
        for i in range(min(len(buf) - s, int(d * 7 * SR))):
            t = i / SR
            buf[s + i] += gain * lv * min(1, t / attack) * math.exp(-t / d) * math.sin(w * i)

def reverb(x, wet):
    out = [0.0] * len(x)
    for ms, g in ((29.7, .72), (37.1, .70), (41.1, .68), (43.7, .66)):
        n = int(ms * SR / 1000); y = x[:]; lp = 0.0
        for i in range(n, len(y)):
            lp = .6 * y[i - n] + .4 * lp
            y[i] += g * lp
        for i in range(len(y)): out[i] += (y[i] - x[i]) / 4
    return [a + wet * b for a, b in zip(x, out)]

def save(name, buf, wet, peak=.5):
    buf = reverb(buf, wet)
    n = len(buf); fade = int(.15 * SR)
    for i in range(fade): buf[n - 1 - i] *= i / fade
    k = peak / max(map(abs, buf))
    with wave.open(str(OUT / f"{name}.wav"), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR)
        w.writeframes(b"".join(struct.pack("<h", int(v * k * 32767)) for v in buf))

new = lambda sec: [0.0] * int(sec * SR)
MARIMBA = [(1, 1, .16), (3.93, .25, .045), (9.2, .08, .015)]
BELL = [(1, 1, .5), (2.0, .35, .3), (2.76, .22, .18), (5.4, .1, .07)]
EPIANO = [(1, 1, .4), (2, .3, .22), (3, .08, .12), (14, .05, .02)]
KALIMBA = [(1, 1, .28), (2, .12, .15), (5.9, .18, .03)]
SOFT = [(1, 1, .3), (2, .12, .2), (3, .04, .1)]

b = new(1.1); note(b, 0, 72, MARIMBA); note(b, .11, 79, MARIMBA); save("marimba", b, .25)
b = new(1.9); note(b, 0, 84, BELL, .8); note(b, .14, 88, BELL, .7); save("glass-bell", b, .4)
b = new(1.8)
for i, m in enumerate((65, 69, 72, 76)): note(b, i * .045, m, EPIANO, .7)
save("electric-piano", b, .3)
b = new(1.4)
for i, m in enumerate((76, 79, 84)): note(b, i * .085, m, KALIMBA, .8)
save("kalimba", b, .3)
b = new(.8)                                 # water drop: pitch sweeps up
for at, f0, g in ((0, 520, 1), (.12, 760, .7)):
    s = int(at * SR); ph = 0
    for i in range(int(.16 * SR)):
        t = i / SR; ph += 2 * math.pi * f0 * (1 + 5 * t) / SR
        b[s + i] += g * min(1, t / .002) * math.exp(-t / .032) * math.sin(ph)
save("water-drop", b, .35)
b = new(1.7); note(b, 0, 67, SOFT, 1, .03); note(b, .16, 74, SOFT, .8, .03); save("soft-pad", b, .45)
b = new(.45)                                # wood tap
for at, m, g in ((0, 79, .8), (.09, 84, 1)):
    note(b, at, m, [(1, 1, .025), (2.6, .4, .01)], g, .0008)
    s = int(at * SR)
    for i in range(240): b[s + i] += g * .25 * random.uniform(-1, 1) * math.exp(-i / 50)
save("wood-tap", b, .12)
