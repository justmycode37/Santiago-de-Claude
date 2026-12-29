#!/bin/bash
# Does the release in this folder answer on $PORT, itself, with a timetable, all of its prepared data and the files for the apps? (kante@.service)
set -uo pipefail
url=http://127.0.0.1:$PORT want=$(head -c 40 COMMIT)
field() { sed -n "s/^$1=//p"; }
for _ in $(seq 1 ${KANTE_CHECK_TRIES:-80}); do
  meta=$(./kante probe --url "$url" --meta 2>/dev/null)
  trips=$(field trips <<<"$meta") doors=$(field doors <<<"$meta") slopes=$(field sloped_edges <<<"$meta")
  if [[ $(field commit <<<"$meta") == "$want" ]] && ((${trips:-0} > 0 && ${doors:-0} > 0 && ${slopes:-0} > 0)) && field features <<<"$meta" | grep -q search-tags; then
    found=$(./kante probe --url "$url" --search Bern 2>/dev/null | field results)
    files=$(curl -fsS -m 5 "$url/client/release.json" | sed -n 's/.*"release":"\([0-9a-f]*\)".*/\1/p')
    ((${found:-0} > 0)) && [[ -n $files ]] && curl -fsSI -m 5 -o /dev/null "$url/client/$files/base.bin" && exit 0
  fi
  sleep 2
done
echo "the release ${want:0:7} does not answer as it should" >&2
exit 1
