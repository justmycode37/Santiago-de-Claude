#!/usr/bin/env python3
"""Deals the tests of scripts/test-logic.sh out to several processes, the longest first, and afterwards looks whether all of their tests ran.

test-shares.py deal <folder with `all`, what `swift test list` says> <times.json> <processes> [--filter <regex>] [--skip <regex>]
test-shares.py check <folder> <times.json>       (says what ran, which tests are slow, and keeps how long each took)
"""

import collections
import json
import re
import sys
from pathlib import Path

SLOW, GUESS = 10, 0.1  # seconds: of a test that is named as slow, of one nobody has timed yet
# What the longest take, for a Mac that has never run them (each of GitHub's): a list that is out of date costs only time.
LONG = {
    "StationProgressTests/theWayFollowsWithAWorsePhone": 54,
    "StationBelowTests/theWayIsKeptWithAPoorPosition": 41,
    "TrackNetTests/anotherPlatformIsNoLeap": 38,
    "StationProgressTests/aFlightChangesTheLevelOnce": 31,
    "ExplorePhotosTests/testWhiteIsReadOnEveryPhotoOfTheApp": 24,
    "TrackMatchTests/everyWayIsOnTheDrawnRails": 22,
    "StationProgressTests/theWayFollowsWhoeverGoesAnother": 17,
    "TripReplayTests/theSBahnBelowGroundAndOnWithATram": 16,
    "DisplayBenchTests/testHoldoutSet": 11,
    "VehicleBusyTests/noneInsideAnother": 11,
}


def known(times):
    try:
        return json.loads(times.read_text())
    except (OSError, ValueError):
        return {}


def deal(folder, times, processes, *args):
    wanted, unwanted = [], []
    while args:
        kind, *args = args
        if kind not in ("--filter", "--skip") or not args:
            sys.exit(f"error: only --filter and --skip go with this script, not {kind}")
        (wanted if kind == "--filter" else unwanted).append(re.compile(args.pop(0)))
    listed = [line for line in (folder / "all").read_text().splitlines() if re.match(r"\w+\.\w", line)]
    suites, chosen = collections.Counter(), collections.defaultdict(list)
    for test in listed:
        suite = test.split("/")[0]
        suites[suite] += 1
        if (not wanted or any(w.search(test) for w in wanted)) and not any(u.search(test) for u in unwanted):
            chosen[suite].append(test)
    if not chosen:
        sys.exit("error: no test is called that")
    took = {**LONG, **known(times)}
    # (by its name alone: how many cases it has stands in its arguments)
    each = {test: took.get(re.sub(r"^\w+\.|\(.*", "", test), GUESS) for tests in chosen.values() for test in tests}
    fair = sum(each.values()) / processes
    # A suite stays together, as it reads its files once; one that would fill much of a process is dealt out test by test.
    parts = []
    for suite, tests in chosen.items():
        cost = sum(each[t] for t in tests)
        if len(tests) == suites[suite] and cost < fair / 4:
            parts.append((cost, [suite], len(tests)))
        else:
            parts += [(each[t], [t], 1) for t in tests]
    shares = [[0.0, [], 0] for _ in range(min(processes, len(parts)))]
    for cost, ids, count in sorted(parts, key=lambda p: p[0], reverse=True):
        share = min(shares, key=lambda s: s[0])
        share[0] += cost
        share[1] += ids
        share[2] += count
    for n, (_, ids, count) in enumerate(shares):
        (folder / f"{n}.filter").write_text("^(" + "|".join(map(re.escape, ids)) + ")(/|$)")
        (folder / f"{n}.count").write_text(str(count))


def check(folder, times):
    took, each, ran, wrong = collections.Counter(), {}, 0, False
    for count in sorted(folder.glob("*.count")):
        text = count.with_suffix(".log").read_text(errors="replace")
        # (the last one of XCTest's is the sum; a run in which nothing matches says no number)
        here = sum(int(n) for n in re.findall(r"Executed (\d+) tests?", text)[-1:])
        here += sum(int(n) for n in re.findall(r"Test run with (\d+) tests?", text))
        ran += here
        if here != int(count.read_text()):
            wrong = True
            print(
                f"error: {here} of {count.read_text()} tests ran in process {count.stem}: {count.with_suffix('.log')}"
            )
        for suite, test, seconds in re.findall(r"Test Case '-\[\w+\.(\w+) (\w+)\]' \w+ \(([\d.]+) seconds\)", text):
            each[f"{suite}/{test}"] = float(seconds)
        # (one suite after the other: a test belongs to the one that began last)
        for part in re.split(r"◇ Suite (?=\w+ started)", text)[1:]:
            suite = part.split()[0]
            for test, seconds in re.findall(
                r"Test (\w+)\([^)\n]*\) (?:with \d+ test cases? )?(?:passed|failed) after ([\d.]+) sec", part
            ):
                each[f"{suite}/{test}"] = float(seconds)
        print(f"TIMES: process {count.stem}: {here} tests")
    for test, seconds in each.items():
        took[test.split("/")[0]] += seconds
    times.write_text(json.dumps({**known(times), **each}, indent=0, sort_keys=True))
    print(f"TESTS: {ran} in {len(took)} suites, {sum(took.values()):.0f} s of work")
    for test, seconds in sorted(each.items(), key=lambda t: -t[1]):
        if seconds >= SLOW:
            print(f"SLOW: {test} {seconds:.0f} s")
    if wrong:
        sys.exit(1)


if __name__ == "__main__":
    what, folder, times, *rest = sys.argv[1:]
    if what == "deal":
        deal(Path(folder), Path(times), int(rest[0]), *rest[1:])
    else:
        check(Path(folder), Path(times))
