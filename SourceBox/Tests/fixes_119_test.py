#!/usr/bin/env python3
"""SourceBox 1.0.18 regression tests: cold-start first paint.

Jonny 14:53 CST: opening SourceBox, the 软件 page takes 5-8s to
show content.

Root causes (code-traced):
1. The persisted catalog snapshot (v1) stored every entry twice:
   full CatalogApp graph (all versions, long descriptions,
   screenshots, recursive alternates) PLUS builtCache duplicates.
   Single-threaded JSON decode of that graph gated first paint —
   AppsView's filtered list stayed empty until decode finished.
2. loadCachedPayloads awaited the snapshot decode BEFORE parsing
   payloads, and parsed sources sequentially in one task, so the
   big store payloads serialized behind each other and behind
   the snapshot.
3. Payload assignments published per source, bursting view
   updates across all four alive pages; launch refreshAll forced
   two extra installed-state rescans; first filter prefetched
   240 icons, competing with decode/parse for disk+CPU.
4. Empty-state copy keyed only on catalogUpdating, which is
   false during cache load, so the blank read as "no apps".

Fixes asserted below: snapshot v2 (first-paint trim, no
builtCache), snapshot/payload concurrency with a publish guard,
parallel payload parse + batched publish, launch scan gating,
48-icon first-paint prefetch, loading copy during cache load,
and 20k rebuild cost cuts (regex pre-check, hoisted token
tables). A size model quantifies the snapshot shrink.
"""
import json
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
models = read("SourceBox/Models.swift")
pbx = read("SourceBox.xcodeproj/project.pbxproj")
workflow = read(".github/workflows/build-sourcebox.yml")

# --- Snapshot v2 -------------------------------------------------------------
check("snapshot version 2 written", "version: 2," in store)
check("snapshot persists first-paint trim", "catalog: cachedCatalog.map(Self.firstPaintEntry)" in store)
check("snapshot drops builtCache", "builtCache: nil" in store)
check("builtCache optional in schema", "var builtCache: [UUID: BuiltSource]?" in store)
check("loader accepts v1 and v2", "persisted.version == 1 || persisted.version == 2" in store)
check("loader tolerates missing builtCache", "builtCache = loaded.builtCache ?? [:]" in store)
check("trim keeps latest version only", "copy.versions = [trimmed]" in store)
check("trim drops descriptions", store.count("localizedDescription = nil") >= 2)
check("trim drops screenshots", "copy.screenshotURLs = []" in store)
check("trim flattens alternates", "trimmed.alternates = []" in store)

# --- Concurrency + publish guard ----------------------------------------------
check("snapshot load races payload parse", "async let snapshotLoad: Void = loadPersistedCatalog()" in store)
check("payload parse parallel", "withTaskGroup(of: (UUID, AltSource)?.self)" in store)
check("no sequential payload loop", "for record in snapshot {" not in store.split("loadCachedPayloads")[1].split("cacheLoaded = true")[0].replace("for record in snapshot {\n                group.addTask", ""))
check("batched payload publish", "payloads = mergedPayloads" in store)
check("rebuild publish flag set", "hasPublishedRebuild = true" in store)
check("snapshot stands down after rebuild", "guard !hasPublishedRebuild else { return }" in store)

# --- Launch work gating --------------------------------------------------------
check("refreshAll force scans gated", store.count("if force { refreshInstalled(force: true) }") == 2)
check("first-paint prefetch 48", "result.prefix(48)" in apps)
check("scroll prefetch still 240", "revealLimit + 240" in apps)
check("loading copy during cache load", "!store.cacheLoaded" in apps)

# --- 20k rebuild cost ----------------------------------------------------------
check("regex pre-check", 'guard lower.contains("test") else { return false }' in models)
check("placeholder set hoisted", "placeholderExactNames" in models and 'let exact: Set<String>' not in models)
check("ad tokens hoisted", "private static let adTokens" in models and "let tokens = [" not in models)
check("cert tokens hoisted", "private static let certSaleTokens" in models and "let saleTokens = [" not in models)
check("blocker tokens hoisted", "private static let adBlockerTokens" in models)

# --- Version + publish gate -----------------------------------------------------
check("marketing version 1.0.18", pbx.count("MARKETING_VERSION = 1.0.18;") == 2)
check("build 22", pbx.count("CURRENT_PROJECT_VERSION = 22;") == 2)
check("workflow writes version appPermissions", '"appPermissions": permissions' in workflow)
check("workflow writes app appPermissions", 'app["appPermissions"] = permissions' in workflow)
check("workflow permissions ent 1 priv 2",
      workflow.count("com.apple.security.application-groups") == 1
      and "NSCameraUsageDescription" in workflow
      and "NSLocalNetworkUsageDescription" in workflow)

# --- Size model: v1 graph vs v2 first-paint ------------------------------------
# Synthetic 20k-entry catalog shaped like a store source: 3 versions
# with notes, a long description, 4 screenshots, 1 alternate on 20%
# of entries. v1 = full graph + builtCache copy; v2 = trimmed.
def full_entry(i):
    app = {
        "name": f"App {i}", "bundleIdentifier": f"com.example.app{i}",
        "developerName": "Dev", "subtitle": "sub",
        "localizedDescription": "长" * 300,
        "iconURL": f"https://example.com/{i}.png",
        "versions": [
            {"version": f"1.{v}.0", "date": "2026-12-01T00:00:00Z",
             "downloadURL": f"https://example.com/{i}-{v}.ipa", "size": 1000000,
             "localizedDescription": "更" * 120}
            for v in range(3)
        ],
        "screenshotURLs": [f"https://example.com/s{i}-{s}.png" for s in range(4)],
    }
    entry = {"app": app, "sourceID": "00000000-0000-0000-0000-000000000001",
             "sourceName": "Store", "searchText": f"app {i} com.example.app{i} dev sub",
             "alternates": [], "groupKey": f"bid:com.example.app{i}",
             "nameKey": f"app{i}", "versionNumbers": [1, 0, 0]}
    if i % 5 == 0:
        alt = json.loads(json.dumps(entry))
        alt["sourceID"] = "00000000-0000-0000-0000-000000000002"
        entry["alternates"] = [alt]
    return entry


def slim_entry(e):
    e = json.loads(json.dumps(e))
    def trim(app):
        app["localizedDescription"] = None
        app["screenshotURLs"] = []
        latest = app["versions"][0]
        latest["localizedDescription"] = None
        app["versions"] = [latest]
    trim(e["app"])
    for alt in e["alternates"]:
        trim(alt["app"])
        alt["alternates"] = []
    return e


catalog = [full_entry(i) for i in range(20000)]
v1 = {"version": 1, "catalog": catalog, "builtCache": {"s1": {"entries": catalog}}}
v2 = {"version": 2, "catalog": [slim_entry(e) for e in catalog]}
v1_bytes = len(json.dumps(v1).encode())
v2_bytes = len(json.dumps(v2).encode())
print(f"  snapshot model: v1 {v1_bytes/1e6:.1f} MB -> v2 {v2_bytes/1e6:.1f} MB ({v2_bytes/v1_bytes:.0%})")
check("v2 snapshot under 35% of v1", v2_bytes < 0.35 * v1_bytes)

# Old behavior reproduction: v1 decode must finish before any paint
# (sequential await) — assert the old ordering is gone.
load_fn = store.split("private func loadCachedPayloads() async {")[1].split("cacheLoaded = true")[0]
check("old sequential await removed", "await loadPersistedCatalog()\n        let snapshot" not in load_fn)

failed = [n for n, ok in tests if not ok]
print(f"\n{len(tests) - len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
