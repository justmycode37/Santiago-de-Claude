#!/usr/bin/env bash
# Run the Cloudflare tunnel in front of the engine. Three ways, first match wins:
#   ~/kante-host/cloudflared.yml       a named tunnel set up with `cloudflared tunnel login` (fixed address)
#   ~/kante-host/secrets/tunnel-token  a tunnel made in the Cloudflare dashboard (fixed address)
#   KANTE_QUICK_TUNNEL=1 (config.env)  a quick tunnel: no account needed, but the address changes at every start
# With none of them it fails (status 78, which kante-tunnel.service does not restart): a lost token must not put the
# engine on a public address nobody chose.
set -euo pipefail
ROOT=$HOME/kante-host
unset KANTE_QUICK_TUNNEL # config.env is the only place that turns it on, not the environment the unit starts in
# shellcheck disable=SC1091
[[ -f $ROOT/config.env ]] && . "$ROOT/config.env"
PORT=${KANTE_PORT:-8080}
CF=$ROOT/bin/cloudflared

if [[ -f $ROOT/cloudflared.yml ]]; then
  exec "$CF" tunnel --no-autoupdate --config "$ROOT/cloudflared.yml" run
elif grep -q '[^[:space:]]' "$ROOT/secrets/tunnel-token" 2>/dev/null; then # (not one that is only a line end)
  exec "$CF" tunnel --no-autoupdate run --token-file "$ROOT/secrets/tunnel-token"
elif [[ ${KANTE_QUICK_TUNNEL:-} == 1 ]]; then
  echo "tunnel: quick tunnel (KANTE_QUICK_TUNNEL=1): the engine gets a public trycloudflare.com address" >&2
  # status.sh reads the address from the metrics port
  exec "$CF" tunnel --no-autoupdate --metrics 127.0.0.1:20248 --url "http://127.0.0.1:$PORT"
else
  echo "tunnel: error: no tunnel set up: $ROOT/secrets/tunnel-token is missing, empty or not readable and there is no $ROOT/cloudflared.yml. Not starting. (For a quick tunnel at a random public address, put KANTE_QUICK_TUNNEL=1 in $ROOT/config.env.)" >&2
  exit 78
fi
