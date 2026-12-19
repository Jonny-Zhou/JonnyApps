#!/usr/bin/env python3
"""fixes_134: background download handoff (1.0.33).

Root cause: the handoff to the background URLSession was
triggered only by UIApplication.didEnterBackgroundNotification
through an async Task hop. Inside zContainer/LiveContainer the
host app stays foreground when the box window is minimized, so
the app-level signal is unreliable, and the Task hop could lose
the race against process suspension — downloads stopped.

Fix: synchronous handoff from scenePhase .background (plus a
3s-delayed .inactive check and the app-level notification),
wrapped in a background-task assertion; idempotent; every
missing range hands off; background range errors retry in
place; merge runs under an assertion; background progress
publishes from didWriteData.
"""
import os

passed = failed = 0
def check(name, cond):
    global passed, failed
    if cond: passed += 1
    else:
        failed += 1
        print("FAIL:", name)

base = os.path.expanduser("~/workspace/SourceBox/SourceBox/")
engine = open(base + "DownloadEngine.swift").read()
app = open(base + "SourceBoxApp.swift").read()
pbx = open(os.path.expanduser("~/workspace/SourceBox/SourceBox.xcodeproj/project.pbxproj")).read()

# Version
check("version 1.0.33", "MARKETING_VERSION = 1.0.33;" in pbx)
check("build 37", "CURRENT_PROJECT_VERSION = 37;" in pbx)

# Synchronous, assertion-wrapped handoff
check("sync observer", "MainActor.assumeIsolated { self?.handleAppBackground() }" in engine)
check("no async handoff hop", "Task { @MainActor in self?.handOffToBackground() }" not in engine)
check("handoff assertion", 'beginBackgroundTask(withName: "sourcebox-bg-handoff")' in engine)
check("handoff idempotent", "guard !runtime.backgrounded else { continue }" in engine)
check("all ranges hand off", "missing.prefix(8)" not in engine and "for range in missing {" in engine)
check("handoff log", "bg handoff:" in engine)
check("task factory", "func makeBackgroundTask(info: BackgroundTaskInfo, finalURL: URL)" in engine)

# Scene triggers
check("scene background handoff", "phase == .background" in app and "downloads.handleAppBackground()" in app)
check("inactive grace handoff", "phase == .inactive" in app and "phaseMirror" in app)

# Background session behavior
check("bg session identifier", 'background(withIdentifier: "com.jonny.sourcebox.downloads")' in engine)
check("bg retry in place", "retries < 2" in engine and "bg range seg=" in engine)
check("merge assertion", 'beginBackgroundTask(withName: "sourcebox-bg-merge")' in engine)
check("bg progress delegate", "didWriteData bytesWritten" in engine)
check("merge log", "merged \\(data.count) bytes" in engine)

# Foreground return path intact
check("foreground resume intact", "func resumeAfterForeground()" in engine and "pickUpBackgroundManifest()" in engine)
check("reattach intact", "func reattachBackgroundTasks()" in engine)

print(f"{passed} passed, {failed} failed")
raise SystemExit(1 if failed else 0)
