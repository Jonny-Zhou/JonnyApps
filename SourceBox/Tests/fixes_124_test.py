#!/usr/bin/env python3
"""SourceBox 1.0.23 regression tests: icon master compression.

1.0.22 (single-size set) only cut the IPA 3.22MB -> 2.98MB:
Assets.car still held 1,995,672 B because actool stores the
three 1024 master renditions at full entropy cost (~650KB
each for the new shopping-bag art; the pre-1.0.20 flat icon
compressed to a 48KB car). The masters are the size driver,
not the rendition count.

1.0.23 posterizes the masters to 6 bits/channel and
quantizes to a 256-color palette. Measured vs the finalized
art: mean channel diff 1.27 (light) / 1.04 (dark), max 25 on
isolated edge pixels; side-by-side renders at 360px and a
2x zoom on the wordmark are indistinguishable. Palette-
limited pixels compress far better in the car.

Changes asserted below:
- Icon set still 3 universal 1024 entries (light/dark/tinted).
- Masters: 1024x1024, <=256 colors, pinned RGB hashes
  (light 2050bad6b5f8, dark bce5962c0bbe, tinted 73360c228136).
- Version 1.0.23 / build 27.
- 1.0.21 import entry markers intact.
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


def rgb_hash(path):
    from PIL import Image
    return hashlib.sha256(Image.open(path).convert("RGB").tobytes()).hexdigest()[:12]


expected = {
    "AppIcon1024.png": "2050bad6b5f8",
    "AppIcon1024-dark.png": "bce5962c0bbe",
    "AppIcon1024-tinted.png": "73360c228136",
}
for fname, h in expected.items():
    p = ICONSET / fname
    from PIL import Image
    im = Image.open(p).convert("RGB")
    check(f"{fname} 1024x1024", im.size == (1024, 1024))
    check(f"{fname} <=256 colors", len(im.getcolors(maxcolors=1 << 24)) <= 256)
    check(f"{fname} pinned pixels", rgb_hash(p) == h)

pbx = (ROOT / "SourceBox.xcodeproj/project.pbxproj").read_text()
check("marketing version 1.0.23", pbx.count("MARKETING_VERSION = 1.0.23;") == 2)
check("build 27", pbx.count("CURRENT_PROJECT_VERSION = 27;") == 2)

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
