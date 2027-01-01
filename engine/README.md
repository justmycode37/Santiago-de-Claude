# Kante engine

The Rust journey planner from the Kante prototype (Powercoders-Hackathon, branch `nikitas-implementation`,
commit `48937e8`). It plans door-to-door trips on the national timetable with its own multi-level walking
network, ties every departure to the exact bus bay, tram edge or platform, and applies live delays from
opentransportdata.swiss.

The apps plan, search, read departure boards and locate vehicles locally. The server at [the configured origin](../shared/server.json) supplies packed data files and live overlays. It answers metadata and train formation RPCs. [Live data](docs/LIVE-API.md) explains the estimates and their limits.

| Path | What |
|---|---|
| `rust/crates/` | The engine. `docs/ARCHITECTURE.md` explains the crates; `docs/ROUTING-50X.md` documents the format-4 routing architecture and benchmarks |
| `client/bench.mjs`, `client/quality.mjs` | Reproducible WASM speed (fast + simulated 4G) and 297-case quality comparison suites |
| `scripts/fetch-data.sh` | Downloads the timetable, the stop registry, OpenStreetMap Switzerland, the building address register and the occupancy forecast (about 1 GB); `--elevation` swisstopo's terrain model, for hills (its URL: the build keeps the heights the walks read, some 400 MB) |
| `scripts/plan.py` | Plans a trip from the command line |

Vehicles are placed on their own line's tracks and roads, laid onto OpenStreetMap by `kante build`
([docs/LIVE-API.md](docs/LIVE-API.md#the-way-vehicles-take)), not on straight lines between stops.

## Running it

Needs Rust, about 6 GB of disk and 5 GB of memory.

```sh
cd engine
scripts/fetch-data.sh                                   # → data/raw
scripts/fetch-data.sh --elevation                       # optional: hills (without it walks are timed as if flat)
(cd rust && cargo build --release -p kante-server)
scripts/fetch-data.sh --border                          # optional: Liechtenstein and the countries around, cut by the binary (docs/CROSS-BORDER.md)
scripts/fetch-data.sh --wikidata                        # optional: photos and logos for search results (slow: ~50 min)
rust/target/release/kante build --data data           # raw inputs in data, station graphs embedded at compile time
rust/target/release/kante client --data data --out data/client
client/build.sh                                      # WebAssembly for the site and CLI tools
rust/target/release/kante serve --data data --port 8080 --app none
scripts/plan.py "Zürich HB" "Ostermundigen, Rüti" 2026-11-23T08:00 steps=1
```

`--app <dir>` serves the app's `apps/web/dist/` beside the API (`--app none`: the API only). A page address falls back to
`index.html`; a file that is not there is a 404, so the app's add-ons and other parts loaded on demand can tell an
updated app from a failed download ([docs/extensions.md](../docs/extensions.md#the-kante-engine)).

## API

The network and local clients share protobuf. [proto/kante/v1/engine.proto](proto/kante/v1/engine.proto) is the contract, and
[proto/README.md](proto/README.md) says how to generate code from it and try a call. Any website may call it (CORS
is open). What `Search` finds and returns (places with their icon, cuisine, hours and photo) is in
[docs/SEARCH.md](docs/SEARCH.md).

## The live-data key

Live data needs a free key from [opentransportdata.swiss](https://api-manager.opentransportdata.swiss/),
subscribed to SIRI-ET and, for fresher forecasts, GTFS-RT. Put it in `data/secrets/otd.json` as
`{"siri-et": "…", "gtfs-rt": "…"}` (or the environment variables `KANTE_OTD_KEY` and `KANTE_OTD_GTFS_RT_KEY`);
without a GTFS-RT key the SIRI-ET one is tried for both. `data/` is git-ignored: never commit the key. Without
a key the engine runs on the timetable alone. `"formation"` (or `KANTE_OTD_FORMATION_KEY`), a key subscribed to the
Train Formation Service, opens `GetFormation` (a train's coaches, passed on from the
service; see `../docs/train-formation.md`).

Learned travel times (optional): `data/profiles/hop.csv.gz` and `dwell.csv.gz`, made by
`python3 -I engine/tools/measure/ist_daten_hops.py --days 15 --cache DIR --write-profile` (files
`profile_hop.csv.gz` and `profile_dwell.csv.gz`). Our server rebuilds them weekly (`deploy/deploy.sh --refresh-data`).

Occupancy forecast (optional): `data/occupancy/occupancy.zip`, opentransportdata.swiss's daily
[occupancy forecast](https://opendata.swiss/en/dataset/occupancy-forecast-json-dataset) (SBB, BLS, Thurbo, SOB, zb;
about three months ahead), fetched by `scripts/fetch-data.sh` (alone: `--occupancy`). The running engine reads it
by itself (a new file within ten minutes) and puts it on the trains' calls (`StopCall.occupancy`); GetMeta lists
"occupancy" while one is loaded. Our server fetches it daily (`deploy/deploy.sh --refresh-data`).

## Things to know

- `scripts/fetch-data.sh` takes the timetable year in force on the day it runs (a new one starts on the
  second Sunday of December); our server fetches it again twice a week (`deploy/deploy.sh --refresh-data`).
  In the last 30 days of a timetable year it joins the next year's timetable to it (`scripts/merge-gtfs.py`),
  so trips after the change can be planned before it; our server tries every night until it has.
- Step-free routes have gaps where OpenStreetMap lacks lifts or ramps, and some walks inside stations
  are drawn wrong. The Kante README in Powercoders-Hackathon lists the known problems.
