#!/bin/bash
# Builds, tests and photographs the app from the command line, for several checkouts on one Mac at once: one build at a
# time and at most two simulators, whoever asks (the others wait their turn). SANTIAGO_SIMULATORS: more of them, on a Mac that has the CPUs and the memory (up to 6).
#
#   scripts/dev.sh build                       compile; prints errors and warnings only
#   scripts/dev.sh test [-only-testing:SantiagoTests/JourneyTests …]   (first takes the app and what it saved off the simulator)
#   scripts/dev.sh test-all [quick [file …]]   the tests that need the simulator (the others: test-logic.sh), in parts, to the end: a part that hangs is stopped and named,
#       what failed is tried once more alone. quick: of those that tap through the app only the few in `taps`, and those in the files named
#   scripts/dev.sh shot <scene> <out.png> [--memory] [--dark] [--wait 8] [--loc 46.949,7.439] [--text XXXL] [--lang de] [--calm] [--contrast] [--phone SE] [--full] [--film 30] [-- -key value …]
#       runs the built app in a scene (App/DebugScene.swift: "home", "journeys:Bern>Zürich HB" …) and takes a picture
#       --calm: Reduce Motion and Reduce Transparency are on for this picture; --contrast: Increase Contrast is
#       --phone SE: the smallest iPhone (375 × 667, with a home button), started for this picture only
#       --memory: what iOS counts for the app in front, 5 and 35 s behind another one, and in front again;
#       --full: every pixel of the screen; --film <seconds>: instead of a picture a recording from the app's start on (out.mp4)
#   scripts/dev.sh archive [out.xcarchive]     a release archive for devices, unsigned: does it build and hold what the App Store asks for?
#   scripts/dev.sh starts [out folder]         before every upload: does the app stay up as people get it? Built like the release (optimised), started five times in
#       Bern, with Home and Work saved, and once in the mountains with nothing near; fails when it is gone after 15 s (WAIT). A picture of each start
#   scripts/dev.sh gen                         the Xcode project again from project.yml
#   scripts/dev.sh reboot                      restarts the simulators (a system prompt left open lies over every picture)
#
# Never run lldb or `sample`: macOS asks for a password first, and until somebody answers no simulator on the Mac starts an app.
#
# `shot` uses the last build: run `build` first after a change. What follows `--` goes to the app as launch arguments
# (UserDefaults: `-santiago.onboarded YES`).
# A scene never asks for a permission; should a question of the system lie over the app all the same, `shot` says so.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
key="$(echo "$here" | shasum | cut -c1-8)"
dd="${SANTIAGO_DERIVED:-$HOME/Library/Developer/Xcode/DerivedData/Santiago-$key}"
locks="${TMPDIR:-/tmp}/santiago-ios-locks"
mkdir -p "$locks"
bundle=app.omniroute.santiago
slots=$(echo A B C D E F | cut -d" " -f"1-${SANTIAGO_SIMULATORS:-2}")
app="$dd/Build/Products/Debug-iphonesimulator/Santiago.app"

device() { # the simulator of slot $1 ("A SE": the small one of slot A), made when it is not there
  local id type=iPhone-17-Pro
  case "$1" in *" SE") type=iPhone-SE-3rd-generation ;; esac
  id=$(xcrun simctl list devices available | grep -F "Santiago $1 (" | grep -oE '[0-9A-F-]{36}' | head -1)
  [ -n "$id" ] || id=$(xcrun simctl create "Santiago $1" com.apple.CoreSimulator.SimDeviceType.$type 2>/dev/null)
  # (an iOS that came for one iPhone alone runs on no other: then that one)
  [ -n "$id" ] || id=$(xcrun simctl create "Santiago $1" "$(xcrun simctl list -j runtimes | python3 -c '
import json, sys
print([t["identifier"] for r in json.load(sys.stdin)["runtimes"] for t in r["supportedDeviceTypes"] if "iPhone" in t["identifier"]][0])')")
  echo "$id"
}
# (what failed comes first: the warnings of a whole build are more than are shown)
summary() {
  grep -E "error:|warning:|BUILD|TEST (SUCCEEDED|FAILED)|Executed|✘|failed on|Test Case.*failed" | grep -vE "appintentsmetadataprocessor|IDERunDestination|sandbox-exec" |
    sort -u | awk '/warning:/ { w[++n] = $0; next } { print } END { for (i = 1; i <= n; i++) print w[i] }' | head -${1:-60}
}
in_slot() { # runs "$0 $@" with a free simulator in $SLOT
  local s n=0
  while :; do
    n=$((n + 1))
    [ $((n % 30)) != 0 ] || echo "waits for a simulator $(date +%T)"
    for s in $slots; do
      if mkdir "$locks/sim-$s" 2>/dev/null; then
        echo $$ >"$locks/sim-$s/pid"
        trap 'rm -rf "$locks/sim-'$s'"' EXIT
        SLOT=$s; return
      fi
      kill -0 "$(cat "$locks/sim-$s/pid" 2>/dev/null || echo 0)" 2>/dev/null || {
        sleep 1
        kill -0 "$(cat "$locks/sim-$s/pid" 2>/dev/null || echo 0)" 2>/dev/null || rm -rf "$locks/sim-$s"
      }
    done
    sleep 2
  done
}
# (what a build that failed leaves behind is the last one that did not: no tests and no pictures of that)
built() {
  local ok=$1
  if [ "$ok" = 0 ]; then rm -f "$dd/failed"; else
    mkdir -p "$dd"
    touch "$dd/failed"
    echo "THE BUILD FAILED" >&2; exit 1
  fi
}
xcb() { # (says every minute that it waits: a silent one is taken for one that hangs)
  local ok
  while :; do
    lockf -kst 60 "$locks/build" xcodebuild -project "$here/Santiago.xcodeproj" -scheme Santiago -derivedDataPath "$dd" -jobs "${SANTIAGO_BUILD_JOBS:-8}" "$@" 2>&1
    ok=$?
    [ $ok = 75 ] || return $ok # (lockf's word for a taken one)
    echo "waits for another build $(date +%T)"
  done
}

limit() { perl -e 'alarm shift; exec @ARGV' "$@"; } # limit <seconds> command …: a hung simulator must not hold the others up
up() {                                              # boots simulator $1
  xcrun simctl boot "$1" 2>/dev/null
  limit 150 xcrun simctl bootstatus "$1" >/dev/null 2>&1 && return
  echo "SIMULATOR DOES NOT BOOT ($1). Is a macOS password prompt open (Developer Tools Access)? It holds every simulator up." >&2; exit 3
}

emptied() { # simulator $1 (Santiago A or B, held by in_slot: only test data) as a new one, with what `shot` grants
  # A Live Activity a test left behind outlives the test. Installed again, the app is then started by the system for it, just before the
  # test starts it, and the test gets that process, without its environment: no scene, no test bundle ("hung before establishing connection").
  # With the app the activity goes too, and the settings, places and permissions of the run or picture before.
  # After a test of the Lock Screen the simulator may go on believing that it is locked, and then iOS never asks for the location ("ignored, at lock-screen").
  [ "$(limit 30 xcrun simctl spawn "$1" notifyutil -g com.apple.springboard.lockstate 2>/dev/null)" != "com.apple.springboard.lockstate 1" ] || {
    echo "the simulator believes it is locked: started again"
    xcrun simctl shutdown "$1"
    up "$1"
  }
  xcrun simctl ui "$1" content_size large
  xcrun simctl ui "$1" increase_contrast disabled
  xcrun simctl ui "$1" appearance light
  xcrun simctl uninstall "$1" $bundle
  limit 120 xcrun simctl install "$1" "$app" || return
  xcrun simctl privacy "$1" grant location $bundle
  xcrun simctl privacy "$1" grant motion $bundle 2>/dev/null
  xcrun simctl location "$1" set 46.9490,7.4390
}
opened_by() { # who had the app of simulator $1 opened first since $2: "from liveactivitiesd" (not the test), "from CoreSimulatorBr" …, or nothing yet
  limit 30 xcrun simctl spawn "$1" log show --style compact --info --debug --start "$2" \
    --predicate "process == 'SpringBoard' AND eventMessage CONTAINS 'Received request to open \"$bundle\"'" 2>/dev/null | grep -oE 'from [A-Za-z]+' | head -1
}
run_tests() { # run_tests <simulator> <log> <last: 1|> <xcodebuild arguments…>; 75: broken off, since the tests did not begin as they should
  local id=$1 log=$2 last=$3 from start=$SECONDS by= begun= why= began='^Test Case .* started|^◇ Test '; shift 3
  from=$(date '+%F %T')
  # (one test of Swift Testing at a time: side by side they saw each other's language)
  TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 limit "${TESTS_LIMIT:-900}" xcodebuild "$@" >"$log" 2>&1 &
  tests=$!
  while [ -z "$last" ] && kill -0 $tests 2>/dev/null; do
    [ -n "$by" ] || by=$(opened_by "$id" "$from")
    [ -n "$begun" ] || ! grep -qaE "$began" "$log" || begun=1
    if [ "$by" = "from liveactivitiesd" ]; then
      why="the system started the app for a Live Activity before the test did"
    elif [ -z "$begun" ] && [ $((SECONDS - start)) -ge 90 ]; then why="no test has begun after 90 s"; fi
    if [ -n "$why" ]; then
      echo "$why: once more" >&2
      {
        kill $tests
        for _ in 1 2 3 4 5 6 7 8 9 10; do
          kill -0 $tests || break
          sleep 1
        done
        kill -9 $tests
        wait $tests
      } 2>/dev/null
      tests=; return 75
    fi
    [ -z "$by" ] || [ -z "$begun" ] || break
    sleep 3
  done
  wait $tests
  ended=$?
  tests=
  # (or the system would not start the app a second time so soon: xcodebuild has given up by itself)
  [ -z "$last" ] && ! grep -qaE "$began" "$log" && grep -qa "Failed to install or launch the test runner" "$log" || return 0
  echo "the tests could not be started: once more" >&2; return 75
}
# (the log leaves out some of Swift Testing's failures, such as a test that took too long: the result file has them all)
results() { # results <result file> <how many there are at least> [file for the names of what failed]: what failed and how many passed
  # False when one failed, when some of them did not run, or when xcodebuild itself did not end well ($ended).
  xcrun xcresulttool get test-results tests --path "$1" >"$1.json" 2>/dev/null
  xcrun xcresulttool get test-results summary --path "$1" 2>/dev/null | python3 -c '
import json, sys
def cases(nodes):
    for n in nodes:
        if n.get("nodeType") == "Test Case": yield n
        yield from cases(n.get("children", []))
try:
    d, tests = json.load(sys.stdin), list(cases(json.load(open(sys.argv[1]))["testNodes"]))
    ran = len(tests)
except ValueError: sys.exit("INCOMPLETE: no result, see the log")
failed = d.get("testFailures", [])
for f in failed: print("FAILED:", f.get("targetName", ""), f.get("testIdentifierString") or f.get("testName"), "|", f.get("failureText", "")[:300])
print(d["result"] + ":", d["passedTests"], "passed,", d["failedTests"], "failed,", d["skippedTests"], "skipped,", d.get("expectedFailures", 0), "known issues,", ran, "of", sys.argv[2])
names = {(f.get("targetName"), f.get("testIdentifierString")) for f in failed}
if len(sys.argv) > 4:
    with open(sys.argv[4], "a") as out:
        for n in sorted(n for n in names if all(n)): print("/".join(n), file=out)
# (xcodebuild ends with 65 when a test failed; a parameterized test counts once, however many values it is given)
if ran < int(sys.argv[2]) or not all(map(all, names)) or sys.argv[3] != ("65" if d["failedTests"] else "0"):
    sys.exit("INCOMPLETE: %d of %s tests ran, xcodebuild ended with %s" % (ran, sys.argv[2], sys.argv[3]))
if len(sys.argv) > 4 and not d["failedTests"]:
    # A screen test starts the app anew. Keep its pass even if another screen skipped.
    passed, other = set(), set()
    for t in tests:
        name = t["nodeIdentifier"].removesuffix("()")
        (passed if t["result"] == "Passed" else other).update((name, name.split("/")[0]))
    base = sys.argv[4].removesuffix(".failed")
    with open(base + ".covered", "w") as out:
        passed -= other
        for line in open(base + ".tests"):
            name = line.strip().split("/", 1)[1]
            if name in passed:
                out.write(line)
            elif line.startswith("-only-testing:SantiagoUITests/") and "/" not in name:
                for method in sorted(passed):
                    if method.startswith(name + "/"): print("-only-testing:SantiagoUITests/" + method, file=out)
sys.exit(d["failedTests"] > 0)' "$1.json" "$2" "${ended:-1}" ${3+"$3"} 2>&1
}

cmd="${1:-}"
shift || true
case "$cmd" in
  gen | build | archive | starts | test | test-all)
    # (a Mac without Node is given the messages: scripts/test-remote.sh)
    [ -n "${SANTIAGO_GENERATED:-}" ] || node "$here/scripts/generate-proto.mjs" || built 1
    ;;
esac
case "$cmd" in
  gen) cd "$here" && xcodegen --quiet ;;
  reboot) # the simulators, each when nobody uses it: takes away a system prompt that lies over every picture
    for s in $slots; do
      until mkdir "$locks/sim-$s" 2>/dev/null; do sleep 2; done
      echo $$ >"$locks/sim-$s/pid"
      trap 'rm -rf "$locks/sim-'$s'"' EXIT
      id=$(device $s)
      xcrun simctl shutdown "$id" 2>/dev/null
      up "$id"
      rm -rf "$locks/sim-$s"
    done
    ;;
  build)
    xcb -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO "$@" build | summary
    built ${PIPESTATUS[0]}
    ;;
  archive)
    out="${1:-$dd/Santiago.xcarchive}"
    xcb -configuration Release -destination 'generic/platform=iOS' -archivePath "$out" CODE_SIGNING_ALLOWED=NO archive | sed 's/ARCHIVE/BUILD (archive)/' | summary
    a="$out/Products/Applications/Santiago.app"
    [ -d "$a" ] || exit 1
    for f in PrivacyInfo.xcprivacy Assets.car Info.plist PlugIns/SantiagoWidgets.appex/{SantiagoWidgets,PrivacyInfo.xcprivacy,platforms.bin} PlugIns/SantiagoShare.appex/{SantiagoShare,PrivacyInfo.xcprivacy}; do [ -e "$a/$f" ] || echo "MISSING: $f"; done
    for k in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion MinimumOSVersion CFBundleIcons.CFBundlePrimaryIcon.CFBundleIconName ITSAppUsesNonExemptEncryption; do
      printf '%s: ' "$k"
      plutil -extract "$k" raw "$a/Info.plist"
    done
    for x in SantiagoWidgets SantiagoShare; do for k in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion MinimumOSVersion; do # (the App Store takes only the app's own version)
      printf '%s %s: ' "$x" "$k"
      plutil -extract "$k" raw "$a/PlugIns/$x.appex/Info.plist"
    done; done
    grep -qE 'static let ours = AppContact\(name: "[^"]+", email: "[^"]+", page: "[^"]+"\)' "$here/Santiago/Settings/Model/AppContact.swift" ||
      echo "WARNING: nobody to contact. Name, mail and support page are missing in Santiago/Settings/Model/AppContact.swift: Settings shows no contact, and the privacy page not who is responsible nor how a shared journey is deleted"
    ! grep -qa "Run the app at this time" "$a/Santiago" || echo "WARNING: the testing tools (Settings › Developer mode) are in this build"
    "$here/scripts/shaders/check.sh" || exit 1
    du -sh "$a"
    ;;
  starts) # (some faults only the optimised app has, and no test shows them)
    out="${1:-$dd/starts}"
    mkdir -p "$out"
    xcb -configuration Release -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build | summary
    [ ${PIPESTATUS[0]} = 0 ] || {
      echo "THE BUILD FAILED" >&2; exit 1
    }
    app="$dd/Build/Products/Release-iphonesimulator/Santiago.app"
    [ -d "$app" ] || exit 1
    in_slot
    id=$(device $SLOT)
    up "$id"
    emptied "$id" || {
      echo "the app cannot be installed" >&2; exit 3
    }
    xcrun simctl terminate "$id" $bundle 2>/dev/null
    saved=$(python3 -c 'import json
at = lambda role, title, lat, lon: {"id": role, "role": role, "t": 1, "p": {"title": title, "sub": "Bern", "kind": "address", "origin": "address", "ll": [lon, lat]}}
print(json.dumps({"v": 1, "items": [at("home", "Länggassstrasse 12", 46.9527, 7.4325), at("work", "Bundesplatz 3", 46.9466, 7.4441)]}).encode().hex())')
    gone=0 n=0
    for loc in 46.9490,7.4390 46.9490,7.4390 46.9490,7.4390 46.9490,7.4390 46.9490,7.4390 46.0000,7.9900; do
      n=$((n + 1))
      xcrun simctl location "$id" set $loc
      pid=$(limit 60 xcrun simctl launch --terminate-running-process "$id" $bundle -santiago.onboarded YES -santiago.settings.v1 '<7b7d>' -santiago.saved-places.v1 "<$saved>" -AppleLanguages "(en)" | awk '{print $2}')
      sleep "${WAIT:-15}"
      if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then echo "start $n at $loc: up"; else
        gone=$((gone + 1))
        echo "start $n at $loc: GONE"
      fi
      xcrun simctl io "$id" screenshot "$out/$n.png" >/dev/null 2>&1
    done
    xcrun simctl terminate "$id" $bundle 2>/dev/null
    xcrun simctl location "$id" set 46.9490,7.4390
    echo "$((n - gone)) of $n stayed up; pictures: $out"
    [ $gone = 0 ]
    ;;
  test) # built under the build lock, run outside it
    xcb -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO build-for-testing | summary
    built ${PIPESTATUS[0]}
    in_slot
    id=$(device $SLOT)
    up "$id"
    tests=
    trap '[ -z "$tests" ] || kill $tests 2>/dev/null; rm -rf "$locks/sim-$SLOT"' EXIT
    result="$dd/last-test.xcresult"
    for last in "" 1; do
      rm -rf "$result"
      emptied "$id" || {
        echo "the app cannot be installed" >&2; exit 3
      }
      run_tests "$id" "$dd/last-test.log" "$last" -project "$here/Santiago.xcodeproj" -scheme Santiago -derivedDataPath "$dd" -destination "id=$id" \
        -resultBundlePath "$result" -test-timeouts-enabled YES -default-test-execution-time-allowance 60 "$@" test-without-building
      [ $? = 75 ] || break
    done
    results "$result" 1
    ok=$?
    [ $ok = 0 ] || echo "log: $dd/last-test.log"; exit $ok
    ;;
  test-all) # in parts, since one run of all of them says nothing when it hangs
    # What everybody does, one of each: search and plan, the pages, the cards, the menu, the timetable, a trip under way, a place, the first start.
    taps="SearchRowTests/testATapOnTheNamePlansTheTrip PagesTests/testThePageInFrontTakesTheTapsAndTheOthersStayAsTheyWere
      NowSwipeTests/testTheBinStandsAndALongSwipeDeletes NowSwipeTests/testTheMenuComesFromTheEdgeAlsoOverACard
      TimetableTests/testAPickedDestinationIsPlannedAndTheArrowBackEndsTheTrip SheetPullTests/testPulledUpItIsAtTheStepUnderWay
      OpenPlaceTests/testAPlaceFarAwayIsShownAboveItsCard TourUITests/testItComesByItselfOnTheFirstStartOnly"
    parts="$dd/parts"
    rm -rf "$parts"
    mkdir -p "$parts"
    # The app's tests in as many parts as there are simulators, dealt out by how long each suite took the last time; those that tap through it (each starts it
    # anew) in parts of 6: a suite stays whole. Which there are is read from the sources: to have Xcode list them takes two minutes.
    taps=$taps lanes=$(echo $slots | wc -w) times="$dd/test-times.json" python3 - "$parts" "$here" "$@" <<'PY' || exit
import glob, json, os, re, sys
out, here, how = sys.argv[1], sys.argv[2], sys.argv[3:]
receipt = os.environ.get("SANTIAGO_COVERED") if not how else None
covered = set(open(receipt).read().splitlines()) if receipt else set()
def suites(name):  # {suite: how many tests}
    text = open(name, encoding="utf8").read()
    found = re.split(r"^(?!\s).*\b(?:class|struct|extension) (\w+Tests)\b", text, flags=re.M)
    tests = {}
    for suite, body in zip(found[1::2], found[2::2]): tests[suite] = tests.get(suite, 0) + len(re.findall(r"^\s*(?:@\w+ )*(?:func test\w*\(|@Test\b)", body, re.M))
    return {s: n for s, n in tests.items() if n}
def files(target): return sorted(glob.glob(f"{here}/{target}/*.swift"))
app = {}
for f in files("SantiagoTests"):
    if not re.search(r"^// LOGIC_TEST$", open(f, encoding="utf8").read(), re.M): app.update(suites(f))
taps = {}
for f in files("SantiagoUITests"):
    if not how or os.path.basename(f) in how[1:]: taps.update(suites(f))
if how:
    for t in os.environ["taps"].split():
        suite, test = t.split("/")
        if f"func {test}(" not in open(f"{here}/SantiagoUITests/{suite}.swift", encoding="utf8").read(): sys.exit(f"there is no {t} any more")
        if suite not in taps: taps[t] = 1
parts = []
for target, selected in [("SantiagoTests", app), ("SantiagoUITests", taps)]:
    group = None
    order = sorted(selected.items())
    if target == "SantiagoTests":
        try: took = json.load(open(os.environ["times"]))
        except (OSError, ValueError): took = {}
        long = lambda suite: took.get(suite, selected[suite] / 2)
        order.sort(key=lambda s: -long(s[0]))
        lanes = [[[], 0, 0] for _ in range(min(int(os.environ["lanes"]), len(order)))]
    for suite, count in order:
        only = f"-only-testing:{target}/{suite}"
        if only in covered: continue
        # Quick runs can cover individual methods of a larger screen suite.
        args = [only]
        if any(s.startswith(only + "/") for s in covered):
            text = open(f"{here}/{target}/{suite}.swift", encoding="utf8").read()
            methods = re.findall(r"^\s*(?:@\w+ )*func (test\w+)\(", text, re.M)
            if len(set(methods)) != count: sys.exit(f"invalid test list for {suite}")
            args = [f"{only}/{m}" for m in methods if f"{only}/{m}" not in covered]
            count = len(args)
        if not count: continue
        if target == "SantiagoTests":
            group = min(lanes, key=lambda g: g[2])
            group[2] += long(suite)
            if not group[1]: parts.append(group)
        elif group is None or group[1] + count > 6:
            group = [[], 0]
            parts.append(group)
        group[0].extend(args)
        group[1] += count
for i, (args, count, *_) in enumerate(parts, 1):
    open(f"{out}/{i:02}.tests", "w").write("\n".join(args) + "\n")
    open(f"{out}/{i:02}.count", "w").write(str(count))
print(sum(p[1] for p in parts), "tests in", len(parts), "parts")
PY
    products="$dd/Build/Products"
    if [ -n "${SANTIAGO_COVERED:-}" ]; then
      [ -f "$parts/01.tests" ] || {
        echo "All simulator tests already passed"; exit 0
      }
      products="${SANTIAGO_COVERED%/*}/Products"
      app="$products/Debug-iphonesimulator/Santiago.app"
      echo "using the verified simulator build"
    else
      [ -s "$parts/01.tests" ] || {
        echo "INCOMPLETE: no simulator tests"; exit 1
      }
      xcb -destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO SWIFT_OPTIMIZATION_LEVEL=-O COMPILATION_CACHE_ENABLE_CACHING=YES build-for-testing >"$parts/build.log"
      ok=$?
      summary <"$parts/build.log"
      built $ok
      echo "built $(date +%T)"
    fi
    plan=$(ls -t "$products"/*.xctestrun | head -1)
    phone() { # takes a free simulator
      in_slot
      id=$(device $SLOT)
      up "$id"
      tests=
      trap '[ -z "$tests" ] || kill $tests 2>/dev/null; rm -rf "$locks/sim-$SLOT"' EXIT
      echo "$id" >>"$parts/simulator"
    }
    part() { # part <name>: the tests of <name>.tests; its result and the names of what failed go to <name>.failed
      local name=$1 last only=() out="$parts/$1.xcresult"
      while IFS= read -r t; do only+=("$t"); done <"$parts/$name.tests"
      : >"$parts/$name.failed"
      for last in "" 1; do
        rm -rf "$out"
        emptied "$id" || {
          echo "the app cannot be installed" >&2; exit 3
        }
        TESTS_LIMIT=1800 run_tests "$id" "$parts/$name.log" "$last" -xctestrun "$plan" -destination "id=$id" -resultBundlePath "$out" -parallel-testing-enabled NO \
          -test-timeouts-enabled YES -default-test-execution-time-allowance 180 "${only[@]}" test-without-building
        [ $? = 75 ] || break
      done
      results "$out" "$(cat "$parts/$name.count")" "$parts/$name.failed" | tee "$parts/$name.result"
      last=${PIPESTATUS[0]}
      python3 - "$out.json" "$parts/$name.took" <<'PY'
# How long each of the app's suites took, for the next time they are dealt out.
import json, sys
took = {}
def walk(nodes):
    for n in nodes:
        if n.get("nodeType") == "Test Case" and "durationInSeconds" in n:
            suite = n["nodeIdentifier"].split("/")[0]
            took[suite] = took.get(suite, 0) + n["durationInSeconds"]
        walk(n.get("children", []))
try: walk(json.load(open(sys.argv[1]))["testNodes"])
except (OSError, ValueError, KeyError): pass
json.dump(took, open(sys.argv[2], "w"))
PY
      rm -rf "$out"
      return $last
    }
    # Each simulator takes the next part that nobody has: the tests mostly wait for a screen to come to rest, and leave the Mac idle.
    lane() {
      local bad=0 f name
      phone
      for f in "$parts"/[0-9]*.tests; do
        name=$(basename "$f" .tests)
        mkdir "$parts/$name.taken" 2>/dev/null || continue
        echo "part $name $(date +%T)"
        part "$name" && continue
        # (what did not run has no name to try once more)
        [ -s "$parts/$name.failed" ] && ! grep -q "^INCOMPLETE" "$parts/$name.result" || {
          echo "PART $name STOPPED at: $(grep -aE '^Test Case .* started|^◇ Test ' "$parts/$name.log" | tail -1 | cut -c1-200)"
          bad=1
        }
      done
      return $bad
    }
    # (the others only once process $SANTIAGO_AFTER, the logic's tests, is done: with those beside them a Mac with 8 GB came to a standstill)
    start=$SECONDS others=()
    for _ in $(echo $slots | cut -s -d' ' -f2-); do
      (
        while kill -0 "${SANTIAGO_AFTER:-0}" 2>/dev/null && [ -n "${SANTIAGO_AFTER:-}" ]; do sleep 2; done
        lane
      ) &
      others+=($!)
    done
    (lane)
    bad=$?
    for other in ${others[@]+"${others[@]}"}; do wait "$other" || bad=1; done
    python3 - "$dd/test-times.json" "$parts"/*.took <<'PY'
import json, os, sys
known, *new = sys.argv[1:]
took = json.load(open(known)) if os.path.exists(known) else {}
now = {}
for f in new: now.update(json.load(open(f)))
json.dump({**took, **now}, open(known, "w"), indent=1, sort_keys=True)
for suite, s in sorted(now.items(), key=lambda x: -x[1]):
    if s >= 20: print(f"SLOW: {suite} {s:.0f} s")
PY
    echo "TIMES: tested in $((SECONDS - start)) s"
    cat "$parts"/[0-9]*.failed | sort -u | sed 's/^/-only-testing:/' >"$parts/again.tests"
    if [ -s "$parts/again.tests" ]; then
      wc -l <"$parts/again.tests" >"$parts/again.count"
      phone
      echo "once more, alone: $(wc -l <"$parts/again.tests" | tr -d ' ') $(date +%T)"
      part again || {
        bad=1
        [ -s "$parts/again.failed" ] || sed 's/^-only-testing://' "$parts/again.tests" >"$parts/again.failed"
      }
      sed 's/^-only-testing://' "$parts/again.tests" | grep -vxFf "$parts/again.failed" | sed 's/^/SHAKY, passed the second time: /'
    fi
    [ $bad = 0 ] && echo "ALL PASSED" || echo "NOT ALL PASSED, logs: $parts"; exit $bad
    ;;
  shot)
    scene="$1"
    out="$2"; shift 2
    look=light wait=8 loc=46.9490,7.4390 text=large lang=en calm= contrast=disabled phone= full= film= memory= args=()
    while [ $# -gt 0 ]; do case "$1" in
      --dark)
        look=dark; shift
        ;;
      --wait)
        wait=$2; shift 2
        ;;
      --loc)
        loc=$2; shift 2
        ;;
      --text)
        text=$2; shift 2
        ;;
      --lang)
        lang=$2; shift 2
        ;;
      --calm)
        calm=1; shift
        ;;
      --contrast)
        contrast=enabled; shift
        ;;
      --full)
        full=1; shift
        ;;
      --memory)
        memory=1; shift
        ;;
      --film)
        film=$2; shift 2
        ;;
      --phone)
        phone=" $2"; shift 2
        ;;
      --)
        shift
        args=("$@"); break
        ;;
      *)
        echo "unknown: $1" >&2; exit 2
        ;;
    esac; done
    [ ! -e "$dd/failed" ] || {
      echo "the last build failed: there is only an older app" >&2; exit 1
    }
    [ -d "$app" ] || {
      echo "no build yet: scripts/dev.sh build" >&2; exit 1
    }
    in_slot
    id=$(device "$SLOT$phone")
    end() {
      [ -z "$calm" ] || calm_off
      [ -z "$phone" ] || xcrun simctl shutdown "$id" 2>/dev/null
      rm -rf "$locks/sim-$SLOT"
    }
    trap end EXIT
    up "$id"
    xcrun simctl ui "$id" appearance $look
    case "$text" in large) t=large ;; XL) t=extra-large ;; XXL) t=extra-extra-large ;; XXXL) t=extra-extra-extra-large ;; AX3) t=accessibility-large ;; AX5) t=accessibility-extra-extra-extra-large ;; *) t=$text ;; esac
    xcrun simctl ui "$id" content_size "$t"
    xcrun simctl ui "$id" increase_contrast $contrast
    xcrun simctl status_bar "$id" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3
    xcrun simctl terminate "$id" $bundle 2>/dev/null
    xcrun simctl install "$id" "$app" || exit 1
    xcrun simctl privacy "$id" grant location $bundle
    xcrun simctl privacy "$id" grant motion $bundle 2>/dev/null
    xcrun simctl location "$id" set "$loc"
    if [ -n "$calm" ]; then
      calm_off() { for k in ReduceMotionEnabled EnhancedBackgroundContrastEnabled; do xcrun simctl spawn "$id" defaults delete com.apple.Accessibility $k 2>/dev/null; done; }
      for k in ReduceMotionEnabled EnhancedBackgroundContrastEnabled; do xcrun simctl spawn "$id" defaults write com.apple.Accessibility $k -bool true; done
    fi
    if [ -n "$film" ]; then # (it writes the file's end only when it is asked to stop)
      wait=$film
      rm -f "$out"
      xcrun simctl io "$id" recordVideo --codec h264 --force "$out" >/dev/null 2>&1 &
      camera=$!
      sleep 2
    fi
    started=$(date +%s)
    # (the default settings, "{}", whatever the last scene left there: another language, for one)
    said="$dd/said-$SLOT.txt"
    rm -f "$said"
    pid=$(SIMCTL_CHILD_SANTIAGO_SCENE="$scene" xcrun simctl launch --terminate-running-process --stderr="$said" "$id" $bundle \
      -santiago.onboarded YES -santiago.settings.v1 '<7b7d>' -AppleLanguages "($lang)" ${args[@]+"${args[@]}"} | awk '{print $2}')
    [ -n "$pid" ] || exit 1
    sleep "$wait"
    [ -z "$film" ] || {
      kill -INT $camera
      wait $camera 2>/dev/null
      [ -s "$out" ] && echo "$out"
    }
    if [ -n "$memory" ]; then # (as iOS counts it: an app in the background that keeps much is ended first)
      kept() {
        printf '%s: ' "$1"
        footprint -p "$pid" 2>/dev/null | grep -Eo 'Footprint: [0-9.]+ [KMG]B' | head -1
      }
      kept "in front"
      xcrun simctl launch "$id" com.apple.Preferences >/dev/null
      sleep 5
      kept "5 s behind"
      used=$(ps -o time= -p "$pid")
      sleep 30
      kept "35 s behind"
      echo "processor time in those 30 s: $used ->$(ps -o time= -p "$pid")"
      xcrun simctl launch "$id" $bundle >/dev/null
      sleep 3
      xcrun simctl io "$id" screenshot "${out%.*}-back.png" >/dev/null 2>&1
      echo "back again: ${out%.*}-back.png"
      sleep 5
      kept "8 s in front again"
    fi
    if ! kill -0 "$pid" 2>/dev/null; then # crashed: what the system says of it
      echo "THE APP CRASHED" >&2
      tail -20 "$said" >&2 2>/dev/null
      # (a slow Mac takes most of a minute to write it; an older one is of another start)
      for _ in $(seq 30); do
        ips=$(ls -t ~/Library/Logs/DiagnosticReports/Santiago-*.ips 2>/dev/null | head -1)
        [ -z "$ips" ] || [ "$(stat -f %m "$ips")" -ge "$started" ] || ips=
        [ -z "$ips" ] || break
        sleep 2
      done
      [ -n "$ips" ] || echo "no report of it: it did not crash by itself, something ended it" >&2
      [ -n "$ips" ] && python3 -c 'import json,sys
b=json.loads(open(sys.argv[1]).read().split("\n",1)[1]); print(b.get("exception"),b.get("asi"))
t=b["threads"][b.get("faultingThread",0)]
for f in (b.get("lastExceptionBacktrace") or t["frames"])[:20]: print("  ",b["usedImages"][f["imageIndex"]].get("name"),f.get("symbol"),f.get("sourceFile",""),f.get("sourceLine",""))' "$ips" >&2
    fi
    [ -n "$film" ] || { xcrun simctl io "$id" screenshot "$out" >/dev/null 2>&1 && { [ -n "$full" ] || sips -Z 1300 "$out" >/dev/null; } && echo "$out"; }
    if [ -e "$(xcrun simctl get_app_container "$id" $bundle data 2>/dev/null)/tmp/covered" ]; then # (DebugScene notes it)
      echo "A SYSTEM QUESTION COVERED THE APP: it is cleared now, take the picture again" >&2
      xcrun simctl spawn "$id" launchctl stop com.apple.SpringBoard
      sleep 6
      xcrun simctl bootstatus "$id" >/dev/null
    fi
    xcrun simctl terminate "$id" $bundle 2>/dev/null
    true
    ;;
  *)
    sed -n 2,19p "$0"; exit 2
    ;;
esac
