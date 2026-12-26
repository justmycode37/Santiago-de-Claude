#!/bin/bash
# tour-film-next.sh <n>: the n-th line of ios/scripts/tour-film-queue.txt, as the branch has it by now: "pictures <shot|try>…" or "film <frames a second> <shot[-dark]>".
# One Mac works through all of them: they are rarely to be had. No line: nothing is done, and the job ends.
set -euo pipefail
# (read as a whole before it runs: the branch, and with it this file, changes under it)
main() {
git fetch -q origin "$GITHUB_REF_NAME" && git reset -q --hard FETCH_HEAD
read -r -a what <<< "$(sed -n "$1p" ios/scripts/tour-film-queue.txt)" || true
[ "${#what[@]}" -gt 1 ] || { echo "no more"; exit 0; }
echo "${what[*]}"; out="$PWD/queue/$1"; mkdir -p "$out"
sources=$(cat $(git ls-files 'ios/Santiago/*.swift' 'ios/SantiagoShared/*.swift' 'ios/SantiagoTests/*.swift' | tr '\n' ' ') | shasum | cut -c1-40)
if [ "$sources" != "$(cat ~/film/built 2>/dev/null || true)" ]; then
  ios/scripts/test-logic.sh --filter TourFilmTests > ~/film/build.txt 2>&1 || { grep "error:" ~/film/build.txt | sort -u | head -20; exit 1; }
  echo "$sources" > ~/film/built
fi
[ -d ~/film/vehicles ] || "$(ios/scripts/vehicles/setup.sh)" ios/scripts/vehicles/film.py ~/film/vehicles
python3 - "$out" "${what[@]}" <<'P'
import json, os, sys
out, kind, *rest = sys.argv[1:]; plan = json.load(open("ios/scripts/tour-film.json")); shots = {s["name"]: s for s in plan["shots"]}; made = []
if kind == "pictures":
    tries = json.load(open("ios/scripts/tour-film-try.json")) if os.path.exists("ios/scripts/tour-film-try.json") else []
    for n in rest:
        if n in shots: made += [dict(shots[n], dark=d, still=shots[n]["best"]) for d in (False, True)]
        made += [dict(shots[t["of"]], **t) for t in tries if n in ("try", t["name"])]
else:
    plan.pop("pace", None); plan["fps"] = int(rest[0]); n = rest[1]; made = [dict(shots[n.removesuffix("-dark")], dark=n.endswith("-dark"))]
# (a station that is cut open is another one: such a shot is drawn by itself)
for name, walks in (("walk", True), ("plan", False)):
    some = [s for s in made if ("walk" in s) == walks]
    if some: json.dump(dict(plan, shots=some), open(f"{out}/{name}.json", "w"))
P
export SANTIAGO_RESOURCES="$PWD/ios/Santiago/Resources/Data" TOUR_FILM_OUT="$out" TOUR_FILM_VEHICLES="$HOME/film/vehicles"
echo "name=$1-$(tr ' ' '-' <<< "${what[*]}")" >> "$GITHUB_OUTPUT"
cd ~/film/santiago-logic-*
for one in walk plan; do
  [ -f "$out/$one.json" ] || continue
  TOUR_FILM="$out/$one.json" swift test --skip-build --filter TourFilmTests 2>&1 | tee "$out/$one.txt" | grep --line-buffered -E "STILL|FILM|TROUBLE|NO FORM|rror"
done
}
main "$@"; exit
