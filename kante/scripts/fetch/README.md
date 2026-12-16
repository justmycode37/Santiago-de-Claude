# kante/scripts/fetch

Per-region raw-input fetchers (`<region>.sh`) sourced by `../fetch-data.sh` in a subshell for each non-Swiss region in `KANTE_REGIONS` (e.g. `ch,de,at`). Shared helpers live in `lib.sh` and `check.py` (untrusted download validators & URL parsers).

## Contract
- Sourced under `set -euo pipefail` in `kante/`, with `fetch`, `young`, `timetable_year`, `$RAW`, `$UA`, `$refresh`, `$REGION`, `$REGION_RAW`.
- Writes only under `$REGION_RAW`, matching `kante regions --regions <region>` (`engine/crates/core/src/region.rs`).
- Keeps existing files on download failure; sets `missing_inputs` and exits non-zero only if a required build input is missing (`../fetch-data.sh` warns unless `KANTE_REQUIRE_REGIONS=1`).
- Polite fetching: one download at a time, pauses between same-host calls, `$UA`, all downloads validated as untrusted data.

## Components
- **Feeds & registries (`lib.sh`, `check.py`)**: `feed_part` skips unchanged sources via `<file>.url` stamp and refreshes feeds expiring within 14d; `gtfs_ok` checks required GTFS tables, stop counts/prefixes, and remaining service days.
- **Austria MVO (`mvo.py`, `../test_mvo.py`)**: uses `KANTE_MVO_TOKEN`, `KANTE_MVO_USER`+`KANTE_MVO_PASSWORD`, or `<data>/secrets/mvo.json` (account must accept "Datenlizenz Mobilitätsverbünde Österreich", else HTTP 451 -> exit 5).
- **Address services (`ogc_hk.py`, `inspire_ad_wfs.py`, `../test_inspire_ad_wfs.py`)**: OGC API Features (BB, SL) and resumable INSPIRE WFS tiling (NI, `ni.zip.parts/`).
- **Terrain & calendars (`lib.sh`)**: `dem_tiles` (Mapterhorn PMTiles URL, also run by `--elevation`), `calendar` (OpenHolidays + `SOURCE`), `mvv_csv` (MVV CSV + `SOURCE`).
