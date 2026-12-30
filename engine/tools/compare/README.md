# Comparing two engines

Each source uses a local Rust session through `engine/tools/kante_client.py` and `engine/client/pipe.mjs`.
Install Node 24, the repository dependencies (`npm ci`) and Python protobuf (`uv run --with protobuf python …`).
Run `engine/client/build.sh` to generate the default WebAssembly program.

For `--a`, `--b` and `--engine`, pass `FILES[,WASM[,LIVE]]`. FILES is a directory containing
`release.json` or an HTTP origin serving `/client/`. WASM is the directory containing a compiled program
and defaults to `engine/client/program`. LIVE is a directory of live overlays or an origin serving `/live/`.
For an HTTP source it defaults to the same origin. Only GetMeta and GetFormation use remote RPCs and
require an HTTP origin. Other requests run locally even when a file is missing or the program fails to start.

To compare code changes, build the WebAssembly program separately in each checkout and use the same raw data.
Two URLs alone compare two releases with the same program. For example, with a reference checkout at
`/tmp/kante-main` and both data directories already built, prepare the client files before sampling.

```bash
/tmp/kante-main/engine/client/build.sh
engine/client/build.sh
/tmp/kante-main/engine/rust/target/release/kante client --data /tmp/data-a --out /tmp/data-a/client
engine/rust/target/release/kante client --data /tmp/data-b --out /tmp/data-b/client
# samples (24 000 points: 40 % register addresses, 20 % beside streets and paths, 10 % station coordinates, 10 %
# stations by id, 12 % off the network (more than 50 m from any way), 8 % near the border; a walk from each to an
# address 100 m – 2.5 km away; 4 800 trips from any of them to an address 3 – 60 km away, each at an hour from
# 05:00 to 23:00 and in one of the three profiles)
cd engine/rust && cargo build --release -p kante-link --bin compare
target/release/compare sample /tmp/data-b 24000 7 > /tmp/samples.json
# ask both
python3 ../tools/compare/compare.py diff --a /tmp/data-a/client,/tmp/kante-main/engine/client/program --b /tmp/data-b/client \
  --samples /tmp/samples.json --data-a /tmp/data-a --data-b /tmp/data-b --bin target/release/compare --out /tmp/cmp
# A's own search code on B's graph, for the lost stops (--main-probe): built in A's worktree
cp ../tools/compare/main-probe.rs /tmp/kante-main/engine/rust/crates/walk/examples/probe.rs
(cd /tmp/kante-main/engine/rust && cargo build --release -p kante-walk --example probe)
# (then add --main-probe /tmp/kante-main/engine/rust/target/release/examples/probe to the compare.py line above)
# every pair of ways a lift of A joins, checked in B; and the lift edges in one graph and not the other
target/release/compare lift-pairs /tmp/data-a/built/walkgraph.bin /tmp/data-b/built/walkgraph.bin
target/release/compare lifts /tmp/data-a/built/walkgraph.bin /tmp/data-b/built/walkgraph.bin
```

What it checks (`summary.json`):

- **reach** (`Reach`): the stops each point may walk to, normal, step-free and in a wheelchair, within 5,
  10 and 20 minutes; how much later B reaches the stops both reach (and by which candidate: B says `point` or
  `door`); and every stop A reaches and B does not with its cause from the built data (`compare explain`: B links
  the stop elsewhere, B's graph puts the start elsewhere, or A's own walk to it, recomputed on A's graph, uses an edge,
  a joint, a node's tags or a lift B's graph does not have as it is); with `--main-probe`, also whether A's own search
  code reaches the stop on B's graph (if not, the loss is the graph's, not B's code's).
- **walks** (`PlanWalk`): where A routes, does B; B's length and time against A's; every pair over 1.5 ×.
- **through**: the straight lines of each walk (from the point to the network and from it to the end) that run
  through a building, by B's outlines and a test of its own (`compare through`: points every 25 cm, some more than
  30 cm inside a building and some more than 30 cm outside it), and whether they are drawn solid or step-free.
- **plans** (`Plan`, Tuesday 24 November 2026): where A has a journey, does B, and does it arrive later;
  every trip that loses its journey or arrives more than five minutes later, with whether B reaches A's first and
  last stop and when.
- **cost** (`--only cost`): `Plan` and `PlanWalk` latency, four requests at a time.

## Auditing one engine

`compare.py audit` asks one engine (no reference) on a fresh sample and counts the answers that break what must always hold:
a guessed end labelled step-free; in the step-free and wheelchair profiles a guessed end without its alert; a
straight line onto the network through a building (`compare through`) not marked a guess; legs out of order, a
journey's times not its legs', an arrive-by journey after its deadline; a reach stop over its limit or lost with more
time; and any error or timeout (not the answer that no stop is within walking distance of a remote place, which
it counts on its own). Plans are asked departing and arriving by, with their earlier and later pages.

```bash
python3 engine/tools/compare/compare.py audit --engine http://127.0.0.1:8092 --data /tmp/data-b --bin target/release/compare \
  --seed 1 [--points 5000 --trips 1000] [--out /tmp/audit-1]
```

It prints each count with up to five JSON requests to replay locally, writes every violation to `violations.json`, and exits 1
if any count is not zero.

## Does it find the fastest journey?

`compare.py fastest` asks one engine random trips across the country and checks each answer two ways: against SBB's planner
(transport.opendata.ch; about a thousand questions a day), and against the engine itself — leaving later can never get
you there earlier, so a question asked a few hours later that finds an earlier arrival shows a journey the first
answer missed.

```bash
# 400 trips between stations of the feed (any two, one of them a large station, or two within 60 km), on a weekday,
# a Saturday and a Sunday; --points asks from and to a point 50–600 m beside each station, as the app does
python3 engine/tools/compare/compare.py fastest sample --gtfs engine/data/raw/gtfs/gtfs.zip --engine http://127.0.0.1:8092 \
  --trips 400 --out /tmp/trips.json [--points]
# the same trips on another build, or with other routing options (SBB's answers are kept)
python3 engine/tools/compare/compare.py fastest rerun --in /tmp/trips.json --engine http://127.0.0.1:8091 --out /tmp/trips-a.json \
  [--set maxWalkMin=40]
# every trip where SBB arrives more than five minutes earlier, with both journeys
python3 engine/tools/compare/compare.py fastest report --in /tmp/trips.json --legs
# the engine against itself (exits 1 if a later question finds an earlier arrival)
python3 engine/tools/compare/compare.py fastest later --in /tmp/trips.json --engine http://127.0.0.1:8092
```

Not every trip SBB wins is a journey the engine should have found. SBB lets you change in the timetable's minimum
change time, which can be less than the walk between the two platforms takes, starts at a neighbouring station at
once, and walks up to about twenty minutes in a straight line; the engine walks the way there is, at the traveller's
pace, and goes beyond the traveller's longest walk only for half an hour gained. What was a fault of the search when
this was written (November 2026): journeys of more than seven rides were never found, a change at a village stop was
missed for the two minutes added to every change, a place whose bus does not run for sixteen hours, or whose nearest
stops nothing calls at out of season, had no journey at all, and a walk a minute over the longest was never taken,
whatever it saved (the first bus at five instead of home at midnight).

## Same answers

A shared session failure or timeout cannot establish equality. The command exits with an error if a program cannot
start, a reply is malformed or the time limit is exceeded. Refusals such as a missing station are compared normally.

`compare.py same` asks two engines (two builds on the same data) every request of a fixed set and reports every answer that
differs, exactly, with each method's latency: for a change that must not change any answer (how the engine stores its
data). `same-requests.jsonl` is the set for the data built in December 2026 (timetable to 12 December), all on
Thursday 10 December 2026 with every time explicit: Search (373: the search-eval suites), Reverse (300), Plan (396:
sample trips, station to station, station to address, pin to station; three profiles, a third arriving by, some
with hills; 96 earlier and later pages), PlanWalk (300, 100 m – 3 km), Reach (200), Departures (200: stations and
quays), Due (100), GetTrip (150), Vehicles (50), Identify (50), Match (50) and GetMeta. GetFormation is not in it: it
asks SBB's formation service (a key, and only for today and the next days).

```bash
# the set (only for new data): samples, then the requests that need ids from answers made from one engine's answers
engine/rust/target/release/compare sample <data dir> 1500 7 > /tmp/samples.json
uv run --with protobuf python -I engine/tools/compare/compare.py requests --samples /tmp/samples.json \
  --engine http://127.0.0.1:8211 --seed 1 --out engine/tools/compare/same-requests.jsonl
# A against B: diffs.jsonl (both answers and every path that differs), summary.json; exits 1 on any difference
uv run --with protobuf python -I engine/tools/compare/compare.py same --a http://127.0.0.1:8211 --b http://127.0.0.1:8212 \
  --requests engine/tools/compare/same-requests.jsonl --out /tmp/same [--repeat 3] [--only Plan,GetTrip] [--ignore-build]
# one engine's latency
uv run --with protobuf python -I engine/tools/compare/compare.py same --a http://127.0.0.1:8211 \
  --requests engine/tools/compare/same-requests.jsonl --out /tmp/lat --only-latency --repeat 3
```

Latency is from sending a request to the last byte of its answer, asked one at a time (`--threads 1`, the default)
in one persistent local session per source; with `--repeat K` the median of K, and an engine whose K answers are not all the same is
counted as `unstable` (unstable.jsonl). Left out of the comparison, and nothing else (two instances of one binary
on one data dir, `--no-ignore`, give 0 other differences in 2 170 requests, and 0 unstable with `--repeat 3`):

- `Plan.tookMs`: the search's own run time.
- with `--ignore-build` only, `GetMeta.commit` and `GetMeta.release`: the commit the binary was built from and the
  name of its folder, which differ between two builds by design.

A request left to "now" is not run-to-run noise but a request that must not be in the set: GetTrip without `t` gives
the vehicle's position now (`position.t`), PlanWalk without `time` the walk's `dep` and `arr` now.

## Mixed local query load

Use a release server on `127.0.0.1` with live feeds disabled for metadata and file downloads. Run one rate at a time from the repository root. Keep the seed and
duration fixed as you raise the rate (up to 1,000 requests/s for 60 seconds, in multiples of 20 total requests).

```bash
uv run --with protobuf python -I engine/tools/compare/capacity.py --port 8211 --rate 100 --duration 20 --seed 1
```

Setup checks the timetable, screens plans and departure boards from the fixed set, and holds one journey per
usable plan. After five seconds of the same mix, the script measures 10% Plan, 40% Search, 25% Departures and
25% Refresh. Up to 64 Python workers queue requests to one local engine. The result measures the throughput
and queueing of a single client session. JSON reports setup and warm-up separately. Each measured p95 includes
errors and starts at the scheduled time. The five-second deadline includes time spent waiting for a worker
and for the shared local session. Record the feed, WebAssembly build and CPU allocation with each run.
