#!/usr/bin/env bash
# Manage and deploy the Kante engine from origin/main.
#   deploy/deploy.sh [--force | --install [--no-tunnel | --test] | --status | --tunnel | --refresh-data [--now]]
# Exit: 0 ok/noop, 1 build/release/feature guard failed, 3 ok but an enabled service lacks a Python module.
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
# The index can name one graph for several stops. Never ship drawing meshes.
station_graphs() {
  python3 - "$1/stations3d" <<'PY'
import json, pathlib, re, shutil, sys

src, dest = pathlib.Path('data/stations3d'), pathlib.Path(sys.argv[1])
index = src / 'index.js'
names = json.loads(index.read_text().split('window.STATION3D_INDEX = ', 1)[1].strip().removesuffix(';'))
dest.mkdir()
for key in sorted(set(names.values())):
    if not re.fullmatch(r'[a-zA-Z0-9-]+', key):
        raise ValueError('invalid station model name')
    shutil.copyfile(src / f'{key}.js', dest / f'{key}.js')
shutil.copyfile(index, dest / index.name)
PY
}
build_release() {
  local commit=$1 rel=$2 d
  (cd engine/rust && KANTE_COMMIT=$commit CARGO_TARGET_DIR="$ROOT/target" \
    RUSTFLAGS="${RUSTFLAGS:--C target-cpu=native}" cargo build --release --locked -p kante-server)
  mkdir -p "$rel/data" "$ROOT"/{profiles,shares,occupancy,engine-state}
  cp "$ROOT/target/release/kante" "$rel/kante"
  echo "$commit" >"$rel/COMMIT"
  for d in raw secrets profiles occupancy shares; do
    ln -s "$ROOT/$d" "$rel/data/$d"
  done
  ln -s "$ROOT/engine-state" "$rel/data/state"
  station_graphs "$rel/data"
  cp "$ROOT/raw/gtfs/DATASET" "$rel/DATASET" 2>/dev/null || true
  register
  occupancy
  search_data
  border_maps "$rel/kante"
  wikidata "$rel"
  "$rel/kante" build --data "$rel/data"
  # What the apps need to answer by themselves (engine/client/README.md), served at /client/: 0.8 GB for each release.
  "$rel/kante" client --data "$rel/data" --out "$rel/data/client"
}
occupancy() {
  [[ -s $ROOT/occupancy/occupancy.zip ]] && return 0
  has_fetch '--occupancy' || return 0
  KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 engine/scripts/fetch-data.sh --occupancy ||
    log "warning: no occupancy forecast, and none could be fetched"
}
border_maps() {
  local rc=0
  has_fetch '^border()' || return 0
  KANTE_RAW=$ROOT/raw KANTE_BIN=$1 KANTE_REQUIRE_BORDER=1 KANTE_BORDER_MAX_SECONDS=${KANTE_BORDER_MAX_SECONDS:-1200} \
    timeout 1800 engine/scripts/fetch-data.sh --border || rc=$?
  if ((rc == 124)); then
    log "warning: the maps of the countries around could not all be fetched in time; building with those there are"
  elif ((rc)); then
    log "error: the maps of the countries around could not be cut (fetch-data.sh --border: exit status $rc); not building without them"
    return 1
  fi
}
wikidata() {
  local had=0
  has_fetch '--wikidata' || return 0
  [[ -s $ROOT/raw/wikidata/pictures.tsv ]] && had=1
  KANTE_RAW=$ROOT/raw KANTE_BIN=$1/kante KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} KANTE_WIKIDATA_NEW_ONLY=1 \
    KANTE_WIKIDATA_MAX_SECONDS=${KANTE_WIKIDATA_MAX_SECONDS:-600} timeout 900 engine/scripts/fetch-data.sh --wikidata || true
  if [[ -s $ROOT/raw/wikidata/pictures.tsv ]]; then
    ((had)) || log "fetched Wikidata's pictures"
  else
    log "warning: no Wikidata pictures: the search index has OpenStreetMap's photos only"
  fi
}
register() {
  local reg=$ROOT/raw/register/adr.csv.zip tmp
  has_fetch '^register_ok()' || return 0
  reg_valid() {
    [[ -s $1 ]] && (
      unset -f register_ok
      source <(sed -n '/^register_ok()/,/^}/p' engine/scripts/fetch-data.sh)
      declare -F register_ok >/dev/null && register_ok "$1"
    ) 2>/dev/null
  }
  reg_valid "$reg" && return 0
  rm -rf "$ROOT"/raw/.register.* 2>/dev/null || true
  if ! tmp=$(mktemp -d "$ROOT/raw/.register.XXXXXX"); then
    log "warning: no valid building address register, and no room to fetch one"
    return 0
  fi
  KANTE_RAW=$tmp timeout 1200 engine/scripts/fetch-data.sh --register || true
  if reg_valid "$tmp/register/adr.csv.zip" && mkdir -p "$ROOT/raw/register" && mv -f "$tmp/register/adr.csv.zip" "$reg"; then
    log "fetched the building address register"
  else
    log "warning: no valid building address register in $ROOT/raw/register, and none could be fetched"
  fi
  rm -rf "$tmp" || true
}
search_data() {
  has_fetch '--search' || return 0
  [[ -s $ROOT/raw/localities/plz.csv.zip && -s $ROOT/raw/names/swissnames3d.csv.zip ]] && return 0
  KANTE_RAW=$ROOT/raw timeout 1200 engine/scripts/fetch-data.sh --search ||
    log "warning: could not fetch the search's place directories"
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
  local rel=$1 commit=${2:0:7} m have new lost hard valid_to err soft="search-pictures"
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
  hard=$(lost_features "$lost" "" "$soft" | tr '\n' ' ')
  hard=${hard% }
  if [[ -z $hard ]]; then
    log "warning: ${commit} lacks ${lost}, which the running engine lists. Switching to it all the same:" \
      "some places have no picture meanwhile (see deploy/README.md, \"Features\")"
    note_lost "switched to without ${lost} (a warning: some places have no picture meanwhile)"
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
# The release that is now current answers, with its own timetable, and its files for the engine in the apps are there.
healthy() {
  local i m trips valid_from valid_to results commit files client=http://127.0.0.1:$PORT/client want today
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
      ((${results:-0} > 0)) && files=$(curl -fsS -m 5 "$client/release.json" | sed -n 's/.*"release":"\([0-9a-f]*\)".*/\1/p') &&
        [[ -n $files ]] && curl -fsSI -m 5 -o /dev/null "$client/$files/base.bin" && return 0
    fi
    (($(systemctl --user show kante-engine.service -p NRestarts --value) > 2)) && return 1
    sleep 2
  done
  return 1
}
link_shares() {
  local d=$ROOT/current/data/shares o old
  for o in "$ROOT"/current/data/.shares.*/shares; do
    [[ -d $o ]] && mkdir -p "$ROOT/shares" && cp -a "$o/." "$ROOT/shares/" && rm -rf "${o%/shares}"
  done
  [[ -d $ROOT/current/data && ! -L $d ]] || return 0
  mkdir -p "$ROOT/shares"
  if [[ -d $d ]]; then
    cp -a "$d/." "$ROOT/shares/" || true
    old=$(mktemp -d "$ROOT/current/data/.shares.XXXXXX")
    mv "$d" "$old/"
    ln -sT "$ROOT/shares" "$d" || log "warning: the engine made $d again; linking it on the next run"
    cp -a "$old/shares/." "$ROOT/shares/" && rm -rf "$old"
    log "moved the shared journeys out of the release"
  else
    ln -sT "$ROOT/shares" "$d" || log "warning: the engine made $d meanwhile; moving its shared journeys on the next run"
  fi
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
restart_changed() {
  local f unit paths p want have
  mkdir -p "$ROOT/state/runs"
  for f in deploy/units/*.service; do
    [[ -e $f ]] || continue
    paths=$(sed -n 's/^X-Kante-Runs=//p' "$f")
    unit=$(basename "$f")
    [[ -n $paths ]] && systemctl --user is-enabled --quiet "$unit" 2>/dev/null || continue
    want=$(git hash-object "$f")
    for p in $paths; do
      want+=" $(git rev-parse -q --verify "HEAD:$p" || echo -)"
    done
    have=$(cat "$ROOT/state/runs/$unit" 2>/dev/null || true)
    [[ $want == "$have" ]] && continue
    systemctl --user restart "$unit" && echo "$want" >"$ROOT/state/runs/$unit" && log "restarted $unit: its code changed"
  done
  return 0
}
python_note() {
  local f unit m missing=""
  for f in deploy/units/*.service; do
    [[ -e $f ]] || continue
    unit=$(basename "$f")
    systemctl --user is-enabled --quiet "$unit" 2>/dev/null || continue
    for m in $(sed -n 's/^X-Kante-Python=//p' "$f"); do
      python3 -I -c "import $m" 2>/dev/null || missing+="$unit needs the Python module $m; "
    done
  done
  [[ -n $missing ]] || return 0
  log "error: ${missing}install it (Debian: sudo apt install python3-protobuf)"
  trap 'rc=$?; exit $(( rc ? rc : 3 ))' EXIT
}
post_live_notes() {
  local m d r n i trips
  m=$(meta || true)
  d=$(meta_field doors <<<"$m")
  r=$(meta_field register_doors <<<"$m")
  ((${r:-0} < 1000000)) &&
    log "warning: ${d:-0} doors, only ${r:-0} from the building address register" ||
    log "${d} doors, ${r} from the building address register"
  n=$(meta_field sloped_edges <<<"$m")
  ((${n:-0} < 1000000)) &&
    log "warning: ${n:-0} walk edges with a slope: walks timed as if flat" ||
    log "${n} walk edges with a slope"
  [[ -s $ROOT/secrets/otd.json ]] || return 0
  for i in $(seq 1 18); do
    trips=$(meta | meta_field realtime_trips || true)
    ((${trips:-0} > 0)) && log "live data is coming in" && return 0
    sleep 10
  done
  log "warning: no live data three minutes after the start (see the meta's realtime feeds: deploy/deploy.sh --status)"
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
    # (with the units of then: a new one may be why it did not start)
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
  local cur m live lost url
  cur=$(cur_rel)
  echo "release:  $([[ -n $cur ]] && basename "$cur" || echo none)"
  echo "watching: ${BRANCH}, last commit looked at $(cut -c1-7 "$ROOT/state/looked-at" 2>/dev/null || echo none)"
  m=$(engine_meta || true)
  field() { meta_field "$1" <<<"$m"; }
  if [[ -n $m ]]; then
    live=off
    if [[ $(field realtime_enabled) == 1 ]]; then
      [[ -n $(field realtime_updated_at) ]] &&
        live="on, $(field realtime_trips) trips, updated $(($(date +%s) - $(field realtime_updated_at))) s ago" ||
        live="on, waiting for the first update"
      [[ -n $(field realtime_error) ]] && live+=" (error: $(field realtime_error))"
    fi
    echo "engine:   up, timetable $(field valid_from) to $(field valid_to), $(field trips) trips"
    echo "live:     $live"
    [[ -n $(field features) ]] && echo "features: $(field features | tr ',' ' ')"
  else
    echo "engine:   not answering on port $PORT"
  fi
  if [[ -s $ROOT/state/lost-features ]]; then
    lost=$(cat "$ROOT/state/lost-features")
    [[ $lost == *"(a warning"* ]] && echo "warning:  $lost" || echo "ERROR:    $lost"
  fi
  if [[ -n ${KANTE_ADDRESS:-} ]]; then
    echo "address:  $KANTE_ADDRESS"
  elif [[ -f $ROOT/cloudflared.yml ]]; then
    echo "address:  https://$(awk '/hostname:/ {print $NF; exit}' "$ROOT/cloudflared.yml")"
  elif ((TEST)); then
    echo "address:  http://127.0.0.1:$PORT (a test server: only this machine reaches it)"
  elif [[ -s $ROOT/secrets/tunnel-token ]]; then
    echo "address:  the hostname set for this tunnel in the Cloudflare dashboard"
  else
    url=$(curl -fsS -m 3 http://127.0.0.1:20248/quicktunnel 2>/dev/null |
      python3 -c 'import json, sys; print("https://" + json.load(sys.stdin)["hostname"])' 2>/dev/null || true)
    echo "address:  ${url:-none yet} (quick tunnel: changes when the tunnel restarts)"
  fi
  systemctl --user --no-pager list-timers kante-deploy.timer 2>/dev/null |
    sed -n 2p | awk '{print "next check: " $1, $2, $3}' || true
}
cmd_install() {
  local repo_url=${KANTE_REPO:-https://github.com/justmycode37/Santiago-de-Claude} branch=${KANTE_BRANCH:-main} c
  local config="" on=(kante-tunnel.service kante-deploy.timer kante-data.timer)
  # Something else makes it public (or nothing does).
  [[ "${1:-}" == --no-tunnel ]] && on=(kante-deploy.timer kante-data.timer)
  # A test server is not public, and builds only when it is told to.
  [[ "${1:-}" == --test ]] && config=$'KANTE_TEST=1\n' && on=()
  export PATH="$HOME/.cargo/bin:$PATH"
  for c in git curl cc python3 flock cargo; do
    command -v "$c" >/dev/null || {
      echo "missing: $c"; exit 1
    }
  done
  mkdir -p "$ROOT"/{raw,secrets,releases,state,bin,profiles,shares} "$HOME/.config/systemd/user"
  chmod 700 "$ROOT/secrets"
  [[ $branch == main ]] || config+="KANTE_BRANCH=$branch"$'\n'
  [[ -z ${KANTE_PORT:-} ]] || config+="KANTE_PORT=$KANTE_PORT"$'\n'
  [[ -z $config ]] || printf %s "$config" >"$ROOT/config.env"
  [[ -d $ROOT/repo/.git ]] || git clone --quiet --branch "$branch" "$repo_url" "$ROOT/repo"
  if [[ " ${on[*]} " == *" kante-tunnel"* && ! -x $ROOT/bin/cloudflared ]]; then
    curl -fsSL -o "$ROOT/bin/cloudflared.part" \
      https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
    chmod +x "$ROOT/bin/cloudflared.part" && mv "$ROOT/bin/cloudflared.part" "$ROOT/bin/cloudflared"
  fi
  KANTE_RAW=$ROOT/raw "$ROOT/repo/engine/scripts/fetch-data.sh"
  [[ -s $ROOT/secrets/otd.json ]] || echo "note: no $ROOT/secrets/otd.json, so the engine will run without live data"
  cp "$ROOT/repo/deploy/units/"* "$HOME/.config/systemd/user/"
  systemctl --user daemon-reload
  systemctl --user enable kante-engine.service "${on[@]}"
  "$ROOT/repo/deploy/deploy.sh" --force
  ((${#on[@]} == 0)) || systemctl --user start "${on[@]}"
  loginctl enable-linger "$USER" 2>/dev/null || echo "to start at boot, run: sudo loginctl enable-linger $USER"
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
  restart_changed
  for pair in profiles:profiles occupancy:occupancy engine-state:state; do
    [[ -d $ROOT/current/data && ! -e $ROOT/current/data/${pair#*:} ]] &&
      mkdir -p "$ROOT/${pair%:*}" && ln -s "$ROOT/${pair%:*}" "$ROOT/current/data/${pair#*:}"
  done
  link_shares
  [[ -d $ROOT/current/data/built ]] && { unpack_release "$ROOT/current" || true; }
  # (without the net a deploy cut short is still put right, by what is known of the branch)
  git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" || log "warning: cannot fetch $BRANCH"
  new=$(git rev-parse "origin/$BRANCH")
  seen=$(cat "$ROOT/state/looked-at" 2>/dev/null || true)
  recover_attempt "$new"
  if ((! force && ! retry)) && [[ $new == "$seen" ]]; then
    python_note
    exit 0
  fi
  git checkout --quiet --force --detach "$new"
  sync_units
  restart_changed
  python_note
  tree=$(git rev-parse "$new:engine/rust")-$(git rev-parse "$new:engine/proto/kante")-$(git rev-parse "$new:data/stations3d")
  cur=$(cat "$ROOT/state/tree" 2>/dev/null || true)
  built=$(cat "$ROOT/current/COMMIT" 2>/dev/null || true)
  if ((! force && ! retry)) && { [[ $tree == "$cur" ]] || { [[ -n $built ]] && git cat-file -e "$built^{commit}" 2>/dev/null &&
    git diff --quiet "$built" "$new" -- engine/rust engine/proto/kante 'data/stations3d/*.js' ':!data/stations3d/*.solid.js' ':!data/stations3d/_fixture.js'; }; }; then
    log "${new:0:7}: engine, protocol and station graphs are unchanged, nothing to build"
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
    post_live_notes
    find "$ROOT/releases" -mindepth 1 -maxdepth 1 -type d | sort | head -n -2 | xargs -r rm -rf
    [[ ! -d $prev ]] || pack_release "$prev" # (a first release has none before it: no failure)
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
  local now=0 dow repo=$ROOT/repo failed=0 started running ends ahead short=0 got
  local dem=$ROOT/raw/dem/swissaltiregio.tif url=$ROOT/raw/dem/URL occ=$ROOT/occupancy/occupancy.zip k
  [[ "${1:-}" == "--now" ]] && now=1
  dow=$(date +%u)
  started=$(date +%s)
  load_config
  release() {
    local rc=0
    KANTE_DEPLOY_WAIT=1 "$repo/deploy/deploy.sh" --force || rc=$?
    ((rc == 3)) && log "warning: the release is live, but a service cannot run (the deploy's error says why)" && rc=0
    return "$rc"
  }
  if ((now)) || [[ $dow == 1 ]]; then
    if has_fetch '--wikidata' "$repo/engine/scripts/fetch-data.sh" && [[ -x $ROOT/current/kante ]]; then
      log "fetching Wikidata's pictures"
      KANTE_RAW=$ROOT/raw KANTE_BIN=$ROOT/current/kante KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} KANTE_WIKIDATA_MAX_SECONDS=1800 \
        timeout 2400 "$repo/engine/scripts/fetch-data.sh" --wikidata ||
        log "Wikidata's pictures could not be fetched; keeping the ones there are"
    fi
  fi
  running=$(cat "$ROOT/current/DATASET" 2>/dev/null || true)
  want=${KANTE_GTFS_DATASET:-$(
    source <(sed -n '/^timetable_year()/,/^}/p' "$repo/engine/scripts/fetch-data.sh")
    echo "timetable-$(timetable_year)-gtfs2020"
  )}
  ends=$(engine_meta | meta_field valid_to || true)
  ahead=$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)
  [[ -n $ends && $ends < $ahead ]] && short=1
  raw_ends() {
    python3 -I -c 'import csv, io, sys, zipfile
r = next(csv.DictReader(io.TextIOWrapper(zipfile.ZipFile(sys.argv[1]).open("feed_info.txt"), encoding="utf-8-sig")))
d = r["feed_end_date"]
print(f"{d[:4]}-{d[4:6]}-{d[6:]}")' "$ROOT/raw/gtfs/gtfs.zip" 2>/dev/null || true
  }
  if ((now)) || [[ $dow == 1 || $dow == 4 || $running != "$want" ]] || ((short)); then
    log "fetching the timetable ($want, running: ${running:-unknown}, until ${ends:-unknown}) and the map"
    if KANTE_RAW=$ROOT/raw KANTE_OCCUPANCY=$ROOT/occupancy KANTE_BIN=$ROOT/current/kante KANTE_REQUIRE_BORDER=1 \
      "$repo/engine/scripts/fetch-data.sh" --refresh; then
      got=$(raw_ends)
      if ((! now)) && [[ $dow != 1 && $dow != 4 && $running == "$want" && ! ${got:-0} > $ends ]]; then
        log "the timetable still ends ${got:-on a day that cannot be read} (the next year not joined); trying again tomorrow"
      else
        log "building a release with the new data (timetable until ${got:-unknown})"
        if ! release; then
          failed=1
          log "the release with the new data failed; the running engine is untouched"
        fi
      fi
    else
      log "download failed; keeping the data there is"
    fi
  fi
  sloped() { engine_meta | meta_field sloped_edges | grep . || echo unknown; }
  if has_fetch 'dem/URL' "$repo/engine/scripts/fetch-data.sh"; then
    if [[ ! -s $url ]] && ! [[ -n $(find "$url.rejected" -mtime -7 2>/dev/null) ]]; then
      rm -f "$url.rejected"
      log "naming the terrain model's URL"
      KANTE_RAW=$ROOT/raw timeout 300 "$repo/engine/scripts/fetch-data.sh" --elevation ||
        log "the terrain model does not answer; trying again tomorrow"
    fi
    if [[ -s $url || -s $dem ]] && [[ $(sloped) == 0 ]] && ((! failed)); then
      log "the running engine has no slopes: building a release with the terrain model"
      if release; then
        if [[ $(sloped) == 0 ]]; then
          log "the engine built with the terrain model has no slopes: dropping it, naming it again in a week"
          rm -f "$url" "$dem" && touch "$url.rejected" || true
        fi
      else
        log "the release with the terrain model failed; the running engine is untouched"
      fi
    fi
    if [[ -e $dem && -s $ROOT/raw/dem/terrain.bin && -s $url ]] && [[ $(sloped) =~ ^[1-9] ]]; then
      log "the heights the walks read are kept (raw/dem/terrain.bin): removing $dem (10 GB)"
      rm -f "$dem" "$dem.part" "$dem.part.etag" "$dem.rejected"
    fi
  fi
  if ((now)) || [[ $dow == 1 ]] || [[ ! -s $ROOT/profiles/hop.csv.gz ]]; then
    log "rebuilding the travel-time profiles"
    mkdir -p "$ROOT/profiles" "$ROOT/ist-daten"
    local out=$ROOT/ist-daten/out
    find "$ROOT/ist-daten" -maxdepth 1 -type f -name '20*' -mtime +30 -delete 2>/dev/null || true
    rm -rf "$ROOT/ist-daten/raw"
    if python3 -I "$repo/engine/tools/measure/ist_daten_hops.py" --days 15 --cache "$ROOT/ist-daten" --out "$out" --write-profile; then
      for k in hop dwell; do
        cp "$out/profile_${k}.csv.gz" "$ROOT/profiles/$k.csv.gz.part" &&
          mv "$ROOT/profiles/$k.csv.gz.part" "$ROOT/profiles/$k.csv.gz"
      done
      log "profiles updated"
    else
      log "profile build failed; keeping the ones there are"
    fi
  fi
  if [[ -s $occ ]] && (($(stat -c %Y "$occ" 2>/dev/null || echo 0) >= started)); then
    log "occupancy forecast fetched this run already"
  elif has_fetch '--occupancy' "$repo/engine/scripts/fetch-data.sh"; then
    mkdir -p "$ROOT/occupancy"
    KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 "$repo/engine/scripts/fetch-data.sh" --occupancy &&
      log "occupancy forecast updated" || log "occupancy forecast download failed; keeping the one there is"
  fi
}

# The checkout above can replace this file while it runs, so bash must have read all of it first.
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
