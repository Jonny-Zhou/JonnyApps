#!/usr/bin/env python3
"""fixes_133: LC root-cause fix (1.0.32).

Import: runtime classification (isLiveProcess) -> lcUserDefaults
live read -> CFPreferencesCopyAppValue -> plist fallback; last
successful read cached for LiveProcess; AltStoreSourceCache
enumeration distinguishes no-sources from unreadable.
Install: staging moved out of Documents/Inbox into
Documents/SourceBoxStaging (24h retention); LiveProcess uses
loopback -> origin URL -> staging channels; install link via
NSURLComponents with dismiss + 400ms delay; ZIP/BID pre-check;
install.log hand-off trail; guest scan BID prefers
LCOrignalBundleIdentifier.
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
dispatch = open(base + "Dispatch.swift").read()
store = open(base + "SourceStore.swift").read()
sources = open(base + "SourcesView.swift").read()
downloads = open(base + "DownloadsView.swift").read()
pbx = open(os.path.expanduser("~/workspace/SourceBox/SourceBox.xcodeproj/project.pbxproj")).read()

# Version
check("version 1.0.32", "MARKETING_VERSION = 1.0.32;" in pbx)
check("build 36", "CURRENT_PROJECT_VERSION = 36;" in pbx)

# Import channels
check("probe type", "struct HostImportProbe" in store)
check("runtime isLiveProcess probe", 'Selector("isLiveProcess")' in store)
check("lcUserDefaults live read", 'Selector("lcUserDefaults")' in store and "LCAltStoreSourceURLs" in store)
check("cfprefs channel", "CFPreferencesCopyAppValue" in store)
check("plist fallback kept", "sourceURLs(inPreferencesDir" in store)
check("host cache write/read", "host-sources-cache.json" in store and "writeHostSourcesCache" in store and "readHostSourcesCache" in store)
check("source cache witness", "AltStoreSourceCache" in store and "hostHasSourceCache" in store)
check("sandbox probe", "sandbox probe" in store)
check("liveprocess blocked flag", "liveProcessBlocked" in store)
check("import log raw class", "raw class=" in store)
check("sourcesview probe call", "SourceStore.hostImportProbe()" in sources)
check("classic-mode guidance copy", "切到经典模式" in sources)
check("cache copy", "来自上次成功读取的缓存" in sources)

# Install channels
check("staging dir SourceBoxStaging", '"SourceBoxStaging"' in dispatch)
check("no Inbox staging", 'appending(path: "Inbox"' not in dispatch)
check("24h sweep", "sweepStagedIPAs" in dispatch and "24 * 3600" in dispatch)
check("loopback channel A", "channel A loopback" in dispatch and "openHostInstallLink" in dispatch)
check("origin channel B", "channel B origin" in dispatch)
check("staging channel C", "channel C staged" in dispatch)
check("downloadURL threaded", "downloadURL: version.downloadURL" in dispatch and "downloadURL: job.urlString" in downloads)
check("install link components", 'components.host = "install"' in dispatch and "URLQueryItem(name: \"url\"" in dispatch)
check("dismiss + 400ms", "dismissPresentedUI()" in dispatch and ".milliseconds(400)" in dispatch)
check("zip header precheck", "0x50" in dispatch and "verifyIPAForDispatch" in dispatch)
check("bid precheck", "IPAInspector.inspect" in dispatch and "安装包与目标软件不一致" in dispatch)
check("install log", "install.log" in dispatch and "final class InstallLog" in dispatch)
check("classic switch kept", 'components.host = "livecontainer-launch"' in dispatch)
check("scan BID LCOrignal", "LCOrignalBundleIdentifier" in dispatch)
check("classic copy staging name", "SourceBoxStaging 里的" in downloads)
check("no Inbox copy", "Inbox 里的" not in downloads and "Inbox 里的" not in dispatch)

# Regression anchors
check("zeus path intact", "dispatchViaZeus" in dispatch and "sentToZeus" in dispatch)
check("handedToHost outcome", "case handedToHost(container: ContainerKind, classicHostUI: Bool, stagedFileName: String?)" in dispatch)
check("host detection intact", 'hostBundleID == "com.kdt.livecontainer"' in dispatch)

print(f"fixes_133: {passed} passed, {failed} failed")
raise SystemExit(1 if failed else 0)

# 1.0.32 LC root-cause fix (see SourceStore.hostImportProbe / Dispatch.dispatchViaLiveContainer).
