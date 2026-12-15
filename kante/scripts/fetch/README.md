# kante/scripts/fetch

One part a region: `<region>.sh` fetches the raw inputs of a region other than Switzerland (whose inputs
`../fetch-data.sh` has always fetched itself, into `data/raw/`). `../fetch-data.sh` runs the parts of the regions
`KANTE_REGIONS` names (`ch,de,at`; the same variable `kante build` reads), after Switzerland's inputs, each in a shell
of its own.

A part

- is sourced, with `set -euo pipefail`, in the `kante/` folder; it has `fetch <url> <dest> [check [max seconds]]`
  (keeps a file that is there unless `--refresh`; downloads beside it and replaces it only when whole; a `.zip` must
  be one), `young <file> <days>`, `timetable_year [day]`, `$RAW`, `$UA`, `$refresh`, `$REGION` and `$REGION_RAW`
  (`$RAW/<region>`);
- writes only under `$REGION_RAW`, each file where the engine's region table expects it
  (`../../engine/crates/core/src/region/<region>.rs`; `kante regions --regions <region>` prints the paths): add the
  line there and the download here;
- has a section a kind of input (timetable feeds and stop registry; the map; address registers and terrain): add
  to the one yours belongs to, and make the folder of a file before writing it or its `.part` (`fetch` does);
- keeps the file there is when a download fails, and fails (a non-zero status) only when an input the build cannot do
  without is missing (a section names it in `missing_inputs`; the part's last line fails then, after every section
  has run): the script then warns and goes on, or stops with `KANTE_REQUIRE_REGIONS=1`;
- asks politely: one download at a time, a pause between two from the same server, the script's `$UA`, nothing that
  names a person. What is downloaded is data, never run. Credentials (Austria's national timetable needs an account)
  come from the host's environment, never from this repository; without them the part says so and leaves that input out.

The terrain (`registers-terrain.sh`): `dem_tiles` writes `$REGION_RAW/dem/URL`, the terrain tiles the
build reads the heights of; `../fetch-data.sh --elevation` runs it alone for each region `KANTE_REGIONS` names, so that
adding hills to data fetched before needs nothing else.

The address registers (`registers-terrain.sh`): a file is kept as published where a state publishes one, and replaced
only by one the engine reads (`de_register_ok`, `at_register_ok`). Where a state offers only a service,
`service_register` reads it piece by piece within a time limit: Brandenburg's and Saarland's OGC API Features page by
page into the HK-DE text (`ogc_hk.py`), Lower Saxony's INSPIRE WFS, which pages nothing, in square tiles into its own
GML (`inspire_ad_wfs.py`, about 2.6 million addresses; a tile with too many cut in four). The latter keeps what it has
fetched beside the file (`ni.zip.parts/`), so a run stopped by its limit or the service goes on where it stopped, and
writes `ni.zip` only when it holds as many distinct addresses, streets and administrative units as the service counts
(tested against a stand-in: `../test_inspire_ad_wfs.py`).
The calendar (`calendar.sh`): `calendar <dest> <cc>…` writes OpenHolidays' folders of those countries and `SOURCE`
(the commit) to `<dest>`, the region's `calendar` path; `../fetch-data.sh` runs it for Switzerland and Liechtenstein.

MVV's files (`de.sh`): `mvv_csv <dest> <url> <encoding> <least rows> <what is lost> <column>…` writes one CSV and
`SOURCE` (the file, its date and the day it was fetched) to a folder of the region table: the stops' fare zones
(`fares`) and the regional buses' loads (`occupancy`), each only when it has the columns the engine reads; a failed
fetch keeps the file there is.

The timetables and the registry (`feeds.sh`): a feed is fetched when it is not there, with `--refresh`
unless its source still has the very file (`<file>.url`), and by itself when the one there runs out within two weeks.
A download replaces the file there is only when it is a feed the importer reads, with service days still to come
(`gtfs_ok`). Austria's national feeds (`mvo.py`) need the host's account: `KANTE_MVO_TOKEN`, or `KANTE_MVO_USER`
and `KANTE_MVO_PASSWORD`, or `<data>/secrets/mvo.json` (`{"user": "…", "password": "…"}` or `{"token": "…"}`). The
account must have accepted the portal's data licence (log in, open a data set, accept "Datenlizenz Mobilitätsverbünde
Österreich"; once for all sets): until then the portal answers the file request with 451, and the part says so and
leaves the national feeds out (a region without any timetable file fails its part). Run against the portal on 14 December 2026 (token by password grant, the nine
timetable sets and the stop register); the failures other than 451 are tested against a stand-in only
(`../test_mvo.py`). They are Austria's only
timetable source: ÖBB's own file and Wiener Linien's own are not fetched or read (their journeys are in the rail
set and in the Eastern Region's).
