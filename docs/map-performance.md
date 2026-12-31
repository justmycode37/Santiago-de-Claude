# How long the map takes on a phone

`tools/perf/phone-map.mjs` measures opening the map (normal and satellite), changing to satellite, and drawing a planned
route (from Bern to Zürich HB by default), on a first visit and on later ones.

```bash
npm run build -- --release --no-config
export PLAYWRIGHT_DIR=<folder whose node_modules has playwright-core> CHROME=<a Chromium>
node tools/perf/phone-map.mjs --runs 4 --net 4g,train --switch --json before.json
# change something, build again
node tools/perf/phone-map.mjs --runs 4 --net 4g,train --switch --json after.json
node tools/perf/phone-map.mjs compare before.json after.json
```

`--requests` lists every request of one session, `--shots <dir>` takes screenshots, `--dist <dir>` measures
another build, `--cpu 1` is this computer's own speed. Linux only.

## What makes the numbers repeatable

- **Network**: each browser runs in a network namespace of its own, with the kernel (`netem`) delaying and limiting every
  packet: `4g` is 50 ms round trip and 30 Mbit/s, `train` 120 ms and 4 Mbit/s. Connections, TLS and HTTP/2 are real, and
  the workers and the service worker pay for them too.
- **Servers**: all answers are recorded once and replayed, the engine's with the time it took. A session that asked for
  something not recorded is repeated, never counted. The app's clock is fixed (through `sessionStorage`: `?clock=` in the
  address would turn off what the app fetches ahead).
- **Processor**: Chrome's own CPU throttling slows only the page's main thread. The map's tiles are read in workers, so it
  hides much of the work (the other benchmarks here use it). This one runs the browser on four processors shared
  with busy loops, which slows every thread alike (measured: 3.9 to 4.0 times for `--cpu 4`; tasks under 5 ms, 3 times).
- **The browser runs already**: before each visit its graphics process has started and drawn once. Started cold, this
  computer's driver holds back the first frame by a second at the slowed speed. (The tables of "Before" were measured without this.)
- **Visits**: `first` has an empty profile. `again` closes the browser and opens it with everything it kept. `nextday`
  also empties the browser's HTTP cache, so only the service worker's caches are left.

Two runs of the same build differed by 1 to 2% in their medians (four sessions each); *first tile* is less steady, by up to 10%.

What it does not show: the graphics chip is the computer's own, so drawing itself is faster than on a phone, and Safari is
not covered. The times are for comparing builds, not a promise for a certain phone.

## Results since the changes below, 23 December 2026

Medians in ms, two to four sessions, before (commit 5101ac2b4) → after, both measured the same way. *Seen*: a map, or the journey's line, is
drawn, whoever drew it (for the quick line: the first frame after its canvas is there; not whether something covers it). *Page*: from the page's arrival. *Answer*: from the engine's answer.

| | 4G, `--cpu 1` | 4G, `--cpu 4` | Train, `--cpu 4` |
| --- | --: | --: | --: |
| Map seen, opened again | 631 → 72 | 4,835 → 412 | 4,916 → 360 |
| … from the page | 626 → 67 | 4,762 → 342 | 4,838 → 306 |
| Map seen, first visit | 1,764 → 1,618 | 5,641 → 4,075 | 9,811 → 8,875 |
| Line seen, first route, from the tap | 799 → 458 | 2,863 → 807 | 7,302 → 1,123 |
| … from the answer | 392 → 10 | 2,337 → 207 | 6,396 → 87 |
| Everything drawn, first route | 3,913 → 1,337 | 3,050 → 4,381 | 12,774 → 6,225 |
| Downloaded for it | 9.6 → 1.3 MB | 3.0 → 1.4 MB | 5.4 → 1.5 MB |

With `--cpu 2` (after only): the map again after 196, the line 75 after the answer.

What a tap cannot get under: the engine takes about 250 ms to plan Bern–Zürich, and the network its round trip. *Everything
drawn* counts the walks through the stations too, which now come last. So on the slow phone on 4G it is
1.3 s later than it was, though the map and the line are complete no later than before (*drawn*: 3,135 → 2,942).

What was changed:

- **A picture of the map** (`apps/web/src/app/map-picture.ts`, `apps/web/src/inline/map-picture.ts`): kept at the first map drawn, some 130 kB on a phone (at
  most 500 kB; none where tiles failed to load) in `localStorage`, and shown at the next start as soon as the page is read, where the map will be. It follows the map until that is drawn,
  then goes. Only where the app opens as it did (same window width, theme and view, flat, within a third of the screen).
- **The graphics check of `start-guard.ts`** waits for a failed start where a picture is kept: that phone has drawn a map.
- **The journey's line drawn at once**: the map's engine has it in the frame after the answer ([map-engine.md](map-engine.md#the-travellers-layer)). (It was a canvas of its own then, until MapLibre had
  drawn its line.)
- **The camera goes to the journey as it is asked for** (`fitEnds()`, `apps/web/src/app/pill.ts`), not to the destination first, and cuts
  instead of flying where more than three zooms lie between: the tiles of the view come while the engine plans, and none of the zooms between.
- **Terrain only at rest, up to three tile workers, tiles not cut**: MapLibre drew the map then. The engine asks for heights only when the map is tilted, and has two workers.

## Before, 23 December 2026 (commit 5101ac2b4)

MapLibre still drew the map. This and the next section are kept for their causes; the files they name are gone.

Medians in ms at `--cpu 4`. *First tile*: any map in view. *Full*: every tile and label in view.

| Opening | 4G: first tile | 4G: full | Train: first tile | Train: full | Downloaded |
| --- | --: | --: | --: | --: | --: |
| Map, first visit | 5,657 | 6,204 | 9,218 | 9,838 | 2,175 kB |
| Map, again | 5,506 | 6,019 | 5,443 | 6,006 | 14 kB |
| Map, next day | 5,443 | 5,860 | 5,490 | 6,042 | 500 kB |
| Satellite, first visit | 3,227 | 4,947 | 6,511 | 8,246 | 2,477 kB |
| Satellite, again | 2,720 | 4,779 | 2,500 | 4,610 | 14 kB |
| Satellite, next day | 3,010 | 4,981 | 2,786 | 4,693 | 409 kB |

| Route Bern–Zürich HB, from the tap | Engine's answer | Line on the map | Everything drawn | Downloaded |
| --- | --: | --: | --: | --: |
| 4G, map, first visit | 536 | 2,896 | 3,164 | 4.2 MB |
| 4G, map, again | 524 | 2,769 | 2,938 | 0.45 MB |
| 4G, satellite, first visit | 516 | 3,012 | 3,310 | 3.0 MB |
| Train, map, first visit | 850 | 6,243 | 13,951 | 5.9 MB |
| Train, map, again | 668 | 3,129 | 3,192 | 0.45 MB |
| Train, satellite, first visit | 1,099 | 2,010 | 12,900 | 5.3 MB |

Changing to satellite on 4G: 2,438 on the first visit, 2,250 with everything kept.

With a faster processor (4G, first visit): the map is full after 3,167 (`--cpu 2`) and 1,860 (`--cpu 1`), the line is there
after 1,220 and 645. But all is drawn only after 3,000 and 3,956, with 4.8 and 9.5 MB: see the terrain below.

## Why it was slow

Each cause was removed in a build of its own and measured (4G, first visit, normal map, four sessions).

**Opening the map is the processor's work, not the network's.** With everything cached it downloads 99% less and is 3%
faster on 4G. About 2.5 s are the page's own scripts starting. Most of the rest is one worker cutting two city tiles:

- MapLibre starts one worker, except in Safari, and `apps/web/src/app/map.ts` asks for three only there.
- The tiles end at zoom 14 and the map opens at 15. MapLibre's default (`zoomLevelsToOverscale: 4`) cuts each into zoom 15
  tiles, and reads the whole tile again for each.

| Build | Full, first visit | Again |
| --- | --: | --: |
| As it is | 6,204 | 6,019 |
| Three workers | 5,191 | |
| No cutting | 4,948 | 4,852 |
| Both | 4,653 | 4,337 |

**A route waits for five things one after another.** The engine's answer is there after 0.5 s, the line after 2.9:

1. `routeStationWalk()` (`apps/web/src/app/routing.ts`) works out the indoor walks of the listed journeys on the main thread as soon
   as the answer is there: 1.0 s of the 2.5 s that follow, in which the main thread never rests.
2. The `transit` state that hides labels and buildings under a route makes MapLibre read all tiles in view again, though the
   camera is about to leave them.
3. `warmDem()` (`apps/web/src/app/terrain.ts`) makes the relief visible 1.5 s after the first map is drawn, at strength 0 while the map is flat. So
   the camera's flight fetches 3D terrain nobody sees, at every zoom it passes: 3.3 of a first route's 4.2 MB. The more
   frames a phone draws, the more zooms it asks for.
4. The base map's tiles for the new view queue behind these in the same worker.
5. The line is in one source with its labels, so MapLibre holds it back until their font has come.

| Build | Line, 4G | Everything, 4G | Everything, train |
| --- | --: | --: | --: |
| As it is | 2,843 | 3,127 | 13,951 |
| No terrain while flat | 2,820 | 2,820 | 3,298 |
| Line in a source without labels | 2,530 | 3,100 | |
| Indoor walks after the line | 2,274 | 4,428 | |
| No flight (camera jumps) | 2,915 | 3,130 | 6,831 |
| Three workers | 2,955 | 3,145 | |
| Tiles not read again | 2,811 | 3,127 | |
| All of these | 1,226 | 2,913 | 4,667 |

One alone gains little, as the next one is then in the way. Indoor walks later without the terrain fix even take longer until
everything is drawn: the flight gets more frames, and those ask for more terrain. On the train profile the line itself is
there after 6,243 as it is and 1,636 with all of these.
