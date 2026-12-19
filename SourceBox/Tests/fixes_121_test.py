#!/usr/bin/env python3
"""SourceBox 1.0.20 regression tests: new app icon + lower Dock.

Jonny 16:07 CST: icon finalized (Apple Store bag style, box
glyph + SourceBox word; light/dark pair). Jonny 15:53 CST:
the Dock bar still sits too high — move it down further.

Changes asserted below:
- AppIcon becomes a full size set: iPhone + iPad sizes, each
  in default (light) / dark / tinted appearances, plus the
  1024 marketing icon in all three appearances (54 entries,
  same shape as MimicStore 0.3.32). AppIcon1024.png stays the
  light master the build workflow derives loose PNGs and the
  source iconURL image from.
- Dock: bottom edge moves from safe-area bottom + 2pt
  (~36pt above the physical bottom on Face ID iPhones) to
  12pt above the physical bottom via ignoresSafeArea —
  a net 24pt downward move. Page bottom padding drops
  102 -> 78 on all four tab pages so the last row keeps the
  same clearance above the lowered dock.
- 1.0.19 cold-start behavior (per-source incremental
  publish, snapshot probe, coldstart.log) is untouched.
"""
import json
import sys
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
tests = []


def check(name, cond):
    tests.append((name, cond))
    print(("PASS " if cond else "FAIL ") + name)


def read(rel):
    return (ROOT / rel).read_text()


root_view = read("SourceBox/RootView.swift")
apps = read("SourceBox/AppsView.swift")
sources = read("SourceBox/SourcesView.swift")
updates = read("SourceBox/UpdatesView.swift")
downloads = read("SourceBox/DownloadsView.swift")
store = read("SourceBox/SourceStore.swift")
pbx = read("SourceBox.xcodeproj/project.pbxproj")
workflow = read(".github/workflows/build-sourcebox.yml")

# --- Version -----------------------------------------------------------------
check("version 1.0.20", "MARKETING_VERSION = 1.0.20;" in pbx)
check("build 24", "CURRENT_PROJECT_VERSION = 24;" in pbx)
check("no stale 1.0.19", "MARKETING_VERSION = 1.0.19;" not in pbx)

# --- Dock position -------------------------------------------------------------
check("dock bottom padding 12", ".padding(.bottom, 12)" in root_view)
check("dock ignores bottom safe area",
      ".ignoresSafeArea(.container, edges: .bottom)" in root_view)
check("old dock padding 2 gone", ".padding(.bottom, 2)" not in root_view)
for name, text in [("apps", apps), ("sources", sources),
                   ("updates", updates), ("downloads", downloads)]:
    check(f"{name} page bottom padding 78", ".padding(.bottom, 78)" in text)
    check(f"{name} page old padding 102 gone", ".padding(.bottom, 102)" not in text)

# Geometry model: Face ID iPhone bottom safe-area inset is 34pt.
SAFE_AREA_BOTTOM = 34
old_bottom_edge = SAFE_AREA_BOTTOM + 2      # 1.0.19: padding 2 inside safe area
new_bottom_edge = 12                        # 1.0.20: padding 12 from physical bottom
net_down = old_bottom_edge - new_bottom_edge
print(f"model: dock bottom edge {old_bottom_edge}pt -> {new_bottom_edge}pt (net down {net_down}pt)")
check("model: net dock move is 24pt down", net_down == 24)
check("model: page padding delta matches dock move", 102 - 78 == net_down)
check("model: dock still clears home indicator zone", new_bottom_edge >= 8)

# --- Icon set ------------------------------------------------------------------
iconset = ROOT / "SourceBox/Assets.xcassets/AppIcon.appiconset"
contents = json.loads((iconset / "Contents.json").read_text())
entries = contents["images"]
check("icon entries == 54", len(entries) == 54)

appearances = {"default": 0, "dark": 0, "tinted": 0}
missing = []
wrong_size = []
for e in entries:
    apps_list = e.get("appearances") or []
    value = apps_list[0]["value"] if apps_list else "default"
    appearances[value] = appearances.get(value, 0) + 1
    f = iconset / e["filename"]
    if not f.exists():
        missing.append(e["filename"])
        continue
    want = round(float(e["size"].split("x")[0]) * int(e["scale"][0]) if "scale" in e else 1024)
    with Image.open(f) as im:
        if im.size != (want, want):
            wrong_size.append((e["filename"], im.size, want))
        if im.mode not in ("RGB", "RGBA"):
            wrong_size.append((e["filename"], im.mode, "RGB/RGBA"))
check("icon appearances balanced 18/18/18",
      appearances == {"default": 18, "dark": 18, "tinted": 18})
check("no missing icon files", not missing)
check("all icon files correct pixel size", not wrong_size)
if missing:
    print("missing:", missing)
if wrong_size:
    print("wrong size:", wrong_size)

marketing = [e for e in entries if e["size"] == "1024x1024"]
check("marketing icon in 3 appearances", len(marketing) == 3)
check("marketing default is AppIcon1024.png (workflow master)",
      any(e["filename"] == "AppIcon1024.png" and "appearances" not in e for e in marketing))

# Master files must pixel-match Jonny's finalized artwork.
def pixels(path):
    with Image.open(path) as im:
        return list(im.convert("RGB").resize((64, 64)).getdata())

final_light = Path("/home/hatch/workspace/sourcebox-icon/SourceBox-icon-light-1024.png")
final_dark = Path("/home/hatch/workspace/sourcebox-icon/SourceBox-icon-dark-1024.png")
check("light master matches finalized artwork",
      pixels(iconset / "AppIcon1024.png") == pixels(final_light))
check("dark master matches finalized artwork",
      pixels(iconset / "AppIcon1024-dark.png") == pixels(final_dark))

# --- 1.0.19 cold start preserved -------------------------------------------------
check("cold start log kept", "enum ColdStartLog" in store)
check("per-source incremental publish kept", "for await item in group" in store)
check("snapshot probe kept", "snapshot probe" in store)
check("firstPaintReady kept", "firstPaintReady" in store)
check("first-paint prefetch 48 kept", "result.prefix(48)" in apps)
check("search slot 46pt kept", ".frame(height: 46)" in apps)
check("chip slot 42pt kept", ".frame(height: 42)" in apps)

# --- Publish pipeline --------------------------------------------------------------
check("permissions gate in workflow",
      '"appPermissions": permissions' in workflow and 'app["appPermissions"] = permissions' in workflow)
check("workflow derives loose icons from AppIcon1024.png",
      "AppIcon.appiconset/AppIcon1024.png" in workflow)
check("workflow publishes sourcebox-icon.png",
      "cp ../SourceBox/SourceBox/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png sourcebox-icon.png" in workflow)

failed = [n for n, ok in tests if not ok]
print(f"\n{len(tests) - len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
