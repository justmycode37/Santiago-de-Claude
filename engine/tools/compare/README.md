# Comparing two engines

Asks two running engines — A, the reference (usually `main`), and B, the change — the same questions on national
samples and summarises where they differ. Both must be built from the same raw data.

The scripts ask the engines over their protobuf API (engine/proto) through `engine/tools/kante_client.py`, and
need `google.protobuf`: python3-protobuf, or `uv run --with protobuf python3 …`. Both engines must serve it.

```bash
# A: main (any build that serves the protobuf API, which has Reach). Its engine is in kante/engine/, as before the new folder layout;
# for a commit after it: engine/rust/ in all the paths of A
git worktree add /tmp/kante-main origin/main
(cd /tmp/kante-main/kante/engine && cargo build --release -p kante-server)
# both builds from the same raw data (data dirs whose raw/ link to one place)
/tmp/kante-main/kante/engine/target/release/kante build --data /tmp/data-a --force
engine/rust/target/release/kante build --data /tmp/data-b --force
# serve them
.../kante serve --data /tmp/data-a --port 8091 &
.../kante serve --data /tmp/data-b --port 8092 &
# samples (24 000 points: 40 % register addresses, 20 % beside streets and paths, 10 % station coordinates, 10 %
# stations by id, 12 % off the network (more than 50 m from any way), 8 % near the border; a walk from each to an
# address 100 m – 2.5 km away; 4 800 trips from any of them to an address 3 – 60 km away, each at an hour from
# 05:00 to 23:00 and in one of the three profiles)
cd engine/rust && cargo build --release -p kante-link --bin compare
target/release/compare sample /tmp/data-b 24000 7 > /tmp/samples.json
# ask both
python3 ../tools/compare/compare.py diff --a http://127.0.0.1:8091 --b http://127.0.0.1:8092 \
  --samples /tmp/samples.json --data-a /tmp/data-a --data-b /tmp/data-b --bin target/release/compare --out /tmp/cmp
# A's own search code on B's graph, for the lost stops (--main-probe): built in A's worktree
cp ../tools/compare/main-probe.rs /tmp/kante-main/kante/engine/crates/walk/examples/probe.rs
(cd /tmp/kante-main/kante/engine && cargo build --release -p kante-walk --example probe)
# (then add --main-probe /tmp/kante-main/kante/engine/target/release/examples/probe to the compare.py line above)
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

It prints each count with up to five `curl` lines to replay, writes every violation to `violations.json`, and exits 1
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
on a kept-alive connection; with `--repeat K` the median of K, and an engine whose K answers are not all the same is
counted as `unstable` (unstable.jsonl). Left out of the comparison, and nothing else (two instances of one binary
on one data dir, `--no-ignore`, give 0 other differences in 2 170 requests, and 0 unstable with `--repeat 3`):

- `Plan.tookMs`: the search's own run time.
- with `--ignore-build` only, `GetMeta.commit` and `GetMeta.release`: the commit the binary was built from and the
  name of its folder, which differ between two builds by design.

A request left to "now" is not run-to-run noise but a request that must not be in the set: GetTrip without `t` gives
the vehicle's position now (`position.t`), PlanWalk without `time` the walk's `dep` and `arr` now.

## Mixed capacity on loopback

With a separate Kante server on `127.0.0.1` without live feeds, run one rate at a time from the repository root. Keep the seed and
duration fixed as you raise the rate (up to 1,000 requests/s for 60 seconds, in multiples of 20 total requests).

```bash
uv run --with protobuf python -I engine/tools/compare/capacity.py --port 8211 --rate 100 --duration 20 --seed 1
```

Setup checks the timetable, screens plans and departure boards from the fixed set, and holds one journey per
usable plan. After five seconds of the same mix, the script measures 10% Plan, 40% Search, 25% Departures and
25% Refresh across 100 simulated addresses. It uses up to 64 persistent connections without retries.
JSON reports setup and warm-up separately. Each measured p95 includes errors and starts at the scheduled time.
Dispatch lag includes waiting for a worker. Deadlines include gRPC deadlines, socket timeouts and any request
taking at least five seconds, including those already expired before dispatch. Error and deadline counts can overlap.

Start at 20 requests/s for 60 seconds, one request per address every five seconds on average. Aim for fewer
than 1% errors and a p95 below two seconds for Plan and half a second for the other methods. Increase the rate
only if the driver keeps up. Compare `sent` with `count` and check dispatch lag before attributing delays to the server.
For each successful Plan the driver subtracts the engine's reported planning time from the elapsed time after
dispatch. The p95 of that difference (`outside_plan_p95_ms`) includes queueing, transport and any parallel
work that outlasted the main plan. Record the feed, server build, CPU allocation and plan slots with each run.
