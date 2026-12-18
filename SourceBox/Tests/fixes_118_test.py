#!/usr/bin/env python3
"""SourceBox 1.0.17 regression tests: Dock position + page alignment v2.

Jonny 05:53 CST (screenshot 65336DA7): (1) Dock sits too high, move
it down; (2) 软件 page vs source-detail page still stagger after
1.0.16.

Pixel measurements (1290x2796 @3x, pt; band scans at x=450px):
  软件 1.0.16: title glyph 127.7, search 178.7-224.7 (46.0),
    chips 236.7-278.7 (42.0), card1 290.7, dock 819.7-888.0.
  源详情 1.0.15: title glyph 124.7, desc line1 179.7 (frame ~177.7,
    3 lines = 62.6), filtered 252.3-296.3 (44.0), card1 308.3.
  1.0.16 detail predicted: title -3.0, block1 -3.0, block2 +8.7,
    card1 +2.7 vs 软件 — the 8.7pt second-block jump is the stagger
    Jonny still sees. Root cause: 1.0.16 aligned only the first
    card row by compressing, leaving the middle block floating.

Fix: fixed-height slots on both pages — 软件 search 46 / chips 42
(explicit frames), detail description slot 46 / filtered slot 42
with 12pt gaps; detail stack spacing 12 + 1pt top pad; PageHeader
title glyph raised 3pt (top pad 7->4, bottom pad +3 keeps header
height) to match the system large title. Dock bottom padding
10 -> 2, page bottom clearances 110 -> 102.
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


components = read("SourceBox/Components.swift")
apps = read("SourceBox/AppsView.swift")
sources = read("SourceBox/SourcesView.swift")
root_view = read("SourceBox/RootView.swift")
updates = read("SourceBox/UpdatesView.swift")
downloads = read("SourceBox/DownloadsView.swift")
pbx = read("SourceBox.xcodeproj/project.pbxproj")

# --- Dock -------------------------------------------------------------------
dock_pad = float(re.search(r"GlassDock\(tab:.*?\.padding\(\.bottom, ([\d.]+)\)", root_view, re.S).group(1))
check("dock bottom padding 2 (was 10)", dock_pad == 2)
for name, text in [("apps", apps), ("updates", updates), ("downloads", downloads)]:
    check(f"{name} bottom clearance 102", ".padding(.bottom, 102)" in text)
check("sources root clearance 102", ".frame(height: 102)" in sources)
check("detail bottom clearance 102", sources.count(".padding(.bottom, 102)") >= 1)
check("no stale 110 clearances", "110" not in apps + updates + downloads and ".frame(height: 110)" not in sources)

# --- Parse PageHeader constants ---------------------------------------------
hdr = components.split("struct PageHeader")[1].split("struct BigActionButton")[0]
btn_h = float(re.search(r"\.frame\(height: ([\d.]+)\)", hdr).group(1))
title_pad = float(re.search(r"Text\(title\)[^}]*?\.padding\(\.top, ([\d.]+)\)", hdr, re.S).group(1))
title_bottom = float(re.search(r"Text\(title\)[^}]*?\.padding\(\.bottom, ([\d.]+)\)", hdr, re.S).group(1))
hdr_pad = float(re.findall(r"\.padding\(\.top, (-?[\d.]+)\)", hdr)[-1])
hdr_spacing = float(re.search(r"VStack\(alignment: \.leading, spacing: ([\d.]+)\)", hdr).group(1))
check("PageHeader button row height 42", btn_h == 42)
check("PageHeader title top pad 4 (glyph raised 3pt)", title_pad == 4)
check("PageHeader title bottom pad 3 (header height kept)", title_bottom == 3)
check("PageHeader top padding -12", hdr_pad == -12)

# --- Parse 软件 constants ------------------------------------------------------
search_h = float(re.search(r"private var searchField.*?\.frame\(height: ([\d.]+)\)", apps, re.S).group(1))
chips_h = float(re.search(r"private var filterChips.*?\.frame\(height: ([\d.]+)\)", apps, re.S).group(1))
apps_spacing = float(re.search(r"VStack\(alignment: \.leading, spacing: ([\d.]+)\)", apps).group(1))
check("search field fixed height 46", search_h == 46)
check("chips bar fixed height 42", chips_h == 42)
check("apps stack spacing 12", apps_spacing == 12)

# --- Parse detail constants ---------------------------------------------------
detail = sources.split("struct SourceAppsView")[1]
d_spacing = float(re.search(r"LazyVStack\(alignment: \.leading, spacing: ([\d.]+)\)", detail).group(1))
d_top_pad = float(re.search(r"\.padding\(\.top, ([\d.]+)\)\s*\n\s*\.padding\(\.horizontal, 16\)", detail).group(1))
desc_slot = float(re.search(r"minHeight: expanded \? 100 : ([\d.]+)", detail).group(1))
filtered_slot = float(re.search(r"\.frame\(height: ([\d.]+)\)\s*\n\s*\.background\(Color\(uiColor: \.secondarySystemGroupedBackground\), in: RoundedRectangle\(cornerRadius: 14", detail).group(1))
check("detail stack spacing 12", d_spacing == 12)
check("detail top pad 1", d_top_pad == 1)
check("description slot 46 (= search height)", desc_slot == search_h)
check("filtered slot 42 (= chips height)", filtered_slot == chips_h)
check("description truncates at 2 lines", "lineLimit(expanded ? 4 : 2)" in detail)
check("description full-text sheet present", "showDescription" in detail and "源简介" in detail)
check("empty description keeps slot height", "Color.clear.frame(height: 46)" in detail)

# --- Alignment model ------------------------------------------------------------
SAFE_TOP = 59.0
NAV_BOTTOM = 164.7       # derived: desc frame top 177.7 - anchor 1 - spacing 12
GLYPH_OFFSET = 6.7       # 38pt title frame top -> glyph top (measured)
DETAIL_TITLE_GLYPH = 124.7
DETAIL_BTN_CENTER = 80.6

# 软件 page
a_btn_top = SAFE_TOP + 1 + apps_spacing + hdr_pad
a_btn_center = a_btn_top + btn_h / 2
a_title_frame = a_btn_top + btn_h + hdr_spacing + title_pad
a_title_glyph = a_title_frame + GLYPH_OFFSET
a_search_top = a_title_frame + 45 + title_bottom + apps_spacing
a_chips_top = a_search_top + search_h + apps_spacing
a_grid_top = a_chips_top + chips_h + apps_spacing

# Source detail
d_desc_top = NAV_BOTTOM + d_top_pad + 1 + d_spacing
d_filtered_top = d_desc_top + desc_slot + d_spacing
d_grid_top = d_filtered_top + filtered_slot + d_spacing

print(f"  buttons center: apps {a_btn_center:.1f} vs detail {DETAIL_BTN_CENTER}")
print(f"  title glyph:    apps {a_title_glyph:.1f} vs detail {DETAIL_TITLE_GLYPH}")
print(f"  block1 top:     apps {a_search_top:.1f} vs detail {d_desc_top:.1f}")
print(f"  block2 top:     apps {a_chips_top:.1f} vs detail {d_filtered_top:.1f}")
print(f"  grid row1:      apps {a_grid_top:.1f} vs detail {d_grid_top:.1f}")
print(f"  dock bottom:    888.0 -> {888.0 + (10 - dock_pad):.1f} (safe edge 898)")

check("button rows aligned (<=1.5pt)", abs(a_btn_center - DETAIL_BTN_CENTER) <= 1.5)
check("titles aligned (<=1.5pt)", abs(a_title_glyph - DETAIL_TITLE_GLYPH) <= 1.5)
check("first blocks aligned (<=1.5pt)", abs(a_search_top - d_desc_top) <= 1.5)
check("second blocks aligned (<=1.5pt)", abs(a_chips_top - d_filtered_top) <= 1.5)
check("grid first rows aligned (<=1.5pt)", abs(a_grid_top - d_grid_top) <= 1.5)
check("dock moved down 8pt, still inside safe area", dock_pad == 2 and 888.0 + 8 < 898)

# 1.0.16 stagger repro: block2 delta must be detectable in the old model
old_d_filtered = (NAV_BOTTOM + 1 + 10) + 59.7 + 10   # spacing 10, desc 3 lines @19.9
old_delta = old_d_filtered - 236.7
check("1.0.16 block2 stagger reproduced (>5pt)", old_delta > 5)

# --- Version ---------------------------------------------------------------------
check("version 1.0.17", pbx.count("MARKETING_VERSION = 1.0.17;") == 2)
check("build 21", pbx.count("CURRENT_PROJECT_VERSION = 21;") == 2)

failed = [n for n, ok in tests if not ok]
print(f"\n{len(tests) - len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
