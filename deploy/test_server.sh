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
mkdir -p "$tmp"/{bin,conf,state} "$tmp"/from/{state,occupancy,profiles,secrets,releases} "$tmp"/server/{releases,occupancy,profiles,shares,state,secrets}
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
which=\$3
which=\${which#kante@} && which=\${which%.service}
echo "\$2 \$which \$(readlink $tmp/server/\$which)" >>$tmp/did
[[ \$2 == stop ]] && rm -f $tmp/up-\$which && exit 0
[[ \$2 == start && -e $tmp/up-\$which ]] && exit 0
touch $tmp/up-\$which
[[ ! -e $tmp/server/\$which/bad && ! ( \$which == current && -e $tmp/server/\$which/bad-current ) ]]
END
chmod +x "$tmp"/bin/*
echo key >"$tmp/from/secrets/otd.json" && echo own >"$tmp/server/secrets/otd.json"
echo forecast >"$tmp/from/occupancy/occupancy.zip"

release() { # <name> [file…]: as deploy.sh leaves one
  local d=$tmp/from/releases/$1 f
  mkdir -p "$d"/data/{built,client/ab}
  echo program >"$d/kante" && chmod +x "$d/kante"
  echo "${1##*-}000" >"$d/COMMIT"
  echo same >"$d/data/built/same.bin" && touch -d 2027-01-01 "$d/data/built/same.bin"
  echo same >"$d/data/built/dated.bin"
  echo "$1" >"$d/data/built/new.bin"
  for f in occupancy secrets raw; do ln -s "$tmp/from/$f" "$d/data/$f"; done
  for f in "${@:2}"; do touch "$d/$f"; done
  touch -d "${1:0:8} 01:02:03.456789012" "$d"/{kante,COMMIT} "$d/data/built/"{dated,new}.bin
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
check "what is the same is stored once" [ "$tmp/server/releases/$A/data/built/same.bin" -ef "$tmp/server/releases/$B/data/built/same.bin" ]
dated() { [[ $(stat -c %y "$tmp/server/releases/$1/data/built/dated.bin") == "${1:0:4}-${1:4:2}-${1:6:2} 01:02:03.456789012"* ]]; }
check "each release has its own files' dates, to the last digit" eval "dated $A && dated $B"
check "the one before is as it was" [ "$(cat "$tmp/server/releases/$A/data/built/new.bin")" == $A ]

release $C bad
chmod 600 "$tmp/from/releases/$C/data/built/same.bin"
check "one that does not start is refused" bash -c '! bash host/send.sh >/dev/null 2>&1'
check "the running one was not touched" runs $B
check "nor its rights" [ -x "$tmp/server/current/kante" ]
rm "$tmp/asked" && send
check "and it is not sent again" [ ! -e "$tmp/asked" ]
release $D bad-current
check "one that fails only when it is switched to" bash -c '! bash host/send.sh >/dev/null 2>&1'
check "is gone back from" runs $B
check "and leaves nothing" kept "$A $B"

release 20270105-000000-eeeeeee
check "after those the next one runs" send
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
check "without room nothing is taken" bash -c '! KANTE_FREE_GB=99999999 bash host/send.sh 2>/dev/null'
check "and the running one stays" runs $F

((fails == 0)) && echo "all passed" || { echo "$fails failed" && exit 1; }
