#!/bin/bash
# Makes the tour's film again (docs/tour.md): each shot of tour-film.json by day and by night, picture by picture with the app's own renderer, then all of them in one
# file each, small enough for the app, and the pictures out of it. For when the world, the vehicles or the look of the map have changed. Takes hours, and a gigabyte.
# Usage: scripts/tour-film.sh [shot …]     (what is finished is kept, ~/Library/Caches/santiago-tour-film, as long as its lines in tour-film.json are the same; the shots named are
# made anew in any case; with ONLY="shot …" it draws those and leaves the rest and the joining for later). Broken off, it goes on from the last finished shot. It stops by itself when less than 14 GB are free, or as many as TOUR_FILM_ROOM says.
# Needs ffmpeg with libx265, and uv.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
kept="$HOME/Library/Caches/santiago-tour-film"; masters="$kept/shots"; out="$here/Santiago/Resources/Tour"; mkdir -p "$masters"
work="${TMPDIR:-/tmp}/santiago-logic-$(echo "$here" | shasum | cut -c1-8)"
crf="${CRF:-24}" # (all of the tour has to stay under 30 MB, OnboardingTests: 23 gave 32 MB and looks the same)
room="${TOUR_FILM_ROOM:-14}"; [ "$(df -g / | awk 'NR==2 { print $4 }')" -ge "$room" ] || { echo "less than $room GB free" >&2; exit 1; }
# (the trains that stand close to the camera, much finer than the app has them)
"$("$here/scripts/vehicles/setup.sh")" "$here/scripts/vehicles/film.py" "$kept/vehicles"
"$here/scripts/test-logic.sh" --filter TourFilmTests >/dev/null || { echo "it does not build: scripts/test-logic.sh --filter TourFilmTests says why" >&2; exit 1; } # (without a plan it only builds)
# (one run for all that is not there yet as the plan has it now, and one of its own for each station that is cut open for a walk: it is another one then. Broken off, it goes on with the first shot that is not finished)
rm -f "$masters"/plan.json "$masters"/plan-*.json
left=$(python3 - "$here/scripts/tour-film.json" "$masters" "$@" <<'PY'
import json, os, sys
plan, folder, only = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3:]
size, shots = {k: v for k, v in plan.items() if k != "shots"}, []
# (what changes no picture of the film: how long to wait for the world, which pictures to try a shot with)
def drawn(note): return [{k: v for k, v in part.items() if k not in ("within", "pace", "best", "still")} for part in note]
for dark in (False, True):
    for s in plan["shots"]:
        if os.environ.get("ONLY") and s["name"] not in os.environ["ONLY"].split(): continue
        s = dict(s, dark=dark); film = f"{folder}/{s['name']}{'-dark' if dark else ''}.mov"; note = film[:-3] + "json"; now = json.dumps([size, s], sort_keys=True)
        if os.path.exists(film) and s["name"] not in only and os.path.exists(note) and drawn(json.load(open(note))) == drawn([size, s]): continue
        if os.path.exists(film): os.remove(film)
        open(note, "w").write(now); shots.append(s)
runs = {}
for s in shots: runs.setdefault(json.dumps([s["walk"]["station"], sorted(s["walk"].get("without") or [])]) if "walk" in s else "", []).append(s)
for i, some in enumerate(runs.values()): json.dump(dict(plan, shots=some), open(f"{folder}/plan-{i}.json", "w"))
print(len(shots))
PY
)
echo "$left shots to make"
for plan in "$masters"/plan-*.json; do
  [ -f "$plan" ] || continue
  (cd "$work" && TOUR_FILM_ROOM="$room" TOUR_FILM_VEHICLES="$kept/vehicles" SANTIAGO_RESOURCES="$here/Santiago/Resources/Data" TOUR_FILM="$plan" TOUR_FILM_OUT="$masters" nice -n 15 swift test --skip-build --filter TourFilmTests 2>&1 \
    | grep --line-buffered -E "FILM|TROUBLE|NO FORM|error") || { echo "stopped: start it again and it goes on from there" >&2; exit 1; }
done
[ -z "${ONLY:-}" ] || exit 0
# (what the pages play, `TourReel.scenes` and `TourShot`: the first page's places, joined into a round, and the trip)
reel="$here/Santiago/Onboarding/Model/TourReel.swift"
places=$(grep 'static let scenes' "$reel" | grep -oE 'name: "[a-z]+"' | cut -d'"' -f2); trip="walk ride arrival"
colours="-color_primaries bt709 -color_trc iec61966-2-1 -colorspace bt709"
# (somebody who measures on this Mac holds this lock: it waits as long as that)
quiet() { until lockf -s -k -t 0 "${TMPDIR:-/tmp}/santiago-ios-locks/quiet-lock" true; do sleep 10; done; }
picture() { # film second name
  ffmpeg -nostdin -v error -y -ss "$2" -i "$1" -frames:v 1 -sws_dither ed -vf "scale=in_color_matrix=bt709:out_range=pc,format=rgb24" "$masters/still.png"
  sips -s format heic -s formatOptions 70 "$masters/still.png" --out "$out/tour-$3.heic" >/dev/null
}
small() { # master small: each begins with a whole picture of its own, so that the film can be played from there
  [ "$2" -nt "$1" ] && return
  nice -n 15 ffmpeg -v error -y -i "$1" -an -c:v libx265 -preset slow -crf "$crf" -pix_fmt yuv420p10le -tag:v hvc1 $colours \
    -x265-params "log-level=error:keyint=120:open-gop=0:colorprim=bt709:transfer=iec61966-2-1:colormatrix=bt709" "$masters/part.mov"
  mv "$masters/part.mov" "$2"
}
for look in light dark; do
  end=$([ $look = dark ] && echo -dark || true); round=(); newest=
  for n in $places; do round+=("$masters/$n$end.mov"); [ "$masters/round$end.small.mov" -nt "$masters/$n$end.mov" ] || newest=1; done
  if [ -n "$newest" ] || [ "$reel" -nt "$masters/round$end.small.mov" ]; then
    quiet; nice -n 15 uv run -q --with numpy --with opencv-python-headless python "$here/scripts/tour-round.py" "$masters/part.mov" 1320 "$crf" slow "${round[@]}"
    mv "$masters/part.mov" "$masters/round$end.small.mov"
  fi
  echo "file '$masters/round$end.small.mov'" > "$masters/list"
  for n in $trip; do quiet; small "$masters/$n$end.mov" "$masters/$n$end.small.mov"; echo "file '$masters/$n$end.small.mov'" >> "$masters/list"; done
  ffmpeg -v error -y -f concat -safe 0 -i "$masters/list" -c copy -tag:v hvc1 -movflags +faststart "$out/tour-$look.mov"
  # (`TourPhoto`: the round's first, the viaduct, and the last picture of the others)
  picture "$masters/round$end.small.mov" 0 "first-$look"; picture "$masters/landwasser$end.mov" 2.5 "round-$look"
  for n in walensee stmoritz $trip; do
    seconds=$(ffprobe -v error -select_streams v -show_entries stream=duration -of csv=p=0 "$masters/$n$end.mov"); picture "$masters/$n$end.mov" "$(echo "$seconds - 0.03" | bc)" "$n-$look"
  done
done
rm -f "$masters/still.png" "$masters/list" "$masters"/plan-*.json
du -ch "$out"/tour-*.mov "$out"/tour-*.heic | tail -1
