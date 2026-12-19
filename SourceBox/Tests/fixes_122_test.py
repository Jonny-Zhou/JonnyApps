#!/usr/bin/env python3
"""SourceBox 1.0.21 regression tests: import host (LC) sources.

Jonny 16:15 CST: add an import entry that brings in sources
already added in the host LiveContainer; if LC has none,
skip. Placement (16:17 CST): inside the 源管理 page "+"
menu, label 导入已添加的源； the entry stays visible under ZC,
where tapping it shows 暂无可导入的源.

Where LC keeps its source list (verified in the LC 3.8.15.33
tree, LCAltStoreSourcesView): a [String] of source URLs in
the host's standard UserDefaults under `LCAltStoreSourceURLs`
— on disk at <host home>/Library/Preferences/
com.kdt.livecontainer.plist. As a guest the host home comes
from LC_HOME_PATH (classic) / LP_HOME_PATH (LiveProcess),
with a bounded walk-up from Documents as fallback. ZC keeps
no source store (no LCAltStoreSourceURLs anywhere in the ZC
tree), so the import finds nothing there and changes
nothing.

Changes asserted below:
- Store: hostSourceURLsForImport resolves host homes from
  both env keys + bounded walk-up, reads the LC preferences
  plist (with a bounded scan of sibling plists for the same
  key), returns nil on any miss/malformation.
- applyHostImport dedupes through the normal add path
  (normalized, enabled), counts added/skipped/invalid, and
  refreshes once only when something was added. The host
  list is read-only — nothing writes back to it.
- UI: the "+" header control is a Menu with 添加软件源 and
  导入已添加的源； the import runs the scan off-main, then shows
  已导入 N 个源… / 宿主的源都已添加过了 / 暂无可导入的源.
- 1.0.20 icon/Dock and 1.0.19 cold-start behavior untouched.
"""
import plistlib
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
sources = read("SourceBox/SourcesView.swift")
root_view = read("SourceBox/RootView.swift")
pbx = read("SourceBox.xcodeproj/project.pbxproj")

# --- Version -----------------------------------------------------------------
check("version 1.0.21", "MARKETING_VERSION = 1.0.21;" in pbx)
check("build 25", "CURRENT_PROJECT_VERSION = 25;" in pbx)
check("no stale 1.0.20", "MARKETING_VERSION = 1.0.20;" not in pbx)
check("no stale build 24", "CURRENT_PROJECT_VERSION = 24;" not in pbx)

# --- Host lookup ---------------------------------------------------------------
check("LC defaults key", '"LCAltStoreSourceURLs"' in store)
check("LC prefs plist name", "com.kdt.livecontainer.plist" in store)
check("classic env key", '"LC_HOME_PATH"' in store)
check("liveprocess env key", '"LP_HOME_PATH"' in store)
check("walk-up fallback bounded", "for _ in 0..<6" in store)
check("walk-up host markers",
      "Documents/Applications" in store and "Library/Preferences/com.kdt.livecontainer.plist" in store)
check("plist scan bounded", "entries.prefix(200)" in store and "4_000_000" in store)
check("plist parse via PropertyListSerialization",
      "PropertyListSerialization.propertyList" in store)
check("empty host list -> nil", "return urls.isEmpty ? nil : urls" in store)
check("no host list -> foundHostList false",
      "foundHostList: false, hostCount: 0" in store)

# --- Import apply ----------------------------------------------------------------
check("apply dedupes via addSource",
      "addSource(urlString: raw, refresh: false, reportError: false)" in store)
check("counts added/skipped/invalid",
      "report.added += 1" in store and "report.skippedExisting += 1" in store
      and "report.invalid += 1" in store)
check("refresh only when added",
      "if report.added > 0" in store)
check("host list never written back",
      store.count('dict["LCAltStoreSourceURLs"]') == 1
      and 'forKey: "LCAltStoreSourceURLs"' not in store)
check("import scan is nonisolated (off-main safe)",
      "nonisolated static func hostSourceURLsForImport" in store)

# --- UI placement ------------------------------------------------------------------
check("plus is a Menu", "Menu {" in sources)
check("menu has add-source entry", 'Label("添加软件源", systemImage: "plus")' in sources)
check("menu has host-import entry",
      'Label("导入已添加的源", systemImage: "tray.and.arrow.down")' in sources)
check("no standalone import capsule in header",
      sources.count("导入已添加的源") == 2)  # menu label + alert title
check("scan runs detached", "Task.detached(priority: .userInitiated)" in sources
      and "SourceStore.hostSourceURLsForImport()" in sources)
check("none message", '"暂无可导入的源"' in sources)
check("added message", '"已导入 \\(report.added) 个源"' in sources)
check("all-existing message", "宿主的源都已添加过了" in sources)
check("import guarded against double-tap", "guard !importingHost else { return }" in sources)
check("empty-state hint still points at +",
      "点左上角 + 添加一个 AltSource 源地址" in sources)

# --- 1.0.20 / 1.0.19 regressions -----------------------------------------------------
check("dock bottom padding 12 kept", ".padding(.bottom, 12)" in root_view)
check("dock ignores bottom safe area kept",
      ".ignoresSafeArea(.container, edges: .bottom)" in root_view)
check("coldstart log kept", "coldstart.log" in store)
check("snapshot probe kept", "probeSnapshot" in store)

# --- Mirror model: plist extraction + dedupe counting --------------------------------
# Mirrors sourceURLs(inPlist:) + applyHostImport counting.

def extract_urls(plist_bytes):
    try:
        d = plistlib.loads(plist_bytes)
    except Exception:
        return None
    if not isinstance(d, dict):
        return None
    stored = d.get("LCAltStoreSourceURLs")
    if not isinstance(stored, list) or not all(isinstance(s, str) for s in stored):
        return None
    urls = [s.strip() for s in stored if s.strip()]
    return urls or None


def apply_model(host_urls, existing):
    if host_urls is None:
        return (False, 0, 0, 0, 0)
    added = skipped = invalid = 0
    seen = set(existing)
    for raw in host_urls:
        u = raw.strip()
        if not (u.startswith("https://") or u.startswith("http://")) or "." not in u:
            invalid += 1
        elif u in seen:
            skipped += 1
        else:
            seen.add(u)
            added += 1
    return (True, len(host_urls), added, skipped, invalid)


lc_plist = plistlib.dumps({
    "LCAltStoreSourceURLs": [
        "https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json",
        "https://example.com/apps.json",
        "  ",
    ],
    "unrelated": 42,
})
check("model: LC plist extracts 2 urls", extract_urls(lc_plist) == [
    "https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json",
    "https://example.com/apps.json",
])
check("model: missing key -> None",
      extract_urls(plistlib.dumps({"other": []})) is None)
check("model: empty list -> None",
      extract_urls(plistlib.dumps({"LCAltStoreSourceURLs": []})) is None)
check("model: malformed plist -> None", extract_urls(b"not a plist") is None)
check("model: non-string entries -> None",
      extract_urls(plistlib.dumps({"LCAltStoreSourceURLs": [1, 2]})) is None)

check("model: ZC (no host list) is a no-op",
      apply_model(None, {"https://example.com/apps.json"}) == (False, 0, 0, 0, 0))
check("model: dedupe + invalid counting",
      apply_model(
          ["https://example.com/apps.json", "https://new.example.com/s.json",
           "not-a-url", "https://new.example.com/s.json"],
          {"https://example.com/apps.json"},
      ) == (True, 4, 1, 2, 1))
check("model: all existing",
      apply_model(["https://example.com/apps.json"],
                  {"https://example.com/apps.json"}) == (True, 1, 0, 1, 0))

failed = [name for name, ok in tests if not ok]
print(f"\n{len(tests) - len(failed)}/{len(tests)} passed")
if failed:
    print("FAILED:", ", ".join(failed))
    sys.exit(1)
