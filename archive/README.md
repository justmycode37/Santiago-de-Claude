# Archive

Earlier versions, experiments, benchmarks, research notes and raw footage: kept for reference, not part of the site,
the engine, the data builds or the tests. Each file is at `archive/<the path it had>`, so paths written inside it read
as from the repository root with `archive/` in front. Nothing here is built, type-checked or tested; scripts may need
inputs that were never committed.

| Path | What it is |
|---|---|
| `demo/` | The raw screen recordings, the pitch film (`pitch-v4.mp4`) and everything it was made from (`pitch-video/`, its own README), the colour palette |
| `slides/` | The pitch deck |
| `livemap/` | The live map of every Swiss vehicle: a prototype with its own server and path finder (its README), with its first version and the scripts that measured it. The app draws the live vehicles itself now; the measuring scripts the engine's host still runs stay in `livemap/measure/` |
| `rightside/` | RightSide, the native iOS companion (SwiftUI/ARKit), archived on 6 December 2026 as a frozen snapshot: the web app is the client. Its own README; the display bench's recordings and Python OCR front end stay live in `tools/display-bench/` |
| `data/`, `tools/build-{help,help-ch,services,bern-accessibility,bern-frequency,streets}.mts`, `tools/fetch-raw.sh` | Hackathon datasets nothing reads any more (help for newcomers, service points, fares, stop access and frequency, street hazards) and their builders |
| `tools/ar_bench.mts`, `range_detector.mts`, `range_eval.mts`, `png.mts`, `glide_replay.mts`, `audit_station_platforms.py` | One-off benches and audits (AR reading range and labels, vehicle glide, platform positions) |
| `docs/` | Their reports, verification logs, research notes, the AR recognition plan (its rules are in `docs/ar.md`), the merge plan of the November branches and a proposal that was not built |
