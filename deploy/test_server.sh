#!/usr/bin/env bash
# How a release gets from the building machine to the always-on server (host/send.sh, server/receive.sh), without either:
# bash deploy/test_server.sh
set -euo pipefail
cd "$(dirname "$0")"
here=$PWD fails=0
check() {
  local what=$1
  shift
  if "$@"; then echo "ok    $what"; else echo "FAIL  $what" && fails=$((fails + 1)); fi
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp"/{bin,conf,state} "$tmp"/from/{state,occupancy,profiles,secrets,releases} "$tmp"/server/{releases,occupancy,profiles,state,secrets}
export PATH=$tmp/bin:$PATH KANTE_HOME=$tmp/server KANTE_FREE_GB=0
export KANTE_SEND_CONF=$tmp/conf KANTE_SEND_FROM=$tmp/from STATE_DIRECTORY=$tmp/state KANTE_SSH=$tmp/bin/ssh
echo server >"$tmp/conf/server" && : >"$tmp/from/state/lock"
# ssh: the last words are the command, which the server's sshd hands to receive.sh
cat >"$tmp/bin/ssh" <<END
#!/bin/bash
[[ ! -e $tmp/off ]] || exit 255
while [[ \$1 != server && \$1 != kante-in@server ]]; do shift; done
shift
echo "\$*" >>$tmp/asked
SSH_ORIGINAL_COMMAND="\$*" exec bash $here/server/receive.sh
END
# systemctl: start does nothing when it runs already; a release starts unless it holds a file "bad" (never) or "bad-current" (only not as the running one)
cat >"$tmp/bin/systemctl" <<END
#!/bin/bash
if [[ \$1 == show ]]; then
  if [[ -e $tmp/oom ]]; then echo oom-kill; else echo exit-code; fi
  exit 0
fi
which=\$3
which=\${which#kante@} && which=\${which%.service}
echo "\$2 \$which \$(readlink $tmp/server/\$which)" >>$tmp/did
[[ \$2 == stop ]] && rm -f $tmp/up-\$which && exit 0
[[ \$2 == start && -e $tmp/up-\$which ]] && exit 0
touch $tmp/up-\$which
[[ ! ( \$which == next && -e $tmp/oom ) ]] || exit 1
[[ ! -e $tmp/server/\$which/bad && ! ( \$which == current && -e $tmp/server/\$which/bad-current ) ]]
END
cat >"$tmp/bin/date" <<'END'
#!/bin/bash
if [[ $1 == +%s ]]; then echo "$clock"; else exec /bin/date "$@"; fi
END
export clock=1800000000
chmod +x "$tmp"/bin/*
echo key >"$tmp/from/secrets/otd.json" && echo own >"$tmp/server/secrets/otd.json"
echo forecast >"$tmp/from/occupancy/occupancy.zip"

release() { # <name> [file…]: as deploy.sh leaves one
  local d=$tmp/from/releases/$1 f
  mkdir -p "$d"/data/{built,client/ab}
  echo program >"$d/kante" && chmod +x "$d/kante"
  echo "${1##*-}000" >"$d/COMMIT"
  echo same >"$d/data/client/ab/base.bin" && touch -d 2027-01-01 "$d/data/client/ab/base.bin"
  echo same >"$d/data/client/ab/meta.pb"
  echo index >"$d/data/built/search.bin"
  echo "$1" >"$d/data/built/timetable.bin"
  for f in occupancy secrets raw; do ln -s "$tmp/from/$f" "$d/data/$f"; done
  for f in "${@:2}"; do touch "$d/$f"; done
  touch -d "${1:0:8} 01:02:03.456789012" "$d"/{kante,COMMIT} "$d/data/client/ab/meta.pb" "$d/data/built/timetable.bin"
  ln -sfn "$d" "$tmp/from/current"
}
send() { bash host/send.sh >"$tmp/out" 2>&1; }
runs() { [[ $(readlink "$tmp/server/current") == "releases/$1" ]]; }
kept() { [[ $(ls "$tmp/server/releases" | tr '\n' ' ') == "$1 " ]]; }
A=20270101-000000-aaaaaaa B=20270102-000000-bbbbbbb C=20270103-000000-ccccccc D=20270104-000000-ddddddd

release $A
touch "$tmp/from/state/attempt"
send && check "nothing is sent while a deploy is at work" [ ! -e "$tmp/asked" ]
rm "$tmp/from/state/attempt"
check "nor while one has the lock" flock "$tmp/from/state/lock" bash host/send.sh
check "(nothing was asked)" [ ! -e "$tmp/asked" ]
touch "$tmp/off"
check "a server that is off is an error" bash -c '! bash host/send.sh 2>/dev/null'
rm "$tmp/off"
check "and is sent to when it is back" send
check "the first release runs" runs $A
check "its keys are the server's own" [ "$(cat "$tmp/server/current/data/secrets/otd.json")" == own ]
check "no key was sent" bash -c "! grep -rlx key $tmp/server"
check "what changes by itself came along" [ "$(cat "$tmp/server/current/data/occupancy/occupancy.zip")" == forecast ]
check "nothing is left lying" [ ! -e "$tmp/server/incoming/release" -a ! -e "$tmp/server/next" ]
rm "$tmp/asked" && send
check "the same is not sent twice" [ ! -e "$tmp/asked" ]

echo half >"$tmp/from/occupancy/occupancy.zip.part.x"
release $B
rm "$tmp/from/releases/$B/data/secrets" && mkdir "$tmp/from/releases/$B/data/secrets" && echo wrong >"$tmp/from/releases/$B/data/secrets/otd.json"
rm -f "$tmp/did"
check "a new release is sent" send
check "and runs" runs $B
check "it was tried first, beside the running one" [ "$(sed -n 2p "$tmp/did")" == "start next releases/$B" ]
check "keys that lie in it are not taken" [ "$(cat "$tmp/server/current/data/secrets/otd.json")" == own ]
check "nor half a download" [ ! -e "$tmp/server/occupancy/occupancy.zip.part.x" ]
check "only the live timetable leaves the build cache" [ "$(ls "$tmp/server/current/data/built")" == timetable.bin ]
check "what is the same is stored once" [ "$tmp/server/releases/$A/data/client/ab/base.bin" -ef "$tmp/server/releases/$B/data/client/ab/base.bin" ]
dated() { [[ $(stat -c %y "$tmp/server/releases/$1/data/client/ab/meta.pb") == "${1:0:4}-${1:4:2}-${1:6:2} 01:02:03.456789012"* ]]; }
check "each release has its own files' dates, to the last digit" eval "dated $A && dated $B"
check "the one before is as it was" [ "$(cat "$tmp/server/releases/$A/data/built/timetable.bin")" == $A ]

release $C bad
chmod 600 "$tmp/from/releases/$C/data/client/ab/base.bin"
check "one that does not start is refused" bash -c '! bash host/send.sh >/dev/null 2>&1'
check "it is not recorded as delivered" grep -qx "$B" "$tmp/state/release"
check "the server remembers the refusal" test -e "$tmp/server/refused"
check "the running one was not touched" runs $B
check "nor its rights" [ -x "$tmp/server/current/kante" ]
rm "$tmp/asked" && send
check "and it is not sent again" [ ! -e "$tmp/asked" ]
echo changed >"$tmp/from/occupancy/occupancy.zip"
send
check "the refusal does not block a forecast" grep -qx changed "$tmp/server/occupancy/occupancy.zip"
check "nor does the forecast retry the bad release" runs "$B"
release $D bad-current
check "one that fails only when it is switched to" bash -c '! bash host/send.sh >/dev/null 2>&1'
check "is gone back from" runs $B
check "and leaves nothing" kept "$A $B"

release 20270105-000000-eeeeeee
check "after those the next one runs" send
check "a successful switch clears the alert" test ! -e "$tmp/server/refused"
check "only the last two are kept" kept "$B 20270105-000000-eeeeeee"
rm "$tmp/did"
echo tomorrow >"$tmp/from/occupancy/occupancy.zip"
check "a new forecast alone is sent" send
check "and needs no restart" [ "$(cat "$tmp/server/occupancy/occupancy.zip")" == tomorrow -a ! -e "$tmp/did" ]

asks() { SSH_ORIGINAL_COMMAND=$1 bash server/receive.sh >/dev/null 2>&1; }
for what in "" "bash" "cat secrets/otd.json" "switch ../../etc" "switch $B; id" "rsync --server --sender -r . secrets/" "rsync --server -r . ../releases/x/" "rsync --server -r --inplace . release/"; do
  check "the key cannot: ${what:-(a shell)}" bash -c "! $(declare -f asks); ! asks '$what'"
done
# cut short: the switch to E was made, but it never answered as the running one; then F comes, and a trial still runs
E=20270105-000000-eeeeeee F=20270106-000000-fffffff
touch "$tmp/server/releases/$E/bad-current" "$tmp/up-next" && echo $B >"$tmp/server/switching" && rm -f "$tmp/did"
release $F
check "after a power cut in a switch the next one runs" send
check "the one cut short was settled first" grep -q "restart current releases/$B" "$tmp/did"
check "the trial was a fresh one" grep -q "start next releases/$F" "$tmp/did"
check "and there is one to go back to that answers" kept "$B $F"
check "nothing is left of it" [ ! -e "$tmp/server/switching" ]
release 20270107-000000-abcdefa
echo next >"$tmp/from/occupancy/occupancy.zip"
check "without room nothing is taken" bash -c '! KANTE_FREE_GB=99999999 bash host/send.sh 2>/dev/null'
check "and the running one stays" runs $F
asked=$(wc -l <"$tmp/asked")
clock=$((clock + 599))
send
check "no retry a second early" test "$(wc -l <"$tmp/asked")" = "$asked"
clock=$((clock + 1))
check "the same release is tried once there is room" send
check "and runs then" runs 20270107-000000-abcdefa

G=20270108-000000-1234567
release "$G"
touch "$tmp/oom"
for delay in 600 1800 7200 0; do
  rc=0
  send || rc=$?
  check "an OOM is temporary" test "$rc" = 75
  check "the cooldown is $delay seconds (0 stops retries)" grep -qx "$G .* $((delay ? clock + delay : 0))" "$tmp/state/release-refused"
  clock=$((clock + delay))
done
clock=$((clock + 86400))
rm "$tmp/oom"
send
check "after three retries even a day later there is no fourth" test "$(grep -cx "switch $G" "$tmp/asked")" = 4
check "the last good release is still running" runs 20270107-000000-abcdefa
release 20270109-000000-abcdefb
check "a new release can go through immediately" send
check "and runs after a run of failed trials" runs 20270109-000000-abcdefb

# The probe runs the fake engine without notification credentials. Curl only records requests.
export KANTE_PROBE=$tmp/probe
mkdir "$tmp/watch" "$tmp/watch/current" "$tmp/urls"
for name in answer live room release; do echo "https://invalid.example/$name" >"$tmp/urls/$name"; done
cat >"$tmp/watch/current/kante" <<'END'
#!/bin/bash
[[ ! -v CREDENTIALS_DIRECTORY && ! -e off ]] || exit 1
printf 'trips=10\nrealtime_enabled=1\nrealtime_updated_at=%s\nrealtime_error=sensitive\n' "$updated"
END
cat >"$tmp/bin/curl" <<'END'
#!/bin/bash
echo "$*" >>args
cat >>pings
[[ ! -e broken ]] && echo OK
END
chmod +x "$tmp/watch/current/kante" "$tmp/bin/curl"
watch() (
  cd "$tmp/watch"
  : >pings
  updated=$1 bash "$here/server/watch.sh" probe >"$KANTE_PROBE" || true
  CREDENTIALS_DIRECTORY=$tmp/urls bash "$here/server/watch.sh" 2>log
)
touch "$tmp/watch/refused"
KANTE_FREE_GB=99999999 watch "$((clock - 301))"
check "alert independently on a refusal and low disk" test "$(grep -cE '/(release|room)/fail"' "$tmp/watch/pings")" = 2
check "stale live data stops its heartbeat" test "$(grep -c '/live' "$tmp/watch/pings")" = 0
check "the engine itself still answers" grep -q '/answer"' "$tmp/watch/pings"
touch "$tmp/watch/off"
watch "$clock"
check "no heartbeat for an engine that is down" test "$(grep -c /answer "$tmp/watch/pings")" = 0
rm "$tmp/watch/off" "$tmp/watch/refused"
watch "$clock"
check "all four send recovery" test "$(grep -cE '/(answer|live|room|release)"' "$tmp/watch/pings")" = 4
touch "$tmp/watch/broken"
rc=0
watch "$clock" || rc=$?
check "a failed notification is visible" test "$rc" = 1
check "one delivery failure cannot hide another" test "$(wc -l <"$tmp/watch/pings")" = 4
check "no credentials in logs or arguments" bash -c "! grep -E 'invalid.example|sensitive' $tmp/watch/{args,log} $tmp/probe"
touch "$tmp/watch/last-refusal"
watch "$clock" || true
rm "$tmp/watch/broken"
watch "$clock"
check "a refusal survives lost delivery and a later successful switch" grep -q '/release/fail"' "$tmp/watch/pings"
watch "$clock"
check "the recovery follows once the refusal got through" grep -q '/release"' "$tmp/watch/pings"

((fails == 0)) && echo "all passed" || { echo "$fails failed" && exit 1; }
