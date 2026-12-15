# kante/scripts/fetch

Region fetch scripts sourced by `../fetch-data.sh` (under `set -euo pipefail`, cwd `kante/`) for each region in
`KANTE_REGIONS` other than `ch`. Each `<region>.sh` writes only under `$REGION_RAW` (`$RAW/<region>`) at the paths
in `kante_core::region` (`kante regions --regions <region>`), using `fetch`, `young`, `timetable_year`, `$RAW`, `$UA`,
`$refresh`, and the shared helpers in `lib.sh`.

- **Feeds & registries (`lib.sh`, `mvo.py`)**: fetched when missing, on `--refresh` if upstream changed (`<file>.url`),
  or when a feed expires within 14 days; validated (`gtfs_ok`, `zhv_ok`, `openstation_ok`, `mvo_stops_ok`) before replacing.
  Austria's MVO sets need host credentials (`KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or `<data>/secrets/mvo.json`)
  and one-time licence acceptance (451 otherwise).
- **Registers & terrain (`lib.sh`, `ogc_hk.py`, `inspire_ad_wfs.py`)**: published zips kept as-is after validation
  (`de_register_ok`, `at_register_ok`); OGC/WFS-only states (BB, SL, NI) paged/tiled politely (`inspire_ad_wfs.py`
  resumes from `<out>.parts/` and swaps only on exact count match). `dem_tiles` writes `$REGION_RAW/dem/URL` (also via
  `../fetch-data.sh --elevation`).
- **Calendars & MVV CSVs (`lib.sh`, `de.sh`)**: atomic directory swap with `SOURCE` attribution; failures keep existing files.
- A region part fails (non-zero) only when a required input is missing (`missing_inputs`); `fetch-data.sh` warns unless `KANTE_REQUIRE_REGIONS=1`.
