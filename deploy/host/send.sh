#!/bin/bash
# Sends the release that runs here, when it has proved itself, to the always-on server (kante-send.timer, as `kante-send`).
# Nothing is lost when that one or this machine is off: the next run sends what is new then.
set -euo pipefail
CONF=${KANTE_SEND_CONF:-/etc/kante-send} FROM=${KANTE_SEND_FROM:-/mnt/kante-host} STATE=${STATE_DIRECTORY:?}
server=kante-in@$(<"$CONF/server")
# (the key itself is with the agent)
SSH="${KANTE_SSH:-ssh} -i $CONF/key.pub -o IdentitiesOnly=yes -o UserKnownHostsFile=$CONF/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15"

# No deploy starts meanwhile, and none is under way or was cut short: "current" has proved itself.
exec 9<"$FROM/state/lock"
flock -n 9 || exit 0
[[ ! -e $FROM/state/attempt ]] || exit 0

name=$(basename "$(readlink "$FROM/current")")
data=$(find "$FROM/occupancy/" "$FROM/profiles/" -type f ! -name '*.part*' -printf '%f %T@ %s\n' | sort | sha256sum | cut -c1-16)
new() { [[ $2 != "$(cat "$STATE/$1" 2>/dev/null)" ]]; }
new data "$data" || new release "$name" || exit 0

# (links are left out: they lead to what is this machine's own; and downloads under way. The dates go along: by them the
# engine knows its prepared files, and one with another date is a new file there, not a new date on the running release's.)
copy() { rsync -rt --exclude="*.part*" --exclude=/data/{raw,secrets,shares,state,occupancy,profiles} --no-links --no-specials --no-devices --delete --compress --compress-choice=zstd --compress-level=1 --timeout=120 -e "$SSH" "$FROM/$1/" "$server:$2/"; }
$SSH "$server" begin
if new data "$data"; then
  copy occupancy occupancy
  copy profiles profiles
  $SSH "$server" data
  echo "$data" >"$STATE/data"
fi
if new release "$name"; then
  copy "releases/$name" release
  rc=0
  $SSH "$server" "switch $name" || rc=$?
  ((rc == 0 || rc == 2)) || exit 1
  # (one the server refused is not sent again; the next one is)
  echo "$name" >"$STATE/release"
  exit "$rc"
fi
