# Scale & Swiss gate harness (`kante/tools/scale/`)

Tools that guard the DACH expansion's non-negotiable requirements (`docs/dach/plan.md`):
Swiss answers stay unchanged, and memory, hardware, and latency stay flat as Germany and Austria are added.

Run all scripts inside WSL (`Ubuntu`) with the shared Python venv (`~/dach/venv/bin/python`) and ext4 working
directories under `~/dach/j` (never build under `/mnt/c`).

| File | Purpose |
|---|---|
| `swiss-gate.sh` + `gate_report.py` | End-to-end Swiss gate for any commit: archives sources, builds `kante-server`, builds fresh Swiss caches from shared raw inputs, measures cold + incremental timetable-only rebuild, serves on a free port ≥ 8110, runs 3 alternating `same.py` passes under `heavy.lock` against the `main` reference (`127.0.0.1:8101`), compares answers with ride-line geometry tolerance (`--geom-tol 0.25`), private/file-backed RSS (start / after / idle), start time, median-of-3 latency (labelled if taken under load), build peak/time, and cache sizes/hashes. Exits non-zero on failure. |
| `analyze_line_diffs.py` | Groups ride-line shape shifts beyond tolerance by unique transit hop with coordinates/lengths, and lists every non-shape difference one by one. |
| `bisect-step.sh` | Fast Swiss-gate bisection helper (`--methods … --build-only …`) for narrowing a regression already caught by `swiss-gate.sh`. |
| `synthetic-curve.sh` | Replicates Switzerland `k = 1, 4, 8, 16` times via `kante-raptor`'s `raptor-query scale` (non-overlapping shifted copies, prefixed ids; single walk graph/search) and reports private memory, start time, `scratch:` working memory, `lb_graph` heap, and Swiss-request latencies vs `k`. Takes `heavy.lock` for `k ≥ 8`. |
| `dach_requests.py` | Generates reproducible German (`de-requests.jsonl`) and Austrian (`at-requests.jsonl`) request sets matching `same-requests.jsonl` (12 methods, stations weighted by GTFS departure count, OSM addresses/POIs, Plan distance classes: city, 20–50 km, 100–300 km, > 500 km, cross-border CH↔DE / CH↔AT / DE↔AT). |
| `classify_dach_diffs.py` | Classifies `same.py`'s `diffs.jsonl` when comparing Swiss-only vs DACH-loaded engines on `same-requests.jsonl`: allows a Swiss difference only when the new answer uses a non-Swiss trip, stop, or footpath (or known `ADDED` meta fields). |
| `memlimit_bench.py` | Benchmarks an engine under a real cgroup v2 memory cap (`systemd-run --user --scope -p MemoryMax=… -p MemorySwapMax=0`) with file cache dropped (`posix_fadvise(DONTNEED)`), running cold 1-thread, warm 1-thread, warm 8-thread, and geographically interleaved far-apart cities, recording p50/p95/p99, major page faults, `RssAnon`/`RssFile`, cgroup peak/OOM events, and kills. |
| `test_scale_tools.py` | Offline unit tests for the classifier, gate report parser, and city interleaver. |

## Quick commands (WSL)

```bash
# Swiss gate on a commit
bash kante/tools/scale/swiss-gate.sh origin/t3/germany-austria-support

# Synthetic scaling curve (k = 1, 4, 8, 16)
bash kante/tools/scale/synthetic-curve.sh --data ~/dach/ch-main --ks "1 4 8 16" --pairs 100

# Memory-limit benchmark (cold + warm + 8-thread + interleaved far-apart cities)
~/dach/venv/bin/python -B kante/tools/scale/memlimit_bench.py \
    --bin ~/dach/j/runs/<sha>/kante --data ~/dach/j/runs/<sha>/data \
    --requests kante/tools/compare/same-requests.jsonl \
    --memory-max 1500M --out ~/dach/j/memlimit-1500M.json

# Classify Swiss diffs on a DACH-loaded engine
~/dach/venv/bin/python -B kante/tools/scale/classify_dach_diffs.py /path/to/diffs.jsonl

# Unit tests
~/dach/venv/bin/python -B -m unittest kante/tools/scale/test_scale_tools.py
```
