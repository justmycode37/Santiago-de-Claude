#!/bin/bash
# The only thing the building machine's key can do on this server (sshd starts it, as `kante-in`): hand over a finished
# release, which is tried beside the running one, then switched to, and gone back from when it does not answer.
#   begin | rsync … (into incoming/ only) | data | switch <release>
# 0 it runs, 2 this release will not do, 75 short of space or memory (try later).
set -euo pipefail
umask 022
trap '' HUP PIPE # (a line that breaks must not stop a switch half way)
HERE=${KANTE_HOME:-/var/lib/kante}
source "$(dirname "$0")/room.sh"
cd "$HERE"
say() { echo "server: $*" || true; }
now() { basename "$(readlink current 2>/dev/null || true)"; }
point() { ln -sfn "releases/$2" "$1.new" && mv -T "$1.new" "$1"; } # (at once: there is no moment without it)
ctl() { systemctl --no-ask-password "$1" "kante@$2.service"; }

# Read Result before stop or rollback resets it.
failure() {
  local result
  result=$(systemctl show "kante@$1.service" -p Result --value) || result=unknown
  say "$1 failed ($result)" >&2
  touch refused || true
  if [[ $result == oom-kill || $result == resources ]] || ! room; then echo 75; else echo 2; fi
}

begin() {
  # (what a transfer that failed has left goes first)
  room || rm -rf incoming
  room ||
    { say "too little room ($(free_gb .) GB here, $(free_gb /) GB on the machine): nothing taken" >&2 && exit 75; }
  mkdir -p incoming/{occupancy,profiles}
  # What is the same as in the running release is neither sent nor stored twice.
  [[ ! -d incoming/release ]] || return 0
  rm -rf incoming/part
  if [[ -d current/ ]]; then cp -al "$(readlink -f current)" incoming/part; else mkdir incoming/part; fi
  mv incoming/part incoming/release
}

# What changes without a release; the engine reads it within ten minutes.
data() {
  local d f
  for d in occupancy profiles; do
    for f in incoming/$d/*; do
      [[ ! -f $f ]] || mv -f "$f" "$d/"
    done
  done
}

# The release that is now current has to answer, or the one before is back.
settle() {
  local new=$1 old=$2 d rc
  if ctl restart current; then
    rm -f switching
    # Keep the event if the monitor was offline when it happened.
    [[ ! -e refused ]] || mv -f refused last-refusal
    say "$new runs"
    for d in releases/*; do
      [[ $d == "releases/$new" || $d == "releases/$old" ]] || rm -rf "$d"
    done
    return 0
  fi
  rc=$(failure current)
  if [[ -z $old || ! -d releases/$old ]]; then
    say "$new does not answer, and there is none to go back to" >&2
    return "$rc"
  fi
  point current "$old"
  if ctl restart current; then say "$new did not answer; went back to $old" >&2; else say "$new did not answer, and $old does not either" >&2; fi
  rm -rf "releases/$new" switching
  return "$rc"
}

switch() {
  local new=$1 old d rc
  [[ $new =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{7}$ ]] || { say "no such release" >&2 && exit 2; }
  # (a switch that was cut short, by a power cut for one: a trial may still run, or its release not have proved itself)
  ctl stop next || true
  rm -f next
  if [[ -e switching ]]; then
    settle "$(now)" "$(<switching)" || {
      rc=$?
      [[ $new != "$(now)" ]] || exit "$rc"
    }
  fi
  old=$(now)
  [[ $new != "$old" ]] || { rm -rf incoming/release && say "$new runs already" && return 0; }
  [[ -x incoming/release/kante && $(head -c 40 incoming/release/COMMIT) == "${new##*-}"* ]] || { say "$new is not complete" >&2 && exit 1; }
  rm -rf "releases/$new"
  mv incoming/release "releases/$new"
  for d in occupancy profiles shares state secrets; do rm -rf "releases/$new/data/$d" && ln -s "../../../$d" "releases/$new/data/$d"; done

  point next "$new"
  if ! ctl start next; then
    rc=$(failure next)
    ctl stop next || true
    rm -rf next "releases/$new"
    say "$new does not start here; ${old:-nothing} goes on" >&2
    exit "$rc"
  fi
  ctl stop next
  rm -f next

  echo "$old" >switching
  sync -f . # (all of it is on the disk before anything leads to it)
  point current "$new"
  settle "$new" "$old"
}

command=${SSH_ORIGINAL_COMMAND:-}
case $command in
  *--inplace* | *--append*) say "not here" >&2 && exit 1 ;; # (would write into the running release, which shares its files)
  "rsync --server "*) exec ${KANTE_RRSYNC:-rrsync} -wo "$HERE/incoming" ;;
  begin | data | "switch "*)
    exec 9>lock
    flock -w 300 9 || { say "busy" >&2 && exit 1; }
    case $command in
      begin) begin ;;
      data) data ;;
      *) switch "${command#switch }" ;;
    esac
    ;;
  *) say "not here" >&2 && exit 1 ;;
esac
