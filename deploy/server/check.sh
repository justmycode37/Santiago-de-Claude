#!/bin/bash
# Does the release in this folder answer on $PORT, itself, with a timetable and working search? (kante@.service)
set -uo pipefail
url=http://127.0.0.1:$PORT want=$(head -c 40 COMMIT)
field() { sed -n "s/^$1=//p"; }
for _ in $(seq 1 ${KANTE_CHECK_TRIES:-80}); do
  meta=$(./kante probe --url "$url" --meta 2>/dev/null)
  trips=$(field trips <<<"$meta")
  if [[ $(field commit <<<"$meta") == "$want" ]] && ((${trips:-0} > 0)); then
    found=$(./kante probe --url "$url" --search Bern 2>/dev/null | field results)
    ((${found:-0} > 0)) && curl -fsS -m 5 -o /dev/null "$url/health" && exit 0
  fi
  sleep 2
done
echo "the release ${want:0:7} does not answer as it should" >&2
exit 1
