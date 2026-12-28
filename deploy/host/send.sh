#!/bin/bash
# Sends the release that runs here, when it has proved itself, to the always-on server (kante-send.timer, as `kante-send`).
# Nothing is lost when that one or this machine is off: the next run sends what is new then.
#   /etc/kante-send/server: the server's address; key and known_hosts beside it.
set -euo pipefail
CONF=${KANTE_SEND_CONF:-/etc/kante-send} FROM=${KANTE_SEND_FROM:-/var/lib/kante/kante-host} STATE=${STATE_DIRECTORY:?}
server=kante@$(<"$CONF/server")
SSH="${KANTE_SSH:-ssh} -i $CONF/key -o IdentitiesOnly=yes -o UserKnownHostsFile=$CONF/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15"

[[ ! -e $FROM/state/attempt ]] || exit 0 # a deploy is at work; "current" may not have proved itself yet
release=$(readlink -f "$FROM/current")
name=$(basename "$release")
files=$(find "$FROM/occupancy/" "$FROM/profiles/" -type f -printf '%f %T@ %s\n' | sort | sha256sum | cut -c1-16)
what="$name $files"
[[ $what != "$(cat "$STATE/sent" 2>/dev/null)" ]] || exit 0

$SSH "$server" begin
# (links are left out: they lead to what is this machine's own, its keys among them)
copy() { rsync -rpc --no-links --no-specials --no-devices --delete --compress --compress-choice=zstd --compress-level=1 -e "$SSH" "$1/" "$server:$2/"; }
copy "$release" release
copy "$FROM/occupancy" occupancy
copy "$FROM/profiles" profiles
# Another release may have come meanwhile, and this one's files packed or gone.
[[ $(readlink -f "$FROM/current") == "$release" && ! -e $FROM/state/attempt ]] || { echo "send: a newer release came; next time" && exit 0; }
rc=0
$SSH "$server" "switch $name" || rc=$?
((rc == 0 || rc == 2)) || exit 1
# (one the server refused is not sent again; the next one is)
echo "$what" >"$STATE/sent"
exit "$rc"
