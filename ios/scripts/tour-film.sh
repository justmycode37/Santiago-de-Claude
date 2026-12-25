#!/bin/bash
# Makes the tour's film again (docs/tour.md): each shot of tour-film.json by day and by night, picture by picture with the app's own renderer, then all of them in one
# file each, small enough for the app, and the pictures out of it. For when the world, the vehicles or the look of the map have changed. Takes hours, and a gigabyte.
# Usage: scripts/tour-film.sh [shot …]     (only these anew: the others are taken from the last time, ~/Library/Caches/santiago-tour-film)
# Needs ffmpeg with libx265.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
kept="$HOME/Library/Caches/santiago-tour-film"; masters="$kept/shots"; out="$here/Santiago/Resources/Tour"; mkdir -p "$masters"
work="${TMPDIR:-/tmp}/santiago-logic-$(echo "$here" | shasum | cut -c1-8)"
[ "$(df -g / | awk 'NR==2 { print $4 }')" -ge 14 ] || { echo "less than 14 GB free" >&2; exit 1; }
"$here/scripts/test-logic.sh" --filter TourFilmTests >/dev/null # (without a plan it only builds)
for look in light dark; do
  python3 - "$here/scripts/tour-film.json" "$masters/plan.json" $look "$@" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1])); only = sys.argv[4:]
plan["shots"] = [dict(s, dark=sys.argv[3] == "dark") for s in plan["shots"] if not only or s["name"] in only]
json.dump(plan, open(sys.argv[2], "w"))
PY
  (cd "$work" && SANTIAGO_RESOURCES="$here/Santiago/Resources/Data" TOUR_FILM="$masters/plan.json" TOUR_FILM_OUT="$masters" nice -n 15 swift test --skip-build --filter TourFilmTests 2>&1 \
    | grep --line-buffered -E "FILM|TROUBLE|NO FORM|error")
done
names=$(python3 -c 'import json, sys; print(*[s["name"] for s in json.load(open(sys.argv[1]))["shots"]])' "$here/scripts/tour-film.json")
colours="-color_primaries bt709 -color_trc iec61966-2-1 -colorspace bt709"
picture() { # film second name
  ffmpeg -v error -y -ss "$2" -i "$1" -frames:v 1 -vf "scale=in_color_matrix=bt709:out_range=pc,format=rgb24" "$masters/still.png"
  sips -s format heic -s formatOptions 70 "$masters/still.png" --out "$out/tour-$3.heic" >/dev/null
}
for look in light dark; do
  end=$([ $look = dark ] && echo -dark || true); : > "$masters/list"
  for n in $names; do
    small="$masters/$n$end.small.mov"
    # (each begins with a whole picture of its own: the film can be played from there)
    [ "$small" -nt "$masters/$n$end.mov" ] || nice -n 15 ffmpeg -v error -y -i "$masters/$n$end.mov" -an -c:v libx265 -preset slow -crf "${CRF:-23}" -pix_fmt yuv420p10le -tag:v hvc1 $colours \
      -x265-params "log-level=error:keyint=120:open-gop=0:colorprim=bt709:transfer=iec61966-2-1:colormatrix=bt709" "$small"
    echo "file '$small'" >> "$masters/list"
  done
  ffmpeg -v error -y -f concat -safe 0 -i "$masters/list" -c copy -tag:v hvc1 -movflags +faststart "$out/tour-$look.mov"
  python3 - "$here" <<'PY' | while read -r n at; do picture "$masters/$n$end.mov" "$at" "$n-$look"; done
import re, sys
s = open(sys.argv[1] + "/Santiago/Onboarding/Model/TourReel.swift").read().split("var best")[1].split("}")[0]
for n, at in re.findall(r"case \.(\w+): ([\d.]+)", s): print(n, at)
PY
  picture "$masters/landwasser$end.mov" 0 "first-$look"
done
rm -f "$masters/still.png" "$masters/list" "$masters/plan.json"
du -ch "$out"/tour-*.mov "$out"/tour-*.heic | tail -1
