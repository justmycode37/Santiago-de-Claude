#!/usr/bin/env bash
# A region's calendar (`Region::calendar`): OpenHolidays' public and school holidays (openpotato/openholidaysapi.data,
# ODbL), the folders of the region's countries as the project publishes them (src/<cc>/: subdivisions.csv,
# groups.csv, holidays/holidays.*.csv), and SOURCE, the commit they are from. The `holidays` step of `kante build`
# places them on the states' boundaries of the region's map (docs/regions.md, "Public and school holidays"). Sourced
# by fetch-data.sh (Switzerland and Liechtenstein) and by a region's part (uses its $refresh, $UA).

OPENHOLIDAYS=https://codeload.github.com/openpotato/openholidaysapi.data/tar.gz/refs/heads/main

# calendar <dest> <cc>…: the project's main branch (half a megabyte), within two minutes; a failed download, or one
# without every country's public holidays in the columns the engine reads (kante_core::holidays), keeps the calendar
# there is. Optional: without one the engine has no holidays (a place's opening hours on a holiday are not said).
calendar() {
  local dest=$1 tmp
  shift
  if [[ -s $dest/SOURCE && $refresh -eq 0 ]]; then echo "have  $dest"; return 0; fi
  tmp=$(mktemp -d)
  echo "fetch $dest"
  if curl -fsSL --retry 3 --max-time 120 --retry-max-time 120 -A "$UA" -o "$tmp/calendar.tar.gz" "$OPENHOLIDAYS" &&
    python3 -I -c '
import csv, io, os, sys, tarfile
archive, out, countries = sys.argv[1], sys.argv[2], sys.argv[3:]
with tarfile.open(archive) as t:
    # (`git archive` names the commit in the header)
    commit = t.pax_headers.get("comment", "")
    for m in t.getmembers():
        parts = m.name.split("/")
        if not m.isfile() or len(parts) < 4 or parts[1] != "src" or parts[2] not in countries: continue
        rel = parts[2:]
        if any(p in ("", ".", "..") for p in rel) or not rel[-1].endswith(".csv"): continue
        path = os.path.join(out, *rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f: f.write(t.extractfile(m).read())
need = {"StartDate", "Type", "Name"}
for cc in countries:
    p = os.path.join(out, cc, "holidays", "holidays.public.csv")
    if not os.path.exists(p): sys.exit(f"no public holidays of {cc}")
    with open(p, encoding="utf-8-sig", newline="") as f:
        rows = list(csv.reader(f, delimiter=";"))
    if not rows or not need <= set(rows[0]) or len(rows) < 50: sys.exit(f"{p}: not the columns the engine reads")
with open(os.path.join(out, "SOURCE"), "w") as f:
    f.write(f"openpotato/openholidaysapi.data@{commit}\n" if commit else "openpotato/openholidaysapi.data\n")
' "$tmp/calendar.tar.gz" "$tmp/out" "$@"; then
    rm -rf "$dest.old"
    mkdir -p "$(dirname "$dest")"
    [[ -d $dest ]] && mv "$dest" "$dest.old"
    mv "$tmp/out" "$dest" && rm -rf "$dest.old" && echo "wrote $dest ($(cat "$dest/SOURCE"))"
  elif [[ -s $dest/SOURCE ]]; then
    echo "keep  $dest (could not fetch a new one)"
  else
    echo "warning: no calendar at $dest: the engine will have no holidays there" >&2
  fi
  rm -rf "$tmp"
  return 0
}
