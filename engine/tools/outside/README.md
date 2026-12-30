# Less time outside: does it make a difference?

A study, not a feature: before building a "less time outside" mode into the planner (for cold, heat and rain), it
measures how many minutes outside such a mode would save on real Swiss trips, what it would cost in travel time, and
which part of it is worth building. Results: [RESULTS.md](RESULTS.md).

## What it does

1. **Where you wait** (`kante-link`'s `shelter` binary): for every boarding point, what it is under: `indoor`,
   `underground`, `roof` (OpenStreetMap's `shelter=yes` / `covered=yes` on the stop or platform, a covered way, an
   `amenity=shelter` within 15 m, inside a roof, station or shelter outline) or `open`; and the walk to the nearest
   indoor way or waiting room within 4 minutes.
2. **The journeys there are** (`compare.py outside sample`): 3 000 door-to-door trips between addresses of the official building
   register (60 % within one of eight cities, 25 % between a city and its suburbs, 15 % between cities), on eight
   weekdays of November and December 2026 between 06:30 and 20:30. Each is asked of a Kante engine five ways (its
   default answer and next page, walks to the first and from the last stop cut to 8 and 5 minutes, two minutes more
   at every change, both), and every distinct journey is kept.
3. **What happened** (`compare.py outside istdaten`): the open Ist-Daten of the same days, every vehicle's measured arrival and
   departure at every stop.
4. **The comparison** (`compare.py outside analyse`): per trip, the fastest journey against the one a "less time outside" mode would
   pick, by the timetable and replayed against the measured times (missed connections planned again with the
   engine, as the app would), with and without live departure times.

Minutes outside are weighted by what is over you (`--weights`): `cold` counts open 1, roof 0.5, underground 0.25,
indoors and in a vehicle 0; `rain` counts roofs 0.1 and underground 0; `open-only` counts everything but indoors as 1.

## Running it

Build the [local client](../compare/README.md) and use absolute paths for DATA and STUDY below.

```bash
cd engine/rust && cargo build --release -p kante-server -p kante-link --bin kante --bin shelter
target/release/kante build --data DATA && target/release/kante client --data DATA --out DATA/client
target/release/shelter DATA > STUDY/shelter.csv
cd ../tools/outside
uv run --with protobuf python3 ../compare/compare.py outside istdaten STUDY/istdaten 2026-11-16 2026-11-17 2026-11-19 2026-11-20 2026-11-24 2026-11-25 2026-12-01 2026-12-03
uv run --with protobuf python3 ../compare/compare.py outside sample --data DATA --engine DATA/client --trips 3000 --workers 12 \
  --days 2026-11-16,2026-11-17,2026-11-19,2026-11-20,2026-11-24,2026-11-25,2026-12-01,2026-12-03 --out STUDY/candidates.jsonl.gz
uv run --with protobuf python3 ../compare/compare.py outside analyse --candidates STUDY/candidates.jsonl.gz --shelter STUDY/shelter.csv \
  --istdaten STUDY/istdaten --out STUDY/out --engine DATA/client [--weights cold|rain|open-only]
```

The Ist-Daten are online for about 50 days; the timetable in `DATA` must cover the days asked. About 3 GB of
downloads (kept reduced: 35 MB a day), 15 minutes in all on 32 cores.
