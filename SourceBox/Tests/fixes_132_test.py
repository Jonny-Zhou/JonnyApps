#!/usr/bin/env python3
"""fixes_132: LiveContainer install compatibility (1.0.31).

Static checks: host detection (host bundle / Zeus manifest /
guest markers), LC hand-off (stage to host Inbox, LiveProcess
install link, classic switch to host UI), self-update on LC,
host-named copy, installed-version completion polling, and the
ZC Zeus path unchanged.
"""
import os, sys

passed = failed = 0
def check(name, cond):
    global passed, failed
    if cond: passed += 1
    else:
        failed += 1
        print("FAIL:", name)

base = os.path.expanduser("~/workspace/SourceBox/SourceBox/")
dispatch = open(base + "Dispatch.swift").read()
downloads = open(base + "DownloadsView.swift").read()
components = open(base + "Components.swift").read()

# Host detection
check("host kind enum", "enum HostKind" in dispatch and "case liveContainer" in dispatch and "case standalone" in dispatch)
check("detect from argv0 host bundle", 'ProcessInfo.processInfo.arguments.first' in dispatch and '".app/"' in dispatch)
check("host BID zContainer", 'hostBundleID == "app.reiko.zcontainer"' in dispatch)
check("host BID liveContainer", 'hostBundleID == "com.kdt.livecontainer"' in dispatch)
check("zeus manifest confirms ZC", "zeusManifestExists" in dispatch)
check("host home from HOME_PATH env", 'key.hasSuffix("HOME_PATH")' in dispatch)
check("liveprocess from appex argv0", 'argv0.contains(".appex/")' in dispatch)
check("preferred container host-based", "switch hostInfo.kind" in dispatch)
check("host display name LC", 'case .liveContainer: return "LiveContainer"' in dispatch)

# LC hand-off
check("handedToHost outcome", "case handedToHost(container: ContainerKind, classicHostUI: Bool, stagedFileName: String?)" in dispatch)
check("stage to host Inbox", '"Inbox"' in dispatch and "stageIPAForHost" in dispatch)
check("staged size verified", "sourceSize == stagedSize" in dispatch)
check("liveprocess install link", 'components.host = "install"' in dispatch)
check("classic switch to host UI", '"livecontainer-launch"' in dispatch and 'URLQueryItem(name: "bundle-name", value: "ui")' in dispatch)
check("willHandOff before classic switch", "willHandOff?(staged.fileName)" in dispatch)
check("LC dispatch used for LC container", "dispatchViaLiveContainer" in dispatch)
check("old guest file-url install gone", "livecontainer://install?url=" not in dispatch)

# Self-update
self_fn = dispatch[dispatch.index("func dispatchSelfUpdate"):dispatch.index("private func dispatchViaLiveContainer")]
check("self-update LC route", "case .liveContainer:" in self_fn and "dispatchViaLiveContainer" in self_fn)
check("self-update standalone copy names both", "请在 LiveContainer 或 zContainer 里打开盒子" in self_fn)
check("self-update ZC zeus kept", "selfUpdate: true" in self_fn)
check("no zContainer-only self-update gate", "自更新需要 zContainer 宿主完成" not in dispatch)

# Copy names the actual host
check("LC failure copy names LiveContainer", "未能把安装包交给 LiveContainer" in dispatch)
check("LC open failure copy", "无法打开 LiveContainer" in dispatch)
check("coordinator self message host-aware", '"正在交给 \\(hostName) 更新盒子…"' in downloads)
check("coordinator classic message", "classicHandOffMessage" in downloads and "从文件安装" in downloads)
check("timeout copy host-aware", "等待 \\(hostName) 完成安装超时" in downloads)
check("UDID copy host-aware", "hostInfo.kind == .zContainer" in components)

# Completion detection: poll installed version for LC hand-off
check("handedToHost waits for result", downloads.count("case .handedToHost") >= 3)
check("LC poll branch on missing zeus id", "LiveContainer hand-off (no Zeus result channel)" in downloads)
check("installed version match helper", "func installedMatches" in downloads and "installed.origin != .record" in downloads)
check("LC success records LiveContainer", 'container: "LiveContainer"' in downloads)
check("poll refreshes installed scan", "store.refreshInstalled()" in downloads)

# ZC path unchanged
check("zeus dispatch kept", "func dispatchViaZeus" in dispatch and "zcontainer://zeus-request?id=" in dispatch)
check("zeus result poll kept", "func zeusResult" in dispatch)
check("local server fallback kept", "dispatchViaLocalServer" in dispatch)

pbx = open(os.path.expanduser("~/workspace/SourceBox/SourceBox.xcodeproj/project.pbxproj")).read()
check("version 1.0.31", pbx.count("MARKETING_VERSION = 1.0.31;") == 2)
check("build 35", pbx.count("CURRENT_PROJECT_VERSION = 35;") == 2)

print(f"fixes_132: {passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
