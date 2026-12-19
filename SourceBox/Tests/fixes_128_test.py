#!/usr/bin/env python3
"""SourceBox 1.0.27 regression tests: icon cache revalidation.

Jonny 17:00 CST: the box's own catalog still showed the OLD
SourceBox icon versions after the source icon changed. Root
cause: IconCache is keyed by URL and a disk/memory hit returned
forever — touchIfStale only bumped the LRU mtime, nothing ever
re-fetched, so changed bytes at an unchanged URL never landed.

1.0.27 fixes both sides:
- Box: stale-while-revalidate. Each cached icon stores
  validators (ETag / Last-Modified) + a fetch stamp in a
  `<key>.meta` sidecar. Entries older than 24h — and legacy
  entries with no sidecar (age unknowable, mtime is LRU) —
  revalidate in the background with conditional requests;
  304 refreshes the stamp, 200 replaces the bytes and posts
  SourceBoxIconUpdated so visible cells swap live. Cached
  icons still render instantly; per-icon attempts throttle
  to one per hour. Every source refresh (manual + automatic)
  revalidates that source's icons.
- Source: the publish workflow now writes sourcebox-icon-v2.png
  and points the SourceBox entry's iconURL at it, so clients
  with URL-keyed caches pick the current artwork up at once.

The staleness mirror below re-implements the revalidation rule.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
tests = []


def check(name, cond):
    tests.append((name, bool(cond)))


components = (ROOT / "SourceBox/Components.swift").read_text()
store = (ROOT / "SourceBox/SourceStore.swift").read_text()
pbx = (ROOT / "SourceBox.xcodeproj/project.pbxproj").read_text()
workflow = (ROOT / "build-sourcebox.yml").read_text()

check("version 1.0.27", "MARKETING_VERSION = 1.0.27;" in pbx)
check("build 31", "CURRENT_PROJECT_VERSION = 31;" in pbx)

# Revalidation core
check("meta sidecar type", "private struct IconMeta: Codable" in components)
check("meta persisted per key", 'key + ".meta"' in components)
check("24h revalidate TTL", "revalidateTTL: TimeInterval = 24 * 60 * 60" in components)
check("1h attempt throttle", "minRevalidateInterval: TimeInterval = 60 * 60" in components)
check("legacy no-meta is stale", "guard let meta = loadMeta(key) else { return true }" in components)
check("conditional etag header", '"If-None-Match"' in components)
check("conditional modified header", '"If-Modified-Since"' in components)
check("304 refreshes stamp only", "http.statusCode == 304" in components)
check("revalidate bypasses URLCache", components.count(".reloadIgnoringLocalCacheData") >= 2)
check("validators captured on fetch", 'http.value(forHTTPHeaderField: "ETag")' in components)
check("validators tied to serving URL", "sourceURL: candidate.absoluteString" in components)
check("update notification posted", "iconUpdatedNotification" in components and "NotificationCenter.default.post" in components)
check("cell listens for updates", "onReceive(NotificationCenter.default.publisher(for: IconCache.iconUpdatedNotification))" in components)
check("memory hit schedules revalidation", components.count("scheduleRevalidationIfStale(key: key, urlString: urlString)") >= 3)
check("public revalidate entry", "func revalidate(_ urlStrings: [String])" in components)
check("revalidate skips uncached", "guard cached else { continue }" in components)
check("revalidate bounded", "queued >= 1024" in components)
check("gate-bounded revalidation", "await gate.acquire(.prefetch)" in components)
check("legacy jpg superseded", 'appendingPathExtension("jpg")' in components)
check("trim removes meta pair", 'appendingPathExtension("meta")' in components)
check("cache-first display kept", "func peek(_ urlString: String)" in components)
check("negative cache intact", "markNegative(key, ttl: sawNotFound ? 600 : 45)" in components)

# Source-refresh hook
check("refresh hook exists", "private func revalidateIcons(afterRefreshing targets: [SourceRecord])" in store)
check("manual refresh revalidates icons", "revalidateIcons(afterRefreshing: targets)" in store)
check("auto refresh revalidates icons", "revalidateIcons(afterRefreshing: stale)" in store)
check("hook bounded + deduped", "urls.count >= 1024" in store and "seen.insert(url).inserted" in store)
check("auto refresh intact", "func autoRefreshIfNeeded()" in store)
check("cache-first catalog intact", "didSet { catalogDirty = true; scheduleRebuildIfNeeded() }" in store)

# Source side: iconURL v2 bump
check("workflow writes v2 icon", "sourcebox-icon-v2.png" in workflow)
check("workflow iconURL is v2", 'icon = base + "/sourcebox-icon-v2.png"' in workflow)
check("workflow stages v2", "git add SourceBox.ipa apps.json sourcebox-icon.png sourcebox-icon-v2.png" in workflow)

# --- Staleness mirror -------------------------------------------------
TTL = 24 * 60 * 60
MIN_INTERVAL = 60 * 60


def should_revalidate(has_meta, age, attempt_age):
    """Mirror of isStale + scheduleRevalidationIfStale.
    Ages in seconds; attempt_age None = never attempted."""
    if has_meta and age is not None and age < TTL:
        return False
    if attempt_age is not None and attempt_age < MIN_INTERVAL:
        return False
    return True


check("mirror: legacy entry revalidates", should_revalidate(False, None, None))
check("mirror: fresh icon left alone", not should_revalidate(True, 3600, None))
check("mirror: 25h-old icon revalidates", should_revalidate(True, 25 * 3600, None))
check("mirror: exactly 24h revalidates", should_revalidate(True, TTL, None))
check("mirror: just under 24h skipped", not should_revalidate(True, TTL - 1, None))
check("mirror: recent attempt throttled", not should_revalidate(True, 25 * 3600, 600))
check("mirror: hour-old attempt allowed", should_revalidate(True, 25 * 3600, 3600))
check("mirror: legacy throttled too", not should_revalidate(False, None, 60))

failed = [n for n, ok in tests if not ok]
for n, ok in tests:
    print(("PASS " if ok else "FAIL ") + n)
print(f"{len(tests) - len(failed)}/{len(tests)}")
sys.exit(1 if failed else 0)
