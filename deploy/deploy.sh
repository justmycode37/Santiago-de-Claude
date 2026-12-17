#!/usr/bin/env bash
# Manage and deploy the Kante engine from origin/main.
#   deploy/deploy.sh [--force | --install | --status | --tunnel | --refresh-data [--now]]
# Exit: 0 ok/noop, 1 build/release/feature guard failed, 3 ok but an enabled service lacks a Python module.
set -euo pipefail

ROOT=$HOME/kante-host
log() { echo "deploy: $*"; }

# --- engine probe (gRPC-Web via `kante probe`, with JSON fallback for older releases)
has_probe() { [[ $("${1:-$ROOT/current/kante}" 2>&1) == *'kante probe'* ]]; }
meta_field() { sed -n "s/^$1=//p"; }

engine_meta() {
  local bin=${1:-$ROOT/current/kante}
  if has_probe "$bin" && "$bin" probe --url "http://127.0.0.1:$PORT" --meta 2>/dev/null; then
    return 0
  fi
  curl -fsS -m 5 "http://127.0.0.1:$PORT/api/meta" 2>/dev/null | python3 -c '
import json, sys
m = json.load(sys.stdin); c = m.get("counts") or {}; r = m.get("realtime") or {}
for k, v in [("valid_from", m.get("validFrom")), ("valid_to", m.get("validTo")), ("stations", c.get("stations", 0)),
             ("trips", c.get("trips", 0)), ("doors", c.get("doors", 0)), ("register_doors", c.get("registerDoors", 0)),
             ("sloped_edges", c.get("slopedEdges", 0)), ("realtime_enabled", int(bool(r.get("enabled")))),
             ("realtime_trips", r.get("trips") or 0), ("realtime_updated_at", r.get("updatedAt") or ""),
             ("realtime_error", r.get("error")), ("commit", m.get("commit")), ("features", ",".join(m.get("features") or []))]:
    print("%s=%s" % (k, " ".join(str("" if v is None else v).splitlines())))' 2>/dev/null
}

engine_search() {
  if has_probe; then
    "$ROOT/current/kante" probe --url "http://127.0.0.1:$PORT" --search "$1" 2>/dev/null
  else
    curl -fsS -m 10 -G --data-urlencode "q=$1" "http://127.0.0.1:$PORT/api/search" 2>/dev/null \
      | python3 -c 'import json,sys; print("results=%d" % len(json.load(sys.stdin)["results"]))' 2>/dev/null
  fi
}
meta() { engine_meta; }

load_config() {
  # shellcheck disable=SC1091
  if [[ -f $ROOT/config.env ]]; then set -a; . "$ROOT/config.env"; set +a; fi
  BRANCH=${KANTE_BRANCH:-main}
  PORT=${KANTE_PORT:-8080}
}

build_release() { # build_release <commit> <release dir>
  local commit=$1 rel=$2
  (cd kante/engine && KANTE_COMMIT=$commit CARGO_TARGET_DIR="$ROOT/target" RUSTFLAGS="${RUSTFLAGS:--C target-cpu=native}" cargo build --release --locked -p kante-server)
  mkdir -p "$rel/data" "$ROOT/profiles" "$ROOT/shares" "$ROOT/occupancy" "$ROOT/engine-state"
  cp "$ROOT/target/release/kante" "$rel/kante"
  echo "$commit" > "$rel/COMMIT"
  ln -s "$ROOT/raw" "$rel/data/raw"
  ln -s "$ROOT/secrets" "$rel/data/secrets"
  ln -s "$ROOT/profiles" "$rel/data/profiles"
  ln -s "$ROOT/engine-state" "$rel/data/state"
  ln -s "$ROOT/occupancy" "$rel/data/occupancy"
  ln -s "$ROOT/shares" "$rel/data/shares"
  cp "$ROOT/raw/gtfs/DATASET" "$rel/DATASET" 2>/dev/null || true
  register
  occupancy
  search_data
  border_maps "$rel/kante"
  wikidata "$rel"
  "$rel/kante" build --data "$rel/data"
}

occupancy() {
  [[ -s $ROOT/occupancy/occupancy.zip ]] && return 0
  grep -q -- '--occupancy' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 kante/scripts/fetch-data.sh --occupancy || log "warning: no occupancy forecast, and none could be fetched"
}

border_maps() { # border_maps <release kante binary>
  local rc=0
  grep -q '^border()' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  KANTE_RAW=$ROOT/raw KANTE_BIN=$1 KANTE_REQUIRE_BORDER=1 KANTE_BORDER_MAX_SECONDS=${KANTE_BORDER_MAX_SECONDS:-1200} timeout 1800 kante/scripts/fetch-data.sh --border || rc=$?
  if (( rc == 124 )); then
    log "warning: the maps of the countries around could not all be fetched in time; building with those there are"
  elif (( rc )); then
    log "error: the maps of the countries around could not be cut (fetch-data.sh --border: exit status $rc); not building without them"
    return 1
  fi
}

wikidata() { # wikidata <release dir>
  local had=0
  grep -q -- '--wikidata' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  [[ -s $ROOT/raw/wikidata/pictures.tsv ]] && had=1
  KANTE_RAW=$ROOT/raw KANTE_BIN=$1/kante KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} KANTE_WIKIDATA_NEW_ONLY=1 \
    KANTE_WIKIDATA_MAX_SECONDS=${KANTE_WIKIDATA_MAX_SECONDS:-600} timeout 900 kante/scripts/fetch-data.sh --wikidata || true
  if [[ -s $ROOT/raw/wikidata/pictures.tsv ]]; then (( had )) || log "fetched Wikidata's pictures"
  else log "warning: no Wikidata pictures: the search index has OpenStreetMap's photos only"; fi
}

register() {
  local reg=$ROOT/raw/register/adr.csv.zip tmp
  grep -q '^register_ok()' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  reg_valid() {
    [[ -s $1 ]] && (unset -f register_ok; source <(sed -n '/^register_ok()/,/^}/p' kante/scripts/fetch-data.sh); declare -F register_ok >/dev/null && register_ok "$1") 2>/dev/null
  }
  reg_valid "$reg" && return 0
  rm -rf "$ROOT"/raw/.register.* 2>/dev/null || true
  tmp=$(mktemp -d "$ROOT/raw/.register.XXXXXX") || { log "warning: no valid building address register, and no room to fetch one"; return 0; }
  KANTE_RAW=$tmp timeout 1200 kante/scripts/fetch-data.sh --register || true
  if reg_valid "$tmp/register/adr.csv.zip" && mkdir -p "$ROOT/raw/register" && mv -f "$tmp/register/adr.csv.zip" "$reg"; then
    log "fetched the building address register"
  else
    log "warning: no valid building address register in $ROOT/raw/register, and none could be fetched"
  fi
  rm -rf "$tmp" || true
}

search_data() {
  grep -q -- '--search' kante/scripts/fetch-data.sh 2>/dev/null || return 0
  [[ -s $ROOT/raw/localities/plz.csv.zip && -s $ROOT/raw/names/swissnames3d.csv.zip ]] && return 0
  KANTE_RAW=$ROOT/raw timeout 1200 kante/scripts/fetch-data.sh --search || log "warning: could not fetch the search's place directories"
}

lost_features() {
  local f
  LC_ALL=C comm -23 <(tr ', ' '\n\n' <<<"$1" | sed '/^$/d' | LC_ALL=C sort -u) <(tr ', ' '\n\n' <<<"$2" | sed '/^$/d' | LC_ALL=C sort -u) |
    while read -r f; do
      [[ " $(tr ',' ' ' <<<"${3:-}") " == *" $f "* ]] || echo "$f"
    done
}

features_kept() { # features_kept <release dir> <commit>
  local rel=$1 commit=${2:0:7} m have new lost hard valid_to err soft="search-pictures"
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
    log "warning: ${commit} lacks ${lost}, which the running engine lists. Switching to it all the same: the app asks its outside service meanwhile (see deploy/README.md, \"Features\")"
    echo "$(date '+%F %T') ${commit} switched to without ${lost} (a warning: the app asks its outside service meanwhile)" > "$ROOT/state/lost-features"
    return 0
  fi
  valid_to=$(meta_field valid_to <<<"$m")
  if [[ -n $valid_to && ! $valid_to > $(date -d tomorrow +%F) ]]; then
    log "ERROR: ${commit} lacks features the running engine lists: ${lost}. Switching to it all the same: the running engine's timetable ends ${valid_to}"
    echo "$(date '+%F %T') ${commit} switched to without ${lost} (the timetable of the engine before ended ${valid_to})" > "$ROOT/state/lost-features"
    return 0
  fi
  log "ERROR: ${commit} lacks features the running engine lists: ${lost}. Not switching to it; the running engine stays (see deploy/README.md, \"Features\")"
  echo "$(date '+%F %T') ${commit} not switched to: it lacks ${lost}" > "$ROOT/state/lost-features"
  return 1
}

healthy() {
  local i m trips valid_to results
  for i in $(seq 1 90); do
    m=$(meta || true)
    trips=$(meta_field trips <<<"$m")
    valid_to=$(meta_field valid_to <<<"$m")
    if (( ${trips:-0} > 0 )) && [[ -n $valid_to && ! $valid_to < $(date +%F) ]]; then
      results=$(engine_search Bern | meta_field results || true)
      (( ${results:-0} > 0 )) && return 0
    fi
    (( $(systemctl --user show kante-engine.service -p NRestarts --value) > 2 )) && return 1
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
    cmp -s "$f" "$d/$(basename "$f")" || { cp "$f" "$d/"; changed=1; }
  done
  if (( changed )); then
    systemctl --user daemon-reload
    log "updated the systemd units"
  fi
  if ! systemctl --user is-active --quiet kante-data.timer 2>/dev/null; then
    systemctl --user enable --now kante-data.timer >/dev/null 2>&1 && log "started kante-data.timer"
  fi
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
    for p in $paths; do want+=" $(git rev-parse -q --verify "HEAD:$p" || echo -)"; done
    have=$(cat "$ROOT/state/runs/$unit" 2>/dev/null || true)
    [[ $want == "$have" ]] && continue
    if systemctl --user restart "$unit"; then
      echo "$want" > "$ROOT/state/runs/$unit"
      log "restarted $unit: its code changed"
    fi
  done
  return 0
}

missing_python() {
  local f unit m
  for f in deploy/units/*.service; do
    [[ -e $f ]] || continue
    unit=$(basename "$f")
    systemctl --user is-enabled --quiet "$unit" 2>/dev/null || continue
    for m in $(sed -n 's/^X-Kante-Python=//p' "$f"); do
      python3 -I -c "import $m" 2>/dev/null || echo -n "$unit needs the Python module $m; "
    done
  done
}

python_note() {
  local missing
  missing=$(missing_python)
  [[ -n $missing ]] || return 0
  log "error: ${missing}install it (Debian: sudo apt install python3-protobuf)"
  trap 'rc=$?; exit $(( rc ? rc : 3 ))' EXIT
}

post_live_notes() {
  local m d r n i trips
  m=$(meta || true)
  d=$(meta_field doors <<<"$m")
  r=$(meta_field register_doors <<<"$m")
  if (( ${r:-0} < 1000000 )); then log "warning: ${d:-0} doors, only ${r:-0} from the building address register"
  else log "${d} doors, ${r} from the building address register"; fi
  n=$(meta_field sloped_edges <<<"$m")
  if (( ${n:-0} < 1000000 )); then log "warning: ${n:-0} walk edges with a slope: walks timed as if flat"
  else log "${n} walk edges with a slope"; fi
  [[ -s $ROOT/secrets/otd.json ]] || return 0
  for i in $(seq 1 18); do
    trips=$(meta | meta_field realtime_trips || true)
    if (( ${trips:-0} > 0 )); then log "live data is coming in"; return 0; fi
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
  printf 'commit=%s\nrel=%s\nprev=%s\ntree=%s\ntry=%s\nphase=%s\n' "$@" > "$ROOT/state/attempt.part" && mv -f "$ROOT/state/attempt.part" "$ROOT/state/attempt"
}
end_attempt() { rm -f "$ROOT/state/attempt"; }

recover_attempt() { # recover_attempt <origin commit>
  local f=$ROOT/state/attempt commit rel prev tree try phase cur
  retry=0
  [[ -e $f ]] || return 0
  commit=$(sed -n 's/^commit=//p' "$f")
  rel=$(sed -n 's/^rel=//p' "$f")
  prev=$(sed -n 's/^prev=//p' "$f")
  tree=$(sed -n 's/^tree=//p' "$f")
  try=$(sed -n 's/^try=//p' "$f")
  phase=$(sed -n 's/^phase=//p' "$f")
  cur=$(readlink "$ROOT/current" 2>/dev/null || true)
  if [[ $phase == switch && -n $rel && $rel == "$cur" ]]; then
    log "the deploy of ${commit:0:7} was cut short after switching to it: restarting the engine to check it"
    systemctl --user restart kante-engine.service || true
    if healthy; then
      echo "$tree" > "$ROOT/state/tree"
      log "${commit:0:7} is live"
      end_attempt
      [[ -n $prev && -d $prev ]] && pack_release "$prev"
      return 0
    fi
    log "${commit:0:7} did not come up healthy"
    phase=rollback
  fi
  if [[ $phase == rollback ]]; then
    if [[ -n $prev && -d $prev && $prev != "$rel" ]]; then
      unpack_release "$prev" || true
      [[ $cur == "$prev" ]] || ln -sfn "$prev" "$ROOT/current"
      systemctl --user restart kante-engine.service || true
      if healthy; then log "went back to $(basename "$prev")"; else log "went back to $(basename "$prev"), but it does not answer either"; fi
      [[ -n $rel ]] && rm -rf "$rel"
    elif [[ -n $rel ]]; then
      rm -f "$rel/COMMIT" "$ROOT/state/tree"
    fi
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
  elif (( ${try:-1} < 2 )); then
    log "the deploy of ${commit:0:7} was cut short (killed, or the machine stopped): trying it again"
    retry=1
    attempt_write "$commit" "" "$prev" "$tree" 2 build
  else
    log "error: the deploy of ${commit:0:7} was cut short twice; not trying it again (the next commit, or deploy.sh --force, will)"
    end_attempt
  fi
}

roll_back() { # roll_back <release> <release before>
  local rel=$1 prev=$2
  if [[ -n $prev && -d $prev && $prev != "$rel" ]]; then
    unpack_release "$prev" || true
    ln -sfn "$prev" "$ROOT/current"
    systemctl --user restart kante-engine.service
    if healthy; then log "went back to $(basename "$prev")"; else log "went back to $(basename "$prev"), but it does not answer either"; fi
    rm -rf "$rel"
  else
    log "error: no release to go back to; keeping $(basename "$rel"), which does not answer (yet)"
    rm -f "$rel/COMMIT" "$ROOT/state/tree"
  fi
}

cmd_tunnel() {
  load_config
  local cf=$ROOT/bin/cloudflared
  if [[ -f $ROOT/cloudflared.yml ]]; then
    exec "$cf" tunnel --no-autoupdate --config "$ROOT/cloudflared.yml" run
  elif [[ -s $ROOT/secrets/tunnel-token ]]; then
    exec "$cf" tunnel --no-autoupdate run --token-file "$ROOT/secrets/tunnel-token"
  else
    exec "$cf" tunnel --no-autoupdate --metrics 127.0.0.1:20248 --url "http://127.0.0.1:$PORT"
  fi
}

cmd_status() {
  load_config
  echo "release:  $(basename "$(readlink "$ROOT/current" 2>/dev/null)" 2>/dev/null || echo none)"
  echo "watching: ${BRANCH}, last commit looked at $(cut -c1-7 "$ROOT/state/seen" 2>/dev/null || echo none)"
  local m live lost url
  m=$(engine_meta || true)
  field() { meta_field "$1" <<<"$m"; }
  if [[ -n $m ]]; then
    live=off
    if [[ $(field realtime_enabled) == 1 ]]; then
      if [[ -n $(field realtime_updated_at) ]]; then
        live="on, $(field realtime_trips) trips, updated $(( $(date +%s) - $(field realtime_updated_at) )) s ago"
      else
        live="on, waiting for the first update"
      fi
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
    if [[ $lost == *"(a warning"* ]]; then echo "warning:  $lost"; else echo "ERROR:    $lost"; fi
  fi
  if [[ -f $ROOT/cloudflared.yml ]]; then
    echo "address:  https://$(awk '/hostname:/ {print $NF; exit}' "$ROOT/cloudflared.yml")"
  elif [[ -s $ROOT/secrets/tunnel-token ]]; then
    echo "address:  the hostname set for this tunnel in the Cloudflare dashboard"
  else
    url=$(curl -fsS -m 3 http://127.0.0.1:20248/quicktunnel 2>/dev/null | python3 -c 'import json,sys; print("https://" + json.load(sys.stdin)["hostname"])' 2>/dev/null || true)
    echo "address:  ${url:-none yet} (quick tunnel: changes when the tunnel restarts)"
  fi
  systemctl --user --no-pager list-timers kante-deploy.timer 2>/dev/null | sed -n 2p | awk '{print "next check: " $1, $2, $3}' || true
}

cmd_install() {
  local repo_url=${KANTE_REPO:-https://github.com/justmycode37/Santiago-de-Claude}
  local branch=${KANTE_BRANCH:-main} c
  export PATH="$HOME/.cargo/bin:$PATH"
  for c in git curl cc python3 flock cargo; do
    command -v "$c" >/dev/null || { echo "missing: $c"; exit 1; }
  done
  mkdir -p "$ROOT"/{raw,secrets,releases,state,bin,profiles,shares}
  chmod 700 "$ROOT/secrets"
  [[ $branch == main ]] || echo "KANTE_BRANCH=$branch" > "$ROOT/config.env"
  [[ -d $ROOT/repo/.git ]] || git clone --quiet --branch "$branch" "$repo_url" "$ROOT/repo"
  if [[ ! -x $ROOT/bin/cloudflared ]]; then
    curl -fsSL -o "$ROOT/bin/cloudflared.part" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
    chmod +x "$ROOT/bin/cloudflared.part"
    mv "$ROOT/bin/cloudflared.part" "$ROOT/bin/cloudflared"
  fi
  KANTE_RAW=$ROOT/raw "$ROOT/repo/kante/scripts/fetch-data.sh"
  [[ -s $ROOT/secrets/otd.json ]] || echo "note: no $ROOT/secrets/otd.json, so the engine will run without live data"
  mkdir -p "$HOME/.config/systemd/user"
  cp "$ROOT/repo/deploy/units/"* "$HOME/.config/systemd/user/"
  systemctl --user daemon-reload
  systemctl --user enable kante-engine.service kante-tunnel.service kante-deploy.timer kante-data.timer
  "$ROOT/repo/deploy/deploy.sh" --force
  systemctl --user start kante-tunnel.service kante-deploy.timer kante-data.timer
  loginctl enable-linger "$USER" 2>/dev/null || echo "to start at boot, run: sudo loginctl enable-linger $USER"
  "$ROOT/repo/deploy/deploy.sh" --status
}

main() {
  local force=0
  [[ "${1:-}" == "--force" ]] && force=1
  load_config
  export PATH="$HOME/.cargo/bin:$PATH"
  mkdir -p "$ROOT/state" "$ROOT/releases"
  exec 9>"$ROOT/state/lock"
  if [[ -n ${KANTE_DEPLOY_WAIT:-} ]]; then
    flock 9
  else
    flock -n 9 || { log "another deploy is running"; exit 0; }
  fi

  cd "$ROOT/repo"
  sync_units
  restart_changed
  for pair in profiles:profiles occupancy:occupancy engine-state:state; do
    local src=${pair%:*} dst=${pair#*:}
    [[ -d $ROOT/current/data && ! -e $ROOT/current/data/$dst ]] && mkdir -p "$ROOT/$src" && ln -s "$ROOT/$src" "$ROOT/current/data/$dst"
  done
  link_shares
  [[ -d $ROOT/current/data/built ]] && { unpack_release "$ROOT/current" || true; }
  git fetch --quiet origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH"
  local new seen tree cur built retry=0
  new=$(git rev-parse "origin/$BRANCH")
  seen=$(cat "$ROOT/state/seen" 2>/dev/null || true)
  recover_attempt "$new"
  if (( ! force && ! retry )) && [[ $new == "$seen" ]]; then python_note; exit 0; fi

  git checkout --quiet --force --detach "$new"
  sync_units
  restart_changed
  python_note
  tree=$(git rev-parse "$new:kante/engine")-$(git rev-parse -q --verify "$new:kante/proto/kante" || true)
  cur=$(cat "$ROOT/state/tree" 2>/dev/null || true)
  built=$(cat "$ROOT/current/COMMIT" 2>/dev/null || true)
  if (( ! force && ! retry )) && { [[ $tree == "$cur" ]] || { [[ -n $built ]] && git cat-file -e "$built^{commit}" 2>/dev/null \
      && git diff --quiet "$built" "$new" -- kante/engine kante/proto/kante; }; }; then
    log "${new:0:7}: kante/engine and kante/proto/kante are unchanged, nothing to build"
    echo "$new" > "$ROOT/state/seen"
    exit 0
  fi

  echo "$new" > "$ROOT/state/seen"
  local rel rc prev
  rel=$ROOT/releases/$(date +%Y%m%d-%H%M%S)-${new:0:7}
  prev=$(readlink "$ROOT/current" 2>/dev/null || true)
  attempt_write "$new" "$rel" "$prev" "$tree" $(( retry ? 2 : 1 )) build
  log "building ${new:0:7} into $rel"
  set +e
  ( set -e; build_release "$new" "$rel" )
  rc=$?
  set -e
  if (( rc )); then
    log "build of ${new:0:7} failed; the running engine is untouched"
    rm -rf "$rel"
    end_attempt
    exit 1
  fi
  if ! features_kept "$rel" "$new"; then
    rm -rf "$rel"
    end_attempt
    exit 1
  fi

  attempt_write "$new" "$rel" "$prev" "$tree" $(( retry ? 2 : 1 )) switch
  ln -sfn "$rel" "$ROOT/current"
  systemctl --user restart kante-engine.service
  if healthy; then
    echo "$tree" > "$ROOT/state/tree"
    end_attempt
    log "${new:0:7} is live"
    post_live_notes
    find "$ROOT/releases" -mindepth 1 -maxdepth 1 -type d | sort | head -n -2 | xargs -r rm -rf
    [[ -n $prev && -d $prev ]] && pack_release "$prev"
  else
    log "${new:0:7} did not come up healthy"
    attempt_write "$new" "$rel" "$prev" "$tree" $(( retry ? 2 : 1 )) rollback
    roll_back "$rel" "$prev"
    end_attempt
    exit 1
  fi
}

cmd_refresh_data() {
  log() { echo "refresh-data: $*"; }
  local now=0 dow repo failed=0 started running ends ahead short=0 got dem url occ k
  [[ "${1:-}" == "--now" ]] && now=1
  dow=$(date +%u)
  repo=$ROOT/repo
  load_config
  started=$(date +%s)
  release() {
    local rc=0
    KANTE_DEPLOY_WAIT=1 "$repo/deploy/deploy.sh" --force || rc=$?
    if (( rc == 3 )); then
      log "warning: the release is live, but a service cannot run (the deploy's error says why)"
      rc=0
    fi
    return "$rc"
  }
  if (( now )) || [[ $dow == 1 ]]; then
    if grep -q -- '--wikidata' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null && [[ -x $ROOT/current/kante ]]; then
      log "fetching Wikidata's pictures"
      KANTE_RAW=$ROOT/raw KANTE_BIN=$ROOT/current/kante KANTE_WIKIDATA_UA=${KANTE_WIKIDATA_UA:-} KANTE_WIKIDATA_MAX_SECONDS=1800 \
        timeout 2400 "$repo/kante/scripts/fetch-data.sh" --wikidata || log "Wikidata's pictures could not be fetched; keeping the ones there are"
    fi
  fi
  running=$(cat "$ROOT/current/DATASET" 2>/dev/null || true)
want=${KANTE_GTFS_DATASET:-$(source <(sed -n '/^timetable_year()/,/^}/p' "$repo/kante/scripts/fetch-data.sh"); echo "timetable-$(timetable_year)-gtfs2020")}
  ends=$(engine_meta | meta_field valid_to || true)
  ahead=$(date -d "+${KANTE_GTFS_AHEAD_DAYS:-30} days" +%F)
  [[ -n $ends && $ends < $ahead ]] && short=1
  raw_ends() {
    python3 -I -c '
import csv, io, sys, zipfile
r = next(csv.DictReader(io.TextIOWrapper(zipfile.ZipFile(sys.argv[1]).open("feed_info.txt"), encoding="utf-8-sig")))
d = r["feed_end_date"]; print(f"{d[:4]}-{d[4:6]}-{d[6:]}")' "$ROOT/raw/gtfs/gtfs.zip" 2>/dev/null || true
  }
  if (( now )) || [[ $dow == 1 || $dow == 4 || $running != "$want" ]] || (( short )); then
    log "fetching the timetable ($want, running: ${running:-unknown}, until ${ends:-unknown}) and the map"
    if KANTE_RAW=$ROOT/raw KANTE_OCCUPANCY=$ROOT/occupancy KANTE_BIN=$ROOT/current/kante KANTE_REQUIRE_BORDER=1 "$repo/kante/scripts/fetch-data.sh" --refresh; then
      got=$(raw_ends)
      if (( ! now )) && [[ $dow != 1 && $dow != 4 && $running == "$want" && ! ${got:-0} > $ends ]]; then
        log "the timetable still ends ${got:-on a day that cannot be read} (the next year not joined); trying again tomorrow"
      else
        log "building a release with the new data (timetable until ${got:-unknown})"
        release || { failed=1; log "the release with the new data failed; the running engine is untouched"; }
      fi
    else
      log "download failed; keeping the data there is"
    fi
  fi
  dem=$ROOT/raw/dem/swissaltiregio.tif
  url=$ROOT/raw/dem/URL
  sloped() { engine_meta | meta_field sloped_edges | grep . || echo unknown; }
  if grep -q -- 'dem/URL' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null; then
    if [[ ! -s $url ]] && ! [[ -n $(find "$url.rejected" -mtime -7 2>/dev/null) ]]; then
      rm -f "$url.rejected"
      log "naming the terrain model's URL"
      KANTE_RAW=$ROOT/raw timeout 300 "$repo/kante/scripts/fetch-data.sh" --elevation || log "the terrain model does not answer; trying again tomorrow"
    fi
    if [[ -s $url || -s $dem ]] && [[ $(sloped) == 0 ]] && (( ! failed )); then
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
  if (( now )) || [[ $dow == 1 ]] || [[ ! -s $ROOT/profiles/hop.csv.gz ]]; then
    log "rebuilding the travel-time profiles"
    mkdir -p "$ROOT/profiles" "$ROOT/ist-daten"
    local out=$ROOT/ist-daten/out
    find "$ROOT/ist-daten" -maxdepth 1 -type f -name '20*' -mtime +30 -delete 2>/dev/null || true
    rm -rf "$ROOT/ist-daten/raw"
    if python3 -I "$repo/livemap/measure/ist_daten_hops.py" --days 15 --cache "$ROOT/ist-daten" --out "$out" --write-profile; then
      for k in hop dwell; do
        cp "$out/profile_${k}.csv.gz" "$ROOT/profiles/$k.csv.gz.part"
        mv "$ROOT/profiles/$k.csv.gz.part" "$ROOT/profiles/$k.csv.gz"
      done
      log "profiles updated"
    else
      log "profile build failed; keeping the ones there are"
    fi
  fi
  occ=$ROOT/occupancy/occupancy.zip
  if [[ -s $occ ]] && (( $(stat -c %Y "$occ" 2>/dev/null || echo 0) >= started )); then
    log "occupancy forecast fetched this run already"
  elif grep -q -- '--occupancy' "$repo/kante/scripts/fetch-data.sh" 2>/dev/null; then
    mkdir -p "$ROOT/occupancy"
    if KANTE_OCCUPANCY=$ROOT/occupancy timeout 1200 "$repo/kante/scripts/fetch-data.sh" --occupancy; then
      log "occupancy forecast updated"
    else
      log "occupancy forecast download failed; keeping the one there is"
    fi
  fi
}

# The checkout above can replace this file while it runs, so bash must have read all of it first.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  case "${1:-}" in
    --tunnel) cmd_tunnel ;;
    --status) cmd_status ;;
    --install) cmd_install ;;
    --refresh-data) shift; cmd_refresh_data "$@" ;;
    *) main "$@" ;;
  esac
  exit
fi
