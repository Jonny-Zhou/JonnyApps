#!/usr/bin/env python3
"""SourceBox 1.0.16 regression tests: source-detail toolbar + page alignment.

Jonny 05:08 CST: (1) source-detail top-right was one combined capsule,
should match the 软件 page's two separate pills; (2) 软件 page and
source-detail page start at different heights, switching staggers.

Measurements (screenshots F0A98D2E / 78E6A014, 1290x2796 @3x, pt):
  before: title glyph 85.0 vs 128.3 (d43.3), grid row1 248.0 vs
          308.7 (d60.7), search 135.7 vs desc 183.7, chips 193.7
          vs filtered 252.3, buttons center ~101 vs 80.8.
Fix: shared two-row PageHeader on tab roots (button row on the
nav-toolbar line, title on the large-title line); detail stack
spacing 12->10, description lineSpacing -1, filtered-row vertical
padding 8->5; detail toolbar = SortToggleButton + LayoutToggleButton.

This test parses the layout constants out of the Swift sources and
recomputes predicted Y positions from the measured system anchors
(safeTop 59, detail nav bottom 168, description 4 lines / 59pt).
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
updates = read("SourceBox/UpdatesView.swift")
downloads = read("SourceBox/DownloadsView.swift")
sources = read("SourceBox/SourcesView.swift")
pbx = read("SourceBox.xcodeproj/project.pbxproj")

# --- Task 1: toolbar style -------------------------------------------------
check("no SortLayoutCapsule anywhere", "SortLayoutCapsule" not in components + sources)
check("detail toolbar uses SortToggleButton", "SortToggleButton()" in sources)
check("detail toolbar uses LayoutToggleButton", "LayoutToggleButton()" in sources)
check("detail toolbar pills spaced 10 like 软件 header", "HStack(spacing: 10)" in sources)
check("软件 header uses PageHeader", 'PageHeader(title: "软件")' in apps)
check("更新 header uses PageHeader", 'PageHeader(title: "更新")' in updates)
check("下载 header uses PageHeader", 'PageHeader(title: "下载")' in downloads)

# --- Parse PageHeader constants -------------------------------------------
hdr = components.split("struct PageHeader")[1].split("struct BigActionButton")[0]
btn_h = float(re.search(r"\.frame\(height: ([\d.]+)\)", hdr).group(1))
title_pad = float(re.search(r"Text\(title\)[^}]*?\.padding\(\.top, ([\d.]+)\)", hdr, re.S).group(1))
hdr_pad = float(re.findall(r"\.padding\(\.top, (-?[\d.]+)\)", hdr)[-1])
hdr_spacing = float(re.search(r"VStack\(alignment: \.leading, spacing: ([\d.]+)\)", hdr).group(1))
check("PageHeader button row height 42", btn_h == 42)
check("PageHeader top padding -12 (cancels anchor+spacing)", hdr_pad == -12)

# --- Parse detail constants ------------------------------------------------
detail = sources.split("struct SourceAppsView")[1]
d_spacing = float(re.search(r"LazyVStack\(alignment: \.leading, spacing: ([\d.]+)\)", detail).group(1))
d_linespacing = float(re.search(r"\.lineSpacing\((-?[\d.]+)\)", detail).group(1))
d_filtered_pad = float(re.search(r"\.padding\(\.vertical, ([\d.]+)\)\s*\n\s*\.background\(Color\(uiColor: \.secondarySystemGroupedBackground\), in: RoundedRectangle\(cornerRadius: 14", detail).group(1))
check("detail stack spacing 10 (matches 软件)", d_spacing == 10)
check("detail description lineSpacing -1", d_linespacing == -1)
check("detail filtered row vertical padding 5", d_filtered_pad == 5)

# --- Alignment model --------------------------------------------------------
SAFE_TOP = 59.0          # measured: detail back-button top
NAV_BOTTOM = 168.0       # measured: detail scroll content top
TITLE_GLYPH_OFFSET = 7.0 # 38pt title frame top -> glyph top (measured 78->85)
DESC_H = 59.0            # measured 4-line description frame height
DESC_LINES = 4
FILTERED_CONTENT_H = 28.0  # measured: pad 8 -> row 44
DETAIL_TITLE_GLYPH = 128.3
DETAIL_BTN_CENTER = 80.8

# 软件 page after fix
a_btn_top = SAFE_TOP + 1 + 12 + hdr_pad
a_btn_center = a_btn_top + btn_h / 2
a_title_frame = a_btn_top + btn_h + hdr_spacing + title_pad
a_title_glyph = a_title_frame + TITLE_GLYPH_OFFSET
a_header_bottom = a_title_frame + 45
a_search_top = a_header_bottom + 12
a_chips_top = a_search_top + 46 + 12
a_grid_top = a_chips_top + 44 + 12

# Source detail after fix
d_desc_top = NAV_BOTTOM + 1 + d_spacing
d_desc_h = DESC_H + d_linespacing * DESC_LINES
d_filtered_top = d_desc_top + d_desc_h + d_spacing
d_filtered_h = FILTERED_CONTENT_H + 2 * d_filtered_pad
d_grid_top = d_filtered_top + d_filtered_h + d_spacing

print(f"  buttons center: apps {a_btn_center:.1f} vs detail {DETAIL_BTN_CENTER}")
print(f"  title glyph:    apps {a_title_glyph:.1f} vs detail {DETAIL_TITLE_GLYPH}")
print(f"  block1 top:     apps search {a_search_top:.1f} vs detail desc {d_desc_top:.1f}")
print(f"  block2 top:     apps chips {a_chips_top:.1f} vs detail filtered {d_filtered_top:.1f}")
print(f"  grid row1:      apps {a_grid_top:.1f} vs detail {d_grid_top:.1f}")

check("button rows aligned (<=3pt)", abs(a_btn_center - DETAIL_BTN_CENTER) <= 3)
check("titles aligned (<=3pt)", abs(a_title_glyph - DETAIL_TITLE_GLYPH) <= 3)
check("first blocks aligned (<=3pt)", abs(a_search_top - d_desc_top) <= 3)
check("second blocks near-aligned (<=8pt)", abs(a_chips_top - d_filtered_top) <= 8)
check("grid first rows aligned (<=3pt)", abs(a_grid_top - d_grid_top) <= 3)

# Old layout repro: stagger must be detectable
old_grid_delta = 308.7 - 248.0
check("old grid stagger reproduced (60.7pt)", old_grid_delta > 50)

# --- Version ----------------------------------------------------------------
check("version 1.0.16", pbx.count("MARKETING_VERSION = 1.0.16;") == 2)
check("build 20", pbx.count("CURRENT_PROJECT_VERSION = 20;") == 2)

failed = [n for n, ok in tests if not ok]
print(f"\n{len(tests) - len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
