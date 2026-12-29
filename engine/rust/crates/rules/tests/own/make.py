#!/usr/bin/env python3
"""Makes the made-up rides in this folder again: README.md. make.py <apps/ios of a checkout> <folder for the package> <folder for the rides> [arguments of swift test]"""

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ios, work, out = (Path(p).resolve() for p in sys.argv[1:4])
model, main, tests = ios / "Santiago/Live/Model", work / "Sources/Santiago", work / "Tests/SantiagoTests"
for d in (main, tests, out):
    d.mkdir(parents=True, exist_ok=True)


def cut(text, start, end=None):
    """Without what begins with `start`: up to `end`, or to the bracket that closes it."""
    a = text.index(start)
    if end is not None:
        return text[:a] + text[text.index(end, a) :]
    k, depth = text.index("{", a), 0
    while True:
        depth += {"{": 1, "}": -1}.get(text[k], 0)
        k += 1
        if depth == 0:
            return text[:a] + text[k:]


def take(name, *cuts, into=None, change=lambda t: t):
    text = (ios / "Santiago" / name).read_text()
    for c in cuts:
        text = cut(text, *c) if isinstance(c, tuple) else cut(text, c)
    (main / (into or Path(name).name)).write_text(change(text))


live = "Live/Model/"
for name in ("OwnClock", "OwnDetect", "OwnFilter", "OwnRide", "OwnStart", "OwnWay", "RideSense", "LiveGeo"):
    take(f"{live}{name}.swift")
# (the tracker by another name: `OwnGolden` stands in for it)
take(
    f"{live}OwnTracker.swift",
    ("    /// What it thinks now, for a recorded ride (`RideLog`)", "    #if DEBUG"),
    into="OwnCore.swift",
    change=lambda t: re.sub(r"private(\(set\))? ", "", t).replace("struct OwnTracker:", "struct OwnCore:"),
)
take(f"{live}GPSFilter.swift", "    init?(_ l: CLLocation)")
take(
    "Kante/KanteHelpers.swift",
    "nonisolated extension Kante_V1_Coord",
    ("/// A mode as the app names it", "    /// An SF Symbol"),
    change=lambda t: t[: t.index("    /// An SF Symbol")],
)
take(
    f"{live}VehicleMotion.swift",
    "    init(_ w: Kante_V1_HopWay",
    "    init(_ v: Kante_V1_Vehicle",
    "    var proto: Kante_V1_BBox",
)
survey = (model / "TrainRun.swift").read_text()
survey = cut(
    survey[survey.index("/// What the survey knows of the tracks along a way") :],
    "    init?(_ line: LiveLine, _ tracks: RailTracks",
)
(main / "TrainRun.swift").write_text(
    "import CoreLocation\nimport Foundation\n\n" + cut(survey, "nonisolated extension RideWay")
)
take(
    f"{live}TrackSide.swift",
    change=lambda t: (
        t.replace("passes ? FunicularTracks.app\n            .line(way) : ", "")
        .replace(",\n             on funiculars: @autoclosure () -> FunicularTracks = .app", "")
        .replace("        if passes { return funiculars().lay(line) }\n", "")
    ),
)
plan = (model / "OwnPlan.swift").read_text()
hops = plan[
    plan.index("    /// The hops as the net of the tracks wants them") : plan.index(
        "    /// The trip with the times that the place"
    )
]
(main / "OwnPlan.swift").write_text(
    "import CoreLocation\nimport Foundation\n\nnonisolated enum OwnPlan {\n" + hops + "}\n"
)
(main / "Stubs.swift").write_text("""import CoreLocation
nonisolated enum Kante_V1_Mode: Sendable, Hashable {
    case unspecified, rail, tram, metro, bus, onDemand, boat, funicular, cableway, lift
}
nonisolated enum TrackNet {
    static func led(_ a: Double, _ b: Double, of len: Double) -> (from: Double, to: Double) { (0, 0) }
}
""")
for t in (
    "OwnRideFixtures",
    "OwnRides",
    "OwnRidesTests",
    "OwnHardTests",
    "OwnStartTests",
    "OwnTrackerTests",
    "OwnStepsTests",
):
    shutil.copy(ios / f"SantiagoTests/{t}.swift", tests)
start = tests / "OwnStartTests.swift"
if "RideLog" in start.read_text():
    # (recorded rides stay with whoever recorded them)
    text = start.read_text()
    a = text.rfind("\n    @Test", 0, text.index("RideLog"))
    start.write_text(text[: text.rfind("\n\n", 0, a)] + "\n}\n")
shutil.copy(Path(__file__).with_name("OwnGolden.swift"), tests)
(work / "Package.swift").write_text("""// swift-tools-version:6.2
import PackageDescription
let settings: [SwiftSetting] = [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self), .unsafeFlags(["-O"]),
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"), .enableUpcomingFeature("InferIsolatedConformances")]
let package = Package(name: "Golden", platforms: [.macOS(.v15)], targets: [
  .target(name: "Santiago", path: "Sources/Santiago", swiftSettings: settings),
  .testTarget(name: "SantiagoTests", dependencies: ["Santiago"], path: "Tests/SantiagoTests", swiftSettings: settings),
])
""")
sys.exit(
    subprocess.run(
        ["nice", "-n", "19", "swift", "test", "--jobs", "3", *sys.argv[4:]],
        cwd=work,
        env={**os.environ, "OWN_GOLDEN": str(out)},
    ).returncode
)
