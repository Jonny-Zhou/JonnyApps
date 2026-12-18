#!/usr/bin/env python3
"""SourceBox 1.0.14 regression tests: install capsule fill direction.

Bug (Jonny 03:58 CST): the installing capsule fill ran BACKWARD
every second. Root cause: the indeterminate sweep was a triangle
wave (0.25 -> 0.75 -> 0.25 over 2.4s) sampled once per second, so
half the ticks shrank the fill.

Fix: AltStore-style left-to-right indeterminate fill
    fill(t) = 0.92 * (1 - e^(-t/7))
strictly increasing, bounded by a 92% cap, with a 1s linear glide
between ticks. Elapsed text unchanged.
"""
import math
import sys

def fill(t):
    return 0.92 * (1 - math.exp(-max(0.0, t) / 7))

def old_sweep(t):
    phase = (t % 2.4) / 2.4
    return 0.25 + 0.5 * (phase * 2 if phase < 0.5 else (1 - phase) * 2)

tests = []

def check(name, cond):
    tests.append((name, cond))
    print(("PASS " if cond else "FAIL ") + name)

# Old behavior reproduces the bug: some 1s steps shrink.
old_steps = [old_sweep(t + 1) - old_sweep(t) for t in range(0, 30)]
check("old sweep shrinks on some ticks (bug repro)", any(s < 0 for s in old_steps))

# New fill: monotonic non-decreasing at 1s ticks, never shrinks.
vals = [fill(t) for t in range(0, 601)]
check("fill monotonic over 600 ticks", all(b >= a for a, b in zip(vals, vals[1:])))
check("fill strictly grows early", fill(5) > fill(4) > fill(3) > fill(2) > fill(1) > fill(0))

# Bounded: starts at 0, approaches but never reaches/exceeds cap 0.92.
check("fill(0) == 0", fill(0) == 0)
check("fill bounded by 0.92 cap", all(v <= 0.92 for v in vals))
check("fill near cap by 60s", fill(60) > 0.91)
check("fill never claims 100%", fill(3600) < 1.0)

# Shape: fast start, easing — first second covers more than a later second.
check("easing: 0-1s gain > 20-21s gain", (fill(1) - fill(0)) > (fill(21) - fill(20)))
check("visible progress by 3s (>30%)", fill(3) > 0.30)
check("half-way feel by ~6s", 0.45 < fill(6) < 0.60)

# Negative elapsed (clock skew) clamps to 0, no negative fill.
check("negative elapsed clamps", fill(-5) == 0)

# Sub-second sampling also monotonic (glide interpolation stays sane).
fine = [fill(t / 10) for t in range(0, 300)]
check("fill monotonic at 0.1s sampling", all(b >= a for a, b in zip(fine, fine[1:])))

failed = [n for n, c in tests if not c]
print(f"\nfixes_115: {len(tests)-len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
