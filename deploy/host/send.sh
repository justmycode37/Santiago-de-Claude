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
# Only a successful switch advances "release". Keep a refusal separate, so a later
# release can go straight through and a bad one never blocks new forecasts.
ready() {
  local refused count after
  record=$STATE/$1-refused key=$2 tries=0
  if [[ -s $record ]] && read -r refused count after <"$record" && [[ $refused == "$key" ]]; then
    tries=$count
    ((after > 0 && after <= $(date +%s)))
    return
  fi
  return 0
}
release=0
if new release "$name" && ready release "$name"; then
  release=1
elif ! new data "$data" || ! ready data "$data"; then
  exit 0
fi

refused() {
  local rc=$1 delays=(600 1800 7200) after=0
  # A broken connection is still tried next minute. Only the receiver can refuse a release.
  ((rc == 75 || rc == 2)) || exit "$rc"
  if ((rc == 75 && tries < ${#delays[@]})); then
    after=$(($(date +%s) + delays[tries]))
    echo "$key: retry in ${delays[tries]} s" >&2
  else
    echo "$key: waiting for a new version or manual retry" >&2
  fi
  echo "$key $((tries + 1)) $after" >"$record"
  # When nothing was admitted, don't immediately retry the same transfer for its data.
  if [[ $2 == begin ]] && ((release)) && new data "$data"; then
    echo "$data $((tries + 1)) $after" >"$STATE/data-refused"
  fi
  exit "$rc"
}

# (links are left out: they lead to what is this machine's own; and downloads under way. The dates go along: by them the
# engine knows its prepared files, and one with another date is a new file there, not a new date on the running release's.)
# Only live feed matching uses a build artifact at runtime. The query indexes stay with the packer.
copy() { rsync -rt --include=/data/built/timetable.bin --exclude='/data/built/*' --exclude="*.part*" --exclude=/data/{raw,secrets,state,occupancy,profiles} --no-links --no-specials --no-devices --delete --compress --compress-choice=zstd --compress-level=1 --timeout=120 -e "$SSH" "$FROM/$1/" "$server:$2/"; }
$SSH "$server" begin || refused "$?" begin
if new data "$data"; then
  copy occupancy occupancy
  copy profiles profiles
  $SSH "$server" data
  echo "$data" >"$STATE/data"
  rm -f "$STATE/data-refused"
fi
if ((release)); then
  copy "releases/$name" release
  $SSH "$server" "switch $name" || refused "$?" switch
  echo "$name" >"$STATE/release"
  rm -f "$STATE/release-refused"
fi
