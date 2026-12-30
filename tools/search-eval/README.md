# Search evaluation

The default run works offline. It applies today's web search and ranking code to archived candidates.
It measures what changed in the page, including parsing, deduplication and ordering. To measure the
current Rust search index itself, use a packed release and `--fresh`.

## Run the checks

From the repository root, install the Node dependencies and the Rust `wasm32-unknown-unknown` target.
The harness loads the shared ranking rules through the web test helper.

```bash
npm run search-eval -- --recorded-map --check
npm run search-eval -- --suite li --recorded-map --check
npm run search-eval -- --suite kinds --check
npm run search-eval -- --suite reverse --check
```

The main and Liechtenstein recordings predate the removal of the map centre from name searches.
Strict replay (`npm run search-eval`) reports missing keys. `--recorded-map` can use a recorded
request at the original map centre for the same case. Where parsing changed, it can use the original
typed name, the old stop prefix handling or the name previously used for a category. The harness
clears candidate caches between cases because the same shop name can have different recordings in
different towns. This option is offline only and refuses `--record`, `--fresh`, `--kante` overrides
and baseline updates. Category tests use public map views. Separate web tests cover privacy.

## Test a new index

Build [the browser program](../../engine/client/README.md) first. Point the harness at a server
hosting the release files. The Node process runs Rust WebAssembly locally. It downloads the timetable,
index files and any needed live data. No search text, reverse query or map centre is sent as an RPC.
The files selected for download can indicate parts of a search or an area.

```bash
engine/client/build.sh
npm run search-eval -- --kante http://127.0.0.1:8115 --fresh --check
npm run search-eval -- --kante http://127.0.0.1:8115 --suite kinds --fresh --check
```

`--record` fills gaps and `--fresh` replaces the engine answers used by a run. The default data origin
uses `answers.json.gz` or `answers-<suite>.json.gz`. A different origin uses its own file with the
host in the name. A full unfiltered recording prunes unused engine responses from the selected
archive. `--shard k/n` splits large runs. `--parallel n` controls concurrency for kinds and reverse.
`--pace ms` spaces out calls to the local engine.

All historical third-party responses come from files. Missing references are reported as missing.
The harness never sends a query to Photon, swisstopo, OpenStreetMap or Wikidata. `--photon` selects
a read-only historical baseline for the main or Liechtenstein suite. It does not add Photon to current
results. The main Photon baseline covers `--group place,category`.

## What the scores mean

- **Main** covers 2,077 queries for 424 targets. **li** covers 140 queries for Liechtenstein stops,
  addresses, places, postcodes and villages. Each case goes through the web page's `search()` and
  through Kante `Search` alone. Both report top-1, top-3, top-10, mean reciprocal rank and the share
  of empty lists. The page displays three rows before “Show more”. `--check` compares the page's top-3
  share to its baseline. Use `--group stop --show 10` to inspect ten misses.
- **kinds** covers 300 category and location pairs. The reference reconstructs a historical list from
  archived Photon results and OpenStreetMap and Wikidata details. The candidate uses Kante's tag
  search and the page's current ranking. **rec40** measures the share of reference places found in the
  first 40 candidates. **rec10** restricts the reference to the first ten shown. **pool** measures recall
  in the pool used by the page. **near5** checks the five nearest. The report also shows empty lists,
  unnamed places, distance and the availability of photos, hours and websites. `--check` gates mean rec40.
- **reverse** covers 500 pins, including 50 on named places and 30 near Liechtenstein addresses.
  It compares current Kante label formatting with a recorded Photon reference. **exact** compares the
  full text. **same** ignores “Near” and house numbers to identify the same place or street. `--check`
  gates the share marked **same**.

Checks also fail for missing answers or an unusable baseline. `--update-baseline` saves the ranks
or scores after a deliberate change. Use it only with complete current recordings. Historical
recordings and a fresh index can have very different candidate sets.

## Cases and judgments

`node tools/search-eval/prepare.mts --targets --out <dir>` chooses targets from ATLAS,
OpenStreetMap and the national amenities lists. `queries.jsonl` contains alternative phrasings,
abbreviations, typos and descriptions for these targets. `node tools/search-eval/prepare.mts --cases`
places each case near the destination or in a different town, depending on whether it needs local context.

For the other suites, extract points from Geofabrik's Switzerland and Liechtenstein data, then generate cases.

```bash
uv run --no-project --with osmium python -I tools/search-eval/osm-points.py switzerland-latest.osm.pbf liechtenstein-latest.osm.pbf points.json.gz
node tools/search-eval/prepare.mts --suites --osm points.json.gz
```

New cases need matching historical references for comparisons that use them. Keep the original cases
and archives together for reproducible checks.

`--judge-out <file>` writes ungraded lists with the query, intended result, map position and first three
rows. Grades in `judged.jsonl` run from 0 to 3 and assess usefulness beyond the rank of the target.
The latest grade for an identical list wins.
