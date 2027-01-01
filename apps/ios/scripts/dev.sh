#!/bin/bash
# Builds and photographs the app from the command line, for several checkouts on one Mac at once: one build at a time and at most two simulators,
# whoever asks (the others wait their turn). SANTIAGO_SIMULATORS: more of them, on a Mac that has the CPUs and the memory (up to 6).
# No test runs in a simulator: scripts/test-logic.sh and scripts/test-app.sh run on the Mac itself (docs/no-simulator.md).
#
#   scripts/dev.sh build                       compile; prints errors and warnings only
#   scripts/dev.sh shot <scene> <out.png> [--memory] [--dark] [--wait 8] [--loc 46.949,7.439] [--text XXXL] [--lang de] [--calm] [--contrast] [--phone SE] [--full] [--film 30] [-- -key value …]
#       runs the built app in a scene (App/DebugScene.swift: "home", "journeys:Bern>Zürich HB" …) and takes a picture
#       --calm: Reduce Motion and Reduce Transparency are on for this picture; --contrast: Increase Contrast is
#       --phone SE: the smallest iPhone (375 × 667, with a home button), started for this picture only
#       --memory: what iOS counts for the app in front, 5 and 35 s behind another one, and in front again;
#       --full: every pixel of the screen; --film <seconds>: instead of a picture a recording from the app's start on (out.mp4)
#   scripts/dev.sh archive [out.xcarchive]     a release archive for devices, unsigned: does it build and hold what the App Store asks for?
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
  grep -E "error:|warning:|BUILD" | grep -vE "appintentsmetadataprocessor|IDERunDestination|sandbox-exec" |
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
# (what a build that failed leaves behind is the last one that did not: no pictures of that)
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

cmd="${1:-}"
shift || true
case "$cmd" in
  gen | build | archive)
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
    du -sh "$a"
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
    sed -n 2,15p "$0"; exit 2
    ;;
esac
