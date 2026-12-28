#!/bin/bash
# Every iPhone test on one Mac, for whoever asks and from any computer: the one way to run them all. One commit at a time, in the order they
# were asked for, main first; the others wait. The Mac fetches the commit from GitHub itself, so push first: nothing is copied to it.
#
#   scripts/mac-tests.sh            the pushed commit of this branch: waits for its turn, shows what happens, ends with PASSED, FAILED or STOPPED and why
#   scripts/mac-tests.sh <branch>   the last commit of that branch (main, say)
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

on_mac() { # the same script there: it is sent along, so that every computer uses its own version of the asking
  if [ "$(uname)" = Darwin ]; then bash "$home/mac-tests.sh" "$@"; else ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 "$mac" "bash santiago-tests/mac-tests.sh $*" </dev/null; fi
}
send() {
  local put='mkdir -p ~/santiago-tests/queue ~/santiago-tests/results ~/santiago-tests/logs && cat >~/santiago-tests/new.$$ && mv ~/santiago-tests/new.$$ ~/santiago-tests/mac-tests.sh'
  if [ "$(uname)" = Darwin ]; then bash -c "$put" <"$0"; else tr -d '\r' <"$0" | ssh -o BatchMode=yes -o ConnectTimeout=20 "$mac" "$put"; fi
}

# ---- on the Mac

ticket_of() { ls "$home/queue" | grep -E "^[0-9]+\+${1//\//+}\$" | head -1; } # the place in the line of branch $1
line() { ls "$home/queue" | sort -t+ -k1,1n | awk -F+ '$2 == "main" && NF == 2 { print; next } { rest = rest $0 "\n" } END { printf "%s", rest }'; }
work() { # starts the one that works through the line, unless it is there
  [ -n "$(ls "$home/queue")" ] || return 0
  nohup caffeinate -is lockf -kst 0 "$home/working" bash "$home/mac-tests.sh" --work >>"$home/work.log" 2>&1 </dev/null &
}

# step <minutes> <name> command …: false when it failed, 9 when it was stopped (why: in $why)
step() {
  local most=$(($1 * 60)) name=$2 start=$SECONDS pid new seen="" since=$SECONDS big ok
  shift 2
  why=
  say "$name begins"
  set -m
  "$@" >"$logs/$name.log" 2>&1 &
  pid=$!
  set +m
  while kill -0 $pid 2>/dev/null; do
    sleep 10
    new=$(stat -f '%m %z' "$logs/$name.log" "$logic/test.log" "$dd"/parts/*.log 2>/dev/null)
    if [ "$new" != "$seen" ]; then seen=$new since=$SECONDS; fi
    big=$(top -l 1 -o mem -n 6 -stats mem,command | grep -E '^[0-9]+G' | grep -E 'xctest|swift|Santiago|xcodebuild|clang|SWB|node' | awk '$1 + 0 >= 6 { print $1, $2 }' | head -1)
    if [ $((SECONDS - since)) -ge 600 ]; then
      why="it wrote nothing for 10 minutes"
    elif [ -n "$big" ]; then
      why="too much memory: $big"
    elif [ "$(room)" -lt 3 ]; then
      why="the disk is full"
    elif [ $((SECONDS - start)) -ge $most ]; then
      why="it took more than $((most / 60)) minutes"
    elif [ "$branch" != main ] && [ "$(cat "$home/queue/$ticket" 2>/dev/null)" != "$sha" ]; then why="a newer commit of $branch is waiting"; fi
    if [ -n "$why" ]; then
      kill -TERM -- -$pid 2>/dev/null
      sleep 5
      kill -KILL -- -$pid 2>/dev/null
      break
    fi
  done
  wait $pid 2>/dev/null
  ok=$?
  cp "$logic/test.log" "$logs/$name-tests.log" 2>/dev/null
  [ -z "$why" ] || {
    say "$name was stopped after $(((SECONDS - start) / 60)) min: $why. The last it wrote:"
    tail -n 3 "$(ls -t "$logs/$name.log" "$logic/test.log" "$dd"/parts/*.log 2>/dev/null | head -1)" | cut -c1-300 >>"$result"
    return 9
  }
  grep -aE '^(FAILED|SHAKY|PART .* STOPPED|NOT TESTED|error:|✘|THE BUILD FAILED)|error:|Test Case .*failed|Test run with|Executed [0-9]+ test|^[A-Za-z]+: [0-9]+ passed' "$logs/$name.log" | sed 's/^/  /' | head -80 >>"$result"
  say "$name $([ $ok = 0 ] && echo passed || echo failed) after $(((SECONDS - start) / 60)) min"
  return $ok
}
say() { echo "$(date +%H:%M) $*" >>"$result"; }
room() { df -g "$home" | tail -1 | awk '{ print $4 }'; }

test_one() { # the commit $sha of $branch: writes $result, whose last line is the outcome
  local bad=0 s behind
  say "$branch ${sha:0:9}, $(room) GB free"
  [ -d "$code/.git" ] || git clone -q --no-checkout --filter=blob:none "$repo" "$code" || {
    echo "STOPPED: GitHub cannot be reached" >>"$result"; return
  }
  git -C "$code" fetch -q origin main "$sha" && git -C "$code" checkout -qf --detach "$sha" && git -C "$code" clean -ffdxq || {
    echo "STOPPED: this commit cannot be fetched from GitHub" >>"$result"; return
  }
  behind=$(git -C "$code" rev-list --count "$sha..origin/main")
  [ "$behind" = 0 ] || say "NOTE: main has $behind commits that this one does not: what is tested is not what a merge would give"
  # (what the runs before left makes the next one quicker, but goes first when there is little room)
  [ "$(room)" -ge 10 ] || rm -rf "$dd" "$logic"
  [ "$(room)" -ge 8 ] || {
    echo "STOPPED: only $(room) GB of the disk are free, 8 are needed" >>"$result"; return
  }
  rm -rf "$dd/parts" "$logic/test.log"
  for s in logic memory app; do
    case $s in
      logic) step 40 $s "$code/apps/ios/scripts/test-logic.sh" ;;
      memory) step 20 $s "$code/apps/ios/scripts/test-logic.sh" --asan --filter DecodeSafetyTests ;;
      app) step 180 $s "$code/apps/ios/scripts/dev.sh" test-all ;;
    esac
    case $? in 0) ;; 9)
      echo "STOPPED: $s, $why" >>"$result"; return
      ;;
    *) bad=1 ;; esac
  done
  mkdir -p "$logs/parts"
  cp "$dd"/parts/*.log "$logs/parts/" 2>/dev/null
  [ $bad = 0 ] && echo "PASSED ${sha:0:9} $(date '+%F %H:%M')" >>"$result" || echo "FAILED ${sha:0:9} $(date '+%F %H:%M'), logs on the Mac: $logs" >>"$result"
}

case "${1:-}" in
  --ask) # <branch> <commit>
    ticket=$(ticket_of "$2")
    result="$home/results/$3"
    if grep -q '^PASSED' "$result" 2>/dev/null; then exit; fi
    [ -n "$ticket" ] && [ "$(cat "$home/queue/$ticket")" = "$3" ] || {
      rm -f "$result"
      echo "$3" >"$home/queue/${ticket:-$(date +%s)+${2//\//+}}"
    }
    work
    exit
    ;;
  --show) # <branch> <commit> <lines already shown>
    work
    if [ -e "$home/results/$3" ]; then tail -n +$(($4 + 1)) "$home/results/$3"; else
      ticket=$(ticket_of "$2")
      if [ -n "$ticket" ] && [ "$(cat "$home/queue/$ticket")" = "$3" ]; then echo "waits: $(line | grep -nxF "$ticket" | cut -d: -f1). in the line"; else echo "STOPPED: a newer commit of $2 took its place"; fi
    fi
    exit
    ;;
  --status)
    work
    echo "in the line:"
    line | while read -r t; do
      sha=$(cat "$home/queue/$t")
      echo "  $(echo "${t#*+}" | tr + /) ${sha:0:9}: $(tail -1 "$home/results/$sha" 2>/dev/null || echo waits)"
    done
    echo "last results:"
    ls -t "$home/results" | head -8 | while read -r r; do ! grep -qE "$over" "$home/results/$r" || echo "  $(head -1 "$home/results/$r" | cut -d' ' -f2,3 | tr -d ,) $(tail -1 "$home/results/$r")"; done
    exit
    ;;
  --work)
    export PATH="$HOME/.local/bin:/opt/homebrew/bin:$PATH" SANTIAGO_DERIVED="$home/derived"
    code=$home/code dd=$SANTIAGO_DERIVED
    logic="${TMPDIR:-/tmp}/santiago-logic-$(echo "$code/apps/ios" | shasum | cut -c1-8)"
    while ticket=$(line | head -1) && [ -n "$ticket" ]; do
      sha=$(cat "$home/queue/$ticket") branch=$(echo "${ticket#*+}" | tr + /)
      result="$home/results/$sha" logs="$home/logs/$sha"
      if [ -s "$result" ]; then # (it was being tested when the Mac went down)
        echo "STOPPED: the Mac was switched off or restarted during the tests" >>"$result"
      else
        rm -rf "$logs"
        mkdir -p "$logs"
        test_one
      fi
      [ "$(cat "$home/queue/$ticket" 2>/dev/null)" != "$sha" ] || rm -f "$home/queue/$ticket"
      ls -t "$home/logs" | tail -n +11 | while read -r old; do rm -rf "${home:?}/logs/$old"; done
    done
    exit
    ;;
esac

# ---- where it is asked for

mac=$(git config santiago.mac)
[ "$(uname)" = Darwin ] || [ -n "$mac" ] || {
  echo "which Mac? git config --global santiago.mac <its name for ssh>" >&2; exit 2
}
send || {
  echo "the Mac cannot be reached: nothing was tested" >&2; exit 3
}
[ "${1:-}" != status ] || {
  on_mac --status; exit
}
branch=${1:-$(git rev-parse --abbrev-ref HEAD)}
sha=$(git ls-remote "$repo" "refs/heads/$branch" | cut -f1)
[ -n "$sha" ] || {
  echo "GitHub has no branch $branch: push it first" >&2; exit 2
}
[ $# -gt 0 ] || [ "$sha" = "$(git rev-parse HEAD)" ] || {
  echo "the last commit of $branch is not pushed" >&2; exit 2
}
on_mac --ask "$branch" "$sha" || exit 3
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
