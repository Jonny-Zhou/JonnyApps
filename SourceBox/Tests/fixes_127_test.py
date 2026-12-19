#!/usr/bin/env python3
"""SourceBox 1.0.26 regression tests: proactive update checks.

Jonny 16:54 CST: update checking was not proactive — he had to
pull-to-refresh to detect updates. Root cause: the only automatic
refresh was the launch-time refreshAll(force: false), and
performRefresh skips any source fetched within the 6-hour cache
TTL; foreground returns and page entries never refreshed sources
at all.

1.0.26 adds SourceStore.autoRefreshIfNeeded():
- Triggers: app foreground (SourceBoxApp scenePhase), entering
  软件/更新 tabs (RootView tab change), and launch (RootView task
  replaces the TTL-bound refreshAll(force: false)).
- Freshness throttle: a source is refetched only when its data is
  >= 5 minutes old (or missing); per-source attempt stamps stop a
  failing source from retrying on every page entry. Manual
  pull-to-refresh (force) stamps attempts too.
- Cache-first preserved: payloads keep rendering; stale sources
  refetch in the background with bounded concurrency and each
  landing payload republishes the catalog incrementally
  (payloads.didSet), so badges/counts move live. ETag conditional
  requests keep no-change checks at 304.
- Updates page shows a 正在检查更新… banner while a check runs.
- Pull-to-refresh stays the manual override (force: true).

The staleness mirror below re-implements the selection rule and
asserts its behavior on the cases that matter.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
tests = []


def check(name, cond):
    tests.append((name, bool(cond)))


store = (ROOT / "SourceBox/SourceStore.swift").read_text()
root = (ROOT / "SourceBox/RootView.swift").read_text()
app = (ROOT / "SourceBox/SourceBoxApp.swift").read_text()
updates = (ROOT / "SourceBox/UpdatesView.swift").read_text()
apps = (ROOT / "SourceBox/AppsView.swift").read_text()
pbx = (ROOT / "SourceBox.xcodeproj/project.pbxproj").read_text()

check("version 1.0.26", "MARKETING_VERSION = 1.0.26;" in pbx)
check("build 30", "CURRENT_PROJECT_VERSION = 30;" in pbx)

# Auto-refresh core
check("autoRefreshIfNeeded exists", "func autoRefreshIfNeeded()" in store)
check("freshness throttle 5 min", "autoRefreshFreshness: TimeInterval = 5 * 60" in store)
check("attempt stamps", "lastAutoAttemptAt" in store)
check("auto joins single flight", "guard autoRefreshTask == nil" in store)
check("auto waits for cache load", "await cacheLoadTask?.value" in store)
check("auto bypasses 6h TTL via force", "await refreshTargets(stale, force: true)" in store)
check("auto rescans installed", store.count("refreshInstalled()") >= 2)
check("manual force stamps attempts", "lastAutoAttemptAt[record.id] = now" in store)
check("bounded concurrency helper", "private func refreshTargets" in store and "min(3, targets.count)" in store)

# Triggers
check("foreground trigger", "store.autoRefreshIfNeeded()" in app)
check("launch trigger", "store.autoRefreshIfNeeded()" in root)
check("apps/updates tab trigger", "newTab == .apps || newTab == .updates" in root)
check("old TTL launch call gone", "await store.refreshAll(force: false)" not in root)

# Cache-first + live badges preserved
check("payloads publish incrementally", "didSet { catalogDirty = true; scheduleRebuildIfNeeded() }" in store)
check("first-paint guard intact", "firstPaintReady" in store and "awaitingFirstPaint" in store)
check("badge sync on rebuild", "IconBadgeSync.sync(count: badgeUpdateCount)" in store)
check("etag conditional intact", '"If-None-Match"' in store and "statusCode == 304" in store)
check("6h TTL still guards non-force", "cacheTTL: TimeInterval = 6 * 60 * 60" in store)

# Manual override + UI feedback
check("apps pull-to-refresh force", "await store.refreshAll(force: true)" in apps)
check("updates pull-to-refresh force", "await store.refreshAll(force: true)" in updates)
check("updates checking banner", "正在检查更新…" in updates)
check("apps refreshing banner intact", "正在刷新" in apps)

# --- Staleness mirror -------------------------------------------------
FRESH = 5 * 60


def is_stale(enabled, local, has_payload, last_fetched_age, last_attempt_age):
    """Mirror of performAutoRefresh's selection rule.
    Ages in seconds; None = missing."""
    if not enabled or local:
        return False
    if last_attempt_age is not None and last_attempt_age < FRESH:
        return False
    if not has_payload or last_fetched_age is None:
        return True
    return last_fetched_age >= FRESH


check("mirror: fresh cache skipped", not is_stale(True, False, True, 60, None))
check("mirror: 6-min-old cache refetched", is_stale(True, False, True, 360, None))
check("mirror: exactly 5 min refetched", is_stale(True, False, True, 300, None))
check("mirror: no payload refetched", is_stale(True, False, False, None, None))
check("mirror: missing lastFetched refetched", is_stale(True, False, True, None, None))
check("mirror: recent failed attempt throttled", not is_stale(True, False, True, 3600, 120))
check("mirror: old failed attempt retried", is_stale(True, False, True, 3600, 600))
check("mirror: disabled source skipped", not is_stale(False, False, False, None, None))
check("mirror: local file skipped", not is_stale(True, True, False, None, None))
check("mirror: manual pull 1 min ago not auto-refetched", not is_stale(True, False, True, 60, 60))

failed = [n for n, ok in tests if not ok]
for n, ok in tests:
    print(("PASS " if ok else "FAIL ") + n)
print(f"{len(tests) - len(failed)}/{len(tests)}")
sys.exit(1 if failed else 0)
