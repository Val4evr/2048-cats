#!/usr/bin/env python3
"""
2048 Cats! — audio asset generator.

Synthesises every sound the app ships with, using the Python 3 standard library
only (wave / math / struct / array / random).  Nothing here needs numpy.

Design bar: storybook-gentle.  Everything is quiet (peaks around -12 dBFS or
lower), every one-shot has a cosine attack and a cosine release so it can never
click, and the music bed is a 24 s pad that loops perfectly.

Outputs (44.1 kHz, 16-bit):
    Resources/Audio/music_loop.wav   ~24 s seamless ambient pad (stereo)
    Resources/Audio/sfx_swipe.wav    soft cloth whoosh
    Resources/Audio/sfx_merge.wav    warm marimba blip
    Resources/Audio/sfx_spawn.wav    tiny pluck
    Resources/Audio/sfx_charge.wav   soft chime sparkle
    Resources/Audio/sfx_powerup.wav  rising shimmer
    Resources/Audio/sfx_thud.wav     soft low thud
    Resources/Audio/sfx_kill.wav     dusty pop
    Resources/Audio/sfx_nuke.wav     soft boom + shimmer
    Resources/Audio/sfx_win.wav      little arpeggio
    Resources/Audio/sfx_gameover.wav gentle descending phrase
    Resources/Audio/sfx_button.wav   tick

Usage:  python3 Scripts/generate_audio.py [--out DIR]

## Why the music loop is seamless

Every oscillator, tremolo and cross-fade envelope in `make_music()` is an exact
periodic function of the loop length L = 24 s: partial frequencies are snapped
to integer multiples of 1/L (`qf()`), and the chord cross-fades are raised
cosines of the *circular* distance to their centre (`bump()`).  The signal at
t = L is therefore bit-for-bit the signal at t = 0 in both amplitude *and*
phase, so the wrap-around introduces no discontinuity at all.  The generator
renders one extra sample and asserts that identity before trimming it
(`verify_loop()`), so a regression would fail the build rather than ship a
click.
"""

from __future__ import annotations

import argparse
import math
import os
import random
import sys
import wave
import zlib
from array import array

SR = 44100
LOOP_SECONDS = 24.0

TWO_PI = 2.0 * math.pi


# --------------------------------------------------------------------------
# small helpers
# --------------------------------------------------------------------------

def db(amount_db: float) -> float:
    """dBFS -> linear amplitude."""
    return 10.0 ** (amount_db / 20.0)


def nsamp(seconds: float) -> int:
    return int(round(seconds * SR))


def new_buf(seconds: float) -> list:
    return [0.0] * nsamp(seconds)


def clamp(x: float, lo: float, hi: float) -> float:
    return lo if x < lo else (hi if x > hi else x)


def qf(freq: float, loop: float = LOOP_SECONDS) -> float:
    """Snap a frequency to the nearest exact multiple of 1/loop.

    A frequency that completes a whole number of cycles inside the loop is
    phase-continuous across the loop point, which is what makes the pad
    seamless.  The worst-case detune is 1/(2*loop) = ~0.021 Hz — inaudible.
    """
    return max(1.0, round(freq * loop)) / loop


# --------------------------------------------------------------------------
# envelopes
# --------------------------------------------------------------------------

def cosine_rise(x: float) -> float:
    """Smooth 0 -> 1 for x in 0...1 (zero slope at both ends)."""
    if x <= 0.0:
        return 0.0
    if x >= 1.0:
        return 1.0
    return 0.5 - 0.5 * math.cos(math.pi * x)


def ar_env(t: float, dur: float, attack: float, tau: float, hold: float = 0.0) -> float:
    """Cosine attack, optional hold, then exponential decay.

    The tail is faded to zero over the last 15 ms of `dur` so the note can
    never end on a step.
    """
    if t < 0.0 or t > dur:
        return 0.0
    if t < attack:
        g = cosine_rise(t / attack) if attack > 0 else 1.0
    else:
        d = t - attack - hold
        g = 1.0 if d <= 0.0 else math.exp(-d / tau)
    tail = 0.015
    if t > dur - tail:
        g *= cosine_rise(max(0.0, (dur - t)) / tail)
    return g


def swell_env(t: float, dur: float, attack: float, release: float) -> float:
    """Slow cosine swell up then cosine down — for whooshes and pads."""
    if t < 0.0 or t > dur:
        return 0.0
    if t < attack:
        return cosine_rise(t / attack) if attack > 0 else 1.0
    d = dur - attack
    if d <= 0.0:
        return 0.0
    x = (t - attack) / d
    # cosine fall with a gentle exponential bias so it feels natural
    return cosine_rise(1.0 - x) * math.exp(-x * (dur / max(release, 1e-4)) * 0.25)


def declick(buf: list, fade_in: float = 0.004, fade_out: float = 0.020) -> None:
    """Guarantee cosine fades at both ends of a one-shot buffer, in place."""
    n = len(buf)
    if n == 0:
        return
    a = min(nsamp(fade_in), n // 2)
    b = min(nsamp(fade_out), n // 2)
    for i in range(a):
        buf[i] *= cosine_rise((i + 0.5) / a)
    for i in range(b):
        buf[n - 1 - i] *= cosine_rise((i + 0.5) / b)
    # hard-pin the very first and last sample to silence
    buf[0] = 0.0
    buf[-1] = 0.0


# --------------------------------------------------------------------------
# oscillators / noise
# --------------------------------------------------------------------------

def add_partial(buf: list, start: float, dur: float, freq: float, amp: float,
                attack: float = 0.004, tau: float = 0.2, hold: float = 0.0,
                freq_end: float | None = None, phase0: float = 0.0,
                env=None) -> None:
    """Add one sine partial with an AR envelope (and optional pitch glide)."""
    i0 = nsamp(start)
    n = nsamp(dur)
    if n <= 0:
        return
    total = len(buf)
    phase = phase0
    dt = 1.0 / SR
    env_fn = env or (lambda t, d: ar_env(t, d, attack, tau, hold))
    for i in range(n):
        idx = i0 + i
        if idx >= total:
            break
        t = i * dt
        if freq_end is None:
            f = freq
        else:
            # exponential glide reads more musical than a linear one
            f = freq * (freq_end / freq) ** (i / n)
        phase += TWO_PI * f * dt
        g = env_fn(t, dur)
        if g != 0.0:
            buf[idx] += amp * g * math.sin(phase)


def white_noise(n: int, rng: random.Random) -> list:
    return [rng.uniform(-1.0, 1.0) for _ in range(n)]


def svf(source: list, cutoff, q_factor: float, mode: str = "band") -> list:
    """Chamberlin state-variable filter; `cutoff` is a float or a per-sample list."""
    n = len(source)
    out = [0.0] * n
    low = 0.0
    band = 0.0
    damp = 1.0 / max(q_factor, 0.5)
    const_f = None
    if not isinstance(cutoff, list):
        const_f = 2.0 * math.sin(math.pi * min(cutoff, SR * 0.22) / SR)
    for i in range(n):
        f = const_f if const_f is not None else 2.0 * math.sin(
            math.pi * min(cutoff[i], SR * 0.22) / SR)
        x = source[i]
        # two passes per sample for stability at higher cutoffs
        for _ in range(2):
            low += f * band
            high = x - low - damp * band
            band += f * high
        out[i] = band if mode == "band" else (low if mode == "low" else high)
    return out


def add_noise_layer(buf: list, start: float, dur: float, amp: float, rng: random.Random,
                    cutoff_start: float, cutoff_end: float, q_factor: float = 0.8,
                    mode: str = "band", env=None, curve: float = 1.0) -> None:
    n = nsamp(dur)
    if n <= 0:
        return
    src = white_noise(n, rng)
    cutoffs = [cutoff_start * (cutoff_end / cutoff_start) ** ((i / n) ** curve)
               for i in range(n)]
    filtered = svf(src, cutoffs, q_factor, mode)
    i0 = nsamp(start)
    total = len(buf)
    env_fn = env or (lambda t, d: swell_env(t, d, dur * 0.25, dur * 0.5))
    for i in range(n):
        idx = i0 + i
        if idx >= total:
            break
        buf[idx] += amp * env_fn(i / SR, dur) * filtered[i]


def bell(buf: list, start: float, freq: float, amp: float, decay: float,
         partials=((1.0, 1.0, 1.0), (2.76, 0.36, 0.55), (5.40, 0.14, 0.32),
                   (8.93, 0.05, 0.2))) -> None:
    """Soft struck-bell tone: inharmonic partials with shorter upper decays."""
    for ratio, level, dscale in partials:
        f = freq * ratio
        if f > SR * 0.45:
            continue
        add_partial(buf, start, decay * 1.15, f, amp * level,
                    attack=0.003, tau=decay * dscale)


def marimba(buf: list, start: float, freq: float, amp: float, decay: float = 0.18) -> None:
    """Warm wooden blip: fundamental + the classic 4th/10th bar partials."""
    add_partial(buf, start, decay * 3.2, freq, amp, attack=0.003, tau=decay)
    add_partial(buf, start, decay * 1.4, freq * 4.0, amp * 0.24, attack=0.002, tau=decay * 0.30)
    add_partial(buf, start, decay * 0.9, freq * 9.2, amp * 0.06, attack=0.002, tau=decay * 0.16)
    # a whisper of body resonance an octave down
    add_partial(buf, start, decay * 2.0, freq * 0.5, amp * 0.10, attack=0.006, tau=decay * 0.7)


def pluck(buf: list, start: float, freq: float, amp: float, decay: float = 0.07) -> None:
    """Tiny nylon-ish pluck: a few odd harmonics dying fast, slight pitch drop."""
    add_partial(buf, start, decay * 3.0, freq, amp, attack=0.002, tau=decay,
                freq_end=freq * 0.985)
    add_partial(buf, start, decay * 1.6, freq * 2.0, amp * 0.30, attack=0.002, tau=decay * 0.5)
    add_partial(buf, start, decay * 1.0, freq * 3.0, amp * 0.12, attack=0.002, tau=decay * 0.3)


# --------------------------------------------------------------------------
# output
# --------------------------------------------------------------------------

def peak(buf: list) -> float:
    return max((abs(x) for x in buf), default=0.0)


def normalize(buf: list, peak_db: float) -> None:
    p = peak(buf)
    if p <= 1e-12:
        return
    g = db(peak_db) / p
    for i in range(len(buf)):
        buf[i] *= g


def remove_dc(buf: list) -> None:
    if not buf:
        return
    mean = sum(buf) / len(buf)
    if abs(mean) < 1e-9:
        return
    for i in range(len(buf)):
        buf[i] -= mean


def write_wav(path: str, channels: list) -> None:
    """channels = [mono] or [left, right]; floats in -1...1."""
    n = len(channels[0])
    nch = len(channels)
    data = array("h", bytes(2 * n * nch))
    for c, buf in enumerate(channels):
        for i in range(n):
            v = int(round(clamp(buf[i], -1.0, 1.0) * 32767.0))
            if v > 32767:
                v = 32767
            elif v < -32768:
                v = -32768
            data[i * nch + c] = v
    if sys.byteorder == "big":
        data.byteswap()
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with wave.open(path, "wb") as w:
        w.setnchannels(nch)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes(data.tobytes())


# --------------------------------------------------------------------------
# music — 24 s seamless ambient pad
# --------------------------------------------------------------------------

def bump(t: float, center: float, half: float, loop: float) -> float:
    """Raised-cosine cross-fade window using circular distance (loop-periodic).

    With `half` equal to the chord spacing, neighbouring windows sum to exactly
    1.0, so the pad never pumps.
    """
    d = abs((t - center + loop * 0.5) % loop - loop * 0.5)
    if d >= half:
        return 0.0
    return 0.5 + 0.5 * math.cos(math.pi * d / half)


def make_music():
    """Return (left, right) float buffers of exactly LOOP_SECONDS."""
    loop = LOOP_SECONDS
    n = nsamp(loop)
    n1 = n + 1                      # one extra sample, used to prove the loop
    left = [0.0] * n1
    right = [0.0] * n1

    # --- chord cross-fade envelopes (C major pentatonic: no harsh intervals)
    chord_count = 4
    spacing = loop / chord_count    # 6 s
    envs = []
    for c in range(chord_count):
        center = spacing * (c + 0.5)
        e = array("f", bytes(4 * n1))
        for i in range(n1):
            e[i] = bump(i / SR, center, spacing, loop)
        envs.append(e)

    # --- voice table -------------------------------------------------------
    # (freq, amp, pan, chord index or None for the constant drone, tremolo)
    C2, G2, C3, E3, G3 = 65.41, 98.00, 130.81, 164.81, 196.00
    D4, E4, G4, A4, C5, E5 = 293.66, 329.63, 392.00, 440.00, 523.25, 659.25

    voices = []

    def add_voice(freq, amp, pan, chord, trem_hz=0.0, trem_depth=0.0,
                  trem_phase=0.0, detune=True, harmonic=0.0):
        voices.append(dict(freq=qf(freq), amp=amp, pan=pan, chord=chord,
                           trem_hz=qf(trem_hz) if trem_hz else 0.0,
                           trem_depth=trem_depth, trem_phase=trem_phase))
        if detune:
            # slow beating twin, panned the other way: gives the pad its width
            voices.append(dict(freq=qf(freq) + 3.0 / loop, amp=amp * 0.62,
                               pan=-pan, chord=chord,
                               trem_hz=qf(trem_hz) if trem_hz else 0.0,
                               trem_depth=trem_depth,
                               trem_phase=trem_phase + math.pi * 0.5))
        if harmonic > 0.0:
            voices.append(dict(freq=qf(freq) * 2.0, amp=amp * harmonic, pan=pan * 0.5,
                               chord=chord, trem_hz=0.0, trem_depth=0.0, trem_phase=0.0))

    # constant drone bed
    add_voice(C2, 0.170, 0.00, None, harmonic=0.10)
    add_voice(G2, 0.085, -0.25, None, harmonic=0.08)
    add_voice(C3, 0.115, 0.25, None, harmonic=0.10)
    add_voice(E3, 0.055, -0.35, None, 1.0 / 12.0, 0.25, 0.0)
    add_voice(G3, 0.050, 0.35, None, 1.0 / 12.0, 0.25, math.pi)

    # slowly cross-fading upper chords
    chords = [
        [(E4, 0.085, -0.30), (G4, 0.075, 0.30)],
        [(D4, 0.085, 0.30), (A4, 0.070, -0.30)],
        [(G4, 0.080, -0.25), (C5, 0.065, 0.25)],
        [(A4, 0.075, 0.25), (E5, 0.055, -0.25)],
    ]
    for ci, notes in enumerate(chords):
        for f, a, p in notes:
            add_voice(f, a, p, ci, 1.0 / 8.0, 0.18, ci * 0.7)

    # airy shimmer far above, barely there
    for k, (f, p, th) in enumerate([(1046.50, -0.5, 0.0),
                                    (1318.51, 0.5, 1.1),
                                    (1567.98, -0.2, 2.2)]):
        add_voice(f, 0.011, p, None, (2 * k + 3) / loop, 0.65, th, detune=False)

    # --- render ------------------------------------------------------------
    dt = 1.0 / SR
    for v in voices:
        w = TWO_PI * v["freq"] * dt
        amp = v["amp"]
        pan = clamp(v["pan"], -1.0, 1.0)
        gl = amp * math.sqrt(0.5 * (1.0 - pan))
        gr = amp * math.sqrt(0.5 * (1.0 + pan))
        env = envs[v["chord"]] if v["chord"] is not None else None
        tw = TWO_PI * v["trem_hz"] * dt
        td = v["trem_depth"]
        tp = v["trem_phase"]
        for i in range(n1):
            g = env[i] if env is not None else 1.0
            if g == 0.0:
                continue
            if td:
                g *= 1.0 - td + td * (0.5 + 0.5 * math.sin(tw * i + tp))
            s = math.sin(w * i) * g
            left[i] += s * gl
            right[i] += s * gr

    # --- gentle global breathing (also exactly loop-periodic) --------------
    w_breath = TWO_PI * (2.0 / loop) * dt
    for i in range(n1):
        g = 0.94 + 0.06 * math.sin(w_breath * i)
        left[i] *= g
        right[i] *= g

    verify_loop(left, right, n)

    # peak ~-16 dBFS: it is a background bed under everything else
    p = max(peak(left[:n]), peak(right[:n]))
    if p > 0:
        g = db(-16.0) / p
        for i in range(n):
            left[i] *= g
            right[i] *= g

    return left[:n], right[:n]


def verify_loop(left: list, right: list, n: int) -> None:
    """Assert amplitude AND slope continuity across the loop point."""
    for name, buf in (("L", left), ("R", right)):
        wrap_amp = abs(buf[n] - buf[0])
        # biggest step anywhere inside the buffer, for scale
        step = 0.0
        for i in range(1, n, 7):          # sampled: 150k comparisons is plenty
            d = abs(buf[i] - buf[i - 1])
            if d > step:
                step = d
        wrap_step = abs(buf[0] - buf[n - 1])
        assert wrap_amp < 1e-6, f"music loop amplitude discontinuity ({name}): {wrap_amp}"
        assert wrap_step <= step * 1.5 + 1e-9, (
            f"music loop slope discontinuity ({name}): {wrap_step} vs max step {step}")
        print(f"    loop check {name}: |s[N]-s[0]| = {wrap_amp:.3e}, "
              f"wrap step {wrap_step:.3e} <= max interior step {step:.3e}")


# --------------------------------------------------------------------------
# sound effects
# --------------------------------------------------------------------------

def make_swipe(rng: random.Random) -> list:
    """Soft cloth whoosh — filtered noise sweeping up and settling."""
    dur = 0.34
    buf = new_buf(dur)
    env = lambda t, d: swell_env(t, d, 0.075, 0.16)
    add_noise_layer(buf, 0.0, dur, 0.9, rng, 520.0, 2100.0, q_factor=0.75,
                    mode="band", env=env, curve=0.7)
    add_noise_layer(buf, 0.01, dur - 0.02, 0.35, rng, 1800.0, 700.0, q_factor=0.6,
                    mode="band", env=lambda t, d: swell_env(t, d, 0.10, 0.20))
    # a breath of air underneath
    add_noise_layer(buf, 0.0, dur, 0.18, rng, 300.0, 260.0, q_factor=0.7,
                    mode="low", env=lambda t, d: swell_env(t, d, 0.09, 0.22))
    remove_dc(buf)
    declick(buf, 0.008, 0.06)
    normalize(buf, -19.0)
    return buf


def make_merge(rng: random.Random) -> list:
    """Warm marimba-ish blip (also used as the settings preview sample)."""
    dur = 0.55
    buf = new_buf(dur)
    marimba(buf, 0.0, 523.25, 0.85, decay=0.15)          # C5
    marimba(buf, 0.012, 783.99, 0.30, decay=0.11)        # G5, a soft fifth on top
    add_partial(buf, 0.0, 0.10, 130.81, 0.10, attack=0.004, tau=0.035)   # wooden body
    add_noise_layer(buf, 0.0, 0.035, 0.05, rng, 2600.0, 1400.0, q_factor=1.0,
                    env=lambda t, d: ar_env(t, d, 0.002, 0.010))          # mallet
    declick(buf, 0.003, 0.05)
    normalize(buf, -12.0)
    return buf


def make_spawn(rng: random.Random) -> list:
    """Tiny pluck when a new cat appears."""
    dur = 0.26
    buf = new_buf(dur)
    pluck(buf, 0.0, 880.0, 0.8, decay=0.055)
    add_partial(buf, 0.0, 0.16, 1760.0, 0.07, attack=0.002, tau=0.030)
    declick(buf, 0.003, 0.05)
    normalize(buf, -16.0)
    return buf


def make_charge(rng: random.Random) -> list:
    """Soft chime sparkle for earning a power-up charge."""
    dur = 1.0
    buf = new_buf(dur)
    for i, f in enumerate((1046.50, 1318.51, 1567.98)):   # C6 E6 G6
        bell(buf, 0.06 * i, f, 0.45 - 0.09 * i, decay=0.42)
    bell(buf, 0.20, 2093.00, 0.11, decay=0.30)
    add_noise_layer(buf, 0.02, 0.55, 0.030, rng, 6000.0, 3200.0, q_factor=1.2,
                    env=lambda t, d: ar_env(t, d, 0.02, 0.13))
    declick(buf, 0.004, 0.09)
    normalize(buf, -15.0)
    return buf


def make_powerup(rng: random.Random) -> list:
    """Gentle rising shimmer when a power-up is used."""
    dur = 0.85
    buf = new_buf(dur)
    for i, f in enumerate((523.25, 659.25, 783.99, 1046.50)):
        marimba(buf, 0.055 * i, f, 0.42 - 0.05 * i, decay=0.13)
    bell(buf, 0.24, 1318.51, 0.16, decay=0.34)
    add_noise_layer(buf, 0.0, 0.5, 0.06, rng, 900.0, 4800.0, q_factor=0.9,
                    env=lambda t, d: swell_env(t, d, 0.22, 0.16), curve=0.8)
    declick(buf, 0.004, 0.09)
    normalize(buf, -14.0)
    return buf


def make_thud(rng: random.Random) -> list:
    """Soft low thud for an invalid move — felt more than heard."""
    dur = 0.32
    buf = new_buf(dur)
    add_partial(buf, 0.0, 0.26, 116.0, 0.85, attack=0.005, tau=0.058, freq_end=62.0)
    add_partial(buf, 0.0, 0.18, 232.0, 0.16, attack=0.004, tau=0.028, freq_end=150.0)
    add_noise_layer(buf, 0.0, 0.09, 0.10, rng, 420.0, 180.0, q_factor=0.7, mode="low",
                    env=lambda t, d: ar_env(t, d, 0.003, 0.022))
    remove_dc(buf)
    declick(buf, 0.005, 0.07)
    normalize(buf, -15.0)
    return buf


def make_kill(rng: random.Random) -> list:
    """Dusty little pop when a tile is removed."""
    dur = 0.30
    buf = new_buf(dur)
    add_partial(buf, 0.0, 0.09, 300.0, 0.55, attack=0.002, tau=0.022, freq_end=96.0)
    add_noise_layer(buf, 0.004, 0.26, 0.55, rng, 1500.0, 480.0, q_factor=0.75,
                    env=lambda t, d: ar_env(t, d, 0.004, 0.070))
    add_noise_layer(buf, 0.0, 0.10, 0.12, rng, 4200.0, 2600.0, q_factor=1.0,
                    env=lambda t, d: ar_env(t, d, 0.002, 0.020))
    remove_dc(buf)
    declick(buf, 0.004, 0.07)
    normalize(buf, -15.0)
    return buf


def make_nuke(rng: random.Random) -> list:
    """Soft boom with a shimmer tail — big but never harsh."""
    dur = 1.7
    buf = new_buf(dur)
    add_partial(buf, 0.0, 1.2, 138.0, 0.9, attack=0.010, tau=0.30, freq_end=42.0)
    add_partial(buf, 0.0, 0.7, 276.0, 0.18, attack=0.008, tau=0.16, freq_end=96.0)
    add_noise_layer(buf, 0.0, 1.1, 0.28, rng, 2600.0, 240.0, q_factor=0.6, mode="low",
                    env=lambda t, d: ar_env(t, d, 0.012, 0.34), curve=0.6)
    for i, f in enumerate((1567.98, 2093.00, 2637.02)):
        bell(buf, 0.12 + 0.07 * i, f, 0.10 - 0.02 * i, decay=0.62)
    add_noise_layer(buf, 0.10, 1.1, 0.035, rng, 7000.0, 4000.0, q_factor=1.1,
                    env=lambda t, d: swell_env(t, d, 0.16, 0.5))
    remove_dc(buf)
    declick(buf, 0.006, 0.16)
    normalize(buf, -12.0)
    return buf


def make_win(rng: random.Random) -> list:
    """Little celebratory arpeggio, resolving on a soft chord."""
    dur = 1.9
    buf = new_buf(dur)
    notes = [(0.00, 523.25), (0.11, 659.25), (0.22, 783.99),
             (0.33, 880.00), (0.45, 1046.50)]
    for i, (t, f) in enumerate(notes):
        marimba(buf, t, f, 0.55 - 0.04 * i, decay=0.16)
    for f, a in ((523.25, 0.16), (659.25, 0.13), (783.99, 0.12), (1046.50, 0.09)):
        add_partial(buf, 0.50, 1.30, f, a, attack=0.05, tau=0.55)
    bell(buf, 0.52, 2093.00, 0.09, decay=0.55)
    add_noise_layer(buf, 0.46, 0.8, 0.030, rng, 5200.0, 3000.0, q_factor=1.2,
                    env=lambda t, d: ar_env(t, d, 0.05, 0.22))
    declick(buf, 0.004, 0.20)
    normalize(buf, -12.0)
    return buf


def make_gameover(rng: random.Random) -> list:
    """Gentle descending phrase — wistful, not punishing."""
    dur = 2.1
    buf = new_buf(dur)
    notes = [(0.00, 587.33), (0.20, 493.88), (0.40, 392.00), (0.62, 329.63)]
    for i, (t, f) in enumerate(notes):
        marimba(buf, t, f, 0.42 + 0.03 * i, decay=0.22)
    for f, a in ((164.81, 0.16), (196.00, 0.12), (246.94, 0.10)):
        add_partial(buf, 0.60, 1.40, f, a, attack=0.10, tau=0.60)
    declick(buf, 0.005, 0.25)
    normalize(buf, -13.0)
    return buf


def make_button(rng: random.Random) -> list:
    """Soft parchment tick."""
    dur = 0.085
    buf = new_buf(dur)
    add_partial(buf, 0.0, 0.06, 1760.0, 0.45, attack=0.0015, tau=0.012)
    add_partial(buf, 0.0, 0.05, 2637.0, 0.16, attack=0.0015, tau=0.008)
    add_noise_layer(buf, 0.0, 0.045, 0.22, rng, 3600.0, 2000.0, q_factor=1.0,
                    env=lambda t, d: ar_env(t, d, 0.0015, 0.009))
    remove_dc(buf)
    declick(buf, 0.002, 0.020)
    normalize(buf, -20.0)
    return buf


SFX_BUILDERS = [
    ("sfx_swipe", make_swipe),
    ("sfx_merge", make_merge),
    ("sfx_spawn", make_spawn),
    ("sfx_charge", make_charge),
    ("sfx_powerup", make_powerup),
    ("sfx_thud", make_thud),
    ("sfx_kill", make_kill),
    ("sfx_nuke", make_nuke),
    ("sfx_win", make_win),
    ("sfx_gameover", make_gameover),
    ("sfx_button", make_button),
]


# --------------------------------------------------------------------------
# reporting
# --------------------------------------------------------------------------

def report(name: str, channels: list, path: str) -> None:
    n = len(channels[0])
    p = max(peak(c) for c in channels)
    total = sum(sum(x * x for x in c) for c in channels)
    rms = math.sqrt(total / (n * len(channels))) if n else 0.0
    size = os.path.getsize(path)
    pk_db = 20 * math.log10(p) if p > 0 else -999
    rms_db = 20 * math.log10(rms) if rms > 0 else -999
    print(f"  {name:16s} {n / SR:6.3f}s  {len(channels)}ch  "
          f"peak {pk_db:6.1f} dBFS  rms {rms_db:6.1f} dBFS  {size:>9,d} bytes")


def main() -> int:
    here = os.path.dirname(os.path.abspath(__file__))
    root = os.path.dirname(here)
    ap = argparse.ArgumentParser(description="Generate 2048 Cats! audio assets.")
    ap.add_argument("--out", default=os.path.join(root, "Resources", "Audio"),
                    help="output directory (default: <repo>/Resources/Audio)")
    args = ap.parse_args()
    out = os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)

    print(f"2048 Cats! audio -> {out}")

    print("  music_loop ...")
    left, right = make_music()
    music_path = os.path.join(out, "music_loop.wav")
    write_wav(music_path, [left, right])
    report("music_loop.wav", [left, right], music_path)

    for name, builder in SFX_BUILDERS:
        # deterministic per-sound seed (str hashing is salted per process)
        rng = random.Random(0xC0FFEE ^ zlib.crc32(name.encode("utf-8")))
        buf = builder(rng)
        path = os.path.join(out, name + ".wav")
        write_wav(path, [buf])
        report(name + ".wav", [buf], path)

    print("done.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
