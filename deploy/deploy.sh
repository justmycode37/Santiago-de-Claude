#!/usr/bin/env bash
# Manage and deploy the Kante engine from origin/main.
#   deploy/deploy.sh [--force | --install [--no-tunnel | --test] | --status | --tunnel | --refresh-data [--now]]
# Exit: 0 ok/noop, 1 build/release/feature guard failed.
set -euo pipefail

ROOT=$HOME/kante-host
log() { echo "deploy: $*"; }
meta_field() { sed -n "s/^$1=//p"; }
has_fetch() { grep -q -- "$1" "${2:-engine/scripts/fetch-data.sh}" 2>/dev/null; }
cur_rel() { readlink "$ROOT/current" 2>/dev/null || true; }
meta() { engine_meta; }

engine_meta() { "${1:-$ROOT/current/kante}" probe --url "http://127.0.0.1:$PORT" --meta 2>/dev/null; }
engine_search() { "$ROOT/current/kante" probe --url "http://127.0.0.1:$PORT" --search "$1" 2>/dev/null; }
load_config() {
  # shellcheck disable=SC1091
  if [[ -f $ROOT/config.env ]]; then
    set -a
    . "$ROOT/config.env"
    set +a
  fi
  BRANCH=${KANTE_BRANCH:-main}
  PORT=${KANTE_PORT:-8080}
  TEST=${KANTE_TEST:-0}
}
build_release() {
  local commit=$1 rel=$2 d
  (cd engine/rust && KANTE_COMMIT=$commit CARGO_TARGET_DIR="$ROOT/target" \
    RUSTFLAGS="${RUSTFLAGS:--C target-cpu=native}" cargo build --release --locked -p kante-server)
  mkdir -p "$rel/data" "$ROOT"/{occupancy,engine-state}
  cp "$ROOT/target/release/kante" "$rel/kante"
  echo "$commit" >"$rel/COMMIT"
  for d in raw secrets occupancy; do
    ln -s "$ROOT/$d" "$rel/data/$d"
  done
  ln -s "$ROOT/engine-state" "$rel/data/state"
  cp "$ROOT/raw/gtfs/DATASET" "$rel/DATASET" 2>/dev/null || true
  fetch_opt "$ROOT/raw/register/adr.csv.zip" '--register' KANTE_RAW="$ROOT/raw"
  fetch_opt "$ROOT/occupancy/occupancy.zip" '--occupancy' KANTE_OCCUPANCY="$ROOT/occupancy"
  [[ -s $ROOT/raw/localities/plz.csv.zip && -s $ROOT/raw/names/swissnames3d.csv.zip ]] ||
    fetch_opt "" '--search' KANTE_RAW="$ROOT/raw"
  "$rel/kante" build --data "$rel/data"
}
fetch_opt() {
  [[ -n $1 && -s $1 ]] && return 0
  has_fetch "$2" || return 0
  env "$3" timeout 1200 engine/scripts/fetch-data.sh "$2" || log "warning: fetch $2 failed"
}

lost_features() {
  local f
  LC_ALL=C comm -23 <(tr ', ' '\n\n' <<<"$1" | sed '/^$/d' | LC_ALL=C sort -u) \
    <(tr ', ' '\n\n' <<<"$2" | sed '/^$/d' | LC_ALL=C sort -u) |
    while read -r f; do
      [[ " $(tr ',' ' ' <<<"${3:-}") " == *" $f "* ]] || echo "$f"
    done
}
features_kept() {
  local rel=$1 commit=${2:0:7} m have new lost valid_to err
  note_lost() { echo "$(date '+%F %T') ${commit} $1" >"$ROOT/state/lost-features"; }
  m=$(engine_meta "$rel/kante" || true)
  have=$(meta_field features <<<"$m")
  if [[ -z $have ]]; then
    log "the running engine does not answer or lists no features: none to keep"
    return 0
  fi
  err=$(mktemp)
  if ! new=$("$rel/kante" features --data "$rel/data" 2>"$err" | meta_field features) || [[ -z $new ]]; then
    log "error: ${commit}'s data does not load (kante features):"
    tail -n 20 "$err" | sed 's/^/  /'
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  lost=$(lost_features "$have" "$new" "${KANTE_ALLOW_LOST_FEATURES:-}" | tr '\n' ' ')
  lost=${lost% }
  if [[ -z $lost ]]; then
    rm -f "$ROOT/state/lost-features"
    log "${commit} lists every feature the running engine does (${new//,/ })"
    return 0
  fi
  valid_to=$(meta_field valid_to <<<"$m")
  if [[ -n $valid_to && ! $valid_to > $(date -d tomorrow +%F) ]]; then
    log "ERROR: ${commit} lacks features the running engine lists: ${lost}." \
      "Switching to it all the same: the running engine's timetable ends ${valid_to}"
    note_lost "switched to without ${lost} (the timetable of the engine before ended ${valid_to})"
    return 0
  fi
  log "ERROR: ${commit} lacks features the running engine lists: ${lost}." \
    "Not switching to it; the running engine stays (see deploy/README.md, \"Features\")"
  note_lost "not switched to: it lacks ${lost}"
  return 1
}
healthy() {
  local i m trips valid_from valid_to results commit want today
  want=$(cat "$ROOT/current/COMMIT" 2>/dev/null || true)
  today=$(date +%F)
  for i in $(seq 1 90); do
    m=$(meta || true)
    trips=$(meta_field trips <<<"$m")
    valid_to=$(meta_field valid_to <<<"$m")
    valid_from=$(meta_field valid_from <<<"$m")
    commit=$(meta_field commit <<<"$m")
    if ((${trips:-0} > 0)) && [[ -n $valid_to && ! $valid_to < $today && ! $valid_from > $today ]] &&
      [[ -z $want || $commit == "$want" ]]; then
      results=$(engine_search Bern | meta_field results || true)
      ((${results:-0} > 0)) && curl -fsS -m 5 -o /dev/null "http://127.0.0.1:$PORT/health" && return 0
    fi
    (($(systemctl --user show kante-engine.service -p NRestarts --value) > 2)) && return 1
    sleep 2
  done
  return 1
}
sync_units() {
  local d=$HOME/.config/systemd/user f changed=0
  mkdir -p "$d"
  [[ -d deploy/units ]] || return 0
  for f in deploy/units/*; do
    cmp -s "$f" "$d/$(basename "$f")" || { cp "$f" "$d/" && changed=1; }
  done
  ((changed)) && systemctl --user daemon-reload && log "updated the systemd units"
  ((${TEST:-0})) || systemctl --user is-active --quiet kante-data.timer 2>/dev/null ||
    { systemctl --user enable --now kante-data.timer >/dev/null 2>&1 && log "started kante-data.timer"; } || true
  return 0
}
pack_release() {
  local f
  command -v xz >/dev/null || return 0
  [[ $(readlink -f "$1") != "$(readlink -f "$ROOT/current")" ]] || return 0
  for f in "$1"/data/built/*.bin; do
    [[ -f $f ]] || continue
    if nice xz -T0 -1 -c -- "$f" >"$f.xz.part" && touch -r "$f" "$f.xz.part" && mv -f "$f.xz.part" "$f.xz"; then
      rm -f -- "$f"
    else
      rm -f -- "$f.xz.part"
      log "warning: could not pack $f"
      return 0
    fi
  done
}
unpack_release() {
  local x f
  rm -f "$1"/data/built/*.part
  for x in "$1"/data/built/*.bin.xz; do
    [[ -f $x ]] || continue
    f=${x%.xz}
    if [[ -f $f ]]; then
      rm -f -- "$x"
    elif xz -d -T0 -c -- "$x" >"$f.part" && touch -r "$x" "$f.part" && mv -f "$f.part" "$f"; then
      rm -f -- "$x"
    else
      rm -f -- "$f.part"
      log "error: could not unpack $x"
      return 1
    fi
  done
}
attempt_write() {
  printf 'commit=%s\nrel=%s\nprev=%s\ntree=%s\ntry=%s\nphase=%s\n' "$@" >"$ROOT/state/attempt.part" &&
    mv -f "$ROOT/state/attempt.part" "$ROOT/state/attempt"
}
end_attempt() { rm -f "$ROOT/state/attempt"; }
roll_back() {
  local rel=$1 prev=$2 quiet=${3:-} cur
  if [[ -n $prev && -d $prev && $prev != "$rel" ]]; then
    unpack_release "$prev" || true
    cur=$(readlink "$ROOT/current" 2>/dev/null || true)
    [[ $cur == "$prev" ]] || ln -sfn "$prev" "$ROOT/current"
    [[ ! -s $prev/COMMIT ]] || { git checkout --quiet --force --detach "$(<"$prev/COMMIT")" && sync_units; } || true
    systemctl --user restart kante-engine.service || true
    healthy && log "went back to $(basename "$prev")" || log "went back to $(basename "$prev"), but it does not answer either"
    [[ -n $rel ]] && rm -rf "$rel"
  elif [[ -n $rel ]]; then
    [[ -n $quiet ]] || log "error: no release to go back to; keeping $(basename "$rel"), which does not answer (yet)"
    rm -f "$rel/COMMIT" "$ROOT/state/tree"
  fi
}
recover_attempt() {
  local f=$ROOT/state/attempt commit rel prev tree try phase cur k
  retry=0
  [[ -e $f ]] || return 0
  for k in commit rel prev tree try phase; do
    printf -v "$k" '%s' "$(sed -n "s/^$k=//p" "$f")"
  done
  cur=$(readlink "$ROOT/current" 2>/dev/null || true)
  if [[ $phase == switch && -n $rel && $rel == "$cur" ]]; then
    log "the deploy of ${commit:0:7} was cut short after switching to it: restarting the engine to check it"
    systemctl --user restart kante-engine.service || true
    if healthy; then
      echo "$tree" >"$ROOT/state/tree"
      log "${commit:0:7} is live"
      end_attempt
      [[ -n $prev && -d $prev ]] && pack_release "$prev"
      return 0
    fi
    log "${commit:0:7} did not come up healthy"
    phase=rollback
  fi
  if [[ $phase == rollback ]]; then
    roll_back "$rel" "$prev" quiet
    end_attempt
    return 0
  fi
  if [[ -n $rel && -d $rel && $rel != "$cur" ]]; then
    rm -rf "$rel"
    log "removed $(basename "$rel"), left by a deploy that was cut short"
  fi
  if [[ $commit != "$1" ]]; then
    log "the deploy of ${commit:0:7} was cut short; origin is at ${1:0:7} now"
    end_attempt
  elif ((${try:-1} < 2)); then
    log "the deploy of ${commit:0:7} was cut short (killed, or the machine stopped): trying it again"
    retry=1
    attempt_write "$commit" "" "$prev" "$tree" 2 build
  else
    log "error: the deploy of ${commit:0:7} was cut short twice; not trying it again (the next commit, or deploy.sh --force, will)"
    end_attempt
  fi
}

cmd_tunnel() {
  load_config
  local cf=$ROOT/bin/cloudflared
  [[ -f $ROOT/cloudflared.yml ]] && exec "$cf" tunnel --no-autoupdate --config "$ROOT/cloudflared.yml" run
  [[ -s $ROOT/secrets/tunnel-token ]] && exec "$cf" tunnel --no-autoupdate run --token-file "$ROOT/secrets/tunnel-token"
  exec "$cf" tunnel --no-autoupdate --metrics 127.0.0.1:20248 --url "http://127.0.0.1:$PORT"
}
cmd_status() {
  load_config
  local cur m
  cur=$(cur_rel)
  echo "release:  $([[ -n $cur ]] && basename "$cur" || echo none)"
  echo "watching: ${BRANCH}, last commit $(cut -c1-7 "$ROOT/state/looked-at" 2>/dev/null || echo none)"
  if m=$(engine_meta) && [[ -n $m ]]; then
    echo "engine:   up, timetable $(meta_field valid_from <<<"$m") to $(meta_field valid_to <<<"$m"), $(meta_field trips <<<"$m") trips"
    echo "live:     enabled=$(meta_field realtime_enabled <<<"$m") trips=$(meta_field realtime_trips <<<"$m") error=$(meta_field realtime_error <<<"$m")"
    echo "features: $(meta_field features <<<"$m" | tr ',' ' ')"
  else
    echo "engine:   not answering on port $PORT"
  fi
  if [[ -s $ROOT/state/lost-features ]]; then
    echo "lost:     $(cat "$ROOT/state/lost-features")"
  fi
}
cmd_install() {
  local repo_url=${KANTE_REPO:-https://github.com/justmycode37/Santiago-de-Claude} branch=${KANTE_BRANCH:-main} c
  local config="" on=(kante-tunnel.service kante-deploy.timer kante-data.timer)
  [[ "${1:-}" == --no-tunnel ]] && on=(kante-deploy.timer kante-data.timer)
  [[ "${1:-}" == --test ]] && config=$'KANTE_TEST=1\n' && on=()
  export PATH="$HOME/.cargo/bin:$PATH"
  for c in git curl cc python3 flock cargo; do
    command -v "$c" >/dev/null || { echo "missing: $c" && exit 1; }
  done
  mkdir -p "$ROOT"/{raw,secrets,releases,state,bin} "$HOME/.config/systemd/user"
  chmod 700 "$ROOT/secrets"
  [[ $branch == main ]] || config+="KANTE_BRANCH=$branch"$'\n'
  [[ -z ${KANTE_PORT:-} ]] || config+="KANTE_PORT=$KANTE_PORT"$'\n'
  [[ -z $config ]] || printf %s "$config" >"$ROOT/config.env"
  [[ -d $ROOT/repo/.git ]] || git clone --quiet --branch "$branch" "$repo_url" "$ROOT/repo"
  if [[ " ${on[*]} " == *" kante-tunnel"* && ! -x $ROOT/bin/cloudflared ]]; then
    curl -fsSL -o "$ROOT/bin/cloudflared.part" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
    chmod +x "$ROOT/bin/cloudflared.part" && mv "$ROOT/bin/cloudflared.part" "$ROOT/bin/cloudflared"
  fi
  KANTE_RAW=$ROOT/raw "$ROOT/repo/engine/scripts/fetch-data.sh"
  cp "$ROOT/repo/deploy/units/"* "$HOME/.config/systemd/user/"
  systemctl --user daemon-reload
  systemctl --user enable kante-engine.service "${on[@]}"
  "$ROOT/repo/deploy/deploy.sh" --force
  ((${#on[@]} == 0)) || systemctl --user start "${on[@]}"
  loginctl enable-linger "$USER" 2>/dev/null || true
  "$ROOT/repo/deploy/deploy.sh" --status
}
main() {
  local force=0 pair new seen tree cur built retry=0 rel rc prev
  [[ "${1:-}" == "--force" ]] && force=1
  load_config
  export PATH="$HOME/.cargo/bin:$PATH"
  mkdir -p "$ROOT/state" "$ROOT/releases"
  exec 9>"$ROOT/state/lock"
  if [[ -n ${KANTE_DEPLOY_WAIT:-} ]]; then
    flock 9
  elif ! flock -n 9; then
    log "another deploy is running"
    exit 0
  fi
  cd "$ROOT/repo"
  sync_units
  for pair in occupancy:occupancy engine-state:state; do
    [[ -d $ROOT/current/data && ! -e $ROOT/current/data/${pair#*:} ]] &&
      mkdir -p "$ROOT/${pair%:*}" && ln -s "$ROOT/${pair%:*}" "$ROOT/current/data/${pair#*:}"
  done
  [[ -d $ROOT/current/data/built ]] && { unpack_release "$ROOT/current" || true; }
  git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" || log "warning: cannot fetch $BRANCH"
  new=$(git rev-parse "origin/$BRANCH")
  seen=$(cat "$ROOT/state/looked-at" 2>/dev/null || true)
  recover_attempt "$new"
  if ((! force && ! retry)) && [[ $new == "$seen" ]]; then
    exit 0
  fi
  git checkout --quiet --force --detach "$new"
  sync_units
  tree=$(git rev-parse "$new:engine/rust")-$(git rev-parse "$new:engine/proto/kante")
  cur=$(cat "$ROOT/state/tree" 2>/dev/null || true)
  built=$(cat "$ROOT/current/COMMIT" 2>/dev/null || true)
  if ((! force && ! retry)) && { [[ $tree == "$cur" ]] || { [[ -n $built ]] && git cat-file -e "$built^{commit}" 2>/dev/null &&
    git diff --quiet "$built" "$new" -- engine/rust engine/proto/kante; }; }; then
    log "${new:0:7}: engine and protocol are unchanged, nothing to build"
    echo "$new" >"$ROOT/state/looked-at"
    exit 0
  fi
  echo "$new" >"$ROOT/state/looked-at"
  rel=$ROOT/releases/$(date +%Y%m%d-%H%M%S)-${new:0:7}
  prev=$(cur_rel)
  set_attempt() { attempt_write "$new" "$rel" "$prev" "$tree" $((retry ? 2 : 1)) "$1"; }
  set_attempt build
  log "building ${new:0:7} into $rel"
  set +e
  (set -e && build_release "$new" "$rel")
  rc=$?
  set -e
  if ((rc)) || ! features_kept "$rel" "$new"; then
    ((rc)) && log "build of ${new:0:7} failed; the running engine is untouched"
    rm -rf "$rel"
    end_attempt
    exit 1
  fi
  set_attempt switch
  ln -sfn "$rel" "$ROOT/current"
  if systemctl --user restart kante-engine.service && healthy; then
    echo "$tree" >"$ROOT/state/tree"
    end_attempt
    log "${new:0:7} is live"
    find "$ROOT/releases" -mindepth 1 -maxdepth 1 -type d | sort | head -n -2 | xargs -r rm -rf
    [[ ! -d $prev ]] || pack_release "$prev"
  else
    log "${new:0:7} did not come up healthy"
    set_attempt rollback
    roll_back "$rel" "$prev"
    end_attempt
    exit 1
  fi
}
cmd_refresh_data() {
  log() { echo "refresh-data: $*"; }
  local now=0 dow repo=$ROOT/repo started running ends ahead short=0 occ=$ROOT/occupancy/occupancy.zip
  [[ "${1:-}" == "--now" ]] && now=1
  dow=$(date +%u)
  started=$(date +%s)
  load_config
  running=$(cat "$ROOT/current/DATASET" 2>/dev/null || true)
  want=${KANTE_GTFS_DATASET:-$(
    source <(sed -n '/^timetable_year()/,/^}/p' "$repo/engine/scripts/fetch-data.sh")
    echo "timetable-$(timetable_year)-gtfs2020"
  )}
  ends=$(engine_meta | meta_field valid_to || true)
  ahead=$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)
  [[ -n $ends && $ends < $ahead ]] && short=1
  if ((now)) || [[ $dow == 1 || $dow == 4 || $running != "$want" ]] || ((short)); then
    log "fetching timetable ($want, running: ${running:-unknown}, until ${ends:-unknown}) and map"
    if KANTE_RAW=$ROOT/raw KANTE_OCCUPANCY=$ROOT/occupancy "$repo/engine/scripts/fetch-data.sh" --refresh; then
      KANTE_DEPLOY_WAIT=1 "$repo/deploy/deploy.sh" --force || log "release with new data failed; running engine untouched"
    else
      log "download failed; keeping existing data"
    fi
  fi
  if [[ -s $occ ]] && (($(stat -c %Y "$occ" 2>/dev/null || echo 0) >= started)); then
    return 0
  elif has_fetch '--occupancy' "$repo/engine/scripts/fetch-data.sh"; then
    mkdir -p "$ROOT/occupancy"
    KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 "$repo/engine/scripts/fetch-data.sh" --occupancy &&
      log "occupancy forecast updated" || log "occupancy forecast download failed"
  fi
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  case "${1:-}" in
    --tunnel) cmd_tunnel ;;
    --status) cmd_status ;;
    --install) shift && cmd_install "$@" ;;
    --refresh-data) shift && cmd_refresh_data "$@" ;;
    *) main "$@" ;;
  esac
  exit
fi
