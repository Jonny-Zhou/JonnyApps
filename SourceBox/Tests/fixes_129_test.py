#!/usr/bin/env python3
"""SourceBox 1.0.28 regression tests: card menu + installed-version truth.

Three Jonny items (2026-12-19 17:04–17:06 CST):
1. App card long-press menu becomes three items: 打开应用
   (installed only, host launch link), 复制链接 (download URL
   exists), 卸载应用 in red (installed only, confirmation
   first; zContainer via a Zeus "uninstall" request,
   LiveContainer via guest-file deletion mirroring the host).
   Capsule behaviors unchanged.
2. After self-updating to 1.0.27 the box still offered
   1.0.26 → 1.0.27 and 下载 said 已安装 1.0.26: the box's own
   installed version now always comes from Bundle.main, the
   entry is seeded at init, and a version change forces an
   installed rescan on launch.
3. Audit widened to ALL apps: the scan merge let the host
   manifest's version override the just-read bundle
   Info.plist version, so any app whose manifest lagged an
   install showed a phantom update. The scanned bundle is
   now the version authority; the manifest only fills gaps.
   Rescan triggers: launch, foreground, install completion
   (recordDispatch force + verify poll until the scanned
   version matches the dispatched one).

The mirror below re-implements the scan merge + update
classification and asserts the regression case: install a
newer version → the update entry disappears with no manual
refresh.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
tests = []


def check(name, cond):
    tests.append((name, bool(cond)))


apps = (ROOT / "SourceBox/AppsView.swift").read_text()
store = (ROOT / "SourceBox/SourceStore.swift").read_text()
dispatch = (ROOT / "SourceBox/Dispatch.swift").read_text()
components = (ROOT / "SourceBox/Components.swift").read_text()
app = (ROOT / "SourceBox/SourceBoxApp.swift").read_text()
pbx = (ROOT / "SourceBox.xcodeproj/project.pbxproj").read_text()

check("version 1.0.28", "MARKETING_VERSION = 1.0.28;" in pbx)
check("build 32", "CURRENT_PROJECT_VERSION = 32;" in pbx)

# --- Card menu (three items, contextual) ---
check("shared card menu", "struct AppCardMenu: View" in apps)
check("open item", 'Label("打开应用", systemImage: "arrow.up.forward.app")' in apps)
check("copy item renamed", 'Label("复制链接", systemImage: "doc.on.doc")' in apps)
check("uninstall item destructive", 'Button(role: .destructive)' in apps and 'Label("卸载应用", systemImage: "trash")' in apps)
check("open needs folder", "installed.folder != nil" in apps)
check("copy needs URL", "entry.bestEntry.latest?.downloadURL" in apps)
check("uninstall needs installed", "if let installed = store.installedApp(for: entry) {" in apps)
check("both cards use menu", apps.count("AppCardMenu(entry: entry") == 2)
check("uninstall confirmation", "confirmationDialog(" in apps and "将删除该应用及其数据，此操作不可撤销。" in apps)
check("uninstall rescan after", "store.refreshInstalled(force: true)" in apps)
check("capsule long-press untouched", "取消下载" in components)

# --- Open / uninstall routes ---
check("launch link host", '"livecontainer-launch"' in dispatch)
check("launch bundle-name folder", 'URLQueryItem(name: "bundle-name", value: folder)' in dispatch)
check("zeus uninstall kind", 'kind: "uninstall"' in dispatch)
check("uninstall deletingData", "deletingData: true" in dispatch)
check("uninstall result completed", 'result.outcome == "completed"' in dispatch)
check("old host update prompt", "当前 zContainer 版本不支持盒子卸载" in dispatch)
check("LC guest-file route", "uninstallViaGuestFiles" in dispatch)
check("LC containers from LCAppInfo", '"LCContainers"' in dispatch and '"LCDataUUID"' in dispatch)
check("LC fail-closed BID check", 'info["CFBundleIdentifier"] as? String == app.bundleIdentifier' in dispatch)
check("LC container name guard", 'name != ".."' in dispatch)
check("guest folder helper shared", "guestApplicationsFolder()" in dispatch)

# --- Own-version truth ---
check("own BID from Bundle.main", "Bundle.main.bundleIdentifier" in store)
check("own version from Bundle.main", 'info?["CFBundleShortVersionString"]' in store)
check("own entry seeded at init", "installed[Self.ownBundleID] = Self.ownInstalledApp(existing: nil)" in store)
check("scan override own entry", "apps[Self.ownBundleID] = Self.ownInstalledApp(existing: apps[Self.ownBundleID])" in store)
check("version-change rescan", "rescanInstalledIfOwnVersionChanged()" in store and "sourcebox.lastOwnVersion" in store)

# --- All-apps scan truth ---
check("scanned version wins", "version: scanned.version ?? app.version" in dispatch)
check("scanned build wins", "build: scanned.build ?? app.build" in dispatch)
check("manifest no longer overrides", "version: app.version ?? scanned.version" not in dispatch)
check("scan reads plist fresh", "PropertyListSerialization.propertyList" in dispatch)
check("launch rescan", "refreshInstalled()" in store)
check("foreground rescan", "store.refreshInstalled()" in app)
check("install completion force rescan", "refreshInstalled(force: true)" in store)
check("verify poll waits for version", "current.version == expected" in store)
check("update classification uses installed", "VersionCompare.isNewer(version: best.version" in store)

# --- Icon revalidation anchors (1.0.27, must not regress) ---
check("icon revalidation intact", "revalidateTTL: TimeInterval = 24 * 60 * 60" in components)
check("icon refresh hook intact", "revalidateIcons(afterRefreshing:" in store)

# --- Regression mirror: install newer -> update disappears -------------
def merge_version(scanned, manifest):
    """Mirror of scanInstalledApps enrichment: scanned wins."""
    return scanned if scanned is not None else manifest


def has_update(installed_version, latest_version):
    def key(v):
        return tuple(int(p) if p.isdigit() else 0 for p in v.split("."))
    return key(latest_version) > key(installed_version)


# The bug: app updated 1.0.26 -> 1.0.27; bundle plist reads
# 1.0.27, manifest still says 1.0.26, source latest is 1.0.27.
installed = merge_version("1.0.27", "1.0.26")
check("regression: scanned 1.0.27 beats stale manifest", installed == "1.0.27")
check("regression: update entry disappears", not has_update(installed, "1.0.27"))
# Old rule would have kept the phantom update:
check("regression: old rule reproduced the bug", has_update("1.0.26", "1.0.27"))
# Genuine update still shows:
check("mirror: real update still offered", has_update(merge_version("1.0.26", "1.0.26"), "1.0.27"))
# Manifest fills only when the bundle plist didn't parse:
check("mirror: manifest fills missing scan version", merge_version(None, "2.0.0") == "2.0.0")
check("mirror: manifest-only app up to date", not has_update(merge_version(None, "2.0.0"), "2.0.0"))
# Own BID: Bundle.main wins over every scan source.
def own_version(bundle_main, scanned, manifest, record):
    return bundle_main
check("mirror: own version is Bundle.main", own_version("1.0.28", "1.0.27", "1.0.26", "1.0.26") == "1.0.28")
check("mirror: own phantom update gone", not has_update(own_version("1.0.28", "1.0.27", "1.0.26", "1.0.26"), "1.0.28"))

failed = [n for n, ok in tests if not ok]
for n, ok in tests:
    print(("PASS " if ok else "FAIL ") + n)
print(f"{len(tests) - len(failed)}/{len(tests)}")
sys.exit(1 if failed else 0)
