#!/bin/bash
# Two users: the one that runs a release never gets the notification URLs.
set -euo pipefail
if [[ ${1:-} == probe ]]; then
  meta=$(current/kante probe --url http://127.0.0.1:8480 --meta 2>/dev/null) || exit 1
  grep -Eq '^trips=[1-9][0-9]*$' <<<"$meta" || exit 1
  now=$(date +%s) live=0
  updated=$(sed -n 's/^realtime_updated_at=//p' <<<"$meta")
  if grep -qx 'realtime_enabled=1' <<<"$meta" && [[ $updated =~ ^[1-9][0-9]{0,9}$ ]] &&
      ((updated <= now && now - updated <= 300)); then live=1; fi
  echo "$now $live"
  exit 0
fi

source "$(dirname "$0")/room.sh"
rc=0
ping_check() {
  local url answer
  url=$(<"$CREDENTIALS_DIRECTORY/$1")
  # No URLs in process arguments, errors or the journal. Keep checking if one fails.
  if [[ ! $url =~ ^https://[a-zA-Z0-9.:/-]+$ ]] ||
      ! answer=$(curl -q -fs --max-time 8 --config - <<<"url = \"$url${2:-}\"") || [[ $answer != OK ]]; then
    echo "could not report $1" >&2
    rc=1
  elif [[ $1 == release && ${2:-} == /fail ]]; then
    touch "$STATE_DIRECTORY/reported"
  fi
}

# For a brief restart, let the external check's grace period pass before alerting.
now=$(date +%s)
if read -r at live <"${KANTE_PROBE:-/run/kante-probe}" && [[ $at =~ ^[1-9][0-9]{9}$ ]] &&
    ((at <= now && now - at < 60)); then
  ping_check answer
  if [[ $live == 1 ]]; then ping_check live; else echo "no fresh live data" >&2; fi
else
  echo "no answer" >&2
fi
if room; then ping_check room; else ping_check room /fail; fi
if [[ -e refused || last-refusal -nt $STATE_DIRECTORY/reported ]]; then
  ping_check release /fail
else
  ping_check release
fi
exit "$rc"
