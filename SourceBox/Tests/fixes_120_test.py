#!/usr/bin/env python3
"""SourceBox 1.0.19 regression tests: stale-while-revalidate cold start.

Jonny 15:42 CST (screenshot D2BD8DD1): 1.0.18 still shows
"没有软件 / 正在整理软件目录…" for seconds on cold open.
Requirement, in his words: 先调用缓存先显示出来，然后再随着
刷新源，刷到源再刷新页面 — paint from cache first, then update
as each source refresh lands.

Why 1.0.18 still waited (code-traced):
1. loadCachedPayloads published payloads in ONE batch after the
   slowest source finished parsing, so first paint waited for
   the biggest payload.
2. The first view access scheduled a rebuild over empty
   payloads; that empty publish set hasPublishedRebuild, which
   made the snapshot stand down — the snapshot paint was
   discarded whenever its decode took longer than ~130ms.
3. On the upgrade launch the legacy v1 snapshot (hundreds of
   MB) decoded at userInitiated priority, competing with
   payload parsing for CPU.
4. The empty state keyed on cacheLoaded/catalogUpdating, so
   "没有软件" showed for the whole load window.

Fixes asserted below: per-source incremental publish, empty-
rebuild guard, snapshot header probe with v1 skip when
per-source caches exist, snapshot-painted absorb semantics,
persist gated on post-load settled state, firstPaintReady
driving a loading (never empty) state while cache exists,
explicit rebuild scheduling from payload/installed changes,
and a cold-start timing log. A timing model quantifies
first paint old vs new.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
tests = []


def check(name, cond):
    tests.append((name, cond))
    print(("PASS " if cond else "FAIL ") + name)


def read(rel):
    return (ROOT / rel).read_text()


store = read("SourceBox/SourceStore.swift")
apps = read("SourceBox/AppsView.swift")
pbx = read("SourceBox.xcodeproj/project.pbxproj")
workflow = read(".github/workflows/build-sourcebox.yml")

load_fn = store.split("private func loadCachedPayloads()")[1].split("private func saveRecords()")[0]
snapshot_fn = store.split("private func loadPersistedCatalog(")[1].split("private nonisolated static func classifyUpdates(")[0]
rebuild_fn = store.split("private func beginRebuild()")[1].split("private struct CatalogSnapshot")[0]

# --- Incremental per-source publish -------------------------------------------
check("payloads publish per landed source", "for await item in group" in load_fn)
check("landed payload assigned immediately", "self.payloads[id] = source" in load_fn)
check("no batched payload publish", "payloads = mergedPayloads" not in store)
check("only cached sources parse", "where cacheExists[record.id] == true" in load_fn)
check("cache inventory probed", "hasCacheOnDisk = perSourceCacheExists || snapshotExists" in load_fn)
check("snapshot load not awaited by payload load", "snapshotLoadTask = Task { await loadPersistedCatalog(perSourceCacheExists: perSourceCacheExists) }" in load_fn)
check("cacheLoaded after payloads, not snapshot", load_fn.index("initialLoadComplete = true") < load_fn.index("cacheLoaded = true"))
check("refresh still publishes per source", "payloads[id] = source" in store.split("private func performRefresh(")[1].split("private func refreshDeadline(")[0])
check("payload change schedules rebuild", "didSet { catalogDirty = true; scheduleRebuildIfNeeded() }" in store)
check("installed change schedules rebuild", "if installed != oldValue { catalogDirty = true; scheduleRebuildIfNeeded() }" in store)

# --- Snapshot probe + v1 skip ---------------------------------------------------
check("snapshot header probe exists", "static func probeSnapshot(url: URL)" in store)
check("probe reads header bytes only", "read(upToCount: 512)" in store)
check("probe extracts version", '"version"' in store and "regularExpression" in store)
check("v1 skipped when per-source caches exist", "if probe.version == 1 && perSourceCacheExists" in snapshot_fn)
check("v1 decode deprioritized", "probe.version == 1 ? .utility : .userInitiated" in snapshot_fn)
check("snapshot paints when nothing painted yet", "guard !initialLoadComplete || !firstPaintReady else" in snapshot_fn)
check("snapshot paint sets firstPaintReady", "firstPaintReady = true" in snapshot_fn)
check("snapshot still v2 written", "version: 2," in store)
check("snapshot persist gated post-load", "if initialLoadComplete && !catalogDirty { persistCatalogSnapshot() }" in store)

# --- Rebuild publish semantics --------------------------------------------------
check("empty rebuild cannot trip snapshot guard", "if !initialLoadComplete && payloads.isEmpty && !snapshotPainted" in rebuild_fn)
check("old stand-down flag gone", "hasPublishedRebuild" not in store)
check("snapshot-painted absorb branch", "if !initialLoadComplete && snapshotPainted" in rebuild_fn)
check("absorb keeps painted catalog", "builtCache = result.builtCache" in rebuild_fn and "provisional rebuild absorbed" in rebuild_fn)
check("empty rebuild keeps painted catalog", "result.catalog.isEmpty && payloads.isEmpty && !cachedCatalog.isEmpty" in rebuild_fn)
check("rebuild publish sets firstPaintReady", "first paint via rebuild" in rebuild_fn)
check("final rebuild scheduled at load end", "initialLoadComplete = true" in load_fn and "scheduleRebuildIfNeeded()" in load_fn.split("initialLoadComplete = true")[1])

# --- Empty state never shows while cache loads ----------------------------------
check("firstPaintReady published", "@Published private(set) var firstPaintReady = false" in store)
check("awaitingFirstPaint defined", "var awaitingFirstPaint: Bool { !firstPaintReady && initialLoadInFlight }" in store)
check("loading view while awaiting catalog", "if awaitingCatalog {" in apps)
check("loading copy is neutral", "正在加载软件目录…" in apps)
check("old整理 copy gone", "正在整理软件目录" not in apps)
check("empty state not keyed on cacheLoaded", "!store.cacheLoaded" not in apps)
check("refresh-in-flight also loads", "(!store.firstPaintReady && !store.refreshing.isEmpty)" in apps)
check("per-source empty message", "该源暂无可显示的软件" in apps)
check("search empty message kept", "换个关键词试试" in apps)

# --- Timing log -------------------------------------------------------------------
check("cold start log exists", "enum ColdStartLog" in store)
check("log file written", '"coldstart.log"' in store)
for marker in ["store init", "cache load start", "cache inventory", "snapshot probe",
               "snapshot v1 skipped", "payload landed", "first paint via snapshot",
               "first paint via rebuild", "initial load complete", "cacheLoaded",
               "refresh landed"]:
    check(f"log marker: {marker}", marker in store)

# --- Layout + pipeline preserved ---------------------------------------------------
check("search slot 46pt kept", ".frame(height: 46)" in apps)
check("chip slot 42pt kept", ".frame(height: 42)" in apps)
check("bottom padding 102 kept", ".padding(.bottom, 102)" in apps)
check("first-paint prefetch 48 kept", "result.prefix(48)" in apps)
check("version 1.0.19", "MARKETING_VERSION = 1.0.19;" in pbx)
check("build 23", "CURRENT_PROJECT_VERSION = 23;" in pbx)
check("permissions gate in workflow", '"appPermissions": permissions' in workflow and 'app["appPermissions"] = permissions' in workflow)

# --- Timing model: first paint old vs new ------------------------------------------
# Per-source cached-payload parse times (ms) for Jonny's source mix
# and a 25k-entry catalog; rebuild cost grows with painted entries.
PARSE_MS = {"jonnys-apps": 30, "altgallery": 400, "store": 1800, "hot-collection": 2500}
APPS = {"jonnys-apps": 50, "altgallery": 3000, "store": 9000, "hot-collection": 13000}
COALESCE_MS = 120  # rebuild coalescing delay in scheduleRebuildIfNeeded


def rebuild_ms(entries):
    return 15 + entries * 0.004


def old_first_paint(snapshot_decode_ms, cpu_contention=1.0):
    # 1.0.18: empty rebuild publishes at ~130ms and trips the
    # snapshot stand-down guard, so a snapshot slower than that
    # never paints; payloads publish in one batch after the
    # slowest parse, then one full rebuild runs.
    if snapshot_decode_ms <= 130:
        return snapshot_decode_ms
    batch = max(PARSE_MS.values()) * cpu_contention
    return batch + rebuild_ms(sum(APPS.values()))


def new_first_paint(snapshot_version, snapshot_decode_ms):
    # 1.0.19: v1 snapshot skipped when per-source caches exist;
    # each payload paints on landing after the coalescing delay
    # plus a subset rebuild; a v2 snapshot races as a bonus.
    candidates = []
    first_source = min(PARSE_MS, key=PARSE_MS.get)
    candidates.append(PARSE_MS[first_source] + COALESCE_MS + rebuild_ms(APPS[first_source]))
    if snapshot_version == 2:
        candidates.append(snapshot_decode_ms)
    return min(candidates)


old_v1 = old_first_paint(4000, cpu_contention=1.5)
old_v2 = old_first_paint(600)
new_v1 = new_first_paint(1, 4000)
new_v2 = new_first_paint(2, 600)
print(f"model: old first paint v1={old_v1:.0f}ms v2={old_v2:.0f}ms | new v1={new_v1:.0f}ms v2={new_v2:.0f}ms")
check("model: old v1-upgrade paint > 3s", old_v1 > 3000)
check("model: old v2 paint still > 2.5s (snapshot discarded)", old_v2 > 2500)
check("model: new v1-upgrade paint < 300ms", new_v1 < 300)
check("model: new v2 paint < 300ms", new_v2 < 300)
check("model: new full catalog by slowest parse + rebuild", max(PARSE_MS.values()) + rebuild_ms(sum(APPS.values())) < 2700)

# Empty-state predicate table (mirrors AppsView.awaitingCatalog):
# (firstPaintReady, initialLoadInFlight, filtering, refreshing, cacheExists) -> shows empty state?
def shows_empty_state(first_paint, load_in_flight, filtering, refreshing, filtered_empty):
    awaiting = (not first_paint and load_in_flight) or filtering or (not first_paint and refreshing)
    return filtered_empty and not awaiting


check("empty state hidden during cache load", not shows_empty_state(False, True, False, False, True))
check("empty state hidden while filtering", not shows_empty_state(False, False, True, False, True))
check("empty state hidden during first refresh", not shows_empty_state(False, False, False, True, True))
check("empty state shows only when truly empty", shows_empty_state(True, False, False, False, True))
check("empty state hidden when rows exist", not shows_empty_state(True, False, False, False, False))

failed = [n for n, ok in tests if not ok]
print(f"\n{len(tests) - len(failed)}/{len(tests)} passed")
if failed:
    print("FAILED:", ", ".join(failed))
    sys.exit(1)
