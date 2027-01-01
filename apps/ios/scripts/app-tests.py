"""The tests that need the app itself: those in SantiagoTests without the line `// LOGIC_TEST` (the others run in scripts/test-logic.sh).

python3 app-tests.py count                 how many there are. Fails when it is not the number in app-tests.max, which may only fall
python3 app-tests.py batches [name …]      a line for each run of xcodebuild: how many tests, then -only-testing:…
python3 app-tests.py result <json> <n> <status>   what failed in a result of xcodebuild, and whether all n ran
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parent
TESTS = SCRIPTS.parent / "SantiagoTests"
MOST = SCRIPTS / "app-tests.max"
# One app that runs them all keeps too much memory for a small Mac.
BATCH = 160


def suites():
    """{suite: how many tests}. A parameterized one counts once, as in Xcode's results."""
    found = {}
    for file in sorted(TESTS.glob("*.swift")):
        text = file.read_text(encoding="utf8")
        if re.search(r"^// LOGIC_TEST$", text, re.M):
            continue
        parts = re.split(r"^(?!\s).*\b(?:class|struct|extension) (\w+Tests)\b", text, flags=re.M)
        for suite, body in zip(parts[1::2], parts[2::2]):
            n = len(re.findall(r"^\s*(?:@\w+ )*(?:func test\w*\(|@Test\b)", body, re.M))
            if n:
                found[suite] = found.get(suite, 0) + n
    return found


def count():
    n, most = sum(suites().values()), int(MOST.read_text())
    print(f"{n} tests need the app")
    if n > most:
        sys.exit(
            f"At most {most} may. A new one goes where it needs no app: into Rust, or into a file with // LOGIC_TEST (docs/no-simulator.md)"
        )
    if n < most:
        sys.exit(f"Fewer than before: write {n} into apps/ios/scripts/app-tests.max, so that it stays so")
    base = os.getenv("PR_BASE")
    if base:
        subprocess.run(
            ["git", "rev-parse", "--quiet", "--verify", f"{base}^{{commit}}"], check=True, stdout=subprocess.DEVNULL
        )
        was = subprocess.run(["git", "show", f"{base}:./{MOST.name}"], cwd=SCRIPTS, capture_output=True, text=True)
        if was.returncode == 0 and n > int(was.stdout):
            sys.exit(f"app-tests.max was {was.stdout.strip()}: it may only fall")


def batches(names):
    every = suites()
    if names:
        for name in names:
            if name.split("/")[0] not in every:
                sys.exit(f"{name} does not need the app, or is not there")
        print(sum(1 if "/" in n else every[n] for n in names), *(f"-only-testing:SantiagoTests/{n}" for n in names))
        return
    group, n = [], 0
    for suite, tests in every.items():
        if group and n + tests > BATCH:
            print(n, *group)
            group, n = [], 0
        group.append(f"-only-testing:SantiagoTests/{suite}")
        n += tests
    print(n, *group)


def result(file, expected, status):
    def cases(nodes):
        for node in nodes:
            if node.get("nodeType") == "Test Case":
                yield node
            yield from cases(node.get("children", []))

    def why(node):
        if node.get("nodeType") == "Failure Message":
            yield node["name"]
        for child in node.get("children", []):
            yield from why(child)

    try:
        ran = list(cases(json.loads(Path(file).read_text())["testNodes"]))
    except (OSError, ValueError, KeyError):
        sys.exit("INCOMPLETE: no result, see the log")
    passed = [t for t in ran if t["result"] in ("Passed", "Expected Failure")]
    for t in ran:
        if t["result"] not in ("Passed", "Expected Failure"):
            print(f"{t['result'].upper()}: {t['nodeIdentifier']} |", " | ".join(why(t))[:400])
    for t in ran:
        if t.get("durationInSeconds", 0) >= 10:
            print(f"SLOW: {t['nodeIdentifier']} {t['durationInSeconds']:.0f} s")
    print(f"{len(passed)} of {expected} passed")
    if len(passed) != int(expected) or len(ran) != int(expected) or status != "0":
        sys.exit(1)


{"count": count, "batches": lambda *names: batches(names), "result": result}[sys.argv[1]](*sys.argv[2:])
