#!/usr/bin/env python3
"""SourceBox 1.0.15 regression tests: download-failure visibility.

Bug (Jonny 04:09 CST): a failed download (WrtHub HTTP 404) only
showed on the 下载 page; on 软件/更新 the capsule silently reverted
to 安装/更新. Root cause: installState only surfaced *install*
failures (completed + dispatch failed), never download failures
(job.state == .failed).

Fix: AppInstallState.downloadFailed(message:) fed by
DownloadEngine.failedDownloadJob; red '失败 · 重试' capsule on all
pages; tap resumes the failed job; reason text shown in
rows/cells/detail/updates. Installed-at-latest still wins over a
stale failure record.
"""
import sys

tests = []

def check(name, cond):
    tests.append((name, cond))
    print(("PASS " if cond else "FAIL ") + name)

def install_state(jobs, installed_version, latest_version, locked=False):
    """Mirror of SourceStore.installState decision order (1.0.15)."""
    for j in jobs:
        if j["state"] in ("downloading", "queued", "paused"):
            return j["state"]
    for j in jobs:
        if j["state"] == "completed" and j["dispatch"] in ("dispatching", "waitingResult"):
            return "installing"
    if locked:
        return "locked"
    installed_at_latest = installed_version == latest_version and installed_version is not None
    if not installed_at_latest:
        for j in jobs:
            if j["state"] == "failed" and j["version"] == latest_version:
                return ("downloadFailed", j["error"])
        for j in jobs:
            if j["state"] == "completed" and j["dispatch"] == "failed" and j["version"] == latest_version:
                return ("installFailed", j["dispatchMessage"])
    if installed_version is None:
        return "notInstalled"
    return "updateAvailable" if latest_version != installed_version else "installed"

def old_install_state(jobs, installed_version, latest_version, locked=False):
    """1.0.14 behavior: download failures invisible."""
    for j in jobs:
        if j["state"] in ("downloading", "queued", "paused"):
            return j["state"]
    if locked:
        return "locked"
    if installed_version is None:
        return "notInstalled"
    return "updateAvailable" if latest_version != installed_version else "installed"

wrt = {"state": "failed", "version": "3.8", "error": "HTTP 404：文件不存在或已被删除",
       "dispatch": "notDispatched", "dispatchMessage": None}

# Bug repro: old logic hides the 404 behind 安装.
check("old logic hides download failure (bug repro)",
      old_install_state([wrt], None, "3.8") == "notInstalled")

# New logic: failure surfaces with reason, on not-installed apps.
s = install_state([wrt], None, "3.8")
check("download failure surfaces", s[0] == "downloadFailed")
check("failure reason carried", "404" in s[1])

# Update page case: older version installed, update download failed.
s = install_state([wrt], "3.7", "3.8")
check("update download failure surfaces over 更新", s[0] == "downloadFailed")

# Installed at latest wins over stale failure (success flip).
check("installed-at-latest wins over stale failure",
      install_state([wrt], "3.8", "3.8") == "installed")

# Failure for an older version does not pin the new version's capsule.
old_fail = dict(wrt, version="3.7")
check("stale-version failure does not surface",
      install_state([old_fail], None, "3.8") == "notInstalled")

# Active transfer still wins over an old failure record.
active = {"state": "downloading", "version": "3.8", "error": None,
          "dispatch": "notDispatched", "dispatchMessage": None}
check("active transfer wins over failure", install_state([active, wrt], None, "3.8") == "downloading")

# Install failure path unchanged.
inst_fail = {"state": "completed", "version": "3.8", "error": None,
             "dispatch": "failed", "dispatchMessage": "zContainer 未完成安装"}
s = install_state([inst_fail], None, "3.8")
check("install failure still surfaces", s[0] == "installFailed" and "未完成" in s[1])

# Installing phase still wins over failure records.
installing = {"state": "completed", "version": "3.8", "error": None,
              "dispatch": "waitingResult", "dispatchMessage": None}
check("installing wins over failure", install_state([installing, wrt], None, "3.8") == "installing")

# Locked still wins (failure unreachable while locked).
check("locked wins", install_state([wrt], None, "3.8", locked=True) == "locked")

# No jobs at all: plain states unchanged.
check("no jobs -> notInstalled", install_state([], None, "3.8") == "notInstalled")
check("no jobs -> updateAvailable", install_state([], "3.7", "3.8") == "updateAvailable")
check("no jobs -> installed", install_state([], "3.8", "3.8") == "installed")

failed = [n for n, c in tests if not c]
print(f"\nfixes_116: {len(tests)-len(failed)}/{len(tests)} passed")
sys.exit(1 if failed else 0)
