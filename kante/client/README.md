# On-device routing for the web app

The web app runs scheduled journeys, walking directions, place search, reverse lookup,
departures and trip details in a shared module worker. The UI uses these paths by default.
A failed search or route never falls back to a server. Add `?engine=off` to disable
the separate backend for live vehicles, due trips, train formations and shared journeys.

The worker fetches static files as needed, so an uncached area still needs a connection.
Boards and journey times follow the timetable, without real-time delays or cancellations.
Ride lines join scheduled calls, and transfers can have approximate geometry.

## Build

Use Node 22.18+ and Rust. Start with a matching timetable, links, walking graph,
walking attributes and search index from [kante build](../README.md). Include slopes
for hill-aware routing. From the repository root, run

```sh
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --version 0.2.130 --locked
bash kante/client/build.sh kante/data/built
npm run build
```

The CLI version must match the engine's Cargo.lock. The script stages the WebAssembly
module and exported data together in the ignored directory `kante/data/client`.
Both `npm run dev` and `npm run build` copy the files and worker into `dist/kante-local`.
Re-run the export after changing Rust or the source dataset, then rebuild the site.

If the export is missing, the web build tries to generate it from `kante/data/built`.
Without either dataset, development builds warn and release builds fail.
Publish the complete directory from one build. Serve the WASM as `application/wasm`
and compressed binary data as ordinary bytes. The worker handles decompression.

## Loading and memory

- The timetable date picker reads `meta.json`. The first transit query loads the national
  snapshot (8.9 MiB for feed 20261215). Trip records share text and service patterns.
  The worker indexes active trips for the requested date and adjacent service days.
  A preference for fewer stairs or step-free transfers can load an additional table.
- Prefix search loads a catalog and matching compressed files independently of transit.
  It keeps the last assembled index and up to 4 MiB of compressed data. Short prefixes
  sample prominent candidates, so fuzzy results and rankings can differ from the full index.
- Nearby categories and reverse lookups read spatial tiles with a separate 4 MiB cache.
  Reverse lookup considers addresses within 60 m and tagged places within 500 m.
- Walking uses tiles around the endpoints and intermediate places. The radius depends on
  pace and walking time. The worker retains the current neighborhoods and up to 4 MiB of
  compressed tiles. Station IDs alone need no walking tiles. Nearby stations with known
  coordinates can also offer a direct walk.

## Verify

Choose a departure inside the exported timetable. If you set `CARGO_TARGET_DIR`,
use its release directory for the native executable.

```sh
node kante/client/compare.mjs kante/engine/target/release/kante-client 2026-12-28T08:00 --walk --search
```

This runs the built worker under Node against local files. It compares the native and
WebAssembly planners, checks UI requests with the backend disabled and unreachable,
and tests walking directions and departure board conversion. Add `--stress` to cycle
through eight locations over 48 queries. The reported WASM size measures linear memory
only. The timings exclude internet latency.

Compare the exported data with the original full indexes using

```sh
KANTE_BUILT="$PWD/kante/data/built" KANTE_SEARCH="$PWD/dist/kante-local/search" \
  KANTE_WALK="$PWD/dist/kante-local/walk" KANTE_SNAPSHOT="$PWD/dist/kante-local/transit.bin" \
  cargo test --manifest-path kante/engine/Cargo.toml --locked --release -p kante-client -- --include-ignored --nocapture
```
