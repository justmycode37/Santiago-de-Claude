#!/bin/bash
# The only thing the building machine's key can do on this server (sshd starts it, as `kante`): hand over a finished
# release, which is tried beside the running one, then switched to, and gone back from when it does not answer.
#   current | begin | rsync … (into incoming/ only) | switch <release>
# Exit of switch: 0 it runs, 2 this release will not do (do not send it again).
set -euo pipefail
HOME_DIR=${KANTE_HOME:-/var/lib/kante}
MIN_FREE_GB=${KANTE_MIN_FREE_GB:-8}
cd "$HOME_DIR"
say() { echo "server: $*"; }
now() { basename "$(readlink current 2>/dev/null || true)"; }
point() { ln -sfn "releases/$2" "$1.new" && mv -T "$1.new" "$1"; } # (at once: there is no moment without it)
ctl() { systemctl --no-ask-password "$@"; }

begin() {
  local free
  free=$(($(df --output=avail -k . | tail -1) / 1048576))
  ((free >= MIN_FREE_GB)) || { say "only $free GB free, $MIN_FREE_GB needed: nothing taken" >&2 && exit 1; }
  mkdir -p incoming/{occupancy,profiles}
  # What is the same as in the running release is neither sent nor stored twice.
  [[ -d incoming/release ]] && return 0
  rm -rf incoming/part
  if [[ -d current/ ]]; then cp -al "$(readlink -f current)" incoming/part; else mkdir incoming/part; fi
  mv incoming/part incoming/release
}

switch() {
  local new=$1 old d f
  [[ $new =~ ^[0-9]{8}-[0-9]{6}-[0-9a-f]{7}$ ]] || { say "no such release" >&2 && exit 2; }
  for d in occupancy profiles; do
    for f in incoming/$d/*; do
      [[ ! -f $f ]] || cmp -s "$f" "$d/$(basename "$f")" || mv -f "$f" "$d/"
    done
  done
  old=$(now)
  [[ $new != "$old" ]] || { rm -rf incoming && say "$new runs already" && return 0; }
  [[ -x incoming/release/kante && $(<incoming/release/COMMIT) == "${new##*-}"* ]] || { say "$new is not complete" >&2 && exit 1; }
  rm -rf "releases/$new"
  mv incoming/release "releases/$new"
  rm -rf incoming
  for d in occupancy profiles shares state secrets; do ln -sfn "../../../$d" "releases/$new/data/$d"; done

  point next "$new"
  if ! ctl start kante@next.service; then
    ctl stop kante@next.service || true
    rm -rf next "releases/$new"
    say "$new does not start here; ${old:-nothing} goes on" >&2
    exit 2
  fi
  ctl stop kante@next.service
  rm -f next

  point current "$new"
  if ! ctl restart kante@current.service; then
    if [[ -n $old && -d releases/$old ]]; then
      point current "$old"
      ctl restart kante@current.service && say "$new did not answer; went back to $old" >&2 ||
        say "$new did not answer; went back to $old, which does not answer either" >&2
      rm -rf "releases/$new"
    else
      say "$new does not answer, and there is none to go back to" >&2
    fi
    exit 2
  fi
  say "$new runs"
  for d in releases/*; do
    [[ $d == "releases/$new" || $d == "releases/$old" ]] || rm -rf "$d"
  done
}

command=${SSH_ORIGINAL_COMMAND:-}
case $command in
  current) now ;;
  "rsync --server "*) mkdir -p incoming && exec ${KANTE_RRSYNC:-rrsync} -wo "$HOME_DIR/incoming" ;;
  begin | "switch "*)
    exec 9>lock
    flock -w 300 9 || { say "busy" >&2 && exit 1; }
    if [[ $command == begin ]]; then begin; else switch "${command#switch }"; fi
    ;;
  *) say "not here" >&2 && exit 1 ;;
esac
