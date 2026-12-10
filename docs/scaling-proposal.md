# Scaling to a million users: a proposal

> **For discussion only, not for merging.** This document records two answers about scaling the system: what
> would have to change to serve 1M users with the current design, and what the cheapest possible design (the
> "speed of light", SOL) looks like. Load and cost figures are back-of-envelope estimates unless marked as
> measured.

## 1. Where the system stands today

- **Engine.** One `kante serve` process on a single machine, put on the internet by a Cloudflare tunnel
  ([deploy/README.md](../deploy/README.md)). The same machine rebuilds the engine and its data from `main` every
  two minutes and restarts it, with a few seconds of downtime at each restart.
- **App.** Static files on GitHub Pages, with about 67 MB of data in the build (`platforms.js` alone is 2.5 MB).
- **State.** The engine keeps the timetable, walk network and search index in memory, about 4 GB. Nothing is
  stored per user: saved places and history stay on the device. The only data written on the server is shared
  journeys, kept as one JSON file each on local disk
  ([shares.rs](../kante/engine/crates/server/src/shares.rs)).
- **Built-in limits:**
  - At most 200 open `StreamVehicles` streams per process
    ([liveapi.rs](../kante/engine/crates/server/src/liveapi.rs), `MAX_STREAMS`).
  - Vehicle lists are computed 4 at a time (`App::heavy`).
  - Plans and `Due` boards run one per CPU core. Requests over that wait in a queue with no cap and no deadline
    (`run_heavy`).
  - Shared journeys are capped at 1,000 writes an hour in total and 200,000 kept.
  - The train-formation proxy is capped at 30 calls a minute and 18,000 a day, with a cache per process
    ([formation.rs](../kante/engine/crates/server/src/formation.rs)).

## 2. Rough load at 1M users

The assumptions are 1M monthly users, about 300k on a given day, and about 30k at once in the commute peak.

| Work | Peak rate (estimate) | Cost per request |
|---|---|---|
| Plan | 100–300/s | About 30 ms journey search plus up to 200 ms walk search when it isn't cached ([ARCHITECTURE.md](../kante/docs/ARCHITECTURE.md)) |
| Live times of the ride you're on (`livePoll`, every 30 s, [pill.ts](../src/app/pill.ts)) | About 1,000/s | Computed per request |
| Nearby vehicles (every 15 s, [live-vehicles.ts](../src/app/live-vehicles.ts)) | About 2,000/s | Computed per request for that user's map area |

Plans alone need tens of cores, which means a few large machines rather than hundreds. Live polling is the
bigger load, and every user sees the same live data, so most of it is repeated work.

## 3. Scaling the current design

Most important first:

1. **Compute live data once per update and serve it from a cache.** Vehicles per map tile, departures per stop
   and trip status per trip, recomputed on each live update and served as cacheable `GET` URLs with short cache
   lifetimes. gRPC-Web uses POST, which CDNs don't cache. The cost then follows the number of tiles and stations
   instead of the number of users, and the 200-stream limit goes away.
2. **Real hosting.** The app on a proper CDN. Several engine copies behind a load balancer in two or more zones.
   Each copy needs about 4 GB of memory, and about 40% more in the 30 days before a timetable change, when two
   years are joined.
3. **Build once, then deploy.** Build the binary and data caches once in CI or on a builder, store the result,
   and roll it out without downtime. Readiness should wait until the data has loaded. Today anyone who can push
   to `main` runs code on the server, so add a release step.
4. **One live-data ingest.** Each copy polls opentransportdata.swiss itself, so N copies would use N times the
   key's quota. One ingest service should fetch the feeds and send each update to the copies. Train formations
   need a shared cache, loaded ahead of time for every train, or a bigger plan with the provider.
5. **Shed load instead of queueing it.** Give the request queues a limit and a deadline and answer
   `RESOURCE_EXHAUSTED` past them. CORS is fully open and there's no limit per client, so add rate limits at the
   edge, and probably app keys or attestation. Make the 128-entry walk-search cache (`ReachCache`) much bigger.
6. **Shared journeys in central storage.** Object storage or a small database instead of local files, with the
   hourly and total caps raised.
7. **Stop calling free public services from every phone:**

   | Service | Used for | Replacement |
   |---|---|---|
   | `translate.googleapis.com?client=gtx` | UI translation | It's an unofficial endpoint. The UI text is fixed, so translate it at build time and ship it as static files |
   | `photon.komoot.io`, `overpass-api.de` | Place search and data | Host your own, or use Kante search and data built ahead of time |
   | `routing.openstreetmap.de`, `brouter.de` | Ride shapes and the backup walk router | Host your own or drop them; the engine has its own shapes |
   | `transport.opendata.ch` | Fares, how full trains are | It's a volunteer project: ask them, or find another source |
   | `tiles.mapterhorn.com`, Hugging Face, jsDelivr | Terrain, OCR models | Copy them to our own CDN |
   | Google Places | Place details | Pay for it or turn it off; the free monthly allowance won't last |

   swisstopo's tiles (`vectortiles.geo.admin.ch`) are a federal service and are probably fine, but tell them
   about the expected volume.
8. **Monitoring.** Today there are only journald logs and the `server-timing` header. Add metrics, alerts on
   live-data freshness and plan latency, and tracing.

## 4. The SOL design: cost that doesn't grow with users

Server work that grows with users can be brought down to zero. The remaining server work depends only on the
data: read each live feed once, and rebuild the timetable a few times a week. Phones do the per-user work, and
the only part that grows with users is delivering bytes, which costs nothing from a CDN that doesn't charge for
egress.

### The measurement that makes it practical

One weekday of the national timetable (10 Dec 2026), measured with
[`tools/perf/gtfs_day_size.py`](../tools/perf/gtfs_day_size.py):

| | |
|---|---|
| Trips | 193,088 |
| Stop events | 3,033,515 |
| Stops used | 57,597 |
| Distinct stop sequences | 21,682 |
| Distinct timing profiles | 36,428 |
| Stored as stop sequence + timing profile + start times | **4.3 MB raw, 0.6 MB compressed (xz)** |

That size leaves out the stop table, transfer footpaths and trip names. A complete daily package is probably
2–4 MB, which is less than the data the app already ships. The server's 668 MB `timetable.bin` holds the whole
year in planning-friendly form; a phone needs only today and tomorrow.

The engine is pure Rust with no C dependencies, which [ARCHITECTURE.md](../kante/docs/ARCHITECTURE.md) makes a
rule, so the planner can compile to WebAssembly almost as it is. A plan takes about 30 ms native and would
probably take 60–150 ms on a phone.

### Components

**Builder, a few times a week.** A GitHub Actions job or a spot VM turns timetable, OpenStreetMap and swisstopo
data into static files with versioned names:

- day timetable packages for today and tomorrow, about 0.6–2 MB each;
- walk-network tiles, so a phone fetches only the area around each end of a trip;
- a search index split by name prefix: station names whole, addresses and places in pieces fetched while typing;
- line-shape tiles, so phones can draw vehicles on their real tracks and roads;
- learned travel times and occupancy forecasts (opentransportdata.swiss publishes the forecasts as a dataset);
- pre-translated UI text, one file per language.

**Ingest, one small VM (about €4–5 a month).**

- Polls SIRI-ET and GTFS-RT once and keeps the API keys.
- Publishes on each update:
  - a small change file of delays and cancellations since the last update, tied to the timetable package version;
  - vehicle lists per map tile;
  - per-trip status files.
- Loads every train's formation ahead of time (about 10–12k calls a day against the 20k daily quota) and
  publishes them. That cost follows the number of trains, not users.
- Serves these files itself with `Cache-Control: max-age=15–30` behind Cloudflare with tiered cache, so it gets
  about one request per file per cache interval, however many people are reading.

**CDN: Cloudflare and R2.** No charge for cached traffic or for R2 egress.

**The phone:**

- plans with the WebAssembly planner on the day package and the live change file;
- routes walking legs on downloaded walk tiles;
- computes departure boards from the timetable and the delays;
- places moving vehicles along their shapes between live updates;
- searches the prefix pieces;
- reads signs for AR on the device, as today, with the models moved from Hugging Face to R2.

**Shared journeys** go in the link itself: about 200 bytes, a link of roughly 300 characters. A free-tier
Cloudflare Worker can decode the link to build the preview card.

### What still costs money per user

| Item | What to do |
|---|---|
| Google Places | Billed per request, so it can never be free at scale. Use OpenStreetMap only, or cache it hard |
| Fares (transport.opendata.ch) | There's no open fare data to bundle that we know of. Keep calling it from the phone, or drop the feature |
| Free public services in section 3, item 7 | Replace with build-time data or files on R2 |

### What it costs to build

- **It's a re-platforming, not a tweak.** The planner moves to WebAssembly, live-data matching moves from the
  engine into the ingest job, and the server's walk search (up to 200 ms near big stations) has to run on the
  phone on downloaded tiles. The 40-station warm-up, the walk-search cache and the step-free and hills logic
  move with it.
- **It's harder to change and debug.** A planner bug ships to phones. The app is already a PWA loaded from the
  CDN, so updates are no slower than today. Phones and live files must agree on which data version they hold.
- **Slow phones** spend more battery and wait longer for the first plan. A small fallback planner server would
  cover them, and its cost would follow only how many people use the fallback.
- **Licensing.** Check that opentransportdata.swiss's terms allow republishing processed live data to every
  phone. We expect they do, but it hasn't been checked.

## 5. Comparison

Rough guesses for 1M monthly users, not quotes:

| Design | Running cost | Grows with |
|---|---|---|
| Today's engine scaled out (section 3) | Several large machines, roughly €300–600 a month at Hetzner prices and several times that on AWS | Users |
| Live data as static files, server still plans | About 3–6 plan servers plus ingest, €200–500 a month | Plans |
| SOL: phones plan and route (section 4) | €5–25 a month plus a Cloudflare plan | Nothing in practice |

The middle row gets most of the savings for perhaps a fifth of the work. Moving planning onto phones is the step
that removes the last cost tied to users.

## Next measurements

- Run the script on a Sunday and on the day the new timetable starts, and add the stop table, footpaths and trip
  names to get the real package size.
- Measure the walk-network tile sizes around the busiest stations.
- Build the planner for WebAssembly and time `tools/perf/kante-plans.mts`'s trips on a mid-range phone.
- Run `tools/perf/kante-plans.mts` and `kante-latency.mts` against a production-sized server to replace the load
  estimates in section 2.
