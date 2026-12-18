#!/usr/bin/env python3
"""The sound of the Annotate film.

Reads the same timeline as the pictures (story/timeline.js), so each sound sits on its frame.
The six real cues of the app (cues/annotate-*.wav) play where the app plays them. The music
and the other sounds use the voice of those cues: a soft mallet in D major (see CueSynth.swift).

    python3 mix.py timeline.js <folder of the cues> out.wav

No random state: each noise has a fixed seed, so the file is the same on each run.
"""
import json, re, sys, wave
import numpy as np
from scipy.signal import butter, sosfilt, fftconvolve

SR = 48_000
TLPATH, CUEDIR, OUT = sys.argv[1], sys.argv[2], sys.argv[3]
TL = json.loads(re.sub(r"^window\.TL\s*=\s*", "", open(TLPATH).read()).strip().rstrip(";"))
DUR = TL["duration"]
N = int(DUR * SR)
BEAT = 60 / TL["bpm"]
BAR = 4 * BEAT

music = np.zeros((N, 2)); sfx = np.zeros((N, 2)); cue = np.zeros((N, 2)); send = np.zeros((N, 2))


# ---------- Tools ----------
def midi(n): return 440.0 * 2 ** ((n - 69) / 12)
def db(x): return 10 ** (x / 20)
def sos(kind, hz, order=2): return butter(order, hz, kind, fs=SR, output="sos")
def lp(x, hz, order=2): return sosfilt(sos("low", hz, order), x, axis=0)
def hp(x, hz, order=2): return sosfilt(sos("high", hz, order), x, axis=0)
def bp(x, lo, hi, order=2): return sosfilt(sos("band", [lo, hi], order), x, axis=0)
def noise(n, seed): return np.random.default_rng(seed).standard_normal(n)
def tt(sec): return np.arange(int(sec * SR)) / SR
def fade(x, a=0.003, r=0.01):
    x = x.copy(); na, nr = min(len(x), int(a * SR)), min(len(x), int(r * SR))
    if na: x[:na] *= 0.5 - 0.5 * np.cos(np.pi * np.arange(na) / na)
    if nr: x[-nr:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(nr) / nr)
    return x

def add(bus, sig, t, gain=1.0, pan=0.0, rev=0.0):
    """Puts a sound on a bus at the time t. pan: -1 left, 1 right. rev: how much goes to the room."""
    i = int(round(t * SR))
    if i >= N or i + len(sig) <= 0: return
    if sig.ndim == 1:
        a = (pan + 1) * np.pi / 4
        sig = np.stack([sig * np.cos(a) * 1.414, sig * np.sin(a) * 1.414], axis=1)
    if i < 0: sig, i = sig[-i:], 0
    sig = sig[: N - i] * gain
    bus[i:i + len(sig)] += sig
    if rev: send[i:i + len(sig)] += sig * rev

# The mallet of the cues: the same partials, decays and touch as CueSynth.
PARTIALS = [(1, 1.0, 1.0), (2, 0.30, 0.55), (3, 0.11, 0.36), (4, 0.035, 0.24)]
def mallet(hz, decay_ms=90, bright=1.0, touch=1.0, attack_ms=4):
    n = int(SR * min(3.0, decay_ms / 1000 * 7 + 0.05)); t = np.arange(n) / SR
    out = np.zeros(n)
    for k, (ratio, level, dec) in enumerate(PARTIALS):
        if hz * ratio < SR / 2: out += (level * (bright if k else 1)) * np.exp(-t / (decay_ms * dec / 1000)) * np.sin(2 * np.pi * hz * ratio * t)
    if hz * 5.04 < SR / 2: out += 0.09 * touch * np.exp(-t / 0.010) * np.sin(2 * np.pi * hz * 5.04 * t)
    na = int(attack_ms / 1000 * SR); out[:na] *= 0.5 - 0.5 * np.cos(np.pi * np.arange(na) / na)
    return fade(out, 0, 0.03)

def pop(f0=320, f1=900, dur=0.07, body=0.0):
    """A bubble: a sine that rises fast and is gone."""
    t = tt(dur + 0.05); f = f0 * (f1 / f0) ** np.clip(t / dur, 0, 1)
    ph = 2 * np.pi * np.cumsum(f) / SR
    x = np.sin(ph) * np.exp(-t / (dur * 0.45))
    if body: x += body * np.sin(2 * np.pi * f0 * 0.5 * t) * np.exp(-t / 0.03)
    return fade(x, 0.002, 0.02)

def thump(f0=120, f1=48, dur=0.16):
    t = tt(dur + 0.08); f = f1 + (f0 - f1) * np.exp(-t / (dur * 0.25))
    return fade(np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t / (dur * 0.5)), 0.002, 0.03)

def click(seed=1):
    """A mouse button: down, then up."""
    def half(s, g, hz):
        t = tt(0.03); return g * (bp(noise(len(t), s), 1800, 5200) * np.exp(-t / 0.0035) * 0.6 + np.sin(2 * np.pi * hz * t) * np.exp(-t / 0.006) * 0.8)
    x = np.zeros(int(0.12 * SR)); a = half(seed, 1.0, 420); b = half(seed + 1, 0.55, 560)
    x[:len(a)] += a; j = int(0.075 * SR); x[j:j + len(b)] += b[: len(x) - j]
    return x

def key(seed=1, low=190):
    t = tt(0.06)
    return bp(noise(len(t), seed), 1300, 4200) * np.exp(-t / 0.006) * 0.55 + np.sin(2 * np.pi * low * t) * np.exp(-t / 0.014) * 0.9

def sweep(dur, f0, f1, seed, q=1.6, shape=1.0):
    """Air that moves: noise through a filter whose pitch slides. Loud in the middle."""
    n = int(dur * SR); x = noise(n, seed); out = np.zeros(n)
    f = f0 * (f1 / f0) ** (np.arange(n) / n)
    g = 2 * np.sin(np.pi * np.minimum(f, SR / 6.5) / SR); lo = bd = 0.0
    for i in range(n):          # a state variable filter
        lo += g[i] * bd; hi = x[i] - lo - bd / q; bd += g[i] * hi; out[i] = bd
    env = np.sin(np.pi * np.arange(n) / n) ** shape
    return out * env

def scribble(dur, seed):
    """A felt pen on glass: fine noise that follows the speed of the hand."""
    n = int(dur * SR); p = np.arange(n) / n
    speed = np.sin(np.pi * (0.08 + 0.84 * p)) ** 0.8
    wob = 0.7 + 0.3 * lp(noise(n, seed + 5), 28) / 0.05
    x = bp(noise(n, seed), 2200, 7200) * 0.7 + bp(noise(n, seed + 1), 600, 1500) * 0.35
    return fade(x * speed * np.clip(wob, 0.2, 1.6), 0.02, 0.04)

def crunch(seed=3):
    """A bite of an apple: three crisp cracks and the body of the fruit."""
    x = np.zeros(int(0.32 * SR))
    for k, (at, g, lo, hi, dec) in enumerate([(0.0, 1.0, 900, 6500, 0.012), (0.045, 0.7, 1400, 8000, 0.009), (0.09, 0.55, 700, 5000, 0.016), (0.15, 0.3, 1800, 9000, 0.02)]):
        t = tt(0.1); b = bp(noise(len(t), seed + k), lo, hi) * np.exp(-t / dec) * g
        j = int(at * SR); x[j:j + len(b)] += b
    t = tt(0.32); x += 0.9 * np.sin(2 * np.pi * (150 - 60 * t / 0.32) * t) * np.exp(-t / 0.04)
    return x

def tickv(hz, g=1.0): return mallet(hz, 26, 0.6, 0.8) * g

def blip(a=81, b=86):
    """The agent calls a tool: two short notes of the mallet, close together."""
    x = np.zeros(int(0.25 * SR)); n1 = mallet(midi(a), 30, 0.5, 0.5); n2 = mallet(midi(b), 40, 0.5, 0.5)
    x[:len(n1)] += n1[: len(x)] * 0.8; j = int(0.055 * SR); x[j:j + len(n2)] += n2[: len(x) - j]
    return x

def load(name):
    w = wave.open(f"{CUEDIR}/annotate-{name}.wav"); assert w.getframerate() == SR and w.getnchannels() == 2
    return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").reshape(-1, 2) / 32768.0
CUES = {k: load(k) for k in ["start", "stop", "moment", "done", "new-words"]}
def app_cue(name, t, gain=1.0, rev=0.5):
    add(cue, CUES[name], t, gain, rev=rev)


# ---------- Music: D major, 120 beats a minute, one chord a bar ----------
CH = {  # pad notes, arp notes, bass note
    "D":  ([50, 57, 62, 66, 69], [62, 66, 69, 74, 78, 81], 38),
    "Bm": ([47, 54, 59, 62, 66], [59, 62, 66, 71, 74, 78], 35),
    "G":  ([43, 50, 55, 59, 66], [59, 62, 67, 71, 74, 79], 43),
    "A":  ([45, 52, 57, 61, 64], [57, 61, 64, 69, 73, 76], 45),
    "As": ([45, 52, 57, 62, 64], [57, 62, 64, 69, 74, 76], 45),
}
#        chord  pad   bass  kick hat  arp(step, gain)
BARS = [("D",   0.55, 0.0,  0,   0,   None),          # 0  the apple
        ("G",   0.70, 0.0,  0,   0,   None),          # 2  the name
        ("D",   0.80, 1.0,  2,   8,   (8, 0.8)),      # 4  the window, record
        ("Bm",  0.80, 1.0,  2,   8,   (8, 0.8)),      # 6  the menu
        ("G",   0.80, 1.0,  2,   8,   (8, 0.85)),     # 8  the color
        ("A",   0.80, 1.0,  2,   8,   (8, 0.85)),     # 10 clear all
        ("D",   0.85, 0.8,  1,   4,   (4, 0.6)),      # 12 stop, saved
        ("Bm",  0.75, 0.6,  0,   0,   (4, 0.7)),      # 14 the session
        ("G",   0.75, 0.6,  0,   4,   (4, 0.7)),      # 16
        ("As",  0.80, 0.7,  0,   8,   (8, 0.7)),      # 18 the tasks
        ("D",   0.70, 0.8,  0,   4,   (4, 0.5)),      # 20 the agent, the message
        ("Bm",  0.80, 1.0,  2,   8,   (8, 0.8)),      # 22 it reads
        ("G",   0.85, 1.0,  2,   16,  (16, 0.75)),    # 24 it works
        ("As",  0.90, 1.0,  4,   16,  (16, 0.8)),     # 26 it closes each task
        ("D",   1.00, 1.0,  2,   8,   (8, 0.9)),      # 28 all done
        ("G",   0.85, 1.0,  2,   8,   (8, 0.85)),     # 30 merged, installed
        ("A",   0.85, 1.0,  2,   8,   (8, 0.85)),     # 32 the pictures
        ("Bm",  0.85, 1.0,  2,   16,  (8, 0.85)),     # 34
        ("D",   1.00, 0.9,  0,   0,   (4, 0.7)),      # 36 the name
        ("D",   0.80, 0.6,  0,   0,   (2, 0.45)),     # 38
        ("D",   0.55, 0.0,  0,   0,   None)]          # 40 the end
ARP8 = [0, 2, 1, 3, 2, 4, 3, 5]
ARP16 = [0, 1, 2, 3, 1, 2, 3, 4, 2, 3, 4, 5, 3, 4, 5, 4]

def pad_note(n, dur, seed):
    """A warm, slow voice: a few partials, two tunings for the two sides."""
    t = tt(dur); hz = midi(n); out = np.zeros((len(t), 2))
    for side, cents in enumerate((-5, 5)):
        f = hz * 2 ** (cents / 1200)
        for k in range(1, 7):
            if f * k > 2400: break
            out[:, side] += np.sin(2 * np.pi * f * k * t + (seed * k + side) * 1.3) / k ** 1.6
    trem = 1 + 0.06 * np.sin(2 * np.pi * 0.33 * t + seed)
    a, r = int(0.45 * SR), int(0.7 * SR); env = np.ones(len(t))
    env[:a] = 0.5 - 0.5 * np.cos(np.pi * np.arange(a) / a); env[-r:] *= 0.5 + 0.5 * np.cos(np.pi * np.arange(r) / r)
    return out * (env * trem)[:, None]

def kick():
    t = tt(0.22); f = 46 + 70 * np.exp(-t / 0.028)
    return fade(np.sin(2 * np.pi * np.cumsum(f) / SR) * np.exp(-t / 0.085), 0.001, 0.03)
def hat(seed, open_=False):
    t = tt(0.09 if open_ else 0.04)
    return hp(noise(len(t), seed), 7500) * np.exp(-t / (0.03 if open_ else 0.009))

KICK = kick()
for b, (name, pg, bg, kk, hh, arp) in enumerate(BARS):
    t0 = b * BAR; padn, arpn, bassn = CH[name]
    # A bar of the pad overlaps the next one, so that the chords melt.
    for j, n in enumerate(padn):
        add(music, pad_note(n, BAR + 0.75, b * 7 + j), t0 - 0.2, 0.05 * pg * (0.8 if j == 0 else 1), rev=0.12)
    if bg:
        t = tt(BAR * 0.98); hz = midi(bassn)
        bass = (np.sin(2 * np.pi * hz * t) + 0.5 * np.sin(2 * np.pi * 2 * hz * t) + 0.18 * np.sin(2 * np.pi * 3 * hz * t)) * np.exp(-t / 1.4)
        add(music, fade(bass, 0.012, 0.15), t0, 0.12 * bg)
        if kk >= 2:
            t = tt(BEAT * 0.9); b2 = (np.sin(2 * np.pi * hz * t) + 0.5 * np.sin(2 * np.pi * 2 * hz * t)) * np.exp(-t / 0.5)
            add(music, fade(b2, 0.012, 0.1), t0 + 2.5 * BEAT, 0.09 * bg)
    for i in range(kk):
        at = t0 + i * (BAR / kk)
        if 27.7 < at < 28.0: continue
        add(music, KICK, at, 0.24)
    for i in range(hh):
        at = t0 + i * (BAR / hh)
        if b == 6 and at >= 13.0: continue
        if 27.7 < at < 28.0: continue
        acc = 1.0 if i % (hh // 4 or 1) == 0 else 0.55
        add(music, hat(b * 100 + i, open_=(hh >= 8 and i % hh == hh - 2)), at, 0.055 * acc, pan=0.25 if i % 2 else -0.15)
    if arp:
        steps, g = arp; pat = ARP16 if steps == 16 else ARP8 if steps == 8 else [0, 3, 2, 4] if steps == 4 else [3, 5]
        for i in range(steps):
            at = t0 + i * (BAR / steps)
            if b == 6 and at >= 13.0: continue
            if b == 13 and at >= 27.0: continue           # the run of the 17 takes over
            n = arpn[pat[i % len(pat)]] + (12 if b in (12, 13) and i >= steps // 2 else 0)
            acc = 1.0 if i % (steps // 4 or 1) == 0 else 0.7
            add(music, mallet(midi(n), 150 if steps >= 8 else 260, 0.75, 0.6), at, 0.085 * g * acc, pan=(0.45 if i % 2 else -0.45), rev=0.6)

# The run into the window: four notes up.
for i, n in enumerate([69, 71, 74, 78]):
    add(music, mallet(midi(n), 120, 0.9, 0.8), 3.5 + i * 0.125, 0.10 + 0.02 * i, pan=-0.4 + 0.27 * i, rev=0.6)
# Rises before the big moments.
for at, dur, g in [(3.3, 0.7, 0.05), (19.2, 0.8, 0.04), (27.0, 1.0, 0.07), (35.2, 0.8, 0.05)]:
    add(music, sweep(dur, 500, 7000, int(at * 10), q=2.2, shape=2.2), at, g, rev=0.5)
# The last chord: a roll of the mallet, low to high.
for i, n in enumerate([50, 57, 62, 66, 69, 74, 78]):
    add(music, mallet(midi(n), 520, 0.9, 0.7), 36.0 + i * 0.045, 0.11, pan=-0.5 + i / 6, rev=0.9)


# ---------- The sounds of the story ----------
def pan_x(x): return float(np.clip((x - 960) / 960, -1, 1)) * 0.7
I = TL["intro"]
# The apple falls, lands and wobbles.
add(sfx, sweep(0.38, 1800, 300, 11, q=1.2, shape=1.5), I["drop"], 0.10)
add(sfx, thump(150, 55, 0.2), I["land"], 0.22, rev=0.3)
add(sfx, pop(180, 520, 0.09, body=0.5), I["land"], 0.17, rev=0.4)
add(sfx, pop(260, 640, 0.06), I["land"] + 0.19, 0.10)
add(music, mallet(midi(62), 300, 0.8, 0.8), I["land"], 0.16, rev=0.9)
add(music, mallet(midi(69), 300, 0.8, 0.8), I["land"] + 0.5, 0.10, pan=0.3, rev=0.9)
# The cursor comes; the bite.
add(sfx, sweep(0.5, 700, 2600, 12, q=1.5), 0.9, 0.035, pan=0.5)
add(sfx, crunch(), I["bite"], 0.21, pan=-0.15, rev=0.25)
add(music, mallet(midi(66), 260, 0.9, 1), I["bite"], 0.14, pan=-0.2, rev=0.9)
# The name, letter by letter, and the line.
for i in range(8):
    add(sfx, pop(420 + 45 * i, 980 + 90 * i, 0.045), I["word"] + i * 0.04, 0.085, pan=-0.3 + i * 0.085, rev=0.3)
add(music, mallet(midi(74), 320, 1, 1), I["word"], 0.13, rev=0.9)
add(music, mallet(midi(81), 360, 0.9, 0.8), I["tag"], 0.11, pan=0.2, rev=1.0)
add(sfx, sweep(0.35, 900, 3200, 13, q=1.3), I["tag"] - 0.05, 0.03)
# Up into the pill; the window lands.
add(sfx, sweep(0.5, 400, 5200, 14, q=1.8, shape=1.6), I["out"][0], 0.09, rev=0.3)
add(sfx, pop(380, 1100, 0.06), TL["pill"]["in"], 0.20, rev=0.3)
add(sfx, thump(110, 50, 0.22), TL["win"]["in"], 0.30, rev=0.25)
add(sfx, sweep(0.4, 300, 1500, 15, q=1.0), TL["win"]["in"] - 0.05, 0.06)

# Clicks of the mouse.
CLICK_X = {1.5: 826, 5.0: 1056, 6.0: 1360, 8.75: 1200, 10.5: 700, 13.0: 1056, 18.0: 1300, 31.25: 1100, 31.75: 1100}
for i, c in enumerate(TL["clicks"]):
    add(sfx, click(20 + i * 2), c - 0.012, 0.17, pan=pan_x(CLICK_X.get(c, 960)))

# The pen: on, the strokes, off.
PEN_PAN = {"iloop": 0, "loop": 0.25, "arrow": 0.1, "scribble": 0.3, "circle": 0.3, "uline": 0}
for i, (k, (a, b)) in enumerate(TL["strokes"].items()):
    add(sfx, scribble(b - a, 40 + i * 3), a, 0.12 if k != "iloop" else 0.13, pan=PEN_PAN[k], rev=0.12)
    add(sfx, tickv(midi(93), 0.5), b, 0.05, pan=PEN_PAN[k], rev=0.5)
for i, (a, b) in enumerate(TL["pen"]):
    add(sfx, mallet(midi(86), 110, 0.5, 0.4), a, 0.07, rev=0.9)
    add(sfx, mallet(midi(90), 160, 0.5, 0.4), a + 0.06, 0.07, pan=0.2, rev=0.9)
    if i in (1, 2): add(sfx, sweep(0.5, 1500, 6000, 60 + i, q=2.5), a - 0.05, 0.03, rev=0.6)       # the glow at the edge
# Keys.
for k in TL["keys"]["hotkey"]:
    for j in range(3): add(sfx, key(70 + j, 170 + 25 * j), k + 0.04 + j * 0.03, 0.15, pan=-0.08 + 0.08 * j)
for k in TL["keys"]["esc"]: add(sfx, key(75, 150), k + 0.04, 0.15, pan=-0.05)

# Recording: the real cues of the app, where the app plays them.
P = TL["pill"]
app_cue("start", P["recStart"] + 0.02, db(4))
app_cue("stop", P["recStop"] + 0.02, db(4))
add(sfx, pop(300, 760, 0.07), TL["menuBug"][0] + 0.02, 0.16, pan=0.3)
add(sfx, pop(700, 300, 0.06), TL["menuBug"][1], 0.09, pan=0.3)
add(sfx, pop(500, 1200, 0.05), TL["green"] + 0.02, 0.12, pan=0.25)
# Clear all: the ink goes in a puff.
add(sfx, sweep(0.32, 5200, 700, 81, q=1.1, shape=0.6), TL["clear"], 0.11, rev=0.4)
add(sfx, pop(620, 240, 0.09), TL["clear"], 0.10)
# A moment: the real tick, a soft shutter, the picture flies to the pill.
for i, m in enumerate(TL["moments"]):
    app_cue("moment", m, db(9), rev=0.8)
    t = tt(0.07); sh = bp(noise(len(t), 90 + i), 2500, 9000) * np.exp(-t / 0.011)
    add(sfx, sh, m, 0.13, pan=0.2, rev=0.3); add(sfx, sh[::-1].copy() * 0.5, m + 0.06, 0.10, pan=0.2)
    add(sfx, pop(240, 700, 0.08, body=0.4), m, 0.20, pan=0.2, rev=0.3)
    add(sfx, sweep(0.36, 900, 4200, 95 + i, q=1.8), m + 0.24, 0.05, pan=0.1)
    add(sfx, pop(520 + 70 * i, 1300 + 120 * i, 0.05), m + 0.55, 0.16, rev=0.4)
# The camera.
for at, dur, up in [(5.95, 0.7, True), (12.15, 0.65, False), (14.0, 0.6, True), (17.65, 0.55, True), (19.9, 0.7, False), (29.7, 0.7, False), (30.75, 0.45, True), (31.95, 0.5, False)]:
    add(sfx, sweep(dur, 160 if up else 900, 900 if up else 160, int(at * 7), q=0.9), at, 0.22, rev=0.2)
# Banners: the real ones have their cue. Each slides in from the right.
for i, (a, b, *_rest) in enumerate(TL["notifs"]):
    add(sfx, sweep(0.28, 1200, 3600, 100 + i, q=1.5), a - 0.03, 0.05, pan=0.6)
    add(sfx, pop(340, 820, 0.06), a + 0.12, 0.12, pan=0.6, rev=0.3)
    add(sfx, sweep(0.25, 3000, 1000, 105 + i, q=1.5), b - 0.33, 0.025, pan=0.6)
app_cue("new-words", TL["notifs"][2][0] + 0.12, db(5), rev=0.8)

# The session page: markers, the words, the tasks.
S = TL["session"]
for i, m in enumerate(S["markers"]): add(sfx, pop(380 + 90 * i, 900 + 200 * i, 0.05), m, 0.16, pan=-0.3 + 0.2 * i, rev=0.3)
for i, l in enumerate(S["lines"]):
    add(sfx, mallet(midi([66, 69, 74, 78][i]), 140, 0.7, 0.9), l, 0.10, pan=0.35, rev=0.8)
    add(sfx, key(120 + i, 240), l, 0.05, pan=0.35)
add(sfx, sweep(0.3, 800, 2400, 111, q=1.4), S["workTab"] + 0.02, 0.04, pan=0.3)
for i, c in enumerate(S["cards"] + [S["more"]]): add(sfx, pop(260 + 60 * i, 640 + 130 * i, 0.07, body=0.4), c, 0.18, pan=0.3, rev=0.3)

# The agent.
A = TL["agent"]
add(sfx, sweep(0.55, 260, 2200, 120, q=1.2), A["in"][0] - 0.05, 0.09, pan=0.5, rev=0.3)
add(sfx, thump(100, 52, 0.18), A["in"][0] + 0.22, 0.20, pan=0.4)
text_len = 38
for i in range(0, text_len, 2):                                # the person types
    at = A["bubble"][0] + (A["bubble"][1] - A["bubble"][0]) * i / text_len
    add(sfx, key(130 + i, 200 + 18 * (i % 5)), at, 0.075 + 0.02 * (i % 3), pan=0.45 + 0.02 * (i % 4))
add(sfx, sweep(0.22, 900, 4200, 150, q=2), A["send"] - 0.06, 0.07, pan=0.5)
add(sfx, pop(360, 1150, 0.07, body=0.3), A["send"], 0.22, pan=0.5, rev=0.4)
add(music, mallet(midi(78), 200, 0.8, 0.8), A["send"], 0.10, pan=0.4, rev=0.9)
for i, (lt, kind, *rest) in enumerate(A["lines"]):
    if kind == "tool": add(sfx, blip(81, 86) if "update" not in rest[0] else blip(86, 90), lt, 0.13, pan=0.45, rev=0.5)
    elif kind == "result": add(sfx, tickv(midi(86), 1), lt, 0.05, pan=0.45, rev=0.4)
    elif kind == "say":
        for j in range(8): add(sfx, key(170 + j, 260 + 12 * j), lt + j * 0.027, 0.045, pan=0.45)
    elif kind == "edit":
        for j in range(18): add(sfx, tickv(midi([74, 78, 81, 76, 83, 86, 81, 88, 90][j % 9]), 1), lt + 0.6 * (j / 18) ** 0.8, 0.035 + 0.001 * j, pan=0.3 + 0.02 * (j % 8), rev=0.3)
    elif kind == "test":
        for j in range(22): add(sfx, key(200 + j, 300 + 30 * (j % 4)), lt + 0.5 * j / 22, 0.035, pan=0.45)
        add(sfx, mallet(midi(81), 150, 1, 1), lt + 0.5, 0.15, pan=0.45, rev=0.9)
        add(sfx, mallet(midi(83), 170, 1, 1), lt + 0.58, 0.12, pan=0.5, rev=0.9)
for i, tm in enumerate(A["thumbs"]):
    add(sfx, sweep(0.26, 1000, 3800, 160 + i, q=2), tm - 0.3, 0.035, pan=0.1 + 0.15 * i)
    add(sfx, pop(300 + 80 * i, 800 + 170 * i, 0.06, body=0.3), tm, 0.17, pan=0.2 + 0.2 * i, rev=0.3)
add(sfx, pop(300, 600, 0.06), A["progress"], 0.10, pan=-0.2)
# Each task is done: D, F sharp, A. The notes of the "All done" cue, one for each task.
for i, d in enumerate(A["done"]):
    add(sfx, sweep(0.22, 1500, 5000, 170 + i, q=2.2), d - 0.25, 0.04, pan=0.2 - 0.2 * i)
    add(cue, mallet(midi([74, 78, 81][i]), 240, 1, 1), d, 0.30, pan=-0.25, rev=1.0)
    add(cue, mallet(midi([62, 66, 69][i]), 300, 0.8, 0.6), d, 0.12, pan=-0.25, rev=0.8)
    add(sfx, pop(420, 1250, 0.06, body=0.3), d, 0.14, pan=-0.25, rev=0.3)
# The other 17: a run up the scale.
RUN = [74, 76, 78, 79, 81, 83, 85, 86, 88, 90, 91, 93, 95, 97, 98, 100, 102]
for j, n in enumerate(RUN):
    at = A["more"][0] + j * (A["more"][1] - A["more"][0]) / 17
    add(cue, mallet(midi(n), 70, 0.8, 0.9), at, 0.10 + 0.006 * j, pan=-0.45 + 0.03 * j, rev=0.8)
    add(sfx, pop(500 + 40 * j, 1200 + 80 * j, 0.035), at, 0.05, pan=-0.45 + 0.03 * j)
# All done: the real cue of the app, on the first beat of the bar.
app_cue("done", TL["notifs"][3][0], db(6), rev=1.0)
add(sfx, thump(120, 50, 0.25), TL["notifs"][3][0], 0.30, rev=0.3)
for j, n in enumerate([86, 90, 93, 98]): add(music, mallet(midi(n), 420, 0.8, 0.6), TL["notifs"][3][0] + 0.3 + j * 0.07, 0.07, pan=-0.4 + 0.27 * j, rev=1.0)
add(sfx, sweep(0.55, 2200, 300, 180, q=1.2), A["out"][0], 0.07, pan=0.5)

# Merged, installed, the fixed menu.
F = TL["fixed"]
add(sfx, pop(300, 760, 0.07, body=0.4), F["merged"], 0.20, rev=0.3)
add(sfx, mallet(midi(79), 180, 0.9, 0.9), F["merged"] + 0.02, 0.11, rev=0.9)
add(sfx, pop(420, 1100, 0.06), F["build"], 0.18, rev=0.3)
add(sfx, mallet(midi(83), 160, 0.9, 0.9), F["build"], 0.12, rev=0.9); add(sfx, mallet(midi(86), 220, 0.9, 0.9), F["build"] + 0.09, 0.13, rev=0.9)
add(sfx, pop(300, 760, 0.07), F["menu"][0] + 0.02, 0.16, pan=0.2)
add(sfx, mallet(midi(88), 150, 0.9, 1), F["check"] + 0.02, 0.13, pan=0.2, rev=0.9)
add(sfx, pop(700, 300, 0.06), F["menu"][1] + 0.08, 0.08, pan=0.2)
# The pictures of the proof, and their checks.
C = TL["cards"]
for i, c in enumerate(C["in"]):
    add(sfx, sweep(0.34, 300, 1800, 190 + i, q=1.2), c - 0.06, 0.08, pan=-0.6 + 0.6 * i)
    add(sfx, thump(130 + 10 * i, 60, 0.14), c + 0.16, 0.20, pan=-0.6 + 0.6 * i, rev=0.2)
add(sfx, sweep(C["wipe"][1] - C["wipe"][0], 700, 5200, 199, q=2.4, shape=0.8), C["wipe"][0], 0.05, pan=0.6, rev=0.3)
for i, c in enumerate(C["checks"]):
    add(cue, mallet(midi([78, 81, 86][i]), 260, 1, 1), c, 0.26, pan=-0.6 + 0.6 * i, rev=1.0)
    add(sfx, pop(440, 1300, 0.06, body=0.3), c, 0.13, pan=-0.6 + 0.6 * i, rev=0.3)
add(sfx, sweep(0.5, 1800, 260, 203, q=1.2), C["out"][0], 0.08)

# The end: the icon lands, the name, the line. The real "All done" cue signs it.
O = TL["outro"]
add(sfx, thump(140, 48, 0.3), O["icon"], 0.26, rev=0.4)
add(sfx, pop(200, 620, 0.1, body=0.5), O["icon"], 0.16, rev=0.5)
for i in range(8):
    add(sfx, pop(420 + 45 * i, 980 + 90 * i, 0.045), O["word"] + i * 0.04, 0.08, pan=-0.3 + i * 0.085, rev=0.3)
add(music, mallet(midi(74), 380, 1, 1), O["word"], 0.13, rev=1.0)
app_cue("done", O["tag"], db(5), rev=1.2)
app_cue("moment", TL["strokes"]["uline"][1] + 0.02, db(8), rev=1.0)
add(music, mallet(midi(86), 500, 0.8, 0.6), O["sub"], 0.09, pan=0.2, rev=1.2)
add(music, mallet(midi(90), 600, 0.7, 0.5), O["sub"] + 1.75, 0.06, pan=-0.3, rev=1.2)
add(music, mallet(midi(93), 700, 0.7, 0.5), O["sub"] + 2.75, 0.045, pan=0.3, rev=1.2)


# ---------- The room, the mix, the level ----------
def room():
    """A soft small hall: noise that dies in a second and a half, darker at the end."""
    n = int(1.9 * SR); t = np.arange(n) / SR; ir = np.zeros((n, 2))
    for side in (0, 1):
        x = noise(n, 900 + side) * np.exp(-t / 0.33)
        x = lp(x, 5200) * 0.6 + lp(x, 1400) * np.exp(-t / 0.5) * 0.6
        pre = int(0.014 * SR); ir[pre:, side] = x[: n - pre]
    return ir / np.sqrt((ir ** 2).sum(axis=0)).max()
IR = room()
wet = np.stack([fftconvolve(send[:, c], IR[:, c])[:N] for c in (0, 1)], axis=1)
wet = hp(wet, 180)

# The music makes room for the cues and for the loud sounds.
key_sig = np.abs(cue).max(axis=1) * 3.2 + np.abs(sfx).max(axis=1) * 1.2
win = int(0.012 * SR); env = np.convolve(key_sig, np.ones(win) / win, mode="same")
rel = np.exp(-1 / (0.28 * SR)); e = 0.0; duck = np.empty(N)
for i in range(N):
    e = env[i] if env[i] > e else e * rel
    duck[i] = e
duck = 1 - 0.42 * np.clip(duck / 0.22, 0, 1)
music *= lp(duck, 30)[:, None]

mix = hp(music, 32) * 1.0 + sfx * 1.0 + cue * 1.0 + wet * 0.3
# In and out.
fi = int(0.05 * SR); mix[:fi] *= np.linspace(0, 1, fi)[:, None]
f0, f1 = int(TL["outro"]["fade"][0] * SR - 0.6 * SR), N
mix[f0:f1] *= (0.5 + 0.5 * np.cos(np.pi * np.arange(f1 - f0) / (f1 - f0)))[:, None]
# A soft ceiling, then the level: the peak at -1.5 dBFS. The loudness is set by ffmpeg afterwards.
mix = np.tanh(mix * 1.6) / 1.6
mix *= db(-1.5) / np.abs(mix).max()
pcm = (np.clip(mix, -1, 1) * 32767).round().astype("<i2")
w = wave.open(OUT, "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes()); w.close()
for name, bus in [("sfx", sfx), ("cue", cue)]:
    m = np.abs(bus).max(axis=1); top = []
    for _ in range(5):
        i = int(m.argmax()); top.append(f"{i / SR:.2f}s {20 * np.log10(m[i] + 1e-9):.1f}"); m[max(0, i - SR // 4): i + SR // 4] = 0
    print(name, "peaks:", ", ".join(top))
for name, bus in [("music", music), ("sfx", sfx), ("cue", cue), ("room", wet * 0.3)]:
    print(f"{name:6s} rms {20 * np.log10(np.sqrt((bus ** 2).mean()) + 1e-9):6.1f} dB  peak {20 * np.log10(np.abs(bus).max() + 1e-9):6.1f} dB")
