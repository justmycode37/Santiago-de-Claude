# kante/scripts/fetch

One part per region: `<region>.sh` fetches the raw inputs of a region other than Switzerland (whose inputs
`../fetch-data.sh` fetches directly into `data/raw/`). `../fetch-data.sh` runs the parts named by `KANTE_REGIONS`
(`ch,de,at`; the same variable `kante build` reads) after Switzerland's inputs, each in its own subshell.

A part:

- is sourced with `set -euo pipefail` in `kante/`, with `fetch <url> <dest> [check [max seconds]]` (keeps existing files
  unless `--refresh`; downloads to `.part` and replaces only when complete; verifies `.zip`), `young <file> <days>`,
  `timetable_year [day]`, `$RAW`, `$UA`, `$refresh`, `$REGION` and `$REGION_RAW` (`$RAW/<region>`);
- writes only under `$REGION_RAW` at the paths in `kante_core::region` (`kante regions --regions <region>`);
- keeps existing files on download failure and fails (non-zero via `missing_inputs`, after every section runs) only
  when a required input is missing (`fetch-data.sh` warns unless `KANTE_REQUIRE_REGIONS=1`);
- fetches politely (one download at a time, pause between requests to the same server, `$UA`, no personal info); all
  downloaded files are treated as untrusted data and never executed.

Shared helpers live in `lib.sh` and `check.py`:

- **Feeds & stop registries (`lib.sh`, `check.py`, `mvo.py`)**: fetched when missing, with `--refresh` unless upstream
  matches `<file>.url`, and automatically when a feed runs out within 14 days; validated (`gtfs_ok`, `zhv_ok`,
  `openstation_ok`, `mvo_stops_ok`) before replacing. Austria's MVO sets require host credentials (`KANTE_MVO_TOKEN`,
  `KANTE_MVO_USER` + `KANTE_MVO_PASSWORD`, or `<data>/secrets/mvo.json` with `{"user": "…", "password": "…"}` or
  `{"token": "…"}`, never in the repository) and one-time acceptance of "Datenlizenz Mobilitätsverbünde Österreich"
  (451 otherwise; tested in `../test_mvo.py`). ÖBB's own GTFS is not fetched (in set 66); Wiener Linien's GTFS is
  fetched only for Vienna's line colours.
- **Address registers & terrain (`lib.sh`, `check.py`, `ogc_hk.py`, `inspire_ad_wfs.py`)**: published archives are kept
  as published after validation (`de_register_ok`, `at_register_ok`). Service-only states use `service_register` within
  a time cap: Brandenburg & Saarland via OGC API Features (`ogc_hk.py` -> HK-DE text), Lower Saxony via non-paging
  INSPIRE WFS (`inspire_ad_wfs.py`, ~2.6M addresses -> square tiles + prefix splits into GML, resumable in
  `ni.zip.parts/`, swapped only on exact feature counts; tested in `../test_inspire_ad_wfs.py`). `dem_tiles` writes
  `$REGION_RAW/dem/URL` (also run alone by `../fetch-data.sh --elevation`).
- **Calendars & MVV CSVs (`lib.sh`, `check.py`, `de.sh`)**: `calendar <dest> <cc>...` writes OpenHolidays' country
  folders and `SOURCE` commit (also run by `../fetch-data.sh` for CH+LI); `mvv_csv <dest> <url> <encoding> <least rows> <what is lost> <column>...`
  writes MVV fare zones and regional bus loads with `SOURCE` attribution, keeping existing files on failure.
