#!/usr/bin/env python3
"""SourceBox 1.0.25 regression tests: copy download link on cards.

Jonny 16:39 CST: long-press on an app card offers 复制下载链接.
Implemented as a native .contextMenu on CatalogRow and
CatalogGridCell (shared by 软件/更新/源详情 pages), copying
bestEntry.latest.downloadURL to the pasteboard with a success
haptic and a brief 已复制下载链接 toast. The capsule keeps its
own context menu (取消下载） — card menu lives on the card body.

Changes asserted below:
- Both card views carry the 复制下载链接 context menu item.
- Copy uses bestEntry.latest.downloadURL, pasteboard + haptic + toast.
- Capsule cancel menu intact; tap-to-detail intact.
- Version 1.0.25 / build 29; slim icon set untouched.
"""
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
tests = []


def check(name, cond):
    tests.append((name, bool(cond)))


apps = (ROOT / "SourceBox/AppsView.swift").read_text()
comps = (ROOT / "SourceBox/Components.swift").read_text()
pbx = (ROOT / "SourceBox.xcodeproj/project.pbxproj").read_text()

check("version 1.0.25", "MARKETING_VERSION = 1.0.25;" in pbx)
check("build 29", "CURRENT_PROJECT_VERSION = 29;" in pbx)
check("copy menu item x2 (row+grid)", apps.count('Label("复制下载链接"') == 2)
check("contextMenu x2", apps.count(".contextMenu {") >= 2)
check("copies latest downloadURL", "bestEntry.latest?.downloadURL" in apps)
check("pasteboard write", "UIPasteboard.general.string = url" in apps)
check("success haptic", "UINotificationFeedbackGenerator" in apps)
check("toast text", "已复制下载链接" in apps)
check("toast auto-hide", "asyncAfter" in apps)
check("tap-to-detail intact", apps.count("onTapGesture { showDetail = true }") == 2)
check("capsule cancel menu intact", "取消下载" in comps)
check("empty URL hides item", "copyableDownloadURL" in apps)

failed = [n for n, ok in tests if not ok]
for n, ok in tests:
    print(("PASS " if ok else "FAIL ") + n)
print(f"{len(tests) - len(failed)}/{len(tests)}")
sys.exit(1 if failed else 0)
