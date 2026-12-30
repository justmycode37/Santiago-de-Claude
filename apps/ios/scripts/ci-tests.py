"""Choose logic and simulator tests for the iOS workflow. Run from the repository root."""

import json
import os
import re
import subprocess
import sys
from pathlib import Path

IOS = Path(__file__).resolve().parents[1]

# Same critical journeys as dev.sh test-all, except the tour (see #806).
SMOKE = (
    "SearchRowTests/testATapOnTheNamePlansTheTrip",
    "PagesTests/testThePageInFrontTakesTheTapsAndTheOthersStayAsTheyWere",
    "NowSwipeTests/testTheBinStandsAndALongSwipeDeletes",
    "NowSwipeTests/testTheMenuComesFromTheEdgeAlsoOverACard",
    "TimetableTests/testAPickedDestinationIsPlannedAndTheArrowBackEndsTheTrip",
    "SheetPullTests/testPulledUpItIsAtTheStepUnderWay",
    "OpenPlaceTests/testAPlaceFarAwayIsShownAboveItsCard",
)
# The two existing exceptions on GitHub's Macs. mac-tests.sh runs them.
UNSTABLE = ("TourUITests", "SheetPullTests/testPulledUpItStaysWhereTheyRead")
# Full runs use two jobs. The second runs the complement so new tests are included automatically.
FIRST = ("AuditTests", "CardSwipeTests", "HapticTouchTests", "LiveActivityLookTests", "NowSwipeTests")

# Expand a PR's smoke run to the affected screens. Shared UI and harness changes run both slices.
SCREENS = {
    "Search|search_intent|ranking": "SearchRowTests SavePlaceTests TimetableTests",
    "Journey|journey|plan_flow|join|formation|board": "SearchRowTests TimetableTests SheetPullTests AuditTests",
    "Live|tracking|live|reminders|guidance": "SheetPullTests HapticTouchTests LiveActivityLookTests AuditTests",
    "Now|now|saved_trips": "NowSwipeTests PagesTests SavePlaceTests",
    "SantiagoWidgets|SantiagoShared|widget": "WidgetLookTests LiveActivityLookTests",
    "Addons|Explore|SantiagoShare|place_store": "OpenPlaceTests SavePlaceTests CardSwipeTests AuditTests",
    "Outdoors|hike|ski_day|trails": "SkiDayTests CardSwipeTests PagesTests",
    "AR|Map|World|Station3D|Outside|vehicle_map|ways|scene|architecture|indoor": "PhotoTests OpenPlaceTests HapticTouchTests",
    "Settings|Onboarding": "PagesTests AuditTests",
}


def changed_paths():
    """The PR jobs check out the merge commit and its parents, including the tested base."""
    base = os.getenv("PR_BASE")
    if os.getenv("GITHUB_EVENT_NAME") != "pull_request" or not base:
        return None
    try:
        diff = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--"])
    except subprocess.CalledProcessError:
        print("Cannot identify PR changes, running all tests", file=sys.stderr)
        return None
    paths = [os.fsdecode(path) for path in diff.split(b"\0") if path]
    # Exercise both test hosts when changing the mechanism that divides their work.
    harness = (
        ".github/workflows/ios.yml",
        ".github/client-key.sh",
        "apps/ios/scripts/ci-tests.py",
        "apps/ios/scripts/test-logic.sh",
        "apps/ios/Santiago.xcodeproj/",
        "apps/ios/project.yml",
    )
    return None if not paths or any(path.startswith(harness) for path in paths) else paths


def logic(paths):
    # Keep exhaustive geometry checks on map, integration and data changes. A missing diff,
    # a nightly run or a manual invocation always exercises the full suite.
    relevant = (
        "apps/ios/scripts/",
        "apps/ios/SantiagoTests/",
        "apps/ios/SantiagoShared/",
        "engine/",
        "shared/",
        "data/",
        *(
            "apps/ios/Santiago/" + name + "/"
            for name in ("App", "Core", "Kante", "World", "Map", "Station3D", "Resources")
        ),
    )
    if not paths or any(path.startswith(relevant) for path in paths):
        return
    print("SANTIAGO_SKIP_EXHAUSTIVE=1")
    print("TEST_RUNNER_SANTIAGO_SKIP_EXHAUSTIVE=1")


def app_tests(paths):
    yield "-only-testing:SantiagoTests"
    if paths is None:
        return
    # SwiftPM runs the exact // LOGIC_TEST marker. Longer markers explicitly require both
    # platforms. Keep device/OS-specific tests too. Unknown suites run by default.
    pure = set()
    # Exercise the linked Rust client as well as the SwiftPM test process for these boundaries.
    keep = {"KanteClientTests", "SearchBridgeTests", "JourneyPlanningTests", "SharedJourneyTests"}
    for file in (IOS / "SantiagoTests").glob("*.swift"):
        text = file.read_text()
        suites = re.findall(r"^(?!\s).*?\b(?:struct|class|extension) (\w+Tests)\b", text, re.MULTILINE)
        platform = re.search(
            r"^\s*(?:#if .*?(?:targetEnvironment|os\(|canImport)|import (?:Metal|SwiftUI|AVFoundation|CoreHaptics|CoreVideo|VideoToolbox)\b)",
            text,
            re.MULTILINE,
        )
        group = pure if "// LOGIC_TEST" in text.splitlines() and not platform else keep
        group.update(suites)
    for suite in sorted(pure - keep):
        yield f"-skip-testing:SantiagoTests/{suite}"


def screen_tests(paths):
    def only(*tests):
        return [f"-only-testing:SantiagoUITests/{test}" for test in tests]

    def skip(*tests):
        return [f"-skip-testing:SantiagoUITests/{test}" for test in tests]

    full = {"screens 1": only(*FIRST), "screens 2": ["-only-testing:SantiagoUITests", *skip(*FIRST, *UNSTABLE)]}
    if paths is None:
        return full
    suites = set()
    for path in paths:
        if path.startswith("apps/ios/SantiagoUITests/"):
            return full
        match = re.match(r"(?:apps/ios/(?:Santiago/)?|engine/rust/crates/rules/src/)(\w+)", path)
        if not match:
            continue
        area = match[1]
        if area in {"App", "Design", "Core", "Resources", "application"}:
            return full
        for domains, tests in SCREENS.items():
            if area in domains.split("|"):
                suites.update(tests.split())
    if len(suites) >= 8:
        return full
    selected = sorted(suites)
    for test in SMOKE:
        suite, method = test.split("/")
        if suite not in suites:
            if f"func {method}(" not in (IOS / "SantiagoUITests" / f"{suite}.swift").read_text():
                sys.exit(f"Missing smoke test {test}")
            selected.append(test)
    return {"screens": only(*selected) + skip(*UNSTABLE)}


def simulator(products):
    paths = changed_paths()
    parts = {"app": list(app_tests(paths)), **screen_tests(paths)}
    for part, args in parts.items():
        print(part, *args)
        (products / f"{part}.args").write_text("\n".join(args) + "\n")
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("parts=" + json.dumps(list(parts)), file=out)


if __name__ == "__main__":
    if sys.argv[1] == "logic":
        logic(changed_paths())
    else:
        simulator(Path(sys.argv[1]))
