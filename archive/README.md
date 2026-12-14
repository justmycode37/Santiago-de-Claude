# Archive

The site, engine, data builds and tests do not use these files. Older notes use paths relative
to the repository root. Look under `archive/` for the corresponding files, or see
[earlier snapshots](#earlier-snapshots). Some scripts need inputs that were never committed.

| Path | What it is |
|---|---|
| `demo/` | The [pitch film](demo/pitch-v4.mp4), its [render project and production notes](demo/pitch-video/README.md) and the colour palette |
| `slides/` | The pitch deck |
| `livemap/` | The live map of every Swiss vehicle: a prototype with its own server and path finder (its README), with its first version and the scripts that measured it. The app draws the live vehicles itself now; the measuring scripts the engine's host still runs stay in `livemap/measure/` |
| `data/`, `tools/build-{help,help-ch,services,bern-accessibility,bern-frequency,streets}.mts`, `tools/fetch-raw.sh` | Hackathon datasets nothing reads any more (help for newcomers, service points, fares, stop access and frequency, street hazards) and their builders |
| `tools/ar_bench.mts`, `range_detector.mts`, `range_eval.mts`, `png.mts`, `glide_replay.mts`, `audit_station_platforms.py` | One-off benches and audits (AR reading range and labels, vehicle glide, platform positions) |
| `docs/` | Their reports, verification logs, research notes, the AR recognition plan (its rules are in `docs/ar.md`), the merge plan of the November branches and a proposal that was not built |

## Earlier snapshots

Git history retains the [RightSide iOS app](https://github.com/justmycode37/Santiago-de-Claude/tree/0c22fc9cf143b3cafb629df917167dd0ef433101/archive/rightside)
and the [original recordings and pitch production files](https://github.com/justmycode37/Santiago-de-Claude/tree/0c22fc9cf143b3cafb629df917167dd0ef433101/archive/demo).
The web app still uses the [display benchmark](../tools/display-bench/README.md).

To extract both snapshots from a full clone into a temporary directory, run this from the repository root.

```sh
dest=$(mktemp -d) && git archive 0c22fc9cf143b3cafb629df917167dd0ef433101 archive/rightside archive/demo | tar -x -C "$dest"
echo "$dest/archive"
```
