#!/usr/bin/env python3
"""SourceBox 1.0.12 installed-state scan matrix (logic mirror).

Mirrors ContainerBridge.scanInstalledApps precedence:
1. Guest bundle scan = presence ground truth. Manifest-only apps
   count only when their bundle folder still exists on disk;
   a stale manifest cannot resurrect an uninstalled app.
2. Manifest alone (no scan) = authority, incl. withheld BIDs.
3. Dispatch records bridge only: 120s with authority, 24h
   without; contradicted records are pruned, never resurrect.
"""

GRACE = 120
NO_SOURCE_BRIDGE = 24 * 3600


def scan(guest, zeus, records, now=1_000_000):
    """guest: (apps:set, folders:set) | None
       zeus: (apps:dict bid->folder, withheld:set) | None
       records: dict bid->(succeeded, finished_at)"""
    result = set()
    dropped = []
    if guest is not None:
        g_apps, g_folders = guest
        result |= g_apps
        if zeus is not None:
            z_apps, _ = zeus
            for bid, folder in z_apps.items():
                if bid in result:
                    continue
                if folder is not None and folder in g_folders:
                    result.add(bid)
                else:
                    dropped.append(bid)
    elif zeus is not None:
        z_apps, withheld = zeus
        result |= set(z_apps) | withheld

    authoritative = guest is not None or zeus is not None
    contradicted = []
    for bid, (succeeded, finished) in records.items():
        if not succeeded or bid in result:
            continue
        age = now - finished
        if authoritative:
            if age <= GRACE:
                result.add(bid)
            else:
                contradicted.append(bid)
        elif age <= NO_SOURCE_BRIDGE:
            result.add(bid)
    return result, authoritative, contradicted, dropped


def test_stale_manifest_cannot_resurrect():
    # Jonny's device case: Andarium uninstalled (bundle gone),
    # manifest still lists it, old record exists.
    guest = ({"com.jonny.sourcebox"}, {"SourceBox.app"})
    zeus = ({"com.imxieyi.andarium": "Andarium.app",
             "com.jonny.sourcebox": "SourceBox.app"}, set())
    records = {"com.imxieyi.andarium": (True, 1_000_000 - 3600)}
    result, auth, contradicted, dropped = scan(guest, zeus, records)
    assert "com.imxieyi.andarium" not in result, result
    assert dropped == ["com.imxieyi.andarium"]
    assert contradicted == ["com.imxieyi.andarium"]
    assert auth


def test_unparseable_bundle_covered_by_manifest_folder():
    guest = (set(), {"Weird.app"})  # folder present, plist failed
    zeus = ({"com.example.weird": "Weird.app"}, set())
    result, _, _, dropped = scan(guest, zeus, {})
    assert "com.example.weird" in result
    assert not dropped


def test_manifest_only_mode_withheld_counts():
    zeus = ({"a.b": "A.app"}, {"c.d"})
    result, auth, _, _ = scan(None, zeus, {})
    assert result == {"a.b", "c.d"} and auth


def test_no_source_record_bridge_expires():
    records = {"old.app": (True, 1_000_000 - 25 * 3600),
               "new.app": (True, 1_000_000 - 3600)}
    result, auth, contradicted, _ = scan(None, None, records)
    assert result == {"new.app"}, result
    assert not auth and not contradicted  # no authority -> no prune


def test_grace_after_install():
    guest = (set(), set())  # scan ran, bundle not yet visible
    records = {"just.installed": (True, 1_000_000 - 30)}
    result, _, contradicted, _ = scan(guest, None, records)
    assert "just.installed" in result and not contradicted


def test_pruned_record_stays_dead_next_scan():
    # After pruning, a later source-less scan must not revive it.
    guest = ({"com.jonny.sourcebox"}, {"SourceBox.app"})
    records = {"gone.app": (True, 1_000_000 - 7200)}
    _, _, contradicted, _ = scan(guest, None, records)
    records = {k: v for k, v in records.items() if k not in contradicted}
    result, _, _, _ = scan(None, None, records)
    assert "gone.app" not in result


if __name__ == "__main__":
    test_stale_manifest_cannot_resurrect()
    test_unparseable_bundle_covered_by_manifest_folder()
    test_manifest_only_mode_withheld_counts()
    test_no_source_record_bridge_expires()
    test_grace_after_install()
    test_pruned_record_stays_dead_next_scan()
    print("fixes_112: 6/6 passed")
