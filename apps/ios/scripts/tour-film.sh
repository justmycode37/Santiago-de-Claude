#!/bin/bash
# Joins the tour's film (docs/tour.md) from the shots of tour-film.json, one film each by day (<shot>.mov) and by night (<shot>-dark.mov), into one file each, small
# enough for the app, and takes the pictures out of it.
# Usage: scripts/tour-film.sh     (the shots lie in ~/Library/Caches/santiago-tour-film/shots; how they are drawn: docs/tour.md, "Making it again")
# Needs ffmpeg with libx265, and uv.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
masters="$HOME/Library/Caches/santiago-tour-film/shots"
out="$here/Santiago/Resources/Tour"
python3 - "$here/scripts/tour-film.json" "$masters" <<'PY' || exit 1
import json, os, sys
names = [s["name"] + dark for dark in ("", "-dark") for s in json.load(open(sys.argv[1]))["shots"]]
missing = [n for n in names if not os.path.exists(f"{sys.argv[2]}/{n}.mov")]
if missing: sys.exit(f"these shots are missing in {sys.argv[2]}: " + " ".join(missing))
PY
# (what the pages play, `TourReel.scenes` and `TourShot`: the first page's places, joined into a round, and the trip)
reel="$here/Santiago/Onboarding/Model/TourReel.swift"
places=$(sed -n '/static let scenes/,/]/p' "$reel" | grep -oE 'name: "[a-z]+"' | cut -d'"' -f2)
trip="walk ride arrival"
colours="-color_primaries bt709 -color_trc iec61966-2-1 -colorspace bt709"
# (somebody who measures on this Mac holds this lock: it waits as long as that)
quiet() { until lockf -s -k -t 0 "${TMPDIR:-/tmp}/santiago-ios-locks/quiet-lock" true; do sleep 10; done; }
picture() { # film second name
  ffmpeg -nostdin -v error -y -ss "$2" -i "$1" -frames:v 1 -sws_dither ed -vf "scale=in_color_matrix=bt709:out_range=pc,format=rgb24" "$masters/still.png"
  sips -s format heic -s formatOptions 70 "$masters/still.png" --out "$out/tour-$3.heic" >/dev/null
}
small() { # master small: each begins with a whole picture of its own, so that the film can be played from there
  [ "$2" -nt "$1" ] && return
  nice -n 15 ffmpeg -v error -y -i "$1" -an -c:v libx265 -preset slow -crf "${CRF:-23}" -pix_fmt yuv420p10le -tag:v hvc1 $colours \
    -x265-params "log-level=error:keyint=120:open-gop=0:colorprim=bt709:transfer=iec61966-2-1:colormatrix=bt709" "$masters/part.mov"
  mv "$masters/part.mov" "$2"
}
for look in light dark; do
  end=$([ $look = dark ] && echo -dark || true)
  round=()
  newest=
  for n in $places; do
    round+=("$masters/$n$end.mov")
    [ "$masters/round$end.small.mov" -nt "$masters/$n$end.mov" ] || newest=1
  done
  if [ -n "$newest" ] || [ "$reel" -nt "$masters/round$end.small.mov" ]; then
    quiet
    nice -n 15 uv run -q --with numpy --with opencv-python-headless python "$here/scripts/tour-round.py" "$masters/part.mov" 1320 "${CRF:-23}" slow "${round[@]}"
    mv "$masters/part.mov" "$masters/round$end.small.mov"
  fi
  echo "file '$masters/round$end.small.mov'" >"$masters/list"
  for n in $trip; do
    quiet
    small "$masters/$n$end.mov" "$masters/$n$end.small.mov"
    echo "file '$masters/$n$end.small.mov'" >>"$masters/list"
  done
  ffmpeg -v error -y -f concat -safe 0 -i "$masters/list" -c copy -tag:v hvc1 -movflags +faststart "$out/tour-$look.mov"
  # (`TourPhoto`: the round's first, the viaduct, and the last picture of the others)
  picture "$masters/round$end.small.mov" 0 "first-$look"
  picture "$masters/landwasser$end.mov" 2.5 "round-$look"
  for n in walensee stmoritz $trip; do
    seconds=$(ffprobe -v error -select_streams v -show_entries stream=duration -of csv=p=0 "$masters/$n$end.mov")
    picture "$masters/$n$end.mov" "$(echo "$seconds - 0.03" | bc)" "$n-$look"
  done
done
rm -f "$masters/still.png" "$masters/list"
du -ch "$out"/tour-*.mov "$out"/tour-*.heic | tail -1
