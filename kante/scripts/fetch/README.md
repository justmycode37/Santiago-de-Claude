# kante/scripts/fetch

One part per non-Swiss region: `<region>.sh` fetches its raw inputs into `$REGION_RAW` (`$RAW/<region>`), sourced by
`../fetch-data.sh` in a subshell for each region in `KANTE_REGIONS` (e.g. `ch,de,at`). Shared helpers live in
`lib.sh` (download, retry/keep, `feed_part`, `mvo_part`, `register_part`, `service_register`, `sh_register`,
`dem_tiles`, `calendar`, `mvv_csv`) and `check.py` (untrusted download validators & URL parsers).

## Contract for a region part

- Sourced with `set -euo pipefail` in `kante/`, with `fetch <url> <dest> [check [max]]`, `young <file> <days>`,
  `timetable_year [day]`, `$RAW`, `$UA`, `$refresh`, `$REGION`, `$REGION_RAW`.
- Writes only under `$REGION_RAW`, matching `kante regions --regions <region>` (`engine/crates/core/src/region.rs`).
- Keeps existing files on download failure; sets `missing_inputs` and exits non-zero at the end only when a required
  build input is missing (`../fetch-data.sh` warns and continues unless `KANTE_REQUIRE_REGIONS=1`).
- Polite fetching: one download at a time, pauses between same-host calls, `$UA`, downloads treated as untrusted data.

## Helpers & credentials

- **Timetables & stop registries (`lib.sh`, `check.py`)**: `feed_part` skips unchanged sources via `<file>.url` stamp
  and auto-refreshes feeds expiring within 14 days; `gtfs_ok` validates required GTFS tables, stop counts/prefixes,
  and remaining service days.
- **Austria MVO (`mvo.py`)**: requires host credentials (`KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or
  `<data>/secrets/mvo.json`) whose account has accepted "Datenlizenz Mobilitätsverbünde Österreich" (else HTTP 451 ->
  exit 5). Tested against a mock portal in `../test_mvo.py`.
- **Address services (`ogc_hk.py`, `inspire_ad_wfs.py`)**: page/tile through OGC API Features (BB, SL) and INSPIRE
  WFS (NI, resumable in `ni.zip.parts/`; tested in `../test_inspire_ad_wfs.py`) within time limits.
- **Terrain & calendars (`lib.sh`)**: `dem_tiles` writes Mapterhorn's PMTiles URL (`--elevation` runs it alone);
  `calendar` extracts OpenHolidays CSVs + `SOURCE` commit; `mvv_csv` writes MVV CSV + `SOURCE` dates.
