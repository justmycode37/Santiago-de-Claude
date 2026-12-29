#!/bin/bash
# The iPhone tests on one Mac, for whoever asks and from any computer: the one way to run them. One commit at a time, in the order they were asked
# for. The Mac fetches the commit from GitHub itself, so push first: nothing is copied to it.
#
#   scripts/mac-tests.sh            before a merge, the pushed commit of this branch: all the logic, all that needs the app, and one tap through each thing that
#                                   everybody does. Waits for its turn, shows what happens, ends with PASSED, FAILED or STOPPED and why
#   scripts/mac-tests.sh <branch>   the last commit of that branch
#   scripts/mac-tests.sh main       after a merge: finish the full set, including the slow screens and widgets. A clean branch run counts on the same tree.
#   scripts/mac-tests.sh status     what runs, what waits, and the last results
#
# On another computer than the Mac once: git config --global santiago.mac <its name for ssh>
#
# Breaking it off here (or losing the connection) does not stop the tests: ask again and it goes on showing them. A newer commit of the same
# branch takes the place of the older one, also while that runs. What has passed once is not tested again.
# A step is stopped, with the reason, when it writes nothing for 10 minutes, takes more than 6 GB of memory or leaves less than 3 GB of the disk.
# On the Mac all of it is in ~/santiago-tests: results/<commit>, and logs/<commit>/ with what each step wrote.
set -uo pipefail
home=$HOME/santiago-tests
repo=https://github.com/justmycode37/Santiago-de-Claude.git
over='^(PASSED|FAILED|STOPPED)'
there=(ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15)

on_mac() { # the same script there: it is sent along, so that every computer uses its own version of the asking
  if [ "$(uname)" = Darwin ]; then bash "$home/mac-tests.sh" "$@"; else "${there[@]}" "$mac" "bash santiago-tests/mac-tests.sh $*" </dev/null; fi
}
send() {
  local put='mkdir -p ~/santiago-tests/queue ~/santiago-tests/results ~/santiago-tests/logs && cat >~/santiago-tests/new.$$ && mv ~/santiago-tests/new.$$ ~/santiago-tests/mac-tests.sh'
  if [ "$(uname)" = Darwin ]; then bash -c "$put" <"$0"; else tr -d '\r' <"$0" | "${there[@]}" "$mac" "$put"; fi
}

# ---- on the Mac

# The line: files <time>+<branch, / as +> that hold the commit. Only --ask and --done change it, one at a time, under the lock `line`.
ticket_of() { ls "$home/queue" | branch="${1//\//+}" awk '{ b = $0; sub(/^[0-9]+\+/, "", b) } b == ENVIRON["branch"] { print; exit }'; }
with_commit() { grep -lxF "$2" "$home/queue"/* 2>/dev/null | grep "-$([ "$1" = main ] || echo v)e" '+main$' | head -1 | xargs basename 2>/dev/null; } # the place in the line of commit $2 of $1
line() { ls "$home/queue" | sort -t+ -k1,1n; }
of() { [ "$1" = main ] && echo "$2.whole" || echo "$2"; } # the name of the result of commit $2 of branch $1: main has more tests
work() {                                                  # starts the one that works through the line, unless it is there
  [ -n "$(ls "$home/queue")" ] || return 0
  nohup caffeinate -is lockf -kst 2 "$home/working" bash "$home/mac-tests.sh" --work >>"$home/work.log" 2>&1 </dev/null &
}

# Process $1 with the app in its simulator, which is nobody's child, and all that they started, also in groups of their own (as SwiftPM starts the tests, which it leaves behind when it is stopped)
own() {
  ps -axo pid=,ppid= | awk -v all="$1 $(pgrep -f "Devices/($(paste -sd '|' "$dd/parts/simulator" 2>/dev/null || echo none))/.*/Santiago" | tr '\n' ' ')" '{ of[$2] = of[$2] " " $1 } END { for (n = split(all, p, " "); i < n;) { printf "%s ", p[++i]; m = split(of[p[i]], k, " "); for (j = 1; j <= m; j++) p[++n] = k[j] } }'
}

# step <minutes> <name> command …: false when it failed, 9 when it was stopped (why: in $why)
step() {
  local most=$(($1 * 60)) name=$2 start=$SECONDS pid new seen="" since=$SECONDS report=$SECONDS big all ok latest
  shift 2
  why=
  say "$name begins"
  set -m
  "$@" >"$logs/$name.log" 2>&1 &
  pid=$!
  set +m
  while kill -0 $pid 2>/dev/null; do
    sleep 10
    new=$(stat -f '%m %z' "$logs/$name.log" "$logic/test.log" "$logic/test.log.others" "$dd"/parts/*.log 2>/dev/null)
    if [ "$new" != "$seen" ]; then seen=$new since=$SECONDS; fi
    if ((SECONDS - report >= 60)); then
      report=$SECONDS
      latest=$(ls -t "$logs/$name.log" "$logic/test.log" "$logic/test.log.others" "$dd"/parts/*.log 2>/dev/null | head -1)
      say "$name $((SECONDS - start)) s: ${latest##*/}, no change for $((SECONDS - since)) s, $(room) GB free"
    fi
    big=$(top -l 1 -o mem -n 8 -stats pid,mem,command | own=" $(own $pid) " awk '
      ($2 ~ /G/ ? $2 * 1024 : $2 ~ /M/ ? $2 + 0 : 0) >= 6144 && index(ENVIRON["own"], " " $1 " ") { print $2, $3, "(" $1 ")"; exit }')
    if [ $((SECONDS - since)) -ge 600 ]; then
      why="it wrote nothing for 10 minutes"
    elif [ -n "$big" ]; then
      why="too much memory: $big"
    elif [ "$(room)" -lt 3 ]; then
      why="the disk is full"
    elif [ $((SECONDS - start)) -ge $most ]; then
      why="it took more than $((most / 60)) minutes"
    elif [ "$(cat "$home/queue/$ticket" 2>/dev/null)" != "$sha" ]; then why="a newer commit of $branch is waiting"; fi
    if [ -n "$why" ]; then
      all=$(own $pid)
      kill -TERM $all 2>/dev/null
      sleep 5
      kill -KILL -- $all $(own $pid) -$pid 2>/dev/null
      break
    fi
  done
  wait $pid 2>/dev/null
  ok=$?
  cp "$logic/test.log" "$logs/$name-tests.log" 2>/dev/null
  [ -z "$why" ] || {
    say "$name was stopped after $(((SECONDS - start) / 60)) min: $why. The last it wrote:"
    tail -n 3 "$(ls -t "$logs/$name.log" "$logic/test.log" "$dd"/parts/*.log 2>/dev/null | head -1)" | cut -c1-300 | sed 's/^/  /' >>"$result"
    return 9
  }
  grep -aE '^(FAILED|SHAKY|PART .* STOPPED|NOT TESTED|error:|✘|THE BUILD FAILED)|error:|Test Case .*failed|Test run with|Executed [0-9]+ test|^[A-Za-z]+: [0-9]+ passed' "$logs/$name.log" | sed 's/^/  /' | head -80 >>"$result"
  say "$name $([ $ok = 0 ] && echo passed || echo failed) after $((SECONDS - start)) s"
  return $ok
}
say() { echo "$(date +%H:%M) $*" >>"$result"; }
room() { df -g "$home" | tail -1 | awk '{ print $4 }'; }

# The merge commit usually has another ID but exactly the same files. Include the
# runner and tools outside the checkout too. Missing evidence means a fresh run.
inputs() {
  # A local filter or external fixture may change the cases without changing their count.
  local dir=$1
  if compgen -e | grep -E '^(TEST_RUNNER_)?(SIGN_PHOTOS|WALK_ONLY|STATIONS|STATION_WITHOUT|STATION3D_PARITY|OWN_NONE|OWN_BREAKS|SEARCH_REPLAY|RIDE_LOG|WIDGET_LOOKS|TRIP_STATES|SANTIAGO_CHECK_SHADER_PACK)$' >/dev/null; then return 1; fi
  [ -s "$logic/Package.resolved" ] &&
    [ "$runner" = "$(shasum <"$code/apps/ios/scripts/mac-tests.sh")" ] &&
    [ -d "$dir/Products/Debug-iphonesimulator/Santiago.app" ] &&
    [ -s "$(ls -t "$dir"/Products/*.xctestrun | head -1)" ] || return 1
  {
    git -C "$code" rev-parse "$sha^{tree}" &&
      echo "$runner" &&
      sw_vers -buildVersion &&
      xcodebuild -version &&
      xcrun --sdk iphonesimulator --show-sdk-build-version &&
      xcrun simctl list -j | python3 -c '
import json, sys
info = json.load(sys.stdin)
builds = {r["identifier"]: r["buildversion"] for r in info["runtimes"] if r["isAvailable"]}
phones = sorted((d["name"], d["udid"], runtime, builds[runtime])
                for runtime, devices in info["devices"].items() for d in devices
                if d["isAvailable"] and d["name"] in ("Santiago A", "Santiago B"))
if [p[0] for p in phones] != ["Santiago A", "Santiago B"]: sys.exit(1)
print(phones)' &&
      (cd "$code/engine/rust" && rustc -Vv) &&
      node --version &&
      shasum <"$logic/Package.resolved" &&
      tar -cf - -C "$dir" Products
  } | shasum -a 256 | cut -d' ' -f1
}

# A receipt is published only after both the logic and every simulator group
# passed on the first attempt. The job log identifies the commit that ran them.
record_quick() {
  local key part
  [ ! -e "$dd/failed" ] || return 1
  grep -axq PASSED "$logs/logic.log" && ! grep -aq '^SHAKY' "$logs/logic.log" && [ ! -e "$dd/parts/again.log" ] || return 1
  for part in "$dd"/parts/[0-9]*.tests; do
    grep -aq '^Passed: ' "${part%.tests}.result" || return 1
  done
  cat "$dd"/parts/[0-9]*.covered >"$logs/selected" &&
    grep -q '^-only-testing:SantiagoTests/' "$logs/selected" &&
    grep -q '^-only-testing:SantiagoUITests/' "$logs/selected" || return 1
  # APFS clones share unchanged blocks. Only replace a good build after verifying its successor.
  if cp -cRp "$dd/Build/Products" "$logs/" && touch "$logs/Products" && key=$(inputs "$logs") &&
    { echo "$key" && shasum -a 256 <"$logs/selected"; } >"$logs/verified"; then
    ls -td "$home"/logs/*/Products | tail -n +3 | while read -r old; do rm -rf "$old"; done
  else
    rm -rf "${logs:?}/Products"
    return 1
  fi
}

verified_quick() {
  local key dir
  for dir in "$home"/logs/*; do
    [ -s "$dir/selected" ] && [ -f "$dir/verified" ] && [ -d "$dir/Products" ] || continue
    key=$(inputs "$dir") || continue
    { echo "$key" && shasum -a 256 <"$dir/selected"; } | cmp -s - "$dir/verified" || continue
    tail -1 "$home/results/${dir##*/}" | grep -q '^PASSED ' || continue
    echo "$dir/selected"
    return 0
  done
  return 1
}

# Before a merge: the logic on the Mac itself while the app is built, then the app in the simulator. (The logic's build goes first: one at a time.)
quick() {
  local logic_pid ok
  "$code/apps/ios/scripts/test-logic.sh" >"$logs/logic.log" 2>&1 &
  logic_pid=$!
  # The first Swift build writes here after taking the build lock. Rust setup can take longer than the build itself.
  while [ ! -s "$logic/test.log" ] && kill -0 "$logic_pid" 2>/dev/null; do sleep 1; done
  # (a test that taps through the app and was changed is run too)
  SANTIAGO_AFTER=$logic_pid "$code/apps/ios/scripts/dev.sh" test-all quick $(git -C "$code" diff --name-only "origin/main...$sha" -- apps/ios/SantiagoUITests | xargs -n1 basename)
  ok=$?
  wait "$logic_pid" || ok=1
  cat "$logs/logic.log"
  return $ok
}

test_one() { # the commit $sha of $branch: writes $result, whose last line is the outcome
  local bad=0 s behind covered=""
  say "$branch ${sha:0:9}, $(room) GB free"
  step 20 fetch bash "$home/mac-tests.sh" --fetch "$sha" && [ "$(git -C "$code" rev-parse HEAD)" = "$sha" ] || {
    echo "STOPPED: this commit could not be fetched from GitHub: ${why:-$(tail -1 "$logs/fetch.log")}" >>"$result"; return
  }
  behind=$(git -C "$code" rev-list --count "$sha..origin/main")
  [ "$behind" = 0 ] || say "NOTE: main has $behind commits that this one does not: what is tested is not what a merge would give"
  rm -rf "$dd/parts" "$logic/test.log"
  [ "$(room)" -ge 6 ] || rm -rf "${home:?}"/logs/*/Products
  # A warm run used up to 2 GiB. Allow a further GiB above the 3 GiB stop,
  # so a nearly full disk does not force two complete Swift builds every time.
  if [ -d "$dd/Build/Products" ] && [ -d "$logic/.build" ] && [ "$(room)" -ge 6 ]; then
    say "reusing both Swift builds, $(room) GB free"
  else
    [ "$(room)" -ge 8 ] || rm -rf "$dd" "$logic"
    [ "$(room)" -ge 8 ] || {
      echo "STOPPED: only $(room) GB of the disk are free, 8 are needed for a clean build" >>"$result"; return
    }
  fi
  if [ "$branch" = main ] && covered=$(verified_quick); then
    say "reusing the build, logic and simulator checks from $(basename "$(dirname "$covered")" | cut -c1-9)"
  fi
  # (without the engine's library the app is built without an engine of its own, and what goes on round it is not even compiled)
  for s in engine $([ "$branch" = main ] && echo logic memory app || echo quick); do
    if [ -n "$covered" ] && { [ "$s" = engine ] || [ "$s" = logic ]; }; then continue; fi
    case $s in
      engine) step 40 $s "$code/apps/ios/scripts/build-engine.sh" aarch64-apple-ios-sim ;;
      logic) step 40 $s "$code/apps/ios/scripts/test-logic.sh" ;;
      memory) step 20 $s "$code/apps/ios/scripts/test-logic.sh" --asan --filter DecodeSafetyTests ;;
      app) SANTIAGO_COVERED="$covered" step 180 $s "$code/apps/ios/scripts/dev.sh" test-all ;;
      quick) step 60 $s quick ;;
    esac
    case $? in
      0) if [ "$s" = quick ]; then record_quick || say "no reusable result for this run"; fi ;;
      9)
        echo "STOPPED: $s, $why" >>"$result"; return
        ;;
      *)
        bad=1
        [ $s != engine ] || break
        ;;
    esac
  done
  mkdir -p "$logs/parts"
  cp "$dd"/parts/*.log "$logs/parts/" 2>/dev/null
  [ $bad = 0 ] && echo "PASSED ${sha:0:9} $(date '+%F %H:%M')" >>"$result" || echo "FAILED ${sha:0:9} $(date '+%F %H:%M'), logs on the Mac: $logs" >>"$result"
}

case "${1:-}" in
  --ask) # <branch> <commit>
    result="$home/results/$(of "$2" "$3")"
    if tail -1 "$result" 2>/dev/null | grep -q '^PASSED'; then exit 0; fi
    if [ -s "$result" ] && ! tail -1 "$result" | grep -qE "$over"; then exit 0; fi # (it runs)
    [ -z "$(with_commit "$2" "$3")" ] || exit 0
    ticket=$(ticket_of "$2")
    rm -f "$result"
    echo "$3" >"$home/ticket" && mv "$home/ticket" "$home/queue/${ticket:-$(date +%s)+${2//\//+}}"
    exit
    ;;
  --done) # <ticket> <commit>: unless a newer commit took the place meanwhile
    [ "$(cat "$home/queue/$2" 2>/dev/null)" != "$3" ] || rm -f "$home/queue/$2"
    exit
    ;;
  --fetch) # <commit>
    export GIT_TERMINAL_PROMPT=0
    cd "$home" || exit
    [ -d code/.git ] || { rm -rf code code.new && git clone --progress --no-checkout --filter=blob:none "$repo" code.new && mv code.new code; } || exit
    rm -f code/.git/*.lock
    git -C code fetch --progress origin main "$2" && git -C code checkout --progress -f --detach "$2" && git -C code clean -ffdxq
    exit
    ;;
  --show) # <branch> <commit> <lines already shown>
    work
    result="$home/results/$(of "$2" "$3")"
    n=$(cat "$result" 2>/dev/null | wc -l)
    # (shorter than what was shown: it was asked for and tested again meanwhile)
    if [ $n -gt 0 ] && [ $n -lt "$4" ]; then tail -1 "$result" | grep -E "$over"; elif [ $n -gt 0 ]; then tail -n +$(($4 + 1)) "$result"; else
      ticket=$(with_commit "$2" "$3")
      if [ -n "$ticket" ]; then echo "waits: $(line | grep -nxF "$ticket" | cut -d: -f1). in the line"; else echo "STOPPED: a newer commit of the branch took its place"; fi
    fi
    exit
    ;;
  --status)
    if [ -n "$(line)" ] && lockf -kst 0 "$home/working" true; then
      echo "Queue idle. Ask for the waiting branch again to restart the worker."
    fi
    echo "in the line:"
    line | while read -r t; do
      sha=$(cat "$home/queue/$t")
      branch=$(echo "${t#*+}" | tr + /)
      echo "  $branch ${sha:0:9}: $(tail -1 "$home/results/$(of "$branch" "$sha")" 2>/dev/null || echo waits)"
    done
    echo "last results:"
    ls -t "$home/results" | head -8 | while read -r r; do ! grep -qE "$over" "$home/results/$r" || echo "  $(head -1 "$home/results/$r" | cut -d' ' -f2,3 | tr -d ,) $(tail -1 "$home/results/$r")"; done
    exit
    ;;
  --work)
    unset SANTIAGO_COVERED TEST_RUNNER_TRIP_STATES TEST_RUNNER_WIDGET_LOOKS
    # Use the same per-user Swift build and lock directories even over SSH.
    TMPDIR=$(getconf DARWIN_USER_TEMP_DIR) || exit 1
    export TMPDIR
    # Both the simulator library and the rules used by Swift tests survive the next clean checkout.
    export CARGO_TARGET_DIR="$home/engine.noindex"
    # Leave memory for the logic tests and simulators on the 8 GB runner.
    export SANTIAGO_BUILD_JOBS=4
    export PATH="$HOME/.local/bin:/opt/homebrew/bin:$HOME/.cargo/bin:$PATH" SANTIAGO_DERIVED="$home/derived.noindex" # (named so, Spotlight leaves it alone: it took a whole core beside the tests)
    runner=$(shasum <"$0") || exit 1
    code=$home/code dd=$SANTIAGO_DERIVED
    logic="${TMPDIR:-/tmp}/santiago-logic-$(echo "$code/apps/ios" | shasum | cut -c1-8)"
    # (only one works at a time: what has no end now was being tested when the Mac went down)
    for r in "$home"/results/*; do
      [ ! -s "$r" ] || tail -1 "$r" | grep -qE "$over" || echo "STOPPED: the Mac was switched off or restarted during the tests" >>"$r"
    done
    while ticket=$(line | head -1) && [ -n "$ticket" ]; do
      sha=$(cat "$home/queue/$ticket") branch=$(echo "${ticket#*+}" | tr + /)
      result="$home/results/$(of "$branch" "$sha")" logs="$home/logs/$(of "$branch" "$sha")"
      if [ ${#sha} = 40 ] && [ ! -s "$result" ]; then
        rm -rf "$logs"
        mkdir -p "$logs"
        test_one
      fi
      lockf -k "$home/line" bash "$home/mac-tests.sh" --done "$ticket" "$sha"
      ls -t "$home/logs" | tail -n +11 | while read -r old; do rm -rf "${home:?}/logs/$old"; done
      # Keep the same lock, but pick up runner updates even when the queue never empties.
      if [ "$(shasum <"$home/mac-tests.sh")" != "$runner" ]; then exec bash "$home/mac-tests.sh" --work; fi
    done
    exit
    ;;
esac

# ---- where it is asked for

mac=$(git config santiago.mac)
[ "$(uname)" = Darwin ] || [ -n "$mac" ] || {
  echo "which Mac? git config --global santiago.mac <its name for ssh>" >&2; exit 2
}
[ "${1:-}" != status ] || {
  on_mac --status; exit
}
branch=${1:-$(git rev-parse --abbrev-ref HEAD)}
sha=$(git ls-remote "$repo" "refs/heads/$branch" | cut -f1)
case "$branch" in *[!A-Za-z0-9._/-]*)
  echo "a branch with such a name cannot be tested: $branch" >&2; exit 2
  ;;
esac
[ -n "$sha" ] || {
  echo "GitHub has no branch $branch: push it first" >&2; exit 2
}
[ $# -gt 0 ] || [ "$sha" = "$(git rev-parse HEAD)" ] || {
  echo "the last commit of $branch is not pushed" >&2; exit 2
}
send || {
  echo "the Mac cannot be reached: nothing was tested" >&2; exit 3
}
if [ "$(uname)" = Darwin ]; then lockf -k "$home/line" bash "$home/mac-tests.sh" --ask "$branch" "$sha"; else "${there[@]}" "$mac" "lockf -k santiago-tests/line bash santiago-tests/mac-tests.sh --ask $branch $sha" </dev/null; fi || exit 3
shown=0 last= lost=0
while :; do
  if new=$(on_mac --show "$branch" "$sha" $shown); then lost=0; else
    lost=$((lost + 1))
    [ $lost != 3 ] || echo "the Mac does not answer; the tests may go on there: waiting for it"
    new=
  fi
  case "$new" in "") ;; "waits:"*)
    [ "$new" = "$last" ] || echo "$new"
    last=$new
    ;;
  *)
    echo "$new"
    shown=$((shown + $(echo "$new" | wc -l)))
    if echo "$new" | grep -qE "$over"; then
      echo "$new" | grep -q '^PASSED'; exit
    fi
    ;;
  esac
  sleep 20
done
