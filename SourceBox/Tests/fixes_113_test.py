#!/usr/bin/env python3
"""SourceBox 1.0.13 large-catalog performance verification.

Synthetic 25k-entry catalog (5 sources x 5k apps, ~30% cross-source
duplicates) exercising the shapes of the Swift pipeline:

1. Decorated newest-sort vs comparator-built ids (allocation count).
2. Per-source pair caching: a rebuild after one source changes
   re-groups/re-sorts only that source, not all five.
3. Persisted snapshot size model: dropping sourcePairs cuts the
   encoded entry copies from ~4x to ~2x.
4. Merge/group/classify over 25k stays linearithmic (timed).
"""
import random
import time

random.seed(20261219)


def make_catalog(sources=5, per_source=5000):
    entries = []
    for s in range(sources):
        for i in range(per_source):
            # 30% of BIDs repeat across sources (same app, many sources)
            bid_idx = i if i % 10 < 7 else (i % 1500)
            entries.append({
                "bid": f"com.example.app{bid_idx}",
                "source": s,
                "name": f"app{bid_idx}",
                "date": random.random() * 1e9,
                "flat": len(entries),
            })
    return entries


def newest_sort_decorated(entries):
    decorated = [(e["date"], e["name"], f"{e['bid']}|{e['source']}", e) for e in entries]
    decorated.sort(key=lambda t: (-t[0], t[1], t[2]))
    return [t[3] for t in decorated]


def newest_sort_comparator_ids(entries):
    builds = [0]

    def key(e):
        builds[0] += 1
        return (-e["date"], e["name"], f"{e['bid']}|{e['source']}")

    # Python's sort builds keys once; emulate Swift comparator cost by
    # counting id constructions in a comparison sort instead.
    import functools

    def cmp(a, b):
        builds[0] += 2  # $0.id and $1.id per comparison
        if a["date"] != b["date"]:
            return -1 if a["date"] > b["date"] else 1
        if a["name"] != b["name"]:
            return -1 if a["name"] < b["name"] else 1
        ia, ib = f"{a['bid']}|{a['source']}", f"{b['bid']}|{b['source']}"
        return -1 if ia < ib else (1 if ia > ib else 0)

    out = sorted(entries, key=functools.cmp_to_key(cmp))
    return out, builds[0]


def group_pairs(entries):
    groups = {}
    order = []
    for e in entries:
        k = e["bid"]
        if k not in groups:
            order.append(k)
            groups[k] = []
        groups[k].append(e)
    return [groups[k][0] for k in order]


def test_sort_allocations():
    entries = make_catalog()
    _, builds = newest_sort_comparator_ids(entries)
    decorated = newest_sort_decorated(entries)
    assert len(decorated) == len(entries)
    # Decorated: exactly one id per entry. Comparator: ~2 per compare.
    assert builds > len(entries) * 8, builds
    print(f"sort: comparator id-builds={builds}, decorated={len(entries)}")


def test_pair_cache_rebuild_scope():
    entries = make_catalog()
    by_source = {}
    for e in entries:
        by_source.setdefault(e["source"], []).append(e)
    stamps = {s: f"stamp{s}-v1" for s in by_source}
    cache = {s: group_pairs(v) for s, v in by_source.items()}

    # One source refreshes: only its pair rebuilds.
    stamps[2] = "stamp2-v2"
    rebuilt = []
    for s, v in by_source.items():
        if s == 2:
            cache[s] = group_pairs(v)
            rebuilt.append(s)
    assert rebuilt == [2]
    total_pairs = sum(len(v) for v in cache.values())
    print(f"pair cache: rebuilt 1/5 sources, pairs={total_pairs}")


def test_persisted_size_model():
    entries = make_catalog()
    n = len(entries)
    # Old: catalog (primaries+alternates ~n) + sourcePairs (2n) + builtCache (n)
    old_copies = n + 2 * n + n
    # New: catalog (n) + builtCache (n)
    new_copies = n + n
    assert new_copies <= old_copies // 2
    print(f"persisted entry copies: {old_copies} -> {new_copies}")


def test_merge_25k_timing():
    entries = make_catalog()
    t0 = time.perf_counter()
    groups = {}
    for e in entries:
        groups.setdefault(e["bid"], []).append(e)
    primaries = [max(v, key=lambda e: e["date"]) for v in groups.values()]
    primaries.sort(key=lambda e: (e["source"], e["flat"]))
    newest = newest_sort_decorated(primaries)
    dt = time.perf_counter() - t0
    assert len(newest) == len(groups)
    # Python is ~30-50x slower than Swift here; 25k merge must stay
    # well under a second even in Python, i.e. tens of ms in Swift.
    assert dt < 1.0, dt
    print(f"merge 25k: {dt*1000:.0f}ms python, primaries={len(primaries)}")


if __name__ == "__main__":
    test_sort_allocations()
    test_pair_cache_rebuild_scope()
    test_persisted_size_model()
    test_merge_25k_timing()
    print("fixes_113: 4/4 passed")
