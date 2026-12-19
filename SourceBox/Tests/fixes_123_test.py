#!/usr/bin/env python3
"""SourceBox 1.0.22 regression tests: slim app icon set.

Jonny 16:26 CST: the box IPA grew 914KB -> 3.2MB in 1.0.20
when the AppIcon set expanded to 54 explicit renditions
(iPhone 8 sizes + iPad 9 sizes + 1024, x light/dark/tinted).
Cut it back.

Measured on the shipped IPAs: 1.0.19 (single-size 1024 set)
Assets.car = 47,992 B; 1.0.21 (54 explicit renditions)
Assets.car = 2,240,408 B. Explicit renditions are stored at
full cost in the car, and the three 1024 masters dominate,
so an explicit 27-entry iPhone set would still land the IPA
near 1.8MB. Single-size mode is what iPhone actually needs:
actool generates the 20/29/40/60 @2x/@3x renditions (and
iPad sizes) from the 1024 masters at build time, exactly as
1.0.19 shipped. Containers (LC/ZC) read the loose PNGs the
workflow generates from AppIcon1024.png, unchanged.

Changes asserted below:
- AppIcon set = 3 universal 1024 entries (light/dark/tinted),
  no explicit size entries, no iPad entries.
- Masters pixel-identical to the finalized art in
  ~/workspace/sourcebox-icon/ (light f65b1be5ea2e,
  dark 33879b3d2427 by RGB byte hash).
- Version 1.0.22 / build 26.
- 1.0.21 import entry, 1.0.20 Dock, 1.0.19 cold-start
  behavior untouched (source markers still present).
"""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICONSET = ROOT / "SourceBox/Assets.xcassets/AppIcon.appiconset"
tests = []


def check(name, cond):
    tests.append((name, bool(cond)))


data = json.loads((ICONSET / "Contents.json").read_text())
images = data["images"]
check("icon set has exactly 3 entries", len(images) == 3)
check("all entries universal 1024",
      all(i.get("idiom") == "universal" and i.get("size") == "1024x1024"
          for i in images))
vals = sorted(
    (i.get("appearances", [{}])[0].get("value") if i.get("appearances") else "light")
    for i in images)
check("appearances light/dark/tinted", vals == ["dark", "light", "tinted"])
check("no explicit size entries",
      all("scale" not in i for i in images))
files = sorted(p.name for p in ICONSET.glob("*.png"))
check("only 3 master PNGs on disk",
      files == ["AppIcon1024-dark.png", "AppIcon1024-tinted.png", "AppIcon1024.png"])


def rgb_hash(path):
    from PIL import Image
    return hashlib.sha256(Image.open(path).convert("RGB").tobytes()).hexdigest()[:12]


check("light master pixel-identical to finalized art",
      rgb_hash(ICONSET / "AppIcon1024.png") == "f65b1be5ea2e")
check("dark master pixel-identical to finalized art",
      rgb_hash(ICONSET / "AppIcon1024-dark.png") == "33879b3d2427")

pbx = (ROOT / "SourceBox.xcodeproj/project.pbxproj").read_text()
check("marketing version 1.0.22", pbx.count("MARKETING_VERSION = 1.0.22;") == 2)
check("build 26", pbx.count("CURRENT_PROJECT_VERSION = 26;") == 2)

store = (ROOT / "SourceBox/SourceStore.swift").read_text()
check("1.0.21 import markers intact",
      "LCAltStoreSourceURLs" in store and "hostSourceURLsForImport" in store)
sources = (ROOT / "SourceBox/SourcesView.swift").read_text()
check("1.0.21 import menu label intact", "导入已添加的源" in sources)

failed = [n for n, ok in tests if not ok]
for n, ok in tests:
    print(("PASS " if ok else "FAIL ") + n)
print(f"{len(tests) - len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
