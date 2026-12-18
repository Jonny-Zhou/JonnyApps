#!/usr/bin/env python3
"""SourceBox 1.0.11 fix verification (logic mirrors + color math).

Covers Jonny's three items:
1. Progress-capsule label contrast across the fill boundary in
   light and dark appearances (dual-color clipped label).
2. Tapping 更新 flips the capsule to 测速中… immediately
   (preparing set at enqueue, cleared at workers/fail/pause).
3. Uninstalled apps no longer resurrect as 已安装 from stale
   dispatch records when an authoritative host scan exists.
"""

# ---------- 1. Contrast math (WCAG relative luminance) ----------

def srgb_to_lin(c: float) -> float:
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4

def luminance(rgb) -> float:
    r, g, b = (srgb_to_lin(c) for c in rgb)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b

def contrast(a, b) -> float:
    la, lb = luminance(a), luminance(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)

def over(fg, alpha, bg):
    return tuple(f * alpha + b * (1 - alpha) for f, b in zip(fg, bg))

BLACK = (0.0, 0.0, 0.0)
WHITE = (1.0, 1.0, 1.0)
TEAL = (0.0, 0.42, 0.47)  # ProgressCapsuleView default fill

def test_capsule_contrast():
    # Light appearance: white card, track = primary(black) 14% over it.
    track_light = over(BLACK, 0.14, WHITE)
    assert contrast(BLACK, track_light) >= 4.5, contrast(BLACK, track_light)
    assert contrast(WHITE, TEAL) >= 4.5, contrast(WHITE, TEAL)
    # Dark appearance: #1C1C1E card, track = primary(white) 14% over it.
    card_dark = (0x1C / 255, 0x1C / 255, 0x1E / 255)
    track_dark = over(WHITE, 0.14, card_dark)
    assert contrast(WHITE, track_dark) >= 4.5, contrast(WHITE, track_dark)
    assert contrast(WHITE, TEAL) >= 4.5
    # Paused capsule: fill = primary 62% over track, label over fill
    # is systemBackground (white in light, black in dark).
    paused_fill_light = over(BLACK, 0.62, track_light)
    assert contrast(WHITE, paused_fill_light) >= 4.5, contrast(WHITE, paused_fill_light)
    paused_fill_dark = over(WHITE, 0.62, track_dark)
    assert contrast(BLACK, paused_fill_dark) >= 4.5, contrast(BLACK, paused_fill_dark)
    # The old single-color scheme failed: white on the light track.
    assert contrast(WHITE, track_light) < 2.0
    print("contrast: light track %.2f, teal %.2f, dark track %.2f, paused %.2f/%.2f" % (
        contrast(BLACK, track_light), contrast(WHITE, TEAL),
        contrast(WHITE, track_dark),
        contrast(WHITE, paused_fill_light), contrast(BLACK, paused_fill_dark)))

# ---------- 2. Preparing-state mirror ----------

class EngineMirror:
    def __init__(self):
        self.jobs = {}
        self.preparing = set()
        self.progress = {}

    def enqueue(self, job_id):
        self.jobs[job_id] = "queued"
        self.preparing.add(job_id)
        self.progress[job_id] = 0

    def workers_start(self, job_id):
        self.jobs[job_id] = "downloading"
        self.preparing.discard(job_id)

    def fail(self, job_id):
        self.jobs[job_id] = "failed"
        self.preparing.discard(job_id)

    def pause(self, job_id):
        self.jobs[job_id] = "paused"
        self.preparing.discard(job_id)

    def capsule_state(self, job_id):
        state = self.jobs[job_id]
        if state == "downloading" and job_id in self.preparing:
            return "preparing"
        if state == "queued":
            return "queued-progress"
        return state

def test_preparing_flip():
    e = EngineMirror()
    e.enqueue("j1")
    # Same turn as the tap: capsule is already a progress state.
    assert e.capsule_state("j1") in ("preparing", "queued-progress")
    assert e.progress["j1"] == 0
    e.jobs["j1"] = "downloading"  # pumpQueue, probe running
    assert e.capsule_state("j1") == "preparing"
    e.workers_start("j1")
    assert e.capsule_state("j1") == "downloading"
    e.enqueue("j2")
    e.fail("j2")
    assert "j2" not in e.preparing
    e.enqueue("j3")
    e.pause("j3")
    assert "j3" not in e.preparing
    print("preparing: immediate flip + lifecycle clears OK")

# ---------- 3. Installed-scan mirror ----------

GRACE = 120

def scan(zeus, guest, records, now):
    """zeus/guest: None = unreadable, else set of BIDs.
    records: {bid: (succeeded, finished_at)}"""
    result = set()
    if zeus is not None:
        result |= zeus
    if guest is not None:
        result |= guest
    authoritative = zeus is not None or guest is not None
    for bid, (succeeded, finished_at) in records.items():
        if not succeeded or bid in result:
            continue
        if authoritative and finished_at < now - GRACE:
            continue
        result.add(bid)
    return result

def test_installed_scan():
    now = 1_000_000
    old_record = {"com.example.app": (True, now - 86_400)}
    # Uninstalled: authoritative manifest no longer lists it.
    assert "com.example.app" not in scan({"com.jonny.sourcebox"}, None, old_record, now)
    # Authoritative empty manifest: still authoritative.
    assert "com.example.app" not in scan(set(), None, old_record, now)
    # Guest scan authoritative, Zeus unreadable.
    assert "com.example.app" not in scan(None, {"com.jonny.sourcebox"}, old_record, now)
    # Just installed: grace window covers manifest lag.
    fresh = {"com.example.app": (True, now - 5)}
    assert "com.example.app" in scan({"com.jonny.sourcebox"}, None, fresh, now)
    # No authoritative source: records remain the fallback.
    assert "com.example.app" in scan(None, None, old_record, now)
    # Failed dispatch never counts.
    assert "com.example.app" not in scan(None, None, {"com.example.app": (False, now)}, now)
    print("installed scan: authoritative wins, grace + fallback OK")

if __name__ == "__main__":
    test_capsule_contrast()
    test_preparing_flip()
    test_installed_scan()
    print("fixes_111_test: 3/3 OK")
