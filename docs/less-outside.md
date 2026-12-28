# Less outside

Use **Options → Less time outside** when planning a trip on a cold, hot or wet day. While it is on (it stays on
until switched off; the setting is `lessOutside`), the journey shown first is the one that keeps you outside least
for little more time, and every journey says how many minutes of it are outside. It changes no route the engine
finds: it asks for more of them and chooses among them differently.

What it is worth was measured before it was built: [engine/tools/outside/RESULTS.md](../engine/tools/outside/RESULTS.md)
(3 000 trips replayed against the measured times of November and December 2026: 29 % less time outside for 1.8
minutes later, on average).

## What counts as outside

The engine reckons it (`engine/rust/crates/answer/src/outside.rs`) and says it with each journey (`Journey.outside`), when it is asked to
choose ([journeys.md](journeys.md)); `apps/web/src/outside.ts` does the same for an engine that does not yet:

- **Walking**: each stretch of the engine's walk is open, under a roof (an arcade, a passage through a building),
  underground (an underpass, or floors below the street) or indoors, from the walk's `covered` ranges and `levels`.
  Its seconds are the walk's, by distance. A walk without a path is all open.
- **Waiting** for a ride, from when you get to the stop to when it leaves: at the stop, under what is over it
  (`shelter.json`, below). The time the vehicle already stands at the stop is waited in it. A wait long enough to walk to
  the nearest indoor space and back with a minute in hand is spent there.
- **Riding** is inside.

*Minutes outside* in the list and the journey header are the open and roofed ones. The choice weighs them as the
cold does: open 1, roof ½, underground ¼, indoors and in a vehicle 0.

## The journey shown first

`least_outside()` in `engine/rust/crates/answer/src/choose.rs`: of the journeys arriving at most 10 minutes after the quickest (with *Arrive by*: leaving at most
10 minutes before the latest), the least `arrival + 2 × weighted time outside`, where leaving before the quickest costs
the minutes it is earlier, and each change adds what missing it is expected to cost: its chance of being missed by the
time it leaves (49 % under 30 s … 3 % at 8 minutes or more, as measured) times a wait for the next vehicle (the trip's
headway where the engine gives one, else 7.5 min for a tram, 10 for a bus, 15 for an S-Bahn, 30 for other trains), in
time and outside.

With it on, the engine searches twice: as always, and once more with a maximum walk of 8 minutes and
two more minutes at each change, for the journeys that ride closer to the door and keep their changes. The answers are
merged. A journey opened again with your settings (a reload, a saved journey, a link) is looked for among both answers;
at a link's sender's pace there is only the first request. A journey is left out of the list as beaten by another only
when that one also keeps you outside no longer.

## Where it shows

- The trip card’s **Options** button opens the Walking and accessibility section of Settings.
- Each row of the journeys: a fourth line, "9 min outside", and the stretches outside drawn over the dotted walks and
  waits of its bar.
- The journey's header: "45 min · 1 change · 9 min outside".
- A change with two minutes or more to wait: where to wait ("Roof at the stop", "Wait indoors, 1 min away", "No roof
  known at the stop").

## Shelter data: `shelter.json`

What is over each Swiss boarding point, from OpenStreetMap (137 kB: the boarding points are packed by stop into one text, see
`tools/build_platforms.py --shelter`). The one copy is `engine/rust/crates/answer/src/shelter.json`, built into the engine;
`npm run shared` writes the iPhone app's and `data/stops/shelter.js` from it.

`data/stops/shelter.js` is for an engine that does not choose yet: the page loads it the first time the switch is on (49 kB gzipped; `shelterOf()`
in `apps/web/src/outside.ts` reads it; the site has it as `shelter-<hash>.js`, named by its content, so a page reads only its own
build's). A plan then waits for it up to 4 s, a journey opened from a link or a reload as well. Until it has come every
stop counts as open; `outside()` keeps each journey's answer only until it comes, so the list and the sheet are
worked out again with it then. Built in two steps:

```bash
(cd engine/rust && cargo run --release -p kante-link --bin shelter -- <engine data dir>) > shelter.csv
python3 tools/build_platforms.py --shelter shelter.csv && npm run shared
```

The engine's `shelter` tool classifies each stop of the timetable by where it is matched in OpenStreetMap: indoors,
underground, under a roof (a covered way, a stop tagged `shelter=yes`, an `amenity=shelter` within 15 m, inside a
roof or station outline) or open, and finds the nearest indoor space within 4 minutes on foot (a waiting room, a
station hall, an indoor corridor). `build_platforms.py --shelter` keeps the boarding points that have a roof or such a space: 18 000
of them. A stop OpenStreetMap says nothing about counts as open.

## Not yet

- The engine does not route walks to prefer covered ways; the minutes saved by walking are those of the ways it takes.
- No weather: the switch is the traveller's. Nothing is said about temperature or health.
