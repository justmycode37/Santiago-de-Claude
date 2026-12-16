#!/usr/bin/env bash
# One-time setup on the host. Run it as the user that will own the service; a user made only for
# this is best, because the watcher builds and runs whatever is on main. Safe to run again.
#
#   KANTE_BRANCH=main deploy/install.sh
#   KANTE_REGIONS=ch,de,at deploy/install.sh
#
# Needs: git, curl, cc, python3, flock, and Rust (https://rustup.rs); python3-protobuf for the optional due archive.
set -euo pipefail
ROOT=$HOME/kante-host
branch_arg=${KANTE_BRANCH:-} regions_arg=${KANTE_REGIONS:-}
# shellcheck disable=SC1091
if [[ -f $ROOT/config.env ]]; then set -a; . "$ROOT/config.env"; set +a; fi
REPO_URL=${KANTE_REPO:-https://github.com/justmycode37/Santiago-de-Claude}
BRANCH=${branch_arg:-${KANTE_BRANCH:-main}}
REGIONS=${regions_arg:-${KANTE_REGIONS:-ch}}
export PATH="$HOME/.cargo/bin:$PATH"

for c in git curl cc python3 flock cargo; do
  command -v "$c" >/dev/null || { echo "missing: $c"; exit 1; }
done

mkdir -p "$ROOT"/{raw,secrets,releases,state,bin,profiles,shares}
chmod 700 "$ROOT/secrets"
if [[ $BRANCH != main ]] && ! grep -q '^KANTE_BRANCH=' "$ROOT/config.env" 2>/dev/null; then
  echo "KANTE_BRANCH=$BRANCH" >> "$ROOT/config.env"
fi
if [[ $REGIONS != ch ]] && ! grep -q '^KANTE_REGIONS=' "$ROOT/config.env" 2>/dev/null; then
  echo "KANTE_REGIONS=$REGIONS" >> "$ROOT/config.env"
fi
[[ -d $ROOT/repo/.git ]] || git clone --quiet --branch "$BRANCH" "$REPO_URL" "$ROOT/repo"

if [[ ! -x $ROOT/bin/cloudflared ]]; then
  curl -fsSL -o "$ROOT/bin/cloudflared.part" https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64
  chmod +x "$ROOT/bin/cloudflared.part"
  mv "$ROOT/bin/cloudflared.part" "$ROOT/bin/cloudflared"
fi

KANTE_RAW=$ROOT/raw KANTE_SECRETS=$ROOT/secrets KANTE_REGIONS=$REGIONS "$ROOT/repo/kante/scripts/fetch-data.sh"
if [[ ",$REGIONS," == *,ch,* && ! -s $ROOT/secrets/otd.json ]]; then
  echo "note: no $ROOT/secrets/otd.json, so the engine will run without Swiss live data"
fi
if [[ ",$REGIONS," == *,at,* && ! -s $ROOT/secrets/mvo.json && -z ${KANTE_MVO_TOKEN:-} && ( -z ${KANTE_MVO_USER:-} || -z ${KANTE_MVO_PASSWORD:-} ) ]]; then
  echo "note: no $ROOT/secrets/mvo.json (or KANTE_MVO_*), so Austria's timetable cannot be fetched (see deploy/README.md)"
fi
# Learned travel times are optional: built by the first run of kante-data (deploy/refresh-data.sh).

mkdir -p "$HOME/.config/systemd/user"
cp "$ROOT/repo/deploy/units/"* "$HOME/.config/systemd/user/"
systemctl --user daemon-reload
systemctl --user enable kante-engine.service kante-tunnel.service kante-deploy.timer kante-data.timer

"$ROOT/repo/deploy/deploy.sh" --force   # first release: a few minutes
systemctl --user start kante-tunnel.service kante-deploy.timer kante-data.timer
loginctl enable-linger "$USER" 2>/dev/null || echo "to start at boot, run: sudo loginctl enable-linger $USER"
"$ROOT/repo/deploy/status.sh"
