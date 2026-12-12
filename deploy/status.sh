#!/usr/bin/env bash
# Show what is deployed, whether the engine answers, and the public address.
ROOT=$HOME/kante-host
unset KANTE_QUICK_TUNNEL # as tunnel.sh: only config.env turns it on
# shellcheck disable=SC1091
[[ -f $ROOT/config.env ]] && . "$ROOT/config.env"
PORT=${KANTE_PORT:-8080}

echo "release:  $(basename "$(readlink "$ROOT/current" 2>/dev/null)" 2>/dev/null || echo none)"
echo "watching: ${KANTE_BRANCH:-main}, last commit looked at $(cut -c1-7 "$ROOT/state/seen" 2>/dev/null || echo none)"
# the running engine's meta (GetMeta, kante/proto), as key=value lines (engine.sh: by the release's own `kante probe`,
# or by the JSON API of a release from before it)
# shellcheck source=deploy/engine.sh
. "$(dirname "${BASH_SOURCE[0]}")/engine.sh"
meta=$(engine_meta)
field() { meta_field "$1" <<<"$meta"; }
if [[ -n $meta ]]; then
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
  # (a release from before `features=` in `kante probe --meta` prints none)
  [[ -n $(field features) ]] && echo "features: $(field features | tr ',' ' ')"
else
  echo "engine:   not answering on port $PORT"
fi
# a release deploy.sh would not switch to, as it lacked a feature the running engine lists (features_kept), or one it
# switched to without a feature whose loss is only a warning ("a warning" in the line)
if [[ -s $ROOT/state/lost-features ]]; then
  lost=$(cat "$ROOT/state/lost-features")
  if [[ $lost == *"(a warning"* ]]; then echo "warning:  $lost"; else echo "ERROR:    $lost"; fi
fi

if [[ -f $ROOT/cloudflared.yml ]]; then
  echo "address:  https://$(awk '/hostname:/ {print $NF; exit}' "$ROOT/cloudflared.yml")"
elif grep -q '[^[:space:]]' "$ROOT/secrets/tunnel-token" 2>/dev/null; then
  echo "address:  the hostname set for this tunnel in the Cloudflare dashboard"
else
  # asked also without KANTE_QUICK_TUNNEL=1: a quick tunnel started before tunnel.sh needed it runs until its restart
  url=$(curl -fsS -m 3 http://127.0.0.1:20248/quicktunnel 2>/dev/null | python3 -c 'import json,sys; print("https://" + json.load(sys.stdin)["hostname"])' 2>/dev/null)
  if [[ -n $url || ${KANTE_QUICK_TUNNEL:-} == 1 ]]; then
    echo "address:  ${url:-none yet} (quick tunnel: changes when the tunnel restarts)"
  else
    echo "address:  none: no tunnel set up, so kante-tunnel fails (deploy/README.md, \"The public address\")"
  fi
fi
systemctl --user --no-pager list-timers kante-deploy.timer 2>/dev/null | sed -n 2p | awk '{print "next check: " $1, $2, $3}'
