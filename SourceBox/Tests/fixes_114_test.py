#!/usr/bin/env python3
"""SourceBox 1.0.13 regression tests: install-phase capsule.

Bug: after download completed, activeJob no longer matched the job
(state .completed), so installState fell through to 安装/更新 and the
capsule vanished for the whole host-install phase.

Fix model:
- installing job (completed + dispatching/waitingResult) -> 安装中… elapsed
- failed job (completed + dispatch failed, exact version, not
  installed at that version) -> 安装失败 + reason, tap retries dispatch
- installed at catalog version wins over stale failure
- dispatchStartedAt resets only on a fresh dispatching transition
"""
import sys

def install_state(jobs, installed_version, latest_version):
    """Mirror of SourceStore.installState precedence (transfer omitted)."""
    for j in jobs:
        if j["state"] == "completed" and j["dispatch"] in ("dispatching", "waitingResult"):
            return ("installing", j["startedAt"])
    if installed_version == latest_version:
        return ("installed",)
    for j in jobs:
        if j["state"] == "completed" and j["dispatch"] == "failed" and j["version"] == latest_version:
            return ("installFailed", j["message"])
    if installed_version:
        return ("updateAvailable", installed_version)
    return ("notInstalled",)

def elapsed(s):
    total = int(s)
    return f"{total}s" if total < 60 else f"{total//60}m{total%60:02d}s"

def next_started_at(prev_dispatch, new_state, current):
    if new_state == "dispatching" and prev_dispatch not in ("dispatching", "waitingResult"):
        return "NOW"
    return current

tests = []

def check(name, cond):
    tests.append((name, cond))
    print(("PASS " if cond else "FAIL ") + name)

# 1. installing keeps capsule
s = install_state([{"state": "completed", "dispatch": "waitingResult", "version": "2.0", "startedAt": 100}], None, "2.0")
check("installing during waitingResult", s == ("installing", 100))

# 2. dispatching too
s = install_state([{"state": "completed", "dispatch": "dispatching", "version": "2.0", "startedAt": 5}], "1.0", "2.0")
check("installing during dispatching (update)", s[0] == "installing")

# 3. success flip: installed at version wins
s = install_state([{"state": "completed", "dispatch": "failed", "version": "2.0", "message": "x"}], "2.0", "2.0")
check("installed wins over stale failure", s == ("installed",))

# 4. failure visible with reason
s = install_state([{"state": "completed", "dispatch": "failed", "version": "2.0", "message": "签名失败"}], "1.0", "2.0")
check("failure with reason over updateAvailable", s == ("installFailed", "签名失败"))

# 5. failure for older version does not mask newer update
s = install_state([{"state": "completed", "dispatch": "failed", "version": "1.5", "message": "x"}], "1.0", "2.0")
check("stale-version failure ignored", s == ("updateAvailable", "1.0"))

# 6. elapsed formatting
check("elapsed 12s", elapsed(12) == "12s")
check("elapsed 1m05s", elapsed(65) == "1m05s")
check("elapsed 10m00s", elapsed(600) == "10m00s")

# 7. startedAt reset rules
check("fresh dispatch resets", next_started_at("failed", "dispatching", "OLD") == "NOW")
check("waiting->dispatching keeps", next_started_at("waitingResult", "dispatching", "OLD") == "OLD")
check("dispatching->waiting keeps", next_started_at("dispatching", "waitingResult", "OLD") == "OLD")

# 8. Regression (1.0.11 bisect): installed-scan publish/throttle rules.
def scan_decision(now, last, in_flight, force):
    if not force and last is not None and now - last < 1.5:
        return "throttled"
    if in_flight:
        return "inflight"
    return "scan"

check("tab-switch scan throttled", scan_decision(100.5, 100.0, False, False) == "throttled")
check("forced scan bypasses throttle", scan_decision(100.5, 100.0, False, True) == "scan")
check("in-flight scan not duplicated", scan_decision(200.0, 100.0, True, True) == "inflight")
check("stale scan proceeds", scan_decision(102.0, 100.0, False, False) == "scan")

def publish_decision(old, new):
    return "publish" if old != new else "skip"

check("unchanged installed set does not publish", publish_decision({"a": 1}, {"a": 1}) == "skip")
check("changed installed set publishes", publish_decision({"a": 1}, {"a": 2}) == "publish")

# 9. activeJob early-exit equivalence with the old filter version.
def active_old(jobs, bid, version):
    active = [j for j in jobs if j["bid"] == bid and j["state"] in ("downloading", "queued", "paused")]
    if version:
        for j in active:
            if j["version"] == version:
                return j
    return active[0] if active else None

def active_new(jobs, bid, version):
    if version:
        for j in jobs:
            if j["bid"] == bid and j["version"] == version and j["state"] in ("downloading", "queued", "paused"):
                return j
    for j in jobs:
        if j["bid"] == bid and j["state"] in ("downloading", "queued", "paused"):
            return j
    return None

sample = [
    {"bid": "x", "version": "1.0", "state": "completed"},
    {"bid": "x", "version": "2.0", "state": "paused"},
    {"bid": "x", "version": "2.0", "state": "downloading"},
    {"bid": "y", "version": "1.0", "state": "downloading"},
]
check("activeJob exact-version parity", active_old(sample, "x", "2.0") == active_new(sample, "x", "2.0"))
check("activeJob any-version parity", active_old(sample, "x", None) == active_new(sample, "x", None))
check("activeJob miss parity", active_old(sample, "z", "1.0") == active_new(sample, "z", "1.0"))

failed = [n for n, c in tests if not c]
print(f"\nfixes_114: {len(tests)-len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
